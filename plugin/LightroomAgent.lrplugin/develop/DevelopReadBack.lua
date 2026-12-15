local LrTasks = import "LrTasks"

local PluginLoader = require "PluginLoader"
local Contract = PluginLoader.load "Contract"
local DevelopCurves = PluginLoader.load "develop/DevelopCurves"
local JsonValue = PluginLoader.load "shared/JsonValue"
local JSON = PluginLoader.load "shared/JSON"
local PhotoRecord = PluginLoader.load "catalog/PhotoRecord"
local Reply = PluginLoader.load "shared/Reply"
local ProfileLook = PluginLoader.load "profiles/ProfileLook"
local SettingsChanges = PluginLoader.load "develop/SettingsChanges"

local DevelopReadBack = {}

local NORMALISE_SECONDS = 1
DevelopReadBack.WRITE_SETTLE_SECONDS = Contract.WRITE_SETTLE_SECONDS
DevelopReadBack.REPLY_SECONDS = 2
local NAMED_IN_PROBLEM = 10

local KEYS = SettingsChanges.keys

local function valueText(value)
    if type(value) == "table" then return JSON:encode(value) end
    return tostring(value)
end

local function developKeys(settings)
    local keys = {}
    for key in pairs(settings) do
        if KEYS[key] then keys[#keys + 1] = key end
    end
    table.sort(keys)
    return keys
end

function DevelopReadBack.filtersOf(settings)
    local filterList = settings.FilterList
    local filters = type(filterList) == "table" and filterList.Filters
    return type(filters) == "table" and filters or {}
end

local LISTED_EDITS = {
    function(settings) return settings.MaskGroupBasedCorrections end,
    function(settings) return settings.RetouchAreas end,
    DevelopReadBack.filtersOf,
}

function DevelopReadBack.derivedFrom(key) return (KEYS[key] or {}).derives or {} end

function DevelopReadBack.writtenWith(key) return (KEYS[key] or {}).writtenWith end

function DevelopReadBack.removable(settings)
    local keys, causes = {}, {}
    for _, key in ipairs(developKeys(settings)) do
        local removes = KEYS[key].removes
        if removes and settings[key] == removes.value then
            causes[#causes + 1] = key .. " " .. tostring(removes.value)
            for _, removed in ipairs(removes.keys) do
                keys[#keys + 1] = removed
            end
        end
    end
    if #keys == 0 then return nil end
    table.sort(keys)
    return { keys = keys, cause = table.concat(causes, ", ") }
end

function DevelopReadBack.withLabel(values, named)
    local labelled = {}
    for key, value in pairs(values) do
        labelled[key] = value
        local label = DevelopReadBack.writtenWith(key)
        if label and not named[label.key] then labelled[label.key] = label.value end
    end
    return labelled
end

local DEVELOP_NAMES = JsonValue.sortedKeys(KEYS)

function DevelopReadBack.changedEdits(before, after)
    local result = SettingsChanges.compare(before, after, { scope = DEVELOP_NAMES, values = "develop", fillIn = true })
    if result.changeCount > 0 then return true end
    for _, listOf in ipairs(LISTED_EDITS) do
        if #(listOf(after.settings) or {}) < #(listOf(before.settings) or {}) then return true end
    end
    return not ProfileLook.sameProfile(before.settings, after.settings), SettingsChanges.unverified(result)
end

local Reading = {}
Reading.__index = Reading

local function readingOf(values, photo)
    local available, unavailable, keys = {}, {}, {}
    for key, value in pairs(values) do
        keys[key] = true
        if photo and value == -999999 then
            unavailable[key] = true
        else
            available[key] = value
        end
    end
    local photoId = PhotoRecord.idOf(photo)
    local settings = setmetatable({}, {
        __index = function(_, key)
            if unavailable[key] then error(SettingsChanges.unavailableText({ key }, photoId), 0) end
            return available[key]
        end,
    })
    return setmetatable({
        settings = settings,
        unavailable = unavailable,
        photoId = photoId,
        keys = function() return pairs(keys) end,
        settled = function()
            local copy = {}
            for key, value in pairs(available) do
                copy[key] = value
            end
            return copy
        end,
    }, Reading)
end

function DevelopReadBack.fromValues(values) return readingOf(values) end

function Reading:state(key)
    if self.unavailable[key] then return "unavailable" end
    return self.settings[key] ~= nil and "settled" or "absent"
end

local function selected(keys)
    if type(keys) == "function" then return keys end
    local chosen = {}
    for _, key in ipairs(keys) do
        chosen[key] = true
    end
    return function(key) return chosen[key] end
end

function DevelopReadBack.unavailableNames(reading, keys)
    local include = keys and selected(keys)
    local names = {}
    for key in pairs(reading.unavailable) do
        if not include or include(key) then names[#names + 1] = key end
    end
    table.sort(names)
    return names
end

function Reading:problem(keys)
    local names = DevelopReadBack.unavailableNames(self, keys)
    if #names > 0 then return SettingsChanges.unavailableText(names, self.photoId) end
end

function Reading:require(keys)
    local problem = self:problem(keys)
    if problem then error(problem, 0) end
    return self.settings
end

local function everything() return true end

function Reading:available(keys)
    local include = keys and selected(keys) or everything
    local problem = self:problem(include)
    if problem then return nil, problem end
    local result = {}
    for key in self:keys() do
        if include(key) then result[key] = self.settings[key] end
    end
    return result
end

function Reading:only(keys)
    local result, problem = self:available(keys)
    if problem then error(problem, 0) end
    return result
end

function Reading:full() return self:only(everything) end

function DevelopReadBack.read(photo)
    local values = photo:getDevelopSettings()
    if not values then error("Lightroom returned no saved settings for photo " .. PhotoRecord.idOf(photo), 0) end
    return readingOf(values, photo)
end

function DevelopReadBack.readIn(catalog, photo)
    local reading
    catalog:withReadAccessDo(function() reading = DevelopReadBack.read(photo) end)
    return reading
end

function DevelopReadBack.readAfterWrite(context, catalog, photo)
    context:timed("settle", nil, LrTasks.sleep, DevelopReadBack.WRITE_SETTLE_SECONDS)
    if context:timeLeft() < DevelopReadBack.REPLY_SECONDS then
        error("written; not read back within the time budget", 0)
    end
    return DevelopReadBack.readIn(catalog, photo)
end

function DevelopReadBack.entry(photo, settings, before, from, to)
    return { photo = photo, settings = settings, before = before, from = from, to = to }
end

function DevelopReadBack.attempt(context, photo, settings, before, work)
    local entry = DevelopReadBack.entry(photo, settings, before, context.ledger:mark())
    local ok, value = LrTasks.pcall(work, entry)
    entry.to = context.ledger:mark()
    if not ok then
        entry.error = Reply.messageOf(value)
        return entry
    end
    return entry, value
end

local function isConfirmed(result) return result.error == nil and #result.absent == 0 end

function DevelopReadBack.writtenKeys(settings)
    local keys = {}
    for key in pairs(settings) do
        keys[key] = true
        local extended = KEYS[key] and KEYS[key].extended
        if extended then keys[extended] = true end
        for _, derived in ipairs(DevelopReadBack.derivedFrom(key)) do
            keys[derived] = true
        end
    end
    return keys
end

function DevelopReadBack.writeScope(requested, pastedKeys)
    local pasted = pastedKeys and selected(pastedKeys)
    return function(key) return requested[key] or (pasted and pasted(key)) end
end

local function observedWrite(entry, after)
    local keys = developKeys(entry.settings)
    local edits = SettingsChanges.compare(entry.before, after, { scope = keys, values = "develop", fillIn = true })
    if edits.changeCount > 0 then return true end
    local requested = DevelopReadBack.fromValues(entry.settings)
    local scope = { scope = keys, values = "develop" }
    local prior = SettingsChanges.compare(entry.before, requested, scope)
    if prior.changeCount == 0 then return false end
    local now = SettingsChanges.compare(after, requested, scope)
    local different = {}
    for _, change in ipairs(now.changes) do
        different[change.key] = true
    end
    for _, change in ipairs(prior.changes) do
        if after:state(change.key) ~= "unavailable" and not different[change.key] then return true end
    end
    return false
end

local function checkKeys(entry, after, result)
    for _, key in ipairs(JsonValue.sortedKeys(entry.settings)) do
        if not DevelopCurves.isCompanion(entry.settings, key) and not DevelopCurves.read(after.unavailable, key) then
            local requested, value = entry.settings[key], DevelopCurves.read(after.settings, key)
            if value == nil then
                local held = DevelopCurves.read(entry.before.unavailable, key)
                    or DevelopCurves.read(entry.before.settings, key) ~= nil
                local missing = held and result.absent or result.notStored
                missing[#missing + 1] = key
            elseif not result.error then
                result.stored[key] = value
                if SettingsChanges.adjusted(key, requested, value) then
                    result.adjusted[#result.adjusted + 1] = {
                        photo_id = result.photo_id,
                        key = key,
                        requested = requested,
                        stored = value,
                    }
                end
            end
        end
    end
end

function DevelopReadBack.check(context, catalog, entries)
    if #entries == 0 then return {} end
    context:timed("settle", nil, LrTasks.sleep, NORMALISE_SECONDS)
    local checked = {}
    catalog:withReadAccessDo(function()
        for _, entry in ipairs(entries) do
            local reached = context:timeLeft() >= DevelopReadBack.REPLY_SECONDS
            local read, after = false, "not read back within the time budget"
            if reached then
                read, after = LrTasks.pcall(DevelopReadBack.read, entry.photo)
            end
            local result = {
                photo_id = PhotoRecord.idOf(entry.photo),
                stored = {},
                adjusted = {},
                absent = {},
                notStored = {},
                removed = {},
                kept = entry.kept,
                replaced = entry.replaced,
            }
            if not read then
                result.error = entry.error
                    or (reached and "the read-back failed: " .. Reply.messageOf(after) or "written; " .. after)
            elseif entry.error then
                result.error = entry.error
            else
                result.error, result.unavailableWarning = SettingsChanges.confirm(
                    context,
                    SettingsChanges.availability(entry.before, after),
                    DevelopReadBack.writeScope(DevelopReadBack.writtenKeys(entry.settings), entry.pastedKeys),
                    PhotoRecord.idOf(entry.photo)
                )
                if not result.error and entry.compare then result.error = entry.compare(after) end
                checkKeys(entry, after, result)
                if not result.error and entry.warningOf then result.warning = entry.warningOf(after) end
                if not result.error and entry.removable then
                    local removed = SettingsChanges.compare(entry.before, after, { scope = entry.removable.keys })
                    for _, change in ipairs(removed.changes) do
                        if after:state(change.key) == "absent" then result.removed[#result.removed + 1] = change.key end
                    end
                end
                result.removedOn = entry.removable and entry.removable.cause
            end
            if not isConfirmed(result) then
                result.written = context.ledger:since(entry.from, entry.to)
                if read and entry.error and #result.written == 0 and observedWrite(entry, after) then
                    result.written = { "settings Lightroom now shows changed" }
                end
            end
            checked[#checked + 1] = result
        end
    end)
    return checked
end

function DevelopReadBack.classify(checked)
    local failed, unknown = {}, {}
    for _, result in ipairs(checked) do
        if not isConfirmed(result) then
            local replaced = result.replaced and "; " .. result.replaced or ""
            local class, reason = "unknown", result.error
            if #result.absent > 0 then
                local lost = "Lightroom shows no " .. table.concat(result.absent, ", ") .. " after the write"
                reason = reason and reason .. "; " .. lost or lost
            end
            if result.error then
                if #result.written > 0 then
                    reason = reason .. replaced .. (result.kept and "; " .. result.kept or "")
                end
                class, reason = Reply.stopped(reason, result.written)
            else
                reason = reason .. replaced
            end
            local list = class == "failed" and failed or unknown
            list[#list + 1] = Reply.item({ photo_id = result.photo_id }, reason, result.written)
        end
    end
    return failed, unknown
end

function DevelopReadBack.report(checked, data)
    local adjusted, notStored, removed, warnings, problem = {}, {}, {}, {}, nil
    for _, result in ipairs(checked) do
        for _, item in ipairs(result.adjusted) do
            adjusted[#adjusted + 1] = item
        end
        if result.unavailableWarning then warnings[#warnings + 1] = result.unavailableWarning end
        if result.warning then warnings[#warnings + 1] = result.warning end
        if #result.notStored > 0 then
            notStored[#notStored + 1] = { photo_id = result.photo_id, keys = result.notStored }
            warnings[#warnings + 1] = string.format(
                "Lightroom stores no %s for photo %s",
                table.concat(result.notStored, ", "),
                result.photo_id
            )
        end
        if #result.removed > 0 then
            removed[#removed + 1] = { photo_id = result.photo_id, keys = result.removed }
            warnings[#warnings + 1] = string.format(
                "Lightroom removed %s from photo %s on the write of %s",
                table.concat(result.removed, ", "),
                result.photo_id,
                result.removedOn
            )
        end
    end
    if #notStored > 0 and data ~= nil then data.not_stored = notStored end
    if #removed > 0 and data ~= nil then data.removed = removed end
    if #adjusted > 0 then
        if data ~= nil then data.adjusted = adjusted end
        local named, shown = {}, data ~= nil and math.min(#adjusted, NAMED_IN_PROBLEM) or #adjusted
        for index = 1, shown do
            local item = adjusted[index]
            named[#named + 1] = string.format(
                "%s %s on photo %s (written %s)",
                item.key,
                valueText(item.stored),
                item.photo_id,
                valueText(item.requested)
            )
        end
        if #adjusted > shown then named[#named + 1] = string.format("%d more in adjusted", #adjusted - shown) end
        problem = "Lightroom stored other values than written: " .. table.concat(named, ", ")
    end
    return { data = data, warnings = #warnings > 0 and warnings or nil, problem = problem }
end

function DevelopReadBack.confirm(context, catalog)
    return function(results)
        local written, writtenResults, confirmed = {}, {}, {}
        for _, result in ipairs(results) do
            if result.written then
                written[#written + 1] = result.written
                writtenResults[#writtenResults + 1] = result
            else
                confirmed[#confirmed + 1] = result
            end
        end
        local checked = DevelopReadBack.check(context, catalog, written)
        for index, record in ipairs(checked) do
            if isConfirmed(record) then
                writtenResults[index].stored = record.stored
                confirmed[#confirmed + 1] = writtenResults[index]
            end
        end
        local failed, unknown = DevelopReadBack.classify(checked)
        return {
            confirmed = confirmed,
            failed = failed,
            unknown = unknown,
            report = function(data) return DevelopReadBack.report(checked, data) end,
        }
    end
end

return DevelopReadBack
