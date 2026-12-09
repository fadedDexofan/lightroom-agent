local LrApplication = import "LrApplication"
local PluginLoader = require "PluginLoader"
local CatalogFolders = PluginLoader.load "catalog/CatalogFolders"
local Paging = PluginLoader.load "catalog/Paging"
local PathForms = PluginLoader.load "shared/PathForms"
local PhotoSummary = PluginLoader.load "catalog/PhotoSummary"

local FoldersHandler = {}

function FoldersHandler.listFolders(args)
    local page = Paging.page(CatalogFolders.inTreeOrder(LrApplication.activeCatalog()), args)
    local folders = {}
    for _, folder in ipairs(page.items) do
        table.insert(folders, {
            path = folder:getPath(),
            name = folder:getName(),
            photo_count = #(folder:getPhotos(false) or {}),
        })
    end
    return { count = page.count, folders = folders, has_more = page.has_more }
end

function FoldersHandler.getFolderPhotos(args)
    local catalog = LrApplication.activeCatalog()
    local target
    for _, folder in ipairs(CatalogFolders.inTreeOrder(catalog)) do
        if PathForms.same(folder:getPath(), args.folder_path) then
            target = folder
            break
        end
    end
    if not target then error("Folder not found: " .. args.folder_path) end
    local photos = target:getPhotos(args.include_subfolders == true) or {}
    local page = Paging.page(photos, args)
    return { count = page.count, photos = PhotoSummary.rows(catalog, page.items, true), has_more = page.has_more }
end

return FoldersHandler
