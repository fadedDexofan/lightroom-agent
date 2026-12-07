local PluginLoader = require "PluginLoader"
local Contract = PluginLoader.load "Contract"
local DecimalText = PluginLoader.load "shared/DecimalText"
local Reply = PluginLoader.load "shared/Reply"

local PointColor = {}

PointColor.SCALARS = {
    "SrcHue",
    "SrcSat",
    "SrcLum",
    "HueShift",
    "SatScale",
    "LumScale",
    "RangeAmount",
    "Variance",
}
PointColor.SOURCES = { "SrcHue", "SrcSat", "SrcLum" }
local SCALARS = PointColor.SCALARS
local SOURCES = PointColor.SOURCES

local RANGES = Contract.POINT_COLOR.ranges
local RANGE_EDGES = Contract.POINT_COLOR.range_edges

PointColor.DEFAULT_VARIANCE = 0
local DEFAULT_RANGE_AMOUNT = 0.5
local DEFAULT_HUE_RANGE = { LowerNone = 0, LowerFull = 1 / 3, UpperFull = 2 / 3, UpperNone = 1 }
local FULL_HALF_WIDTH = 0.18
local FADE_WIDTH = 0.55
local SRGB_LINEAR_LIMIT = 0.0031308
local SOURCE_STEP = 0.01

local function copyRange(range)
    local copied = {}
    for _, edge in ipairs(RANGE_EDGES) do
        copied[edge] = range[edge]
    end
    return copied
end

function PointColor.copySwatch(swatch)
    local copied = {}
    for _, name in ipairs(SCALARS) do
        copied[name] = swatch[name]
    end
    for _, range in ipairs(RANGES) do
        if swatch[range] then copied[range] = copyRange(swatch[range]) end
    end
    return copied
end

function PointColor.merge(current, patch)
    local merged = PointColor.copySwatch(current)
    for _, name in ipairs(SCALARS) do
        if patch[name] ~= nil then merged[name] = patch[name] end
    end
    for _, range in ipairs(RANGES) do
        if patch[range] ~= nil then merged[range] = copyRange(patch[range]) end
    end
    return merged
end

function PointColor.requireOrderedRanges(swatch, index, consequence)
    for _, range in ipairs(RANGES) do
        local edges = swatch[range]
        for position = 2, #RANGE_EDGES do
            if edges[RANGE_EDGES[position - 1]] > edges[RANGE_EDGES[position]] then
                local values = {}
                for _, edge in ipairs(RANGE_EDGES) do
                    values[#values + 1] = tostring(edges[edge])
                end
                Reply.refuse(
                    string.format(
                        "Point Color swatch %d's %s edges are not ordered (%s): %s; %s",
                        index,
                        range,
                        table.concat(RANGE_EDGES, " <= "),
                        table.concat(values, ", "),
                        consequence
                    )
                )
            end
        end
    end
end

local function sameSource(left, right, places)
    for _, name in ipairs(SOURCES) do
        if DecimalText.fixed(left[name], places) ~= DecimalText.fixed(right[name], places) then return false end
    end
    return true
end

function PointColor.requireNewSource(swatches, added, holder, places)
    for index, held in ipairs(swatches) do
        if sameSource(held, added, places) then
            Reply.refuse(
                string.format(
                    "%s already has a swatch with that source color at index %d; nothing was added",
                    holder,
                    index
                )
            )
        end
    end
end

function PointColor.srgbEncoded(linear)
    if linear <= SRGB_LINEAR_LIMIT then return 12.92 * linear end
    return 1.055 * linear ^ (1 / 2.4) - 0.055
end

local function rangeAround(centre)
    local lowerFull, upperFull = math.max(0, centre - FULL_HALF_WIDTH), math.min(1, centre + FULL_HALF_WIDTH)
    return {
        LowerNone = math.max(0, lowerFull - FADE_WIDTH),
        LowerFull = lowerFull,
        UpperFull = upperFull,
        UpperNone = math.min(1, upperFull + FADE_WIDTH),
    }
end

local function sourceOf(value) return math.floor(value / SOURCE_STEP + 0.5) * SOURCE_STEP end

function PointColor.newSwatch(fields)
    local srcSat, srcLum = sourceOf(fields.SrcSat), sourceOf(fields.SrcLum)
    return {
        SrcHue = sourceOf(fields.SrcHue),
        SrcSat = srcSat,
        SrcLum = srcLum,
        HueShift = fields.HueShift or 0,
        SatScale = fields.SatScale or 0,
        LumScale = fields.LumScale or 0,
        RangeAmount = fields.RangeAmount or DEFAULT_RANGE_AMOUNT,
        Variance = fields.Variance or PointColor.DEFAULT_VARIANCE,
        HueRange = copyRange(fields.HueRange or DEFAULT_HUE_RANGE),
        SatRange = copyRange(fields.SatRange or rangeAround(srcSat)),
        LumRange = copyRange(fields.LumRange or rangeAround(PointColor.srgbEncoded(srcLum))),
    }
end

function PointColor.indexed(swatches)
    local listed = {}
    for index, swatch in ipairs(swatches) do
        local entry = PointColor.copySwatch(swatch)
        entry.index = index
        listed[index] = entry
    end
    return listed
end

return PointColor
