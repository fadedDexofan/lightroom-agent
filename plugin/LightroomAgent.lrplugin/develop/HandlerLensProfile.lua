local LrApplication = import "LrApplication"
local LrTasks = import "LrTasks"

local PluginLoader = require "PluginLoader"
local DevelopReadBack = PluginLoader.load "develop/DevelopReadBack"
local LensProfile = PluginLoader.load "develop/LensProfile"
local Log = PluginLoader.load "shared/Log"
local PhotoLookup = PluginLoader.load "catalog/PhotoLookup"
local PhotoRecord = PluginLoader.load "catalog/PhotoRecord"
local Reply = PluginLoader.load "shared/Reply"

local LensProfileHandler = {}

function LensProfileHandler.read(args)
    local catalog = LrApplication.activeCatalog()
    local found, missing = {}, {}
    for _, entry in ipairs(PhotoLookup.resolveMany(catalog, args.photo_ids)) do
        if entry.photo then
            found[#found + 1] = entry.photo
        else
            missing[#missing + 1] = entry.id
        end
    end
    local photos, failed = {}, {}
    catalog:withReadAccessDo(function()
        for _, photo in ipairs(found) do
            local photoId = PhotoRecord.idOf(photo)
            local read, settings = LrTasks.pcall(
                function() return LensProfile.of(DevelopReadBack.read(photo).settings) end
            )
            if read then
                photos[#photos + 1] = { photo_id = photoId, lens_profile = settings }
            else
                failed[#failed + 1] = { photo_id = photoId, reason = Reply.messageOf(settings) }
            end
        end
    end)
    Log.info(string.format("Read the lens profile of %d photos", #photos))
    return Reply.parts({ data = #photos > 0 and { photos = photos } or nil, failed = failed, not_found = missing })
end

return LensProfileHandler
