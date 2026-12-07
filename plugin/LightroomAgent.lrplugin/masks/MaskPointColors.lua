local PluginLoader = require "PluginLoader"
local Contract = PluginLoader.load "Contract"
local DecimalText = PluginLoader.load "shared/DecimalText"
local PointColor = PluginLoader.load "develop/PointColor"
local Reply = PluginLoader.load "shared/Reply"

local MaskPointColors = {}

local STORED_SCALARS = { "SrcHue", "SrcSat", "SrcLum", "HueShift", "SatScale", "LumScale", "RangeAmount" }
local VARIANCE = "Variance"

local RANGES = Contract.POINT_COLOR.ranges
local RANGE_EDGES = Contract.POINT_COLOR.range_edges

local STORED_PLACES = Contract.STORED_MASK_DECIMAL_PLACES
local STORED_SEPARATOR = ", "
local DEFAULT_VARIANCE = PointColor.DEFAULT_VARIANCE

local function storedNumbers(text)
    local numbers = {}
    if type(text) ~= "string" then return numbers end
    for item in text:gmatch("[^,]+") do
        numbers[#numbers + 1] = DecimalText.parse(item) or false
    end
    return numbers
end

local function storedCount() return #STORED_SCALARS + #RANGES * #RANGE_EDGES end

local function readable(numbers)
    if #numbers ~= storedCount() then return false end
    for _, number in ipairs(numbers) do
        if number == false then return false end
    end
    return true
end

function MaskPointColors.unreadableIndex(colors)
    for index, text in ipairs(type(colors) == "table" and colors or {}) do
        if not readable(storedNumbers(text)) then return index end
    end
    return nil
end

function MaskPointColors.fromStored(colors, variances)
    local swatches = {}
    if type(colors) ~= "table" then return swatches end
    local unreadable = MaskPointColors.unreadableIndex(colors)
    if unreadable then Reply.refuse("Lightroom stored an unreadable Point Color swatch at index " .. unreadable) end
    for index, text in ipairs(colors) do
        local numbers = storedNumbers(text)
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
        swatch[VARIANCE] = type(variances) == "table" and DecimalText.parse(variances[index]) or DEFAULT_VARIANCE
        swatches[index] = swatch
    end
    return swatches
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
    if type(variances) == "table" and variances[index] ~= nil then return variances[index] end
    return DecimalText.fixed(DEFAULT_VARIANCE, STORED_PLACES)
end

return MaskPointColors
