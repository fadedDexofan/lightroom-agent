local LrDevelopController = import "LrDevelopController"
local LrTasks = import "LrTasks"

local PluginLoader = require "PluginLoader"
local DevelopSession = PluginLoader.load "develop/DevelopSession"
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

return RemoveTool
