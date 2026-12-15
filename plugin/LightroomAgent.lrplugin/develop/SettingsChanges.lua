local PluginLoader = require "PluginLoader"
local Contract = PluginLoader.load "Contract"
local DevelopCurves = PluginLoader.load "develop/DevelopCurves"
local JsonValue = PluginLoader.load "shared/JsonValue"

local SettingsChanges = {}

local KEYS = {}
SettingsChanges.keys = KEYS
for _, key in ipairs(Contract.DEVELOP_KEYS) do
    KEYS[key.name] = key
end

function SettingsChanges.same(key, requested, stored)
    if type(requested) == "number" and type(stored) == "number" then
        return math.abs(requested - stored) <= ((KEYS[key] or {}).precision or 0) / 2 + 1e-9
    end
    if type(requested) == "table" and type(stored) == "table" then
        if #requested ~= #stored then return false end
        for index, value in ipairs(requested) do
            if value ~= stored[index] then return false end
        end
        return true
    end
    return requested == stored
end

function SettingsChanges.adjusted(key, requested, stored)
    return KEYS[key] and not SettingsChanges.same(key, requested, stored)
end

local SHOWN_TEXT_LENGTH = 40

local BOOKKEEPING = {
    Version = true,
}

local AS_SHOT = "As Shot"

local FILLED_IN = {
    Temperature = true,
    Tint = true,
}

local function allowsFill(settings) return settings.WhiteBalance == nil or settings.WhiteBalance == AS_SHOT end

local function filledIn(key, before, after, read)
    return FILLED_IN[key] == true and read(before, key) == nil and allowsFill(before) and allowsFill(after)
end

function SettingsChanges.stored(settings, key)
    local value = settings[key]
    if type(value) == "table" and next(value) == nil then return nil end
    return value
end

local function sameStored(_, was, now) return JsonValue.equal(JsonValue.of(was), JsonValue.of(now)) end

local function shape(value)
    if value == nil then return "absent" end
    if type(value) == "table" then
        if next(value) == nil then return "{}" end
        if #value > 0 then return "a list of " .. #value end
        return "a table"
    end
    local text = tostring(value)
    if #text > SHOWN_TEXT_LENGTH then return "a " .. type(value) end
    return text
end

function SettingsChanges.compare(before, after, options)
    options = options or {}
    local scope = options.scope
    local keys = {}
    if type(scope) == "table" then
        for _, key in ipairs(scope) do
            keys[key] = true
        end
    else
        local function collect(reading)
            for key in reading:keys() do
                if not scope or scope(key) then keys[key] = true end
            end
        end
        collect(before)
        collect(after)
    end
    local read = options.values == "develop" and DevelopCurves.read
        or (type(options.values) == "function" and options.values or SettingsChanges.stored)
    local same = options.values == "develop" and SettingsChanges.same or sameStored
    local result = { changes = {}, unavailable = {}, changeCount = 0, unavailableCount = 0 }
    for _, key in ipairs(JsonValue.sortedKeys(keys)) do
        if not BOOKKEEPING[key] and not (options.skip and options.skip(key)) then
            local left, right = before.unavailable[key], after.unavailable[key]
            if left or right then
                result.unavailableCount = result.unavailableCount + 1
                result.unavailable[result.unavailableCount] =
                    { key = key, side = left and (right and "both" or "before") or "after" }
            else
                local was, now = read(before.settings, key), read(after.settings, key)
                local changed = (was == nil) ~= (now == nil) or (was ~= nil and not same(key, was, now))
                if changed and not (options.fillIn and filledIn(key, before.settings, after.settings, read)) then
                    result.changeCount = result.changeCount + 1
                    result.changes[result.changeCount] = {
                        key = key,
                        text = string.format("%s (was %s, now %s)", tostring(key), shape(was), shape(now)),
                    }
                end
            end
        end
    end
    return result
end

