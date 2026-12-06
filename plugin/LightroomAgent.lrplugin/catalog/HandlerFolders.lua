local LrApplication = import "LrApplication"
local PluginLoader = require "PluginLoader"
local Paging = PluginLoader.load "catalog/Paging"
local PathForms = PluginLoader.load "shared/PathForms"
local PhotoSummary = PluginLoader.load "catalog/PhotoSummary"

local FoldersHandler = {}

local function foldersInTreeOrder(catalog)
    local all = {}
    local paths = {}
    local function visit(folder)
        local path = folder:getPath()
        if paths[path] then error("Duplicate folder path in catalog: " .. path) end
        paths[path] = true
        table.insert(all, { folder = folder, path = path, name = folder:getName() })
        for _, child in ipairs(folder:getChildren() or {}) do
            visit(child)
        end
    end
    for _, folder in ipairs(catalog:getFolders() or {}) do
        visit(folder)
    end
    if #all == 0 and #(catalog:getAllPhotos() or {}) > 0 then
        error("Catalog has photos but returned no root folders")
    end
    return all
end

function FoldersHandler.listFolders(args)
    local page = Paging.page(foldersInTreeOrder(LrApplication.activeCatalog()), args)
    local folders = {}
    for _, entry in ipairs(page.items) do
        table.insert(folders, {
            path = entry.path,
            name = entry.name,
            photo_count = #(entry.folder:getPhotos(false) or {}),
        })
    end
    return { count = page.count, folders = folders, has_more = page.has_more }
end

function FoldersHandler.getFolderPhotos(args)
    local catalog = LrApplication.activeCatalog()
    local target
    for _, entry in ipairs(foldersInTreeOrder(catalog)) do
        if PathForms.same(entry.path, args.folder_path) then target = entry.folder end
    end
    if not target then error("Folder not found: " .. args.folder_path) end
    local photos = target:getPhotos(args.include_subfolders == true) or {}
    local page = Paging.page(photos, args)
    return { count = page.count, photos = PhotoSummary.rows(catalog, page.items, true), has_more = page.has_more }
end

return FoldersHandler
