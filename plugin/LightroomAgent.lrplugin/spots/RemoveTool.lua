local LrDevelopController = import "LrDevelopController"
local LrTasks = import "LrTasks"

local PluginLoader = require "PluginLoader"
local DevelopReadBack = PluginLoader.load "develop/DevelopReadBack"
local DevelopSession = PluginLoader.load "develop/DevelopSession"
local GuardedSettingsWrite = PluginLoader.load "develop/GuardedSettingsWrite"
local MaskSelection = PluginLoader.load "masks/MaskSelection"
local Reply = PluginLoader.load "shared/Reply"

local RemoveTool = {}

RemoveTool.TOOL = "dust"

RemoveTool.SWITCH_SECONDS = 5

RemoveTool.AFTER_COMMAND_SECONDS = DevelopReadBack.REPLY_SECONDS
    + DevelopSession.VIEW_RESTORE.timeoutSeconds
    + RemoveTool.SWITCH_SECONDS

function RemoveTool.current() return MaskSelection.selectableTool(LrDevelopController.getSelectedTool()) end

function RemoveTool.open(panel)
    DevelopSession.requireCropToolClosed()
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
    if not restored then context:warn("Could not restore Remove tool state: " .. Reply.messageOf(restoreError)) end
    if not ok then error(result, 0) end
    return result
end

function RemoveTool.readSpots()
    local spots = LrDevelopController.getAllSpots()
    if type(spots) ~= "table" then error("Lightroom could not read the spots") end
    return GuardedSettingsWrite.deepClone(spots)
end

function RemoveTool.maskIdOf(spot)
    local masks = type(spot) == "table" and spot.Masks
    local first = type(masks) == "table" and masks[1]
    return type(first) == "table" and first.MaskID or nil
end

function RemoveTool.requireListedOnce(list, maskId)
    local indices = {}
    for index, entry in ipairs(list) do
        if RemoveTool.maskIdOf(entry) == maskId then indices[#indices + 1] = index end
    end
    if #indices ~= 1 then
        Reply.refuse(
            string.format("Lightroom's spot list holds MaskID %s at %d indices, not exactly one", maskId, #indices)
        )
    end
    return indices[1]
end

function RemoveTool.selectSpot(index, maskId, panel)
    local selected, message = LrDevelopController.setSelectedSpotIndex(index, panel)
    if selected ~= true or LrDevelopController.getSelectedSpotIndex() ~= index then
        Reply.refuse(
            string.format("Could not select the spot with MaskID %s at index %d (%s)", maskId, index, tostring(message))
        )
    end
end

function RemoveTool.requireSelected(catalog, photo, maskId, write)
    local selected =
        RemoveTool.maskIdOf(DevelopSession.readBack(catalog, photo, LrDevelopController.getSelectedSpotParams))
    if selected ~= maskId then
        Reply.refuse(
            string.format(
                "Develop's selected spot shows MaskID %s, not %s, so %s was not sent",
                tostring(selected),
                maskId,
                write
            )
        )
    end
end

local function selectedSpot()
    local index = LrDevelopController.getSelectedSpotIndex()
    if type(index) ~= "number" or index < 1 then return nil end
    return { index = index, maskId = RemoveTool.maskIdOf(LrDevelopController.getSelectedSpotParams()) }
end

local function spotText(spot) return string.format("spot %d (MaskID %s)", spot.index, tostring(spot.maskId)) end

local function indexOf(spots, maskId)
    for index, spot in ipairs(spots) do
        if RemoveTool.maskIdOf(spot) == maskId then return index end
    end
    return nil
end

local function restoreSelection(catalog, photo, previous)
    if previous then
        if previous.maskId == nil then
            error(spotText(previous) .. ", selected before the call, has no MaskID to select it again by", 0)
        end
        local index = indexOf(DevelopSession.readBack(catalog, photo, RemoveTool.readSpots), previous.maskId)
        if index == nil then error(spotText(previous) .. ", selected before the call, no longer exists", 0) end
        LrDevelopController.setSelectedSpotIndex(index)
    end
    local now = DevelopSession.readBack(catalog, photo, selectedSpot)
    if previous == nil and now == nil then return end
    if previous and now and now.maskId == previous.maskId then return end
    if previous then
        error(
            string.format(
                "%s was not selected again; Lightroom shows %s selected",
                spotText(previous),
                now and spotText(now) or "no spot"
            ),
            0
        )
    end
    error(
        string.format(
            "no spot was selected before the call, but Lightroom keeps %s selected, and Lightroom offers no"
                .. " call that clears a spot selection",
            spotText(now)
        ),
        0
    )
end

function RemoveTool.withSpots(context, catalog, photo, body)
    local previousTool = RemoveTool.current()
    local previousSpot
    if previousTool == RemoveTool.TOOL then previousSpot = selectedSpot() end
    return RemoveTool.restoring(context, function()
        if previousTool ~= RemoveTool.TOOL then RemoveTool.open() end
        return body(DevelopSession.readBack(catalog, photo, RemoveTool.readSpots))
    end, function()
        if previousTool == RemoveTool.TOOL then
            restoreSelection(catalog, photo, previousSpot)
        else
            RemoveTool.restore(previousTool)
        end
    end)
end

return RemoveTool
