local LrDevelopController = import "LrDevelopController"

local PluginLoader = require "PluginLoader"
local DevelopReadBack = PluginLoader.load "develop/DevelopReadBack"
local DevelopSession = PluginLoader.load "develop/DevelopSession"
local Reply = PluginLoader.load "shared/Reply"

local HandlerEnhance = {}

local PANEL_READY_SECONDS = 8

local function filterOf(settings)
    local found
    for _, filter in ipairs(DevelopReadBack.filtersOf(settings)) do
        if type(filter) == "table" and filter.Name == "Enhance" then found = filter end
    end
    return found
end

function HandlerEnhance.savedFilter(catalog, photo)
    local filter
    catalog:withReadAccessDo(function() filter = filterOf(DevelopReadBack.saved(photo)) end)
    return filter
end

function HandlerEnhance.readPanel(catalog, photo)
    return DevelopSession.readBack(catalog, photo, LrDevelopController.getEnhancePanelState)
end

function HandlerEnhance.panelEnabling(catalog, photo, mode)
    local panel
    DevelopSession.waitFor(function()
        panel = HandlerEnhance.readPanel(catalog, photo)
        return panel ~= nil and panel[mode .. "Enabled"]
    end, PANEL_READY_SECONDS)
    if not panel then Reply.refuse("Develop panel state unavailable") end
    return panel
end

return HandlerEnhance
