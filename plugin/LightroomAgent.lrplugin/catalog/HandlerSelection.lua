local LrApplication = import "LrApplication"

local PluginLoader = require "PluginLoader"
local Log = PluginLoader.load "shared/Log"
local Paging = PluginLoader.load "catalog/Paging"
local PhotoSummary = PluginLoader.load "catalog/PhotoSummary"

local SelectionHandler = {}

function SelectionHandler.getSelectedPhotos(args)
    local catalog = LrApplication.activeCatalog()

    -- Acquire the target set OUTSIDE withReadAccessDo. getTargetPhotos() reads
    -- the live view selection, which yields to the UI thread; called from
    -- inside the read gate on Windows it deadlocks -- the task never returns
    -- and never releases the gate, so the whole bridge wedges until the 30s
    -- server timeout (issues #134, #124).
    Log.info("getSelectedPhotos: requesting target photos")
    local matches = catalog:getTargetPhotos() or {}
    Log.info(string.format("getSelectedPhotos: getTargetPhotos returned %d", #matches))

    local page = Paging.page(matches, args)
    local results = PhotoSummary.rows(catalog, page.items, args.include_path == true)

    Log.info(string.format("getSelectedPhotos: returning %d", #results))

    return {
        count = page.count,
        photos = results,
        has_more = page.has_more,
    }
end

return SelectionHandler
