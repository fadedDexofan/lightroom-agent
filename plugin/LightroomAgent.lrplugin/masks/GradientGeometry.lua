local PluginLoader = require "PluginLoader"
local Contract = PluginLoader.load "Contract"
local DecimalText = PluginLoader.load "shared/DecimalText"
local MaskTypes = PluginLoader.load "masks/MaskTypes"
local Reply = PluginLoader.load "shared/Reply"
local GradientGeometry = {}

local LINEAR = "linear"
local RADIAL = "radial"

local WHAT_OF_SHAPE = { [LINEAR] = "Mask/Gradient", [RADIAL] = MaskTypes.RADIAL_GRADIENT }
local SHAPE_OF_WHAT = { [WHAT_OF_SHAPE[LINEAR]] = LINEAR, [WHAT_OF_SHAPE[RADIAL]] = RADIAL }

local SHAPE_FIELDS = {
    [LINEAR] = { "start", "end" },
    [RADIAL] = { "center", "width", "height", "rotation", "feather", "area" },
}
local STORED_COORDINATES = {
    [LINEAR] = { "FullX", "FullY", "ZeroX", "ZeroY" },
    [RADIAL] = { "Angle", "Left", "Right", "Top", "Bottom", "Feather" },
}
local OTHER_SHAPE = { [LINEAR] = RADIAL, [RADIAL] = LINEAR }

local AREA_INSIDE = "inside"
local AREA_OUTSIDE = "outside"

local DEFAULTS = Contract.MASK_ARGUMENT_DEFAULTS
local MAX_STORED_TURN_DEGREES = 45
local QUARTER_TURN_DEGREES = 90
local HALF_TURN_DEGREES = 180
local RADIAL_VERSION = 2
local RADIAL_MIDPOINT = 50
local RADIAL_ROUNDNESS = 0
local MIN_LINEAR_LENGTH = 1e-6
local STORED_SCALE = 10 ^ Contract.STORED_MASK_DECIMAL_PLACES

local function fail(message) Reply.refuse(message) end

local function givenFields(args, fields)
    local changes = {}
    for _, field in ipairs(fields) do
        changes[field] = args[field]
    end
    return changes
end

local function samePoint(left, right)
    return math.abs(left.x - right.x) < MIN_LINEAR_LENGTH and math.abs(left.y - right.y) < MIN_LINEAR_LENGTH
end

local function validateGeometry(shape, geometry)
    if shape == LINEAR and samePoint(geometry.start, geometry["end"]) then
        fail("start and end are the same point; a linear gradient needs two different points")
    end
end

function GradientGeometry.parseCreate(args)
    local shape = args.shape
    local geometry
    if shape == LINEAR then
        geometry = { start = args.start, ["end"] = args["end"] }
    else
        geometry = {
            center = args.center,
            width = args.width,
            height = args.height,
            rotation = args.rotation or DEFAULTS.radial.rotation,
            feather = args.feather or DEFAULTS.radial.feather,
            area = args.area or DEFAULTS.radial.area,
        }
    end
    validateGeometry(shape, geometry)
    return {
        shape = shape,
        geometry = geometry,
        maskId = args.mask_id,
        mode = args.mode or DEFAULTS.mode,
        name = args.name,
    }
end

