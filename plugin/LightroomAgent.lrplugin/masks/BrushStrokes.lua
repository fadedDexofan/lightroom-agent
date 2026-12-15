local PluginLoader = require "PluginLoader"
local BrushFeather = PluginLoader.load "masks/BrushFeather"
local Contract = PluginLoader.load "Contract"
local DecimalText = PluginLoader.load "shared/DecimalText"
local MaskTypes = PluginLoader.load "masks/MaskTypes"
local Reply = PluginLoader.load "shared/Reply"

local BrushStrokes = {}

local AGGREGATE_WHAT = "Mask/Aggregate"
BrushStrokes.PAINT_WHAT = "Mask/Paint"
local PAINT_WHAT = BrushStrokes.PAINT_WHAT

local DEFAULTS = Contract.MASK_ARGUMENT_DEFAULTS.brush
local MAX_DABS_PER_STROKE = Contract.MAX_DABS_PER_STROKE
local DAB_SPACING_IN_RADII = Contract.DAB_SPACING_IN_RADII
local TOKEN_PLACES = 4
local TOKEN_SCALE = 10 ^ TOKEN_PLACES
local STORED_PLACES = Contract.STORED_MASK_DECIMAL_PLACES
local STORED_SCALE = 10 ^ STORED_PLACES
local ERASE_VALUE = 0
local DISTANCE_EPSILON = 1e-9

local function fail(message) Reply.refuse(message) end

local function rounded(value, scale) return math.floor(value * scale + 0.5) / scale end

local function tokenValue(value) return type(value) == "number" and rounded(value, TOKEN_SCALE) or value end

local function stepsBetween(from, to, radius)
    local distance = math.sqrt((to.x - from.x) ^ 2 + (to.y - from.y) ^ 2)
    return math.ceil(distance / (radius * DAB_SPACING_IN_RADII) - DISTANCE_EPSILON)
end

local function requireDabBudget(field, dabCount, radius)
    if dabCount > MAX_DABS_PER_STROKE then
        fail(
            string.format(
                "%s would need %d dabs along its path at radius %s; at most %d are allowed (use a larger radius"
                    .. " or a shorter path)",
                field,
                dabCount,
                tostring(radius),
                MAX_DABS_PER_STROKE
            )
        )
    end
end

local function parseStroke(stroke)
    local feather = BrushFeather.fromPercent(stroke.feather == nil and DEFAULTS.feather or stroke.feather)
    local erase = stroke.erase
    if erase == nil then erase = DEFAULTS.erase end
    return {
        points = stroke.points,
        radius = (stroke.radius or DEFAULTS.radius) * BrushFeather.radiusScale(feather),
        flow = tokenValue(stroke.flow or DEFAULTS.flow),
        centerWeight = rounded(BrushFeather.centerWeight(feather), STORED_SCALE),
        density = rounded(stroke.density or DEFAULTS.density, STORED_SCALE),
        erase = erase,
    }
end

function BrushStrokes.parseStrokes(strokes)
    local parsed = {}
    for index, stroke in ipairs(strokes) do
        parsed[index] = parseStroke(stroke)
    end
    return parsed
end

function BrushStrokes.storedPath(frame, stroke, radiusKey)
    local stored = { points = {}, radius = rounded(frame.longEdgeToStored(stroke[radiusKey]), STORED_SCALE) }
    for index, point in ipairs(stroke.points) do
        local x, y = frame.toStored(point.x, point.y)
        stored.points[index] = { x = x, y = y }
    end
    return stored
end

function BrushStrokes.requirePaintable(stored, field, radiusKey)
    if stored.radius <= 0 then fail(field .. "." .. radiusKey .. " is too small to paint") end
    local count = 1
    for index = 2, #stored.points do
        count = count + stepsBetween(stored.points[index - 1], stored.points[index], stored.radius)
    end
    requireDabBudget(field, count, stored.radius)
end

function BrushStrokes.toStoredFrame(strokes, frame)
    local mapped = {}
    for index, stroke in ipairs(strokes) do
        local stored = BrushStrokes.storedPath(frame, stroke, "radius")
        stored.flow, stored.centerWeight = stroke.flow, stroke.centerWeight
        stored.density, stored.erase = stroke.density, stroke.erase
        mapped[index] = stored
    end
    return mapped
