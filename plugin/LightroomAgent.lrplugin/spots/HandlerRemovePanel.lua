local LrApplication = import "LrApplication"
local LrDate = import "LrDate"
local LrDevelopController = import "LrDevelopController"

local PluginLoader = require "PluginLoader"
local CatalogWrite = PluginLoader.load "catalog/CatalogWrite"
local Contract = PluginLoader.load "Contract"
local DevelopReadBack = PluginLoader.load "develop/DevelopReadBack"
local DevelopSession = PluginLoader.load "develop/DevelopSession"
local PhotoLookup = PluginLoader.load "catalog/PhotoLookup"
local RemoveTool = PluginLoader.load "spots/RemoveTool"
local Reply = PluginLoader.load "shared/Reply"

local HandlerRemovePanel = {}

local PEOPLE_SECONDS = Contract.DISTRACTING_PEOPLE_SECONDS
local PEOPLE_PANEL = "distractingPeopleRemoval"
local PEOPLE_FILTER = "remove_people"
local PEOPLE_FILTER_ID = 4
local AFTER_COMMAND_SECONDS = DevelopReadBack.REPLY_SECONDS
    + DevelopSession.VIEW_RESTORE.timeoutSeconds
    + RemoveTool.SWITCH_SECONDS
local PEOPLE_FUNCTIONS = {
    removal = {
        "goToRemove",
        "detectDistractingPeople",
        "countAllSpots",
        "applyRemovalOnDetectedDistractingPeople",
        "hasFilterWithName",
    },
    undo = { "goToRemove", "resetFilterWithName", "hasFilterWithName" },
}

local function savedSettings(catalog, photo)
    local settings
    catalog:withReadAccessDo(function() settings = DevelopReadBack.saved(photo) end)
    return settings
end

local function savesFilter(settings, filterId)
    for _, filter in ipairs(DevelopReadBack.filtersOf(settings)) do
        if type(filter) == "table" and filter.FilterID == filterId then return true end
    end
    return false
end

local function readPeopleFilter(catalog, photo)
    local settings = savedSettings(catalog, photo)
    return {
        saved = savesFilter(settings, PEOPLE_FILTER_ID),
        shown = DevelopSession.readBack(catalog, photo, LrDevelopController.hasFilterWithName, PEOPLE_FILTER),
        enabled = settings.EnableDistractionRemoval,
    }
end

local function readText(read)
    return string.format(
        "the saved settings %s the people filter, Develop's hasFilterWithName answered %s and EnableDistractionRemoval reads %s",
        read.saved and "hold" or "do not hold",
        tostring(read.shown),
        tostring(read.enabled)
    )
end

local function refuseHeldFilter(photoId)
    Reply.refuse("Photo " .. photoId .. " already holds a people filter: undo it with undo: true first")
end

local function requireRoomFor(context, command, waitSeconds)
    if context:isCanceled() then Reply.refuse("the call was cancelled before " .. command .. " was sent") end
    if context:timeLeft() < waitSeconds + AFTER_COMMAND_SECONDS then
        Reply.refuse(
            string.format(
                "too little time is left to send %s and wait %d s for Lightroom to show it",
                command,
                waitSeconds
            )
        )
    end
end

local function waitForRead(read, holds, seconds)
    local last
    local reached = DevelopSession.waitFor(function()
        last = read()
        return holds(last)
    end, seconds)
    return reached, last
end

local function waitForPeopleFilter(catalog, photo, present, seconds)
    return waitForRead(
        function() return readPeopleFilter(catalog, photo) end,
        function(read) return read.saved == present and read.shown == present end,
        seconds
    )
end

local function settledDetections(context, catalog, photo)
    local count, since
    local settled = DevelopSession.waitFor(function()
        requireRoomFor(context, "the removal", PEOPLE_SECONDS.removal)
        local read = DevelopSession.readBack(catalog, photo, LrDevelopController.countAllSpots, PEOPLE_PANEL)
        if read ~= count then
            count, since = read, LrDate.currentTime()
        end
        return type(count) == "number" and count > 0 and LrDate.currentTime() - since >= PEOPLE_SECONDS.steady
    end, PEOPLE_SECONDS.detection)
    return settled, count
end

local function unsettledReason(count)
    if type(count) == "number" and count > 0 then
        return string.format(
            "Lightroom's detection count (last %d) did not hold for %d s within %d s; nothing was written",
            count,
            PEOPLE_SECONDS.steady,
            PEOPLE_SECONDS.detection
        )
    end
    return string.format("no people detected within %d s; nothing was written", PEOPLE_SECONDS.detection)
end

local function removePeople(context, catalog, photo, photoId)
    DevelopSession.requireActive(catalog, photo, "detection")
    LrDevelopController.detectDistractingPeople()
    local settled, count = settledDetections(context, catalog, photo)
    if not settled then
        return Reply.parts({ unknown = { { photo_id = photoId, reason = unsettledReason(count) } } })
    end
    local held = readPeopleFilter(catalog, photo)
    if held.saved or held.shown then refuseHeldFilter(photoId) end
    requireRoomFor(context, "the removal", PEOPLE_SECONDS.removal)
    CatalogWrite.develop(context, catalog, photo, "applyRemovalOnDetectedDistractingPeople")
    local applied, read = waitForPeopleFilter(catalog, photo, true, PEOPLE_SECONDS.removal)
    if not applied then
        error(
            string.format(
                "Lightroom did not show the people filter %d s after the removal was sent: %s",
                PEOPLE_SECONDS.removal,
                readText(read)
            ),
            0
        )
    end
    return { photo_id = photoId, detections = count, people_filter = "applied" }
end

local function undoRemoval(context, catalog, photo, photoId)
    requireRoomFor(context, "the undo", PEOPLE_SECONDS.undo)
    CatalogWrite.develop(context, catalog, photo, "resetFilterWithName", PEOPLE_FILTER)
    local removed, read = waitForPeopleFilter(catalog, photo, false, PEOPLE_SECONDS.undo)
    if not removed then
        error(
            string.format(
                "Lightroom still showed the people filter %d s after the undo was sent: %s",
                PEOPLE_SECONDS.undo,
                readText(read)
            ),
            0
        )
    end
    return { photo_id = photoId, people_filter = "removed" }
end

local function inRemovePanel(context, catalog, photo, panel, body)
    return DevelopSession.withPhoto(context, catalog, photo, function()
        local previousTool = RemoveTool.current()
        return RemoveTool.restoring(context, function()
            RemoveTool.open(panel)
            return body()
        end, function() RemoveTool.restore(previousTool) end)
    end)
end

function HandlerRemovePanel.removeDistractingPeople(args, context)
    local catalog = LrApplication.activeCatalog()
    local photo = PhotoLookup.requireOne(catalog, args.photo_ids[1])
    local photoId = tostring(photo.localIdentifier)
    local undo = args.undo == true
    DevelopSession.requireFunctions(
        "remove_distracting_people",
        "LrDevelopController",
        LrDevelopController,
        undo and PEOPLE_FUNCTIONS.undo or PEOPLE_FUNCTIONS.removal
    )
    local holdsFilter = savesFilter(savedSettings(catalog, photo), PEOPLE_FILTER_ID)
    if undo and not holdsFilter then Reply.refuse("Photo " .. photoId .. " holds no people filter to undo") end
    if not undo and holdsFilter then refuseHeldFilter(photoId) end
    return inRemovePanel(context, catalog, photo, PEOPLE_PANEL, function()
        if undo then return undoRemoval(context, catalog, photo, photoId) end
        return removePeople(context, catalog, photo, photoId)
    end)
end

return HandlerRemovePanel
