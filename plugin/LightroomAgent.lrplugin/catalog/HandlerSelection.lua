local LrApplication = import "LrApplication"

local PluginLoader = require "PluginLoader"
local Paging = PluginLoader.load "catalog/Paging"
local PhotoSummary = PluginLoader.load "catalog/PhotoSummary"

local SelectionHandler = {}

function SelectionHandler.getSelectedPhotos(args)
    local catalog = LrApplication.activeCatalog()

    local matches = catalog:getTargetPhotos() or {}

    local page = Paging.page(matches, args)
    local results = PhotoSummary.rows(catalog, page.items, args.include_path == true)

    return {
        count = page.count,
        photos = results,
        has_more = page.has_more,
    }
end

return SelectionHandler
