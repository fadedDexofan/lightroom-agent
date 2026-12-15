local PluginLoader = require "PluginLoader"
local Contract = PluginLoader.load "Contract"
local DecimalText = PluginLoader.load "shared/DecimalText"

local MaskCurves = {}

local MIN_PAIRS = Contract.POINT_CURVE_MIN_PAIRS

MaskCurves.channels = Contract.MASK_CURVE_CHANNELS

local LINEAR = Contract.STRAIGHT_CURVE

local function isLinear(points)
    if #points ~= #LINEAR then return false end
    for index, value in ipairs(LINEAR) do
        if points[index] ~= value then return false end
    end
    return true
end

local function fromStored(strings)
    if type(strings) ~= "table" or #strings < MIN_PAIRS then return nil end
    local points = {}
    for _, pair in ipairs(strings) do
        if type(pair) ~= "string" then return nil end
        local left, right = pair:match("^([^,]+),([^,]+)$")
        local input, output = DecimalText.parseFinite(left), DecimalText.parseFinite(right)
        if not input or not output then return nil end
        points[#points + 1] = input
        points[#points + 1] = output
    end
    return points
end

function MaskCurves.toStored(points)
    if isLinear(points) then return nil end
    local strings = {}
    for index = 1, #points, 2 do
        strings[#strings + 1] = string.format("%d,%d", points[index], points[index + 1])
    end
    return strings
end

function MaskCurves.ofEntry(entry, channel)
    local stored = entry[channel.extended]
    if stored == nil then stored = entry[channel.stored] end
    if stored ~= nil then return fromStored(stored) end
    local linear = {}
    for index, value in ipairs(LINEAR) do
        linear[index] = value
    end
    return linear
end

return MaskCurves
