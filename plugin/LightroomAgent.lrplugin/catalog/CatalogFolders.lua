local PluginLoader = require "PluginLoader"
local PathForms = PluginLoader.load "shared/PathForms"

local CatalogFolders = {}

local function withoutTrailingSeparator(path) return (path:gsub("[/\\]+$", "")) end

function CatalogFolders.remember(known, path)
    path = withoutTrailingSeparator(path)
    if path == "" then return end
    local key = PathForms.folded(path)
    known[key] = known[key] or {}
    for _, spelling in ipairs(known[key]) do
        if PathForms.same(spelling, path) then return end
    end
    table.insert(known[key], path)
end

function CatalogFolders.inTreeOrder(catalog)
    local all = {}
    local function visit(folder)
        table.insert(all, folder)
        for _, child in ipairs(folder:getChildren() or {}) do
            visit(child)
        end
    end
    for _, folder in ipairs(catalog:getFolders() or {}) do
        visit(folder)
    end
    return all
end

function CatalogFolders.of(catalog)
    local known = {}
    for _, folder in ipairs(CatalogFolders.inTreeOrder(catalog)) do
        CatalogFolders.remember(known, folder:getPath())
    end
    return known
end

function CatalogFolders.spellingsOf(known, path) return known[PathForms.folded(withoutTrailingSeparator(path))] end

return CatalogFolders