end

function BrushStrokes.requirePaintableStrokes(strokes)
    for index, stroke in ipairs(strokes) do
        BrushStrokes.requirePaintable(stroke, "strokes[" .. index .. "]", "radius")
    end
end

local function clampUnit(value) return math.min(1, math.max(0, value)) end

function BrushStrokes.positionsOf(paint)
    local radius = paint.Radius
    local flow, centerWeight = tokenValue(paint.Flow), tokenValue(paint.CenterWeight or 0)
    local mode, points = false, {}
    for _, command in ipairs(paint.Dabs) do
        local tag, first, second = tostring(command):match("^(%S+)%s*(%S*)%s*(%S*)")
        local value = DecimalText.parseFinite(first)
        if tag == "d" or tag == "M" then
            local y = DecimalText.parseFinite(second)
            if value and y then
                if tag == "M" then mode = true end
                points[#points + 1] = {
                    x = value,
                    y = y,
                    radius = radius,
                    flow = flow,
                    centerWeight = centerWeight,
                    mode = mode,
                }
            end
        elseif tag == "r" and value and value > 0 then
            radius = value
        elseif tag == "f" and value then
            flow = value
        elseif tag == "h" and value then
            centerWeight = value
        elseif tag == "m" or tag == "s" then
            mode = tag == "s"
        end
    end
    return points
end

local function dabText(x, y)
    return "d "
        .. DecimalText.fixed(clampUnit(x), STORED_PLACES)
        .. " "
        .. DecimalText.fixed(clampUnit(y), STORED_PLACES)
end

function BrushStrokes.dabsAlong(stroke)
    local dabs = { dabText(stroke.points[1].x, stroke.points[1].y) }
    for index = 2, #stroke.points do
        local from, to = stroke.points[index - 1], stroke.points[index]
        local steps = stepsBetween(from, to, stroke.radius)
        for step = 1, steps do
            local fraction = step / steps
            dabs[#dabs + 1] = dabText(from.x + (to.x - from.x) * fraction, from.y + (to.y - from.y) * fraction)
        end
    end
    return dabs
end

local function brushDabs(stroke)
    local dabs = BrushStrokes.dabsAlong(stroke)
    local tokens = {}
    if stroke.flow < 1 then tokens[#tokens + 1] = "f " .. DecimalText.fixed(stroke.flow, TOKEN_PLACES) end
    if stroke.centerWeight > 0 and stroke.centerWeight < 1 then
        tokens[#tokens + 1] = "h " .. DecimalText.fixed(stroke.centerWeight, TOKEN_PLACES)
    end
    for index = #tokens, 1, -1 do
        table.insert(dabs, 1, tokens[index])
    end
    return dabs
end

local function newPaint(stroke)
    return {
        What = PAINT_WHAT,
        MaskActive = true,
        MaskInverted = false,
        MaskBlendMode = 0,
        MaskValue = stroke.erase and ERASE_VALUE or stroke.density,
        Flow = stroke.flow,
        Radius = stroke.radius,
        CenterWeight = stroke.centerWeight,
        Dabs = brushDabs(stroke),
    }
end

function BrushStrokes.newAggregate(strokes)
    local paints = {}
    for index, stroke in ipairs(strokes) do
        paints[index] = newPaint(stroke)
    end
    return MaskTypes.encode({
        What = AGGREGATE_WHAT,
        MaskActive = true,
        MaskName = "Brush",
        Masks = paints,
    }, "add")
end

function BrushStrokes.isBrush(component)
    if component.What ~= AGGREGATE_WHAT or type(component.Masks) ~= "table" then return false end
    for _, child in ipairs(component.Masks) do
        if type(child) ~= "table" or child.What ~= PAINT_WHAT then return false end
    end
    return true
end

function BrushStrokes.appendStrokes(aggregate, strokes)
    for _, stroke in ipairs(strokes) do
        aggregate.Masks[#aggregate.Masks + 1] = newPaint(stroke)
    end
    return #aggregate.Masks
end

return BrushStrokes
