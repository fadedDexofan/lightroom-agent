local LrPathUtils = import "LrPathUtils"

local CatalogIdentity = {}

function CatalogIdentity.of(catalog)
    local path = catalog:getPath()
    if type(path) ~= "string" or path == "" then return nil end
    return { path = path, name = LrPathUtils.removeExtension(LrPathUtils.leafName(path)) }
end

return CatalogIdentity
