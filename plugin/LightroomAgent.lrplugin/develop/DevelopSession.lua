local LrApplicationView = import "LrApplicationView"
local LrDate = import "LrDate"
local LrDevelopController = import "LrDevelopController"
local LrSelection = import "LrSelection"
local LrTasks = import "LrTasks"

local PluginLoader = require "PluginLoader"
local Contract = PluginLoader.load "Contract"
local JsonValue = PluginLoader.load "shared/JsonValue"
local Log = PluginLoader.load "shared/Log"
local PhotoLookup = PluginLoader.load "catalog/PhotoLookup"
local PhotoSources = PluginLoader.load "catalog/PhotoSources"
local Reply = PluginLoader.load "shared/Reply"

local DevelopSession = {}

local PHOTO_SWITCHED = "photo_switched"
local READ_BACK = "the result was read back"

local SELECT_TIMEOUT_SECONDS = 10
local PANEL_READY_SECONDS = 12
local PANEL_STEADY_SECONDS = Contract.PANEL_STEADY_SECONDS
local FIRST_TRY_SECONDS = 2
local RESELECT_SECONDS = 1
local POLL_SECONDS = 0.1
local PHOTO_SETTLE_SECONDS = 0.5

DevelopSession.PHOTO_OPEN_SECONDS = 3 * SELECT_TIMEOUT_SECONDS + FIRST_TRY_SECONDS + PHOTO_SETTLE_SECONDS

DevelopSession.VIEW_RESTORE = {
    timeoutSeconds = SELECT_TIMEOUT_SECONDS,
    reselectSeconds = RESELECT_SECONDS,
}

local runningTool = nil

local function pastDeadline(deadline) return LrDate.currentTime() > deadline end

function DevelopSession.waitFor(predicate, timeoutSeconds, intervalSeconds)
    local deadline = LrDate.currentTime() + timeoutSeconds
    while true do
        local met = predicate(deadline)
        if pastDeadline(deadline) then return false end
        if met then return true end
        LrTasks.sleep(intervalSeconds or POLL_SECONDS)
        if pastDeadline(deadline) then return false end
    end
end

function DevelopSession.heldFor(same)
    local reference, since
    return function(value)
        local now = LrDate.currentTime()
        if since == nil or not same(reference, value) then
            reference, since = value, now
        end
        return now - since
    end
end

function DevelopSession.retryUntil(done, action, timeoutSeconds, intervalSeconds)
    intervalSeconds = intervalSeconds or RESELECT_SECONDS
    local actedAt
    return DevelopSession.waitFor(function(deadline)
        if done() then return true end
        if pastDeadline(deadline) then return false end
        if actedAt == nil or LrDate.currentTime() - actedAt >= intervalSeconds then
            action()
            actedAt = LrDate.currentTime()
        end
        return false
    end, timeoutSeconds or SELECT_TIMEOUT_SECONDS)
end

local retryUntil = DevelopSession.retryUntil

local function isActive(catalog, photo) return catalog:getTargetPhoto() == photo end

function DevelopSession.requireActive(catalog, photo, step)
    if not isActive(catalog, photo) then Reply.refuse("another photo became active before " .. step, PHOTO_SWITCHED) end
end

function DevelopSession.readBackWith(requirePhoto, catalog, photo, read, ...)
    requirePhoto(catalog, photo, READ_BACK)
    local ok, value = LrTasks.pcall(read, ...)
    requirePhoto(catalog, photo, READ_BACK)
    if not ok then error(value, 0) end
    return value
end

function DevelopSession.readBack(catalog, photo, read, ...)
    return DevelopSession.readBackWith(DevelopSession.requireActive, catalog, photo, read, ...)
end

function DevelopSession.isSwitch(err) return Reply.causeOf(err) == PHOTO_SWITCHED end

function DevelopSession.rethrowSwitch(err)
    if DevelopSession.isSwitch(err) then error(err, 0) end
end

local function observe(catalog)
    local active = catalog:getTargetPhoto()
    return { active = active, selected = active and catalog:getTargetPhotos() or {} }
end

local function shows(observation, photo, selection)
    if observation.active ~= photo then return false end
    local expected = {}
    for _, selected in ipairs(selection or { photo }) do
        expected[selected] = true
    end
    for _, selected in ipairs(observation.selected) do
        if not expected[selected] then return false end
        expected[selected] = nil
    end
    return next(expected) == nil
