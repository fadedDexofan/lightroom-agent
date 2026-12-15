local LrApplication = import "LrApplication"
local LrDevelopController = import "LrDevelopController"
local LrTasks = import "LrTasks"

local PluginLoader = require "PluginLoader"
local DevelopReadBack = PluginLoader.load "develop/DevelopReadBack"
local DevelopSession = PluginLoader.load "develop/DevelopSession"
local MaskSelection = PluginLoader.load "masks/MaskSelection"
local PhotoLookup = PluginLoader.load "catalog/PhotoLookup"
local PhotoRecord = PluginLoader.load "catalog/PhotoRecord"
local RunningLightroom = PluginLoader.load "shared/RunningLightroom"

local Handler = {}

local function isFinite(value)
    return type(value) == "number" and value == value and value ~= math.huge and value ~= -math.huge
end

local function rangesOf(keys)
    local ranges = {}
    for _, key in ipairs(keys or {}) do
        local ok, low, high = LrTasks.pcall(LrDevelopController.getRange, key)
        if ok and isFinite(low) and isFinite(high) and low < high then ranges[key] = { low, high } end
    end
    return ranges
end

function Handler.ranges(args, context)
    local catalog = LrApplication.activeCatalog()
    local photo = PhotoLookup.requireOne(catalog, args.photo_id)
    local photoId = PhotoRecord.idOf(photo)
    local processVersion = DevelopReadBack.readIn(catalog, photo).settings.ProcessVersion
    local lightroom = RunningLightroom.versionAndBuild()
    return DevelopSession.withPhoto(context, catalog, photo, function()
        local result = {
            photo_id = photoId,
            lightroom = lightroom,
            process_version = processVersion,
            ranges = rangesOf(args.keys),
        }
        if args.mask_id ~= nil then
            result.local_ranges = MaskSelection.withMaskSelected(
                catalog,
                photo,
                args.mask_id,
                function() return DevelopSession.readBack(catalog, photo, rangesOf, args.local_keys) end
            )
        end
        return result
    end)
end

return Handler
