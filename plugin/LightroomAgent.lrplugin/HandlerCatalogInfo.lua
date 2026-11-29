local LrApplication = import "LrApplication"

local CatalogIdentity = require "CatalogIdentity"
local Reply = require "Reply"
local RunningLightroom = require "RunningLightroom"

local HandlerCatalogInfo = {}

function HandlerCatalogInfo.get()
    local identity = CatalogIdentity.of(LrApplication.activeCatalog())
    if not identity then Reply.refuse("Lightroom reports no path for the open catalog.") end
    return {
        path = identity.path,
        name = identity.name,
        lightroom = RunningLightroom.versionAndBuild(),
    }
end

return HandlerCatalogInfo
