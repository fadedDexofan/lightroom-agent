local LrTasks = import "LrTasks"

local PluginLoader = require "PluginLoader"
local Contract = PluginLoader.load "Contract"
local DevelopCurves = PluginLoader.load "develop/DevelopCurves"
local JSON = PluginLoader.load "shared/JSON"
local Reply = PluginLoader.load "shared/Reply"
local ProfileLook = PluginLoader.load "profiles/ProfileLook"
local SettingsChanges = PluginLoader.load "develop/SettingsChanges"

local DevelopReadBack = {}

local NORMALISE_SECONDS = 1
DevelopReadBack.WRITE_SETTLE_SECONDS = 2
DevelopReadBack.REPLY_SECONDS = 2
local NAMED_IN_PROBLEM = 10

local KEYS = {}
for _, key in ipairs(Contract.DEVELOP_KEYS) do
    KEYS[key.name] = key
end

local function valueText(value)
    if type(value) == "table" then return JSON:encode(value) end
    return tostring(value)
end

local function same(key, requested, stored)
    if type(requested) == "number" and type(stored) == "number" then
        return math.abs(requested - stored) <= (KEYS[key].precision or 0) / 2 + 1e-9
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

local function sortedKeys(settings)
    local keys = {}
    for key in pairs(settings) do
        if KEYS[key] then keys[#keys + 1] = key end
    end
    table.sort(keys)
    return keys
end

local function keyChanged(key, before, stored)
    return SettingsChanges.changed(key, before, stored, DevelopCurves.read, same)
end

local function landed(key, requested, before, stored)
    return same(key, requested, DevelopCurves.read(stored, key))
        and not same(key, requested, DevelopCurves.read(before, key))
end

local function unchanged(settings, before, stored)
    for _, key in ipairs(sortedKeys(settings)) do
        if keyChanged(key, before, stored) or landed(key, settings[key], before, stored) then return false end
    end
    return true
end

function DevelopReadBack.filtersOf(settings)
    local filterList = settings.FilterList
    local filters = type(filterList) == "table" and filterList.Filters
    return type(filters) == "table" and filters or {}
end

local LISTED_EDITS = {
    { "MaskGroupBasedCorrections", function(settings) return settings.MaskGroupBasedCorrections end },
    { "RetouchAreas", function(settings) return settings.RetouchAreas end },
    { "FilterList", DevelopReadBack.filtersOf },
}

function DevelopReadBack.derivedFrom(key) return (KEYS[key] or {}).derives or {} end

function DevelopReadBack.writtenWith(key) return (KEYS[key] or {}).writtenWith end

function DevelopReadBack.removable(settings)
    local keys, causes = {}, {}
    for _, key in ipairs(sortedKeys(settings)) do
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

function DevelopReadBack.changedEdits(before, after)
    local changed = {}
    for _, key in ipairs(Contract.DEVELOP_KEYS) do
        if keyChanged(key.name, before, after) then changed[#changed + 1] = key.name end
    end
    for _, edit in ipairs(LISTED_EDITS) do
        local name, listOf = edit[1], edit[2]
        if #(listOf(after) or {}) < #(listOf(before) or {}) then changed[#changed + 1] = name end
    end
    if not ProfileLook.sameProfile(before, after) then changed[#changed + 1] = "profile" end
    return changed
end

local function sample(photo)
    local settings = photo:getDevelopSettings()
    if settings == nil then
        error("Lightroom returned no saved settings for photo " .. tostring(photo.localIdentifier), 0)
    end
    local pending
    for key, value in pairs(settings) do
        if value == -999999 then
            local name = tostring(key)
            if not pending or name < pending then pending = name end
        end
    end
    if pending then return nil, pending .. " has not settled for photo " .. tostring(photo.localIdentifier) end
    return settings
end

local function settled(settings, problem)
    if problem then error(problem, 0) end
    return settings
end

function DevelopReadBack.saved(photo) return settled(sample(photo)) end

function DevelopReadBack.sampleIn(catalog, photo)
    local settings, problem
    catalog:withReadAccessDo(function()
        settings, problem = sample(photo)
    end)
    return settings, problem
end

function DevelopReadBack.savedIn(catalog, photo) return settled(DevelopReadBack.sampleIn(catalog, photo)) end

function DevelopReadBack.afterWrite(context, catalog, photo)
    context:timed("settle", nil, LrTasks.sleep, DevelopReadBack.WRITE_SETTLE_SECONDS)
    if context:timeLeft() < DevelopReadBack.REPLY_SECONDS then
        error("written; not read back within the time budget", 0)
    end
    return DevelopReadBack.savedIn(catalog, photo)
end

function DevelopReadBack.before(settings)
    local kept = {}
    for key, value in pairs(settings) do
        if KEYS[key] or DevelopCurves.isCompanion(key) then kept[key] = value end
    end
    return kept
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

function DevelopReadBack.check(context, catalog, written)
    if #written == 0 then return {} end
    context:timed("settle", nil, LrTasks.sleep, NORMALISE_SECONDS)
    local checked = {}
    catalog:withReadAccessDo(function()
        for _, entry in ipairs(written) do
            local reached = context:timeLeft() >= DevelopReadBack.REPLY_SECONDS
            local read, stored = false, "not read back within the time budget"
            if reached then
                read, stored = LrTasks.pcall(DevelopReadBack.saved, entry.photo)
            end
            local mismatch = read and entry.error == nil and entry.compare ~= nil and entry.compare(stored) or nil
            local result = {
                photo_id = tostring(entry.photo.localIdentifier),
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
                    or (reached and "the read-back failed: " .. Reply.messageOf(stored) or "written; " .. stored)
                result.written = context.ledger:since(entry.from, entry.to)
            elseif entry.error ~= nil then
                result.error = entry.error
                result.written = context.ledger:since(entry.from, entry.to)
                if
                    #result.written == 0
                    and entry.before ~= nil
                    and not unchanged(entry.settings, entry.before, stored)
                then
                    result.written = { "settings Lightroom now shows changed" }
                end
            elseif mismatch ~= nil then
                result.error = mismatch
                result.written = context.ledger:since(entry.from, entry.to)
            else
                result.warning = entry.warningOf and entry.warningOf(stored)
                for _, key in ipairs(sortedKeys(entry.settings)) do
                    local requested, value = entry.settings[key], DevelopCurves.read(stored, key)
                    if value == nil and entry.before ~= nil and DevelopCurves.read(entry.before, key) == nil then
                        result.notStored[#result.notStored + 1] = key
                    elseif value == nil then
                        result.absent[#result.absent + 1] = key
                    else
                        result.stored[key] = value
                        if not same(key, requested, value) then
                            result.adjusted[#result.adjusted + 1] = {
                                photo_id = result.photo_id,
                                key = key,
                                requested = requested,
                                stored = value,
                            }
                        end
                    end
                end
                for _, key in ipairs(entry.removable and entry.removable.keys or {}) do
                    if entry.before[key] ~= nil and stored[key] == nil then
                        result.removed[#result.removed + 1] = key
                    end
                end
                result.removedOn = entry.removable and entry.removable.cause
            end
            checked[#checked + 1] = result
        end
    end)
    return checked
end

local function isConfirmed(result) return result.error == nil and #result.absent == 0 end

function DevelopReadBack.classify(checked)
    local failed, unknown = {}, {}
    for _, result in ipairs(checked) do
        if not isConfirmed(result) then
            local replaced = result.replaced and "; " .. result.replaced or ""
            local class, reason =
                "unknown", "Lightroom shows no " .. table.concat(result.absent, ", ") .. " after the write" .. replaced
            if result.error ~= nil then
                class, reason = Reply.stopped(result.error, result.written)
                if class == "unknown" then
                    class, reason = Reply.stopped(
                        result.error .. replaced .. (result.kept and "; " .. result.kept or ""),
                        result.written
                    )
                end
            end
            local list = class == "failed" and failed or unknown
            list[#list + 1] = { photo_id = result.photo_id, reason = reason }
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
