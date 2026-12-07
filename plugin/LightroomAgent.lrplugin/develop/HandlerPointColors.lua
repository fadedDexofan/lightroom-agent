local LrApplication = import "LrApplication"

local PluginLoader = require "PluginLoader"
local CatalogWrite = PluginLoader.load "catalog/CatalogWrite"
local Contract = PluginLoader.load "Contract"
local DecimalText = PluginLoader.load "shared/DecimalText"
local GuardedSettingsWrite = PluginLoader.load "develop/GuardedSettingsWrite"
local JSON = PluginLoader.load "shared/JSON"
local JsonValue = PluginLoader.load "shared/JsonValue"
local Log = PluginLoader.load "shared/Log"
local PhotoLookup = PluginLoader.load "catalog/PhotoLookup"
local PointColor = PluginLoader.load "develop/PointColor"
local Reply = PluginLoader.load "shared/Reply"

local PointColorsHandler = {}

local KEY = "PointColors"
local RANGES = Contract.POINT_COLOR.ranges
local RANGE_EDGES = Contract.POINT_COLOR.range_edges
local SOURCE_PLACES = 6
local QUANTISED_PLACES = 2
local STEPS_PER_UNIT = 10 ^ QUANTISED_PLACES
local FULL_BAND_WIDTH = 0.01
local FULL_BAND_EPSILON = 0.00001
local DROPPED = "Lightroom drops that swatch"
local STEPS = {
    add = "Add Global Point Color Swatch",
    update = "Update Global Point Color Swatch",
    delete = "Delete Global Point Color Swatch",
    clear = "Clear Global Point Color Swatches",
}

local deepClone = GuardedSettingsWrite.deepClone

local POINT_COLORS = {
    noun = "Point Color swatches",
    settleSeconds = 2.5,
    readBackSeconds = 0,
    read = function(settings) return deepClone(settings[KEY] or {}) end,
}

local IS_SOURCE = {}
for _, name in ipairs(PointColor.SOURCES) do
    IS_SOURCE[name] = true
end

local function placesOf(field) return IS_SOURCE[field] and SOURCE_PLACES or QUANTISED_PLACES end

local function sameStored(field, left, right)
    if type(left) ~= "number" or type(right) ~= "number" then return left == right end
    local places = placesOf(field)
    return DecimalText.fixed(left, places) == DecimalText.fixed(right, places)
end

local function quantised(value) return math.floor(value * STEPS_PER_UNIT + 0.5) / STEPS_PER_UNIT end

local function storedValue(field, supplied, current)
    local intended = IS_SOURCE[field] and supplied or quantised(supplied)
    if sameStored(field, intended, current) then return current end
    return quantised(supplied)
end

local function storedFields(fields, current)
    current = current or {}
    local written = {}
    for _, name in ipairs(PointColor.SCALARS) do
        if fields[name] ~= nil then written[name] = storedValue(name, fields[name], current[name]) end
    end
    for _, range in ipairs(RANGES) do
        if fields[range] ~= nil then
            local held = type(current[range]) == "table" and current[range] or {}
            written[range] = {}
            for _, edge in ipairs(RANGE_EDGES) do
                written[range][edge] = storedValue(range, fields[range][edge], held[edge])
            end
        end
    end
    return written
end

local function refuseBand(index, what, value, range, edges)
    Reply.refuse(
        string.format(
            "Point Color swatch %d's %s %s lies outside its %s full-strength band %s to %s; %s",
            index,
            what,
            tostring(value),
            range,
            tostring(edges.LowerFull),
            tostring(edges.UpperFull),
            DROPPED
        )
    )
end

local function requireInBand(index, what, value, range, edges)
    if value < edges.LowerFull or value > edges.UpperFull then refuseBand(index, what, value, range, edges) end
end

local function requireWritable(swatch, index)
    PointColor.requireOrderedRanges(swatch, index, DROPPED)
    for _, range in ipairs(RANGES) do
        local edges = swatch[range]
        if edges.LowerFull + FULL_BAND_WIDTH > edges.UpperFull + FULL_BAND_EPSILON then
            Reply.refuse(
                string.format(
                    "Point Color swatch %d's %s full-strength band %s to %s is narrower than %s; %s",
                    index,
                    range,
                    tostring(edges.LowerFull),
                    tostring(edges.UpperFull),
                    tostring(FULL_BAND_WIDTH),
                    DROPPED
                )
            )
        end
    end
    requireInBand(index, "SrcSat", swatch.SrcSat, "SatRange", swatch.SatRange)
    requireInBand(index, "sRGB-encoded SrcLum", PointColor.srgbEncoded(swatch.SrcLum), "LumRange", swatch.LumRange)
