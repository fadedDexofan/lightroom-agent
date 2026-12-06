local LrTasks = import "LrTasks"

local PluginLoader = require "PluginLoader"
local CatalogWrite = PluginLoader.load "catalog/CatalogWrite"
local DevelopReadBack = PluginLoader.load "develop/DevelopReadBack"
local JsonValue = PluginLoader.load "shared/JsonValue"
local Reply = PluginLoader.load "shared/Reply"
local SettingsChanges = PluginLoader.load "develop/SettingsChanges"

local SettingsPaste = {}

function SettingsPaste.from(context, catalog, source, sourceSettings)
    return { context = context, catalog = catalog, source = source, sourceSettings = sourceSettings }
end

local function pasteUnit(paste, photo, target, unit)
    if paste.source:copySettings("custom", unit.groups) == false then
        return { notCopied = true, reason = "Lightroom did not copy the source's " .. unit.name }
    end
    paste.clipboard = unit.name
    local ledger = paste.context.ledger
    local mark = ledger:mark()
    local pasted = CatalogWrite.invoke(paste.context, "pasteSettings", function() return photo:pasteSettings() end)
    local after = JsonValue.of(DevelopReadBack.afterWrite(paste.context, paste.catalog, photo))
    local changedNothing = #SettingsChanges.differences(target.settings, after) == 0
    if pasted == false and changedNothing then
        ledger:undone(mark)
        return { reason = "Lightroom did not paste the " .. unit.name }
    end
    unit.requirePasted(target, after, paste.sourceSettings)
    return { settings = after, changedNothing = changedNothing }
end

function SettingsPaste.onto(paste, photo, target, unit)
    local ok, result = LrTasks.pcall(pasteUnit, paste, photo, target, unit)
    if not ok then error("the " .. unit.name .. " could not be copied: " .. Reply.messageOf(result), 0) end
    return result
end

function SettingsPaste.warnOfClipboard(paste)
    if not paste.clipboard then return end
    paste.context:warn(
        "Lightroom's Develop clipboard now holds the "
            .. paste.clipboard
            .. " of photo "
            .. tostring(paste.source.localIdentifier)
            .. ": Paste Settings in Lightroom pastes that "
            .. paste.clipboard
            .. " until the next Copy"
    )
end

return SettingsPaste
