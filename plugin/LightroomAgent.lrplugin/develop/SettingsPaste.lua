local LrTasks = import "LrTasks"

local PluginLoader = require "PluginLoader"
local CatalogWrite = PluginLoader.load "catalog/CatalogWrite"
local DevelopReadBack = PluginLoader.load "develop/DevelopReadBack"
local PhotoRecord = PluginLoader.load "catalog/PhotoRecord"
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
    local after = DevelopReadBack.readAfterWrite(paste.context, paste.catalog, photo)
    local comparison = SettingsChanges.compare(target.reading, after)
    local changedNothing = SettingsChanges.unchanged(comparison)
    if (pasted == false or comparison.changeCount == 0) and comparison.unavailableCount > 0 then
        error(SettingsChanges.unverified(comparison), 0)
    end
    if pasted == false and changedNothing then
        ledger:undone(mark)
        return { reason = "Lightroom did not paste the " .. unit.name }
    end
    if unit.requiredKeys then after:require(unit.requiredKeys) end
    SettingsChanges.warn(paste.context, comparison, PhotoRecord.idOf(photo))
    unit.requirePasted(target, after, paste.sourceSettings)
    if pasted == false then
        error("Lightroom refused the paste but changed " .. SettingsChanges.listed(comparison.changes), 0)
    end
    return { reading = after, changedNothing = changedNothing, requiredKeys = unit.requiredKeys }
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
            .. PhotoRecord.idOf(paste.source)
            .. ": Paste Settings in Lightroom pastes that "
            .. paste.clipboard
            .. " until the next Copy"
    )
end

return SettingsPaste