end

local function requireSwatch(index, count)
    if index > count then
        Reply.refuse(string.format("No global Point Color swatch at index %d (the photo has %d)", index, count))
    end
end

local PLANS = {
    add = function(args, previous)
        if #previous >= Contract.POINT_COLOR.max_swatches then
            Reply.refuse(
                string.format(
                    "The photo already holds %d global Point Color swatches, the tool's current limit"
                        .. " (Lightroom's global maximum is not measured)",
                    Contract.POINT_COLOR.max_swatches
                )
            )
        end
        local added = storedFields(PointColor.newSwatch(args.swatch))
        PointColor.requireNewSource(previous, added, "The photo", SOURCE_PLACES)
        requireWritable(added, #previous + 1)
        previous[#previous + 1] = added
        return previous
    end,
    update = function(args, previous)
        requireSwatch(args.index, #previous)
        local current = previous[args.index]
        local merged = deepClone(current)
        for name, value in pairs(storedFields(args.swatch, current)) do
            merged[name] = value
        end
        if JsonValue.equal(merged, current) then return nil end
        requireWritable(merged, args.index)
        previous[args.index] = merged
        return previous
    end,
    delete = function(args, previous)
        requireSwatch(args.index, #previous)
        table.remove(previous, args.index)
        return previous
    end,
    clear = function(_, previous)
        if #previous == 0 then return nil end
        return {}
    end,
}

local function sameField(expected, actual, path) return sameStored(path:match("^[^.]+"), expected, actual) end

local function valueAt(value, path)
    for name in path:gmatch("[^.]+") do
        if type(value) ~= "table" then return nil end
        value = value[name]
    end
    return value
end

local function valueText(value)
    if type(value) == "table" then return JSON:encode(value) end
    return tostring(value)
end

local function mismatchesOf(written, actual)
    local problems = {}
    for index = 1, math.max(#written, #actual) do
        if written[index] == nil then
            problems[#problems + 1] = string.format("swatch %d was stored but not written", index)
        elseif type(actual[index]) ~= "table" then
            problems[#problems + 1] = string.format("swatch %d was written but not stored", index)
        else
            local found = {}
            for _, path in ipairs(JsonValue.differences(written[index], actual[index], sameField)) do
                found[#found + 1] = string.format(
                    "%s wrote %s, stored %s",
                    path,
                    valueText(valueAt(written[index], path)),
                    valueText(valueAt(actual[index], path))
                )
            end
            if #found > 0 then
                problems[#problems + 1] = string.format("swatch %d: %s", index, table.concat(found, ", "))
            end
        end
    end
    return problems
end

function PointColorsHandler.editPointColors(args, context)
    local catalog = LrApplication.activeCatalog()
    local photo = PhotoLookup.requireOne(catalog, args.photo_ids[1])
    local photoId = tostring(photo.localIdentifier)
    local writtenList
    local result = GuardedSettingsWrite.submit(context, catalog, photo, POINT_COLORS, {
        description = STEPS[args.action],
        write = CatalogWrite.developSettings,
        build = function(previous)
            writtenList = PLANS[args.action](args, previous)
            if writtenList == nil then return nil end
            return { [KEY] = writtenList }
        end,
        mismatches = function(actual) return mismatchesOf(writtenList, actual) end,
    })
    if result.rejected then Reply.refuse(result.problems[1]) end
    if #result.problems > 0 then
        error(
            "Lightroom did not store the global Point Color swatches as written: "
                .. table.concat(result.problems, "; "),
            0
        )
    end
    local swatches = result.actual
    Log.info(string.format("Global Point Color %s on photo %s: %d swatches now", args.action, photoId, #swatches))
    return {
        photo_id = photoId,
        action = args.action,
        index = args.action == "add" and #swatches or args.index,
        changed = writtenList ~= nil,
        swatches = PointColor.indexed(swatches),
    }
end

return PointColorsHandler