local SWITCHES = {}
for _, key in ipairs(Contract.DEVELOP_KEYS) do
    if key.removes then SWITCHES[#SWITCHES + 1] = key end
end

local function modeOf(reading, key)
    if reading:state(key) == "unavailable" then return nil, false end
    local value = reading.settings[key]
    if KEYS[key].kind == "boolean" then return value == true, true end
    return value, value ~= nil
end

function SettingsChanges.grayscale(reading) return (modeOf(reading, "ConvertToGrayscale")) end

function SettingsChanges.removable(before, after)
    local keys, named, causes, switched = {}, {}, {}, {}
    for _, key in ipairs(SWITCHES) do
        local was, wasKnown = modeOf(before, key.name)
        local now, nowKnown = modeOf(after, key.name)
        for _, rule in ipairs(key.removes) do
            if wasKnown and nowKnown and was ~= rule.value and now == rule.value then
                switched[key.name] = now
                causes[#causes + 1] = rule.on
                for _, removed in ipairs(rule.keys) do
                    keys[#keys + 1] = removed
                    named[removed] = true
                end
            end
        end
    end
    if #keys == 0 then return nil end
    table.sort(keys)
    return { keys = keys, named = named, cause = table.concat(causes, " and "), switched = switched }
end

function SettingsChanges.removed(before, after, photoId, removable)
    removable = removable or SettingsChanges.removable(before, after)
    if not removable then return nil end
    local keys = {}
    for _, change in ipairs(SettingsChanges.compare(before, after, { scope = removable.keys }).changes) do
        if after:state(change.key) == "absent" then keys[#keys + 1] = change.key end
    end
    if #keys == 0 then return nil end
    return { photo_id = photoId, keys = keys, cause = removable.cause }
end

function SettingsChanges.removedWarnings(removals)
    local groups, order = {}, {}
    for _, removal in ipairs(removals) do
        local label = table.concat(removal.keys, ", ") .. " on " .. removal.cause
        if not groups[label] then
            groups[label] = { keys = removal.keys, cause = removal.cause, photos = {} }
            order[#order + 1] = label
        end
        table.insert(groups[label].photos, removal.photo_id)
    end
    local warnings = {}
    for index, label in ipairs(order) do
        local group = groups[label]
        warnings[index] = string.format(
            "Lightroom removed %s from %s %s on %s",
            table.concat(group.keys, ", "),
            #group.photos == 1 and "photo" or "photos",
            table.concat(group.photos, ", "),
            group.cause
        )
    end
    return warnings
end

function SettingsChanges.warnRemoved(context, removals)
    for _, warning in ipairs(SettingsChanges.removedWarnings(removals)) do
        context:warn(warning)
    end
end

function SettingsChanges.unchanged(result) return result.changeCount == 0 and result.unavailableCount == 0 end

function SettingsChanges.unverified(result)
    if result.unavailableCount == 0 then return nil end
    local names = {}
    for index, item in ipairs(result.unavailable) do
        names[index] = item.key
    end
    return "unavailable settings could not be compared: " .. table.concat(names, ", ")
end

function SettingsChanges.availability(before, after)
    return SettingsChanges.compare(before, after, { scope = function(key) return after.unavailable[key] end })
end

local warnedUnavailable = setmetatable({}, { __mode = "k" })

local function unwarned(context, photoId, keys)
    local byPhoto = warnedUnavailable[context] or {}
    warnedUnavailable[context] = byPhoto
    local warned = byPhoto[photoId] or {}
    byPhoto[photoId] = warned
    local fresh = {}
    for _, key in ipairs(keys) do
        if not warned[key] then
            warned[key] = true
            fresh[#fresh + 1] = key
        end
    end
    return fresh
end

function SettingsChanges.confirm(context, result, written, photoId)
    local missing, warnings = {}, {}
    for _, item in ipairs(result.unavailable) do
        if item.side ~= "before" and written(item.key) then
            missing[#missing + 1] = item.key
        elseif item.side == "after" then
            warnings[#warnings + 1] = item.key
        end
    end
    local problem = #missing > 0 and SettingsChanges.unavailableText(missing, photoId) or nil
    warnings = unwarned(context, photoId, warnings)
    local warning = #warnings > 0
            and SettingsChanges.unavailableText(warnings, photoId) .. ". Open the photo in Develop and read it again."
        or nil
    return problem, warning
end

function SettingsChanges.warn(context, result, photoId)
    local _, warning = SettingsChanges.confirm(context, result, function() return false end, photoId)
    if warning then context:warn(warning) end
end

function SettingsChanges.unavailableText(names, id)
    return table.concat(names, ", ") .. (#names == 1 and " is" or " are") .. " unavailable for photo " .. id
end

function SettingsChanges.listed(changes, limit)
    local shown = math.min(#changes, limit or #changes)
    local texts = {}
    for index = 1, shown do
        texts[index] = changes[index].text
    end
    if #changes > shown then texts[#texts + 1] = string.format("%d more", #changes - shown) end
    return table.concat(texts, ", ")
end

return SettingsChanges
