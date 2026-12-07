local LrDevelopController = import "LrDevelopController"
local LrTasks = import "LrTasks"

local PluginLoader = require "PluginLoader"
local DevelopSession = PluginLoader.load "develop/DevelopSession"
local GuardedSettingsWrite = PluginLoader.load "develop/GuardedSettingsWrite"
local MaskSelection = PluginLoader.load "masks/MaskSelection"
local Reply = PluginLoader.load "shared/Reply"

local RemoveTool = {}

RemoveTool.TOOL = "dust"

RemoveTool.SWITCH_SECONDS = 5

function RemoveTool.current() return MaskSelection.selectableTool(LrDevelopController.getSelectedTool()) end

function RemoveTool.open(panel)
    if panel then
        LrDevelopController.goToRemove(nil, panel)
    else
        LrDevelopController.goToRemove()
    end
    if
        not DevelopSession.waitFor(
            function() return LrDevelopController.getSelectedTool() == RemoveTool.TOOL end,
            RemoveTool.SWITCH_SECONDS
        )
    then
        Reply.refuse("Lightroom did not open Remove")
    end
end

function RemoveTool.restore(previousTool)
    if previousTool == RemoveTool.TOOL then return end
    LrDevelopController.selectTool(previousTool)
    if
        not DevelopSession.waitFor(
            function() return RemoveTool.current() == previousTool end,
            RemoveTool.SWITCH_SECONDS
        )
    then
        error("Lightroom did not restore tool " .. tostring(previousTool))
    end
end

function RemoveTool.restoring(context, body, restore)
    local ok, result = LrTasks.pcall(body)
    local restored, restoreError = LrTasks.pcall(restore)
    local restoreProblem = not restored and ("Could not restore Remove tool state: " .. Reply.messageOf(restoreError))
    if not ok then
        if not restoreProblem then error(result, 0) end
        error(Reply.messageOf(result) .. "; " .. restoreProblem, 0)
    end
    if restoreProblem then context:warn(restoreProblem) end
    return result
end

function RemoveTool.readSpots()
    local spots = LrDevelopController.getAllSpots()
    if type(spots) ~= "table" then error("Lightroom could not read the spots") end
    return GuardedSettingsWrite.deepClone(spots)
end

function RemoveTool.selectSpot(index, count)
    local selected, message = LrDevelopController.setSelectedSpotIndex(index)
    if selected ~= true or LrDevelopController.getSelectedSpotIndex() ~= index then
        Reply.refuse(
            string.format("Could not select spot %d; valid range: 1..%d (%s)", index, count, tostring(message))
        )
    end
end

function RemoveTool.withSpots(context, catalog, photo, body)
    local previousTool = RemoveTool.current()
    local previousIndex
    if previousTool == RemoveTool.TOOL then previousIndex = LrDevelopController.getSelectedSpotIndex() end
    return RemoveTool.restoring(context, function()
        if previousTool ~= RemoveTool.TOOL then RemoveTool.open() end
        return body(DevelopSession.readBack(catalog, photo, RemoveTool.readSpots))
    end, function()
        if previousIndex then
            local count = #RemoveTool.readSpots()
            if previousIndex <= count then LrDevelopController.setSelectedSpotIndex(previousIndex) end
        else
            RemoveTool.restore(previousTool)
        end
    end)
end

return RemoveTool
