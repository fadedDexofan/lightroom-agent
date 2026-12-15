local LrApplication = import "LrApplication"
local LrTasks = import "LrTasks"

local PluginLoader = require "PluginLoader"
local DevelopCurves = PluginLoader.load "develop/DevelopCurves"
local DevelopReadBack = PluginLoader.load "develop/DevelopReadBack"
local JsonValue = PluginLoader.load "shared/JsonValue"
local PhotoLookup = PluginLoader.load "catalog/PhotoLookup"
local PhotoRecord = PluginLoader.load "catalog/PhotoRecord"
local Reply = PluginLoader.load "shared/Reply"
local SavedSettingsBatch = PluginLoader.load "develop/SavedSettingsBatch"

local DevelopSettingsRead = {}

local function keyList(settings, unavailable)
    local keys = {}
    for key in pairs(settings) do
        local value = settings[key]
        local entry = { name = tostring(key), type = type(value) }
        if type(value) == "table" then
            local _, count = JsonValue.shapeOf(value)
            entry.count = count
        end
        keys[#keys + 1] = entry
    end
    for _, key in ipairs(unavailable) do
        keys[#keys + 1] = { name = key, type = "number" }
    end
    table.sort(keys, function(a, b) return a.name < b.name end)
    return keys
end

local function valuesOf(settings, keys, unavailable)
    local values, absent = {}, {}
    for _, key in ipairs(keys) do
        if not (unavailable and unavailable[key]) then
            local value = DevelopCurves.read(settings, key)
            if value == nil then
                absent[#absent + 1] = key
            else
                values[key] = JsonValue.of(value)
            end
        end
    end
    return values, absent
end

function DevelopSettingsRead.get(args, context)
    local reply = SavedSettingsBatch.run(context, LrApplication.activeCatalog(), {
        inputs = args.photo_ids,
        field = "photos",
        project = function(reading)
            local settings = reading:settled()
            local names = DevelopReadBack.unavailableNames(reading, args.keys)
            local row = { unavailable = #names > 0 and names or nil }
            if args.keys then
                row.settings, row.absent = valuesOf(settings, args.keys, reading.unavailable)
            else
                row.keys = keyList(settings, names)
            end
            return row
        end,
        tooLarge = "The requested settings take %d bytes, over the %d-byte limit; request fewer keys",
    })
    for _, row in ipairs(reply.data and reply.data.photos or {}) do
        if row.unavailable then
            reply.warnings = {
                "Lightroom can fill in unavailable settings when you open the photo in Develop. Read it again there.",
            }
            if args.keys then
                reply.problem = "Some requested settings are unavailable. See unavailable on each photo."
            end
            break
        end
    end
    return reply
end

function DevelopSettingsRead.byInput(args, context)
    local catalog = LrApplication.activeCatalog()
    local resolved = PhotoLookup.resolveMany(catalog, args.photo_ids)
    local rows, rowOf, stopped = {}, {}, false
    catalog:withReadAccessDo(function()
        for index, entry in ipairs(resolved) do
            local photo = entry.photo
            if not photo then
                rows[index] = { not_found = true }
            else
                if rowOf[photo] == nil then
                    stopped = stopped or context:stopping(SavedSettingsBatch.REPLY_RESERVE_SECONDS)
                    if stopped then
                        rowOf[photo] = { remaining = true }
                    else
                        local photoId = PhotoRecord.idOf(photo)
                        local ok, reading = LrTasks.pcall(DevelopReadBack.read, photo)
                        rowOf[photo] = ok and { photo_id = photoId, reading = reading }
                            or { photo_id = photoId, failed = Reply.messageOf(reading) }
                    end
                end
                local row = rowOf[photo]
                if row.reading then
                    local keys = args.keys[index]
                    local problem = row.reading:problem(keys)
                    rows[index] = problem and { photo_id = row.photo_id, failed = problem }
                        or { photo_id = row.photo_id, settings = (valuesOf(row.reading.settings, keys)) }
                else
                    rows[index] = row
                end
            end
        end
    end)
    return { rows = rows }
end

return DevelopSettingsRead
