local LrApplicationView = import "LrApplicationView"
local LrDate = import "LrDate"
local LrDevelopController = import "LrDevelopController"
local LrSelection = import "LrSelection"
local LrTasks = import "LrTasks"

local PluginLoader = require "PluginLoader"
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
local PANEL_STEADY_SECONDS = 4
local FIRST_TRY_SECONDS = 2
local RESELECT_SECONDS = 1
local POLL_SECONDS = 0.1
local PHOTO_SETTLE_SECONDS = 0.5

DevelopSession.VIEW_RESTORE = {
    timeoutSeconds = SELECT_TIMEOUT_SECONDS,
    reselectSeconds = RESELECT_SECONDS,
}

local runningTool = nil

local function pastDeadline(deadline) return LrDate.currentTime() > deadline end

function DevelopSession.waitFor(predicate, timeoutSeconds)
    local deadline = LrDate.currentTime() + timeoutSeconds
    while true do
        local met = predicate(deadline)
        if pastDeadline(deadline) then return false end
        if met then return true end
        LrTasks.sleep(POLL_SECONDS)
        if pastDeadline(deadline) then return false end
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

function DevelopSession.readBack(catalog, photo, read, ...)
    DevelopSession.requireActive(catalog, photo, READ_BACK)
    local ok, value = LrTasks.pcall(read, ...)
    DevelopSession.requireActive(catalog, photo, READ_BACK)
    if not ok then error(value, 0) end
    return value
end

function DevelopSession.isSwitch(err) return Reply.causeOf(err) == PHOTO_SWITCHED end

function DevelopSession.rethrowSwitch(err)
    if DevelopSession.isSwitch(err) then error(err, 0) end
end

function DevelopSession.untilSwitch(fn, ...)
    local ok, value = LrTasks.pcall(fn, ...)
    if ok then return value end
    if not DevelopSession.isSwitch(value) then error(value, 0) end
    return nil
end

function DevelopSession.selectionMatches(catalog, photo, selection)
    if not isActive(catalog, photo) then return false end
    local expected = {}
    for _, selected in ipairs(selection or { photo }) do
        expected[selected] = true
    end
    for _, selected in ipairs(catalog:getTargetPhotos() or {}) do
        if not expected[selected] then return false end
        expected[selected] = nil
    end
    return next(expected) == nil
end

function DevelopSession.requireSelectedAlone(catalog, photo, step)
    if not DevelopSession.selectionMatches(catalog, photo) then
        Reply.refuse(
            "photo " .. tostring(photo.localIdentifier) .. " was no longer the only one selected before " .. step,
            PHOTO_SWITCHED
        )
    end
end

function DevelopSession.selectExactly(catalog, photo, selection, timeoutSeconds, intervalSeconds)
    return retryUntil(
        function() return DevelopSession.selectionMatches(catalog, photo, selection) end,
        function() catalog:setSelectedPhotos(photo, selection) end,
        timeoutSeconds,
        intervalSeconds
    )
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

local function switchTo(catalog, state, step, sources, photo)
    Log.info(string.format("Showing photo %s through %s", tostring(photo.localIdentifier), step))
    return DevelopSession.showSources(catalog, state, sources)
end

local function withSourceFallback(catalog, photo, state, select)
    if state.allPhotos then return select(SELECT_TIMEOUT_SECONDS) end
    if select(FIRST_TRY_SECONDS) then return true end
    if not state.folder then
        local folders = PhotoSources.foldersOf(catalog, { photo })
        if folders then
            state.folder = true
            if switchTo(catalog, state, "its folder", folders, photo) and select(SELECT_TIMEOUT_SECONDS) then
                return true
            end
        end
    end
    if not switchTo(catalog, state, "All Photographs", { catalog.kAllPhotos }, photo) then return false end
    state.allPhotos = true
    return select(SELECT_TIMEOUT_SECONDS)
end

function DevelopSession.selectAlone(catalog, photo, state)
    return withSourceFallback(
        catalog,
        photo,
        state,
        function(timeoutSeconds) return DevelopSession.selectExactly(catalog, photo, { photo }, timeoutSeconds) end
    )
end

function DevelopSession.requireAlone(catalog, photo, state)
    if not DevelopSession.selectAlone(catalog, photo, state) then
        Reply.refuse("Could not select photo " .. tostring(photo.localIdentifier) .. " alone")
    end
end