local ALL_FIELDS = {}
for _, shape in ipairs({ LINEAR, RADIAL }) do
    for _, field in ipairs(SHAPE_FIELDS[shape]) do
        ALL_FIELDS[#ALL_FIELDS + 1] = field
    end
end

function GradientGeometry.parseUpdate(args) return { toolId = args.tool_id, changes = givenFields(args, ALL_FIELDS) } end

local function round(value) return math.floor(value * STORED_SCALE + 0.5) / STORED_SCALE end

local function mappedPoints(geometry, mapPoint)
    local carried = {}
    for field, value in pairs(geometry) do
        if type(value) == "table" then
            local x, y = mapPoint(value.x, value.y)
            carried[field] = { x = round(x), y = round(y) }
        else
            carried[field] = value
        end
    end
    return carried
end

local function turnWithin45(rotation)
    if math.abs(rotation) <= MAX_STORED_TURN_DEGREES then return rotation, false end
    local turn = rotation % HALF_TURN_DEGREES
    if turn > QUARTER_TURN_DEGREES then turn = turn - HALF_TURN_DEGREES end
    if math.abs(turn) <= MAX_STORED_TURN_DEGREES then return turn, false end
    return turn > 0 and turn - QUARTER_TURN_DEGREES or turn + QUARTER_TURN_DEGREES, true
end

function GradientGeometry.toStoredFrame(geometry, frame)
    local stored = mappedPoints(geometry, frame.toStored)
    if geometry.width then stored.width = geometry.width * frame.displayedSize.width / frame.storedSize.width end
    if geometry.height then stored.height = geometry.height * frame.displayedSize.height / frame.storedSize.height end
    if geometry.rotation then stored.rotation = round(frame.turnToStored(geometry.rotation)) end
    return stored
end

local function displayedTurn(rotation, frame) return turnWithin45(round(frame.turnToDisplayed(rotation))) end

function GradientGeometry.toDisplayedFrame(shape, geometry, frame)
    local displayed = mappedPoints(geometry, frame.toDisplayed)
    if shape == RADIAL then
        local width, height = geometry.width * frame.storedSize.width, geometry.height * frame.storedSize.height
        local turn, swapped = displayedTurn(geometry.rotation, frame)
        if swapped then
            width, height = height, width
        end
        displayed.width = round(width / frame.displayedSize.width)
        displayed.height = round(height / frame.displayedSize.height)
        displayed.rotation = round(turn)
    end
    return displayed
end

function GradientGeometry.shapeOf(component) return SHAPE_OF_WHAT[component.What] end

local function radialGeometry(component, ratio)
    local radians = math.rad(component.Angle)
    local cosine, sine = math.cos(radians), math.sin(radians)
    local boxHalfWidth = (component.Right - component.Left) / 2 * ratio
    local boxHalfHeight = (component.Bottom - component.Top) / 2
    return {
        center = { x = (component.Left + component.Right) / 2, y = (component.Top + component.Bottom) / 2 },
        width = 2 * math.abs(boxHalfWidth * cosine + boxHalfHeight * sine) / ratio,
        height = 2 * math.abs(boxHalfHeight * cosine - boxHalfWidth * sine),
        rotation = component.Angle,
        feather = component.Feather,
        area = MaskTypes.polarityOf(component) and AREA_OUTSIDE or AREA_INSIDE,
    }
end

function GradientGeometry.geometryOf(component, ratio)
    local shape = GradientGeometry.shapeOf(component)
    if shape == nil then return nil end
    for _, key in ipairs(STORED_COORDINATES[shape]) do
        if not DecimalText.isFinite(component[key]) then return shape, nil end
    end
    if shape == LINEAR then
        return shape,
            {
                start = { x = round(component.FullX), y = round(component.FullY) },
                ["end"] = { x = round(component.ZeroX), y = round(component.ZeroY) },
            }
    end
    local radial = radialGeometry(component, ratio)
    radial.center = { x = round(radial.center.x), y = round(radial.center.y) }
    radial.width, radial.height = round(radial.width), round(radial.height)
    radial.rotation, radial.feather = round(radial.rotation), round(radial.feather)
    return shape, radial
end

function GradientGeometry.mergeChanges(shape, geometry, changes, operation)
    for field in pairs(changes) do
        local belongs = false
        for _, own in ipairs(SHAPE_FIELDS[shape]) do
            belongs = belongs or own == field
        end
        if not belongs then
            fail(
                string.format(
                    "%s only applies to %s gradients, but this tool is a %s gradient",
                    field,
                    OTHER_SHAPE[shape],
                    shape
                )
            )
        end
    end
    if changes.area ~= nil and operation ~= MaskTypes.ADD then
        if changes.area == AREA_INSIDE then
            fail(
                string.format(
                    "area inside is already the reported area of this %s gradient; leave area out to reshape it",
                    operation
                )
            )
        end
        local equivalent = MaskTypes.withInversionFlipped(operation)
        fail(
            string.format(
                "area outside on this %s gradient selects what %s with area inside selects, and"
                    .. " update_gradient_mask keeps the component's operation; leave area out to reshape it",
                operation,
                equivalent
            )
        )
    end
    local merged = givenFields(geometry, SHAPE_FIELDS[shape])
    for field, value in pairs(changes) do
        merged[field] = value
    end
    validateGeometry(shape, merged)
    return merged
end

function GradientGeometry.storedResize(component, changes, frame)
    local _, swapped = displayedTurn(round(component.Angle), frame)
    local ratio = frame.storedSize.width / frame.storedSize.height
    local resize = givenFields(changes, ALL_FIELDS)
    if swapped then
        resize.width = changes.height and changes.height / ratio
        resize.height = changes.width and changes.width * ratio
    end
    return GradientGeometry.mergeChanges(
        RADIAL,
        radialGeometry(component, ratio),
        resize,
        MaskTypes.operationOf(component)
    )
end

local function placeGeometry(shape, component, geometry, ratio)
    if shape == LINEAR then
        component.FullX = geometry.start.x
        component.FullY = geometry.start.y
        component.ZeroX = geometry["end"].x
        component.ZeroY = geometry["end"].y
        return component
    end
    local storedTurn, axesSwapped = turnWithin45(geometry.rotation)
    local radians = math.rad(storedTurn)
    local cosine, sine = math.cos(radians), math.sin(radians)
    local semiWidth, semiHeight = geometry.width / 2 * ratio, geometry.height / 2
    if axesSwapped then
        semiWidth, semiHeight = semiHeight, semiWidth
    end
    local boxHalfWidth = (semiWidth * cosine - semiHeight * sine) / ratio
    local boxHalfHeight = semiWidth * sine + semiHeight * cosine
    component.Left = geometry.center.x - boxHalfWidth
    component.Right = geometry.center.x + boxHalfWidth
    component.Top = geometry.center.y - boxHalfHeight
    component.Bottom = geometry.center.y + boxHalfHeight
    component.Angle = storedTurn
    component.Feather = geometry.feather
    return component
end

function GradientGeometry.reshape(shape, component, geometry, changes, ratio)
    placeGeometry(shape, component, geometry, ratio)
    if shape == RADIAL then
        local inverted = MaskTypes.invertedOf(component)
        if changes.area ~= nil then inverted = changes.area == AREA_OUTSIDE end
        MaskTypes.storeInverted(component, inverted)
    end
    return component
end

function GradientGeometry.newComponent(shape, geometry, mode, aspect)
    local component = MaskTypes.encode({
        What = WHAT_OF_SHAPE[shape],
        MaskActive = true,
        MaskName = shape == LINEAR and "Linear Gradient" or "Radial Gradient",
    }, mode, geometry.area == AREA_OUTSIDE)
    if shape == RADIAL then
        component.Midpoint = RADIAL_MIDPOINT
        component.Roundness = RADIAL_ROUNDNESS
        component.Version = RADIAL_VERSION
    end
    return placeGeometry(shape, component, geometry, aspect)
end

return GradientGeometry
