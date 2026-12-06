local LrPathUtils = import "LrPathUtils"

local PluginLoader = require "PluginLoader"
local Reply = PluginLoader.load "shared/Reply"

local CatalogIdentity = {}

function CatalogIdentity.of(catalog)
    local path = catalog:getPath()
    if type(path) ~= "string" or path == "" then return nil end
    return { path = path, name = LrPathUtils.removeExtension(LrPathUtils.leafName(path)) }
end

function CatalogIdentity.requireOf(catalog)
    return CatalogIdentity.of(catalog) or Reply.refuse("Lightroom reports no path for the open catalog.")
end

return CatalogIdentity
