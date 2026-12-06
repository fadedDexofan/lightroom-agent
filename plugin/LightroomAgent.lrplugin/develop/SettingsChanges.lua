local PluginLoader = require "PluginLoader"
local JsonValue = PluginLoader.load "shared/JsonValue"

local SettingsChanges = {}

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

local function differs(key, before, after, read, same)
    local was, now = read(before, key), read(after, key)
    if was == nil then return now ~= nil end
    return now == nil or not same(key, was, now)
end

function SettingsChanges.changed(key, before, after, read, same)
    return differs(key, before, after, read, same) and not filledIn(key, before, after, read)
end

local function stored(settings, key)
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

function SettingsChanges.differences(before, after, skip)
    local keys, seen = {}, {}
    for _, settings in ipairs({ before, after }) do
        for key in pairs(settings) do
            if not seen[key] and not BOOKKEEPING[key] and not (skip and skip(key)) then
                seen[key] = true
                if differs(key, before, after, stored, sameStored) then keys[#keys + 1] = key end
            end
        end
    end
    table.sort(keys, function(left, right) return tostring(left) < tostring(right) end)
    local changes = {}
    for index, key in ipairs(keys) do
        changes[index] = {
            key = key,
            text = string.format("%s (was %s, now %s)", tostring(key), shape(before[key]), shape(after[key])),
        }
    end
    return changes
end

function SettingsChanges.between(before, after, skip)
    return SettingsChanges.differences(
        before,
        after,
        function(key) return filledIn(key, before, after, stored) or (skip and skip(key)) end
    )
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
