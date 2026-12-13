local LrApplication = import "LrApplication"
local LrTasks = import "LrTasks"

local PluginLoader = require "PluginLoader"
local DevelopCurves = PluginLoader.load "develop/DevelopCurves"
local DevelopReadBack = PluginLoader.load "develop/DevelopReadBack"
local JsonValue = PluginLoader.load "shared/JsonValue"
local PhotoLookup = PluginLoader.load "catalog/PhotoLookup"
local Reply = PluginLoader.load "shared/Reply"
local SavedSettingsBatch = PluginLoader.load "develop/SavedSettingsBatch"

local DevelopSettingsRead = {}

local function keyList(settings)
    local keys = {}
    for _, key in ipairs(JsonValue.sortedKeys(settings)) do
        local value = settings[key]
        local entry = { name = tostring(key), type = type(value) }
        if type(value) == "table" then
            local _, count = JsonValue.shapeOf(value)
            entry.count = count
        end
        keys[#keys + 1] = entry
    end
    return keys
end

local function valuesOf(settings, keys)
    local values, absent = {}, {}
    for _, key in ipairs(keys) do
        local value = DevelopCurves.read(settings, key)
        if value == nil then
            absent[#absent + 1] = key
        else
            values[key] = JsonValue.of(value)
        end
    end
    return values, absent
end

function DevelopSettingsRead.get(args, context)
    return SavedSettingsBatch.run(context, LrApplication.activeCatalog(), {
        inputs = args.photo_ids,
        field = "photos",
        project = function(settings)
            if args.keys == nil then return { keys = keyList(settings) } end
            local values, absent = valuesOf(settings, args.keys)
            return { settings = values, absent = absent }
        end,
        tooLarge = "The requested settings take %d bytes, over the %d-byte limit; request fewer keys",
    })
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
                        local photoId = tostring(photo.localIdentifier)
                        local read, settings = LrTasks.pcall(DevelopReadBack.saved, photo)
                        rowOf[photo] = read and { photo_id = photoId, settings = (valuesOf(settings, args.keys)) }
                            or { photo_id = photoId, failed = Reply.messageOf(settings) }
                    end
                end
                rows[index] = rowOf[photo]
            end
        end
    end)
    return { rows = rows }
end

return DevelopSettingsRead
