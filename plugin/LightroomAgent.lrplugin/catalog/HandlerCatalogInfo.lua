local LrApplication = import "LrApplication"

local PluginLoader = require "PluginLoader"
local CatalogIdentity = PluginLoader.load "catalog/CatalogIdentity"
local RunningLightroom = PluginLoader.load "shared/RunningLightroom"

local HandlerCatalogInfo = {}

function HandlerCatalogInfo.get()
    local identity = CatalogIdentity.requireOf(LrApplication.activeCatalog())
    return {
        path = identity.path,
        name = identity.name,
        lightroom = RunningLightroom.versionAndBuild(),
    }
end

return HandlerCatalogInfo