local function captureView(catalog)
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
    local problem = "the previous selection was not restored"
    local restored = attemptRestore("selection", function()
        local photos = PhotoLookup.inCatalog(catalog, view.selection)
        if #photos > 0 then
            return DevelopSession.selectExactly(
                catalog,
                activeAmong(photos, view.active),
                photos,
                restore.timeoutSeconds,
                restore.reselectSeconds
            )
        end
        problem = "the selection was not cleared"
        return selectNoneAndWait(catalog, restore.timeoutSeconds, restore.reselectSeconds)
    end)
    if not restored then return problem end
end

local function restoreView(catalog, view, state, restore)
    local problems = {}
    if view.module ~= LrApplicationView.getCurrentModuleName() then
        attemptRestore("module", LrApplicationView.switchToModule, view.module)
        if view.module ~= LrApplicationView.getCurrentModuleName() then
            problems[#problems + 1] = "the " .. tostring(view.module) .. " module was not reopened"
        end
    end
    if state.switchedSource and view.sources and not PhotoSources.show(catalog, view.sources) then
        problems[#problems + 1] = "the previous source was not reopened"
    end
    problems[#problems + 1] = restoreSelection(catalog, view, restore)
    return problems
end

local function developModuleShowing() return LrApplicationView.getCurrentModuleName() == "develop" end

function DevelopSession.requireCropToolClosed()
    if not developModuleShowing() then return end
    local tool = LrDevelopController.getSelectedTool()
    if type(tool) ~= "string" then Reply.refuse("Lightroom did not report which Develop tool is open") end
    if tool == "crop" then Reply.refuse("Develop's crop tool is open: close it, then call again") end
end

function DevelopSession.openDevelop(isReady)
    if not developModuleShowing() then LrApplicationView.switchToModule("develop") end
    if not DevelopSession.waitFor(isReady or developModuleShowing, SELECT_TIMEOUT_SECONDS) then
        Reply.refuse("Develop module did not open")
    end
end

function DevelopSession.commitPendingEdits()
    if developModuleShowing() then LrTasks.pcall(LrDevelopController.stopTracking, true) end
end

function DevelopSession.releaseTracking() return LrDevelopController.stopTracking(false) end

local function runBody(context, catalog, restore, body)
    local state = {}
    local view
    local mark = context.ledger:mark()
    local ok, result = LrTasks.pcall(function()
        if restore then view = captureView(catalog) end
        return body(state)
    end)
    if context.ledger:controllerWroteSince(mark) then DevelopSession.commitPendingEdits() end
    if view then
        local restored, problems = LrTasks.pcall(restoreView, catalog, view, state, restore)
        if not restored then problems = { tostring(problems) } end
        if #problems > 0 then
            local warning = context.title .. " could not restore the view: " .. table.concat(problems, "; ")
            Log.warn(warning)
            context:warn(warning)
        end
    end
    if not ok then error(result, 0) end
    return result
end

function DevelopSession.run(context, catalog, restore, body)
    if runningTool then Reply.refuse(runningTool .. " is already running; wait for it to finish, then call again") end
    runningTool = context.title
    local ok, result = LrTasks.pcall(runBody, context, catalog, restore, body)
    runningTool = nil
    if not ok then error(result, 0) end
    return result
end

function DevelopSession.openPhoto(catalog, photo, state)
    DevelopSession.openDevelop()
    if not DevelopSession.selectAlone(catalog, photo, state) then
        Reply.refuse("Could not open photo " .. tostring(photo.localIdentifier) .. " in Develop")
    end
    LrTasks.sleep(PHOTO_SETTLE_SECONDS)
    if not isActive(catalog, photo) then
        Reply.refuse("Another photo became active in Develop while opening photo " .. tostring(photo.localIdentifier))
    end
end

function DevelopSession.withPhoto(context, catalog, photo, fn)
    return DevelopSession.run(context, catalog, DevelopSession.VIEW_RESTORE, function(state)
        DevelopSession.openPhoto(catalog, photo, state)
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
    local latest, admitted, reference, since
    local admittedEnabled = DevelopSession.waitFor(function(deadline)
        local read = sample()
        local now = LrDate.currentTime()
        if now > deadline then return false end
        latest = read
        if since == nil or not JsonValue.equal(reference, read.panel) then
            reference, since = read.panel, now
        end
        local steady = read.panel ~= nil and now - since >= PANEL_STEADY_SECONDS and agrees(read)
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
                string.format(
                    "%s needs %s.%s, a function outside the Lightroom SDK that this Lightroom does not offer",
                    toolName,
                    ownerName,
                    name
                )
            )
        end
    end
end

return DevelopSession
