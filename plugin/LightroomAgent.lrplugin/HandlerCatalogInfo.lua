local LrApplication = import "LrApplication"

local CatalogIdentity = require "CatalogIdentity"
local RunningLightroom = require "RunningLightroom"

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