end

local DESCRIBED_IDS = 10

local function describeSelection(active, photos)
    if active == nil then return "no photo active" end
    local ids = {}
    for index = 1, math.min(#photos, DESCRIBED_IDS) do
        ids[#ids + 1] = tostring(photos[index].localIdentifier)
    end
    local listed = #ids > 0 and table.concat(ids, ", ") or "none"
    if #photos > DESCRIBED_IDS then listed = string.format("%s and %d more", listed, #photos - DESCRIBED_IDS) end
    return string.format("photo %s active with %s selected", tostring(active.localIdentifier), listed)
end

function DevelopSession.selectionMatches(catalog, photo, selection) return shows(observe(catalog), photo, selection) end

function DevelopSession.requireSelectedAlone(catalog, photo, step)
    if not DevelopSession.selectionMatches(catalog, photo) then
        Reply.refuse(
            "photo " .. tostring(photo.localIdentifier) .. " was no longer the only one selected before " .. step,
            PHOTO_SWITCHED
        )
    end
end

function DevelopSession.selectExactly(catalog, photo, selection, timeoutSeconds, intervalSeconds)
    local last
    local matched = retryUntil(function()
        last = observe(catalog)
        return shows(last, photo, selection)
    end, function() catalog:setSelectedPhotos(photo, selection) end, timeoutSeconds, intervalSeconds)
    return matched, last
end

local function selectNoneAndWait(catalog, timeoutSeconds, intervalSeconds)
    local clearedAt, quiet
    return retryUntil(function()
        quiet = quiet and catalog:getTargetPhoto() == nil
        return quiet and LrDate.currentTime() - clearedAt >= intervalSeconds
    end, function()
        LrSelection.selectNone()
        clearedAt, quiet = LrDate.currentTime(), true
    end, timeoutSeconds, intervalSeconds)
end

function DevelopSession.showSources(catalog, state, sources)
    state.switchedSource = true
    return PhotoSources.show(catalog, sources)
end

local function switchTo(catalog, state, step, sources, photos)
    local ids = {}
    for _, photo in ipairs(photos) do
        ids[#ids + 1] = tostring(photo.localIdentifier)
    end
    Log.info(string.format("Showing photos %s through %s", table.concat(ids, ", "), step))
    return DevelopSession.showSources(catalog, state, sources)
end

local function withSourceFallback(catalog, photos, state, toAllPhotos)
    local function select(timeoutSeconds)
        return DevelopSession.selectExactly(catalog, photos[1], photos, timeoutSeconds)
    end
    if state.allPhotos then return select(SELECT_TIMEOUT_SECONDS) end
    if select(FIRST_TRY_SECONDS) then return true end
    if not state.folder then
        local folders = PhotoSources.foldersOf(catalog, photos)
        if folders and #folders == 1 then
            state.folder = true
            if switchTo(catalog, state, "their folder", folders, photos) and select(SELECT_TIMEOUT_SECONDS) then
                return true
            end
        end
    end
    if not toAllPhotos then return false end
    if not switchTo(catalog, state, "All Photographs", { catalog.kAllPhotos }, photos) then return false end
    state.allPhotos = true
    return select(SELECT_TIMEOUT_SECONDS)
end

local function selectAlone(catalog, photo, state) return withSourceFallback(catalog, { photo }, state, true) end

function DevelopSession.selectTogether(catalog, photos, state) return withSourceFallback(catalog, photos, state, false) end

function DevelopSession.requireAlone(catalog, photo, state)
    if not selectAlone(catalog, photo, state) then
        Reply.refuse("Could not select photo " .. tostring(photo.localIdentifier) .. " alone")
    end
end

function DevelopSession.captureView(catalog)
    local active = catalog:getTargetPhoto()
    return {
        module = LrApplicationView.getCurrentModuleName(),
        sources = catalog:getActiveSources(),
        active = active,
        selection = active and catalog:getTargetPhotos() or {},
    }
end

local function activeAmong(photos, previous)
    for _, photo in ipairs(photos) do
        if photo == previous then return photo end
    end
    return photos[1]
end

local function attemptRestore(part, fn, ...)
    local ok, result = LrTasks.pcall(fn, ...)
    if not ok then Log.warn("Restoring the " .. part .. " raised: " .. Reply.messageOf(result)) end
    return ok and result
end

local function restoreSelection(catalog, view, restore)
    local ok, problem = LrTasks.pcall(function()
        local photos = PhotoLookup.inCatalog(catalog, view.selection)
        if #photos == 0 then
            if selectNoneAndWait(catalog, restore.timeoutSeconds, restore.reselectSeconds) then return nil end
            return "the selection was not cleared"
        end
        local active = activeAmong(photos, view.active)
        local matched, last =
            DevelopSession.selectExactly(catalog, active, photos, restore.timeoutSeconds, restore.reselectSeconds)
        if matched then return nil end
        return string.format(
            "the previous selection was not restored: it asked for %s, and the last read showed %s;"
                .. " the requested selection was not confirmed within %s s",
            describeSelection(active, photos),
            describeSelection(last.active, last.selected),
            tostring(restore.timeoutSeconds)
        )
    end)
    if ok then return problem end
    local message = Reply.messageOf(problem)
    Log.warn("Restoring the selection raised: " .. message)
    return "restoring the previous selection raised: " .. message
end

function DevelopSession.restoreView(catalog, view, state, restore)
    local problems = {}
    if view.module ~= LrApplicationView.getCurrentModuleName() then
        attemptRestore("module", LrApplicationView.switchToModule, view.module)
        if view.module ~= LrApplicationView.getCurrentModuleName() then
            problems[#problems + 1] = "the " .. tostring(view.module) .. " module was not reopened"
        end
    end
    local reopens = state.switchedSource and view.sources
    local reopened = reopens and PhotoSources.show(catalog, view.sources)
    problems[#problems + 1] = restoreSelection(catalog, view, restore)
    if reopens and not (reopened and PhotoSources.showing(catalog, view.sources)) then
        problems[#problems + 1] = "the previous source was not reopened"
    end
    return problems
end

function DevelopSession.viewProblem(catalog, view)
    if view.module ~= LrApplicationView.getCurrentModuleName() then
        return "the " .. tostring(view.module) .. " module is not showing"
    end
    if view.sources and not PhotoSources.showing(catalog, view.sources) then
        return "the previous source is not showing"
    end
    local photos = PhotoLookup.inCatalog(catalog, view.selection)
    if #photos > 0 then
        local active = activeAmong(photos, view.active)
        local observation = observe(catalog)
        if not shows(observation, active, photos) then
            return string.format(
                "the previous selection is not showing: it had %s, and Lightroom shows %s",
                describeSelection(active, photos),
                describeSelection(observation.active, observation.selected)
            )
        end
    elseif catalog:getTargetPhoto() ~= nil then
        return "the selection is not cleared"
    end
end

function DevelopSession.warnUnrestored(context, problems)
    if #problems == 0 then return end
    local warning = context.title .. " could not restore the view: " .. table.concat(problems, "; ")
    Log.warn(warning)
    context:warn(warning)
end

local function developModuleShowing() return LrApplicationView.getCurrentModuleName() == "develop" end

function DevelopSession.requireDevelopPhoto(catalog, photo, step)
    if not developModuleShowing() then Reply.refuse("Lightroom left Develop before " .. step, PHOTO_SWITCHED) end
    DevelopSession.requireSelectedAlone(catalog, photo, step)
end

DevelopSession.CROP_TOOL = "crop"

function DevelopSession.openTool()
    if not developModuleShowing() then return false end
    local read, tool = LrTasks.pcall(LrDevelopController.getSelectedTool)
    return true, read and type(tool) == "string" and tool or nil
end

function DevelopSession.refuseWhileCropping()
    local inDevelop, tool = DevelopSession.openTool()
    if not inDevelop then return end
    if tool == nil then
        Reply.refuse(
            "Lightroom did not report which Develop tool is open, so the crop tool may be open:"
                .. " finish or cancel any crop in Lightroom, then call again"
        )
    end
    if tool == DevelopSession.CROP_TOOL then
        Reply.refuse("the crop tool is open in Develop: finish or cancel the crop in Lightroom, then call again")
    end
end

local function openDevelop()
    if not developModuleShowing() then LrApplicationView.switchToModule("develop") end
    if not DevelopSession.waitFor(developModuleShowing, SELECT_TIMEOUT_SECONDS) then
        Reply.refuse("Develop module did not open")
    end
end

function DevelopSession.commitPendingEdits()
    if developModuleShowing() then LrTasks.pcall(LrDevelopController.stopTracking, true) end
end

function DevelopSession.releaseTracking() return LrDevelopController.stopTracking(false) end

local function runBody(context, catalog, restore, body)
    local state = {}
    local mark = context.ledger:mark()
    local ok, result = LrTasks.pcall(function()
        if restore then state.view = DevelopSession.captureView(catalog) end
        return body(state)
    end)
    if context.ledger:controllerWroteSince(mark) then DevelopSession.commitPendingEdits() end
    if state.view then
        local restoringAt = LrDate.currentTime()
        local restored, problems = LrTasks.pcall(DevelopSession.restoreView, catalog, state.view, state, restore)
        context:phaseSince("view_restore", restoringAt)
        DevelopSession.warnUnrestored(context, restored and problems or { tostring(problems) })
    end
    if not ok then error(result, 0) end
    return result
end

function DevelopSession.run(context, catalog, restore, body)
    if runningTool then
        Reply.refuse(
            runningTool
                .. " is already running. Please wait for it to finish, then call again. "
                .. "If it has stalled, check Lightroom for a dialog or a pending task. "
                .. "Only if the operation never returns, restart Lightroom to release the Develop session."
        )
    end
    runningTool = context.title
    local ok, result = LrTasks.pcall(runBody, context, catalog, restore, body)
    runningTool = nil
    if not ok then error(result, 0) end
    return result
end

local function openPhoto(catalog, photo, state)
    openDevelop()
    if not selectAlone(catalog, photo, state) then
        Reply.refuse("Could not open photo " .. tostring(photo.localIdentifier) .. " in Develop")
    end
    LrTasks.sleep(PHOTO_SETTLE_SECONDS)
    if not isActive(catalog, photo) then
        Reply.refuse("Another photo became active in Develop while opening photo " .. tostring(photo.localIdentifier))
    end
end

function DevelopSession.openPhoto(context, catalog, photo, state)
    context:timed("photo_open", "photo " .. tostring(photo.localIdentifier), openPhoto, catalog, photo, state)
end

function DevelopSession.withPhoto(context, catalog, photo, fn)
    return DevelopSession.run(context, catalog, DevelopSession.VIEW_RESTORE, function(state)
        DevelopSession.openPhoto(context, catalog, photo, state)
        return fn()
    end)
end

function DevelopSession.requireRoomFor(context, command, waitSeconds, afterSeconds)
    if context:isCanceled() then Reply.refuse("the call was cancelled before " .. command .. " was sent") end
    if context:timeLeft() < waitSeconds + afterSeconds then
        Reply.refuse(
            string.format(
                "too little time is left to send %s and wait %d s for Lightroom to show it",
                command,
                waitSeconds
            )
        )
    end
end

function DevelopSession.admitPanel(context, photo, panel)
    local room = context:timeLeft() - panel.afterSeconds
    if room < PANEL_STEADY_SECONDS then
        Reply.refuse(
            string.format(
                "too little time is left to wait for Lightroom's %s panel to settle on photo %s",
                panel.name,
                tostring(photo.localIdentifier)
            )
        )
    end
    local limit = math.min(PANEL_READY_SECONDS, room)
    local sample, agrees, enabled = panel.sample, panel.agrees, panel.enabled
    local latest, admitted
    local held = DevelopSession.heldFor(JsonValue.equal)
    local admittedEnabled = DevelopSession.waitFor(function(deadline)
        local read = sample()
        if LrDate.currentTime() > deadline then return false end
        latest = read
        local steady = held(read.panel) >= PANEL_STEADY_SECONDS and read.panel ~= nil and agrees(read)
        admitted = steady and read or nil
        return steady and enabled(read)
    end, limit)
    if admittedEnabled then return admitted end
    if admitted == nil and latest ~= nil and latest.panel == nil then
        Reply.refuse("Develop panel state unavailable")
    end
    if admitted == nil or enabled(admitted) then
        Reply.refuse(
            string.format(
                "Lightroom's %s panel did not settle on photo %s within %.0f s",
                panel.name,
                tostring(photo.localIdentifier),
                limit
            )
        )
    end
    return admitted
end

function DevelopSession.requireFunctions(toolName, ownerName, owner, names)
    for _, name in ipairs(names) do
        if type(owner[name]) ~= "function" then
            Reply.refuse(
                string.format("%s needs %s.%s, a function this Lightroom does not offer", toolName, ownerName, name)
            )
        end
    end
end

return DevelopSession
