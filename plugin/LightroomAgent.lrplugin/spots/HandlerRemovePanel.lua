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
local REFLECTION_PANEL = "reflectionRemoval"
local REFLECTION_FILTER_ID = 3
local REFLECTION_WAIT_SECONDS = Contract.REFLECTION_REMOVAL_WAIT_SECONDS
local AFTER_COMMAND_SECONDS = RemoveTool.AFTER_COMMAND_SECONDS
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
local REFLECTION_FUNCTIONS = {
    "goToRemove",
    "getReflectionRemovalPanelState",
    "toggleReflectionRemoval",
    "changeReflectionRemovalAmount",
    "changeReflectionRemovalQuality",
}

local function savedSettings(catalog, photo)
    local settings
    catalog:withReadAccessDo(function() settings = DevelopReadBack.saved(photo) end)
    return settings
end

local function savedFilter(settings, filterId)
    for _, filter in ipairs(DevelopReadBack.filtersOf(settings)) do
        if type(filter) == "table" and filter.FilterID == filterId then return filter end
    end
    return nil
end

local function readPeopleFilter(catalog, photo)
    local settings = savedSettings(catalog, photo)
    return {
        saved = savedFilter(settings, PEOPLE_FILTER_ID) ~= nil,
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
        DevelopSession.requireRoomFor(context, "the removal", PEOPLE_SECONDS.removal, AFTER_COMMAND_SECONDS)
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
    DevelopSession.requireRoomFor(context, "the removal", PEOPLE_SECONDS.removal, AFTER_COMMAND_SECONDS)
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
    DevelopSession.requireRoomFor(context, "the undo", PEOPLE_SECONDS.undo, AFTER_COMMAND_SECONDS)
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
    local holdsFilter = savedFilter(savedSettings(catalog, photo), PEOPLE_FILTER_ID) ~= nil
    if undo and not holdsFilter then Reply.refuse("Photo " .. photoId .. " holds no people filter to undo") end
    if not undo and holdsFilter then refuseHeldFilter(photoId) end
    return inRemovePanel(context, catalog, photo, PEOPLE_PANEL, function()
        if undo then return undoRemoval(context, catalog, photo, photoId) end
        return removePeople(context, catalog, photo, photoId)
    end)
end

local function readReflection(catalog, photo)
    local panel = DevelopSession.readBack(catalog, photo, LrDevelopController.getReflectionRemovalPanelState)
    return {
        panel = type(panel) == "table" and panel or nil,
        filter = savedFilter(savedSettings(catalog, photo), REFLECTION_FILTER_ID),
    }
end

local function savedAmount(filter)
    local image = type(filter.Images) == "table" and filter.Images[1]
    local ratios = type(image) == "table" and image.BlendParams
    local ratio = type(ratios) == "table" and ratios[1]
    local numerator, denominator = tostring(ratio):match("^(%-?%d+)/(%d+)$")
    return numerator and math.floor(100 * tonumber(numerator) / tonumber(denominator) + 0.5)
end

local function savedFilterText(filter)
    if filter == nil then return "do not hold the reflection filter" end
    local amount = savedAmount(filter)
    if amount == nil then return "hold the reflection filter with no readable amount" end
    return "hold the reflection filter at amount " .. amount
end

local function admittedReflection(context, catalog, photo)
    return DevelopSession.admitPanel(context, photo, {
        name = "Reflection Removal",
        afterSeconds = AFTER_COMMAND_SECONDS,
        sample = function() return readReflection(catalog, photo) end,
        agrees = function(read) return (read.panel.checkboxState == true) == (read.filter ~= nil) end,
        enabled = function(read) return read.panel.enabled == true and read.panel.isSupported == true end,
    })
end

local function shows(read, wanted)
    if (read.filter ~= nil) ~= wanted.filter or read.panel == nil then return false end
    for key, value in pairs(wanted.panel) do
        if read.panel[key] ~= value then return false end
    end
    return not wanted.filter or savedAmount(read.filter) == wanted.panel.amount
end

local function reflectionText(read)
    local panel = read.panel or {}
    return string.format(
        "the panel reads checkbox %s, amount %s, quality %s, enabled %s and isSupported %s, and the saved settings %s",
        tostring(panel.checkboxState),
        tostring(panel.amount),
        tostring(panel.quality),
        tostring(panel.enabled),
        tostring(panel.isSupported),
        savedFilterText(read.filter)
    )
end

local function wantedOf(args, panel)
    if not args.on then return { filter = false, panel = { checkboxState = false } } end
    return {
        filter = true,
        panel = {
            checkboxState = true,
            amount = args.amount or panel.amount,
            quality = args.quality or panel.quality,
        },
    }
end

local function reflectionSteps(wanted, read)
    if not wanted.filter then return { { command = { "toggleReflectionRemoval" }, wanted = wanted } } end
    local panel = read.panel
    local amount, quality = wanted.panel.amount, wanted.panel.quality
    if not panel.checkboxState then
        return { { command = { "toggleReflectionRemoval", amount, quality }, wanted = wanted, turnsOn = true } }
    end
    local steps = {}
    if amount ~= panel.amount or amount ~= savedAmount(read.filter) then
        steps[#steps + 1] = {
            command = { "changeReflectionRemovalAmount", amount },
            wanted = { filter = true, panel = { checkboxState = true, amount = amount } },
        }
    end
    if quality ~= panel.quality then steps[#steps + 1] = { command = { "changeReflectionRemovalQuality", quality } } end
    steps[#steps].wanted = wanted
    return steps
end

local function requireReflectionSendable(photoId, read)
    local panel = read.panel
    if panel.enabled ~= true or panel.isSupported ~= true then
        Reply.refuse(
            string.format("Reflection Removal is not available for photo %s: %s", photoId, reflectionText(read))
        )
    end
end

local function unconfirmedReason(step, read)
    local reason = string.format(
        "Lightroom did not show %s within %d s: %s; it may still land, so check the photo before calling again",
        step.command[1],
        REFLECTION_WAIT_SECONDS,
        reflectionText(read)
    )
    if step.turnsOn and not read.filter then
        return reason .. "; Lightroom may lack its Reflection Removal model, which Remove's panel offers to download"
    end
    return reason
end

local function reflectionState(panel)
    return { on = panel.checkboxState == true, amount = panel.amount, quality = panel.quality }
end

local function setReflection(args, context, catalog, photo, photoId)
    local before = admittedReflection(context, catalog, photo)
    local wanted = wantedOf(args, before.panel)
    if shows(before, wanted) then
        local state = reflectionState(before.panel)
        return { photo_id = photoId, before = state, after = state }
    end
    requireReflectionSendable(photoId, before)
    local read = before
    for _, step in ipairs(reflectionSteps(wanted, before)) do
        DevelopSession.requireRoomFor(context, step.command[1], REFLECTION_WAIT_SECONDS, AFTER_COMMAND_SECONDS)
        CatalogWrite.develop(context, catalog, photo, unpack(step.command))
        local shown
        shown, read = waitForRead(
            function() return readReflection(catalog, photo) end,
            function(now) return shows(now, step.wanted) end,
            REFLECTION_WAIT_SECONDS
        )
        if not shown then error(unconfirmedReason(step, read), 0) end
    end
    return { photo_id = photoId, before = reflectionState(before.panel), after = reflectionState(read.panel) }
end

function HandlerRemovePanel.setReflectionRemoval(args, context)
    local catalog = LrApplication.activeCatalog()
    local photo = PhotoLookup.requireOne(catalog, args.photo_ids[1])
    local photoId = tostring(photo.localIdentifier)
    DevelopSession.requireFunctions(
        "set_reflection_removal",
        "LrDevelopController",
        LrDevelopController,
        REFLECTION_FUNCTIONS
    )
    return inRemovePanel(
        context,
        catalog,
        photo,
        REFLECTION_PANEL,
        function() return setReflection(args, context, catalog, photo, photoId) end
    )
end

return HandlerRemovePanel
