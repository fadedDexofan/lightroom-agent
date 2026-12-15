local PluginLoader = require "PluginLoader"
local Contract = PluginLoader.load "Contract"
local DecimalText = PluginLoader.load "shared/DecimalText"
local JsonValue = PluginLoader.load "shared/JsonValue"
local PointColor = PluginLoader.load "develop/PointColor"

local MaskPointColors = {}

local STORED_SCALARS = { "SrcHue", "SrcSat", "SrcLum", "HueShift", "SatScale", "LumScale", "RangeAmount" }
local VARIANCE = "Variance"

local RANGES = Contract.POINT_COLOR.ranges
local RANGE_EDGES = Contract.POINT_COLOR.range_edges
local STORED_COUNT = #STORED_SCALARS + #RANGES * #RANGE_EDGES

local STORED_PLACES = Contract.STORED_MASK_DECIMAL_PLACES
local STORED_SEPARATOR = ", "
local DEFAULT_VARIANCE = PointColor.DEFAULT_VARIANCE

local function storedNumbers(text)
    if type(text) ~= "string" then return nil end
    local numbers = {}
    for item in (text .. ","):gmatch("([^,]*),") do
        local number = DecimalText.parseFinite(item)
        if not number then return nil end
        numbers[#numbers + 1] = number
    end
    if #numbers ~= STORED_COUNT then return nil end
    return numbers
end

local function listSize(value)
    if value == nil then return 0 end
    if type(value) ~= "table" then return nil end
    local shape, count = JsonValue.shapeOf(value)
    if shape == "array" or shape == "empty" then return count end
    return nil
end

function MaskPointColors.fromStored(colors, variances)
    local count = listSize(colors)
    if not count then return {} end
    if variances ~= nil then
        local size = listSize(variances)
        if not size or size < count then return { count = count } end
    end
    local swatches = {}
    for index, text in ipairs(colors or {}) do
        local numbers = storedNumbers(text)
        local variance = DecimalText.parseFinite(MaskPointColors.storedVariance(variances, index))
        if not numbers or variance == nil then return { count = count, unreadableIndex = index } end
        local swatch, position = {}, 0
        for _, name in ipairs(STORED_SCALARS) do
            position = position + 1
            swatch[name] = numbers[position]
        end
        for _, range in ipairs(RANGES) do
            swatch[range] = {}
            for _, edge in ipairs(RANGE_EDGES) do
                position = position + 1
                swatch[range][edge] = numbers[position]
            end
        end
        swatch[VARIANCE] = variance
        swatches[index] = swatch
    end
    return { count = count, swatches = swatches }
end

function MaskPointColors.toStored(swatch)
    local texts = {}
    for _, name in ipairs(STORED_SCALARS) do
        texts[#texts + 1] = DecimalText.fixed(swatch[name], STORED_PLACES)
    end
    for _, range in ipairs(RANGES) do
        for _, edge in ipairs(RANGE_EDGES) do
            texts[#texts + 1] = DecimalText.fixed(swatch[range][edge], STORED_PLACES)
        end
    end
    return table.concat(texts, STORED_SEPARATOR), DecimalText.fixed(swatch[VARIANCE] or DEFAULT_VARIANCE, STORED_PLACES)
end

function MaskPointColors.storedVariance(variances, index)
    if variances ~= nil then return variances[index] end
    return DecimalText.fixed(DEFAULT_VARIANCE, STORED_PLACES)
end

return MaskPointColors
