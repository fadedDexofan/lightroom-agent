local LrApplication = import "LrApplication"
local LrApplicationView = import "LrApplicationView"
local LrSlideshow = import "LrSlideshow"
local LrTasks = import "LrTasks"

local PluginLoader = require "PluginLoader"
local Contract = PluginLoader.load "Contract"
local DevelopSession = PluginLoader.load "develop/DevelopSession"
local PhotoLookup = PluginLoader.load "catalog/PhotoLookup"
local PhotoRecord = PluginLoader.load "catalog/PhotoRecord"
local PhotoSources = PluginLoader.load "catalog/PhotoSources"
local Reply = PluginLoader.load "shared/Reply"

local HandlerModules = {}

local MODULE_WAIT_SECONDS = 10
local STOP_HOLD_SECONDS = Contract.SLIDESHOW_STOP_HOLD_SECONDS
local STOP_RESTORE_ATTEMPTS = 2
local PEOPLE_VIEW_MODULE = "library"
local NEXT_CALL =
    "call stop_slideshow before any other call: Lightroom reports no playing state, so nothing refuses a call while the slideshow plays"

local captured = nil

local function currentModule() return LrApplicationView.getCurrentModuleName() end

local function requireModule(module, step)
    if not DevelopSession.waitFor(function() return currentModule() == module end, MODULE_WAIT_SECONDS) then
        Reply.refuse(
            "Lightroom reports the " .. tostring(currentModule()) .. " module, not " .. module .. ", after " .. step
        )
    end
end

function HandlerModules.showModule(args, context)
    local catalog = LrApplication.activeCatalog()
    return DevelopSession.run(context, catalog, nil, function()
        if args.view == "people" then
            LrApplicationView.showView("people")
            requireModule(PEOPLE_VIEW_MODULE, "showing the People view")
            context:warn("Lightroom's People view can clear the selection, and it is not restored")
            return { module = PEOPLE_VIEW_MODULE, view = "people", view_confirmed = false, switched = true }
        end
        if currentModule() == args.module then return { module = args.module, switched = false } end
        LrApplicationView.switchToModule(args.module)
        requireModule(args.module, "the switch")
        return { module = args.module, switched = true }
    end)
end

local function chosenPhotos(catalog, photoIds)
    local entries, notFound = PhotoLookup.resolveDistinct(catalog, photoIds)
    if #notFound > 0 then return nil, notFound end
    if #entries < 2 then Reply.refuse(Contract.SLIDESHOW_MINIMUM_TEXT) end
    local photos = {}
    for _, entry in ipairs(entries) do
        photos[#photos + 1] = entry.photo
    end
    return photos
end

local function viewProblem(catalog, view)
    local read, problem = LrTasks.pcall(DevelopSession.viewProblem, catalog, view)
    if not read then return Reply.messageOf(problem) end
    return problem
end

local function restoreProblems(catalog, view, state)
    local restored, problems =
        LrTasks.pcall(DevelopSession.restoreView, catalog, view, state, DevelopSession.VIEW_RESTORE)
    if not restored then return { Reply.messageOf(problems) } end
    return problems
end

local function restoring(context, catalog, view, state)
    local problems = restoreProblems(catalog, view, state)
    if #problems == 0 then problems = { viewProblem(catalog, view) } end
    DevelopSession.warnUnrestored(context, problems)
    return #problems == 0
end

local function heldProblem(catalog, view)
    local observed
    DevelopSession.waitFor(function()
        local read, problem = LrTasks.pcall(DevelopSession.viewProblem, catalog, view)
        if read then observed = problem end
        return observed ~= nil
    end, STOP_HOLD_SECONDS)
    return observed or viewProblem(catalog, view)
end

local function restoringHeld(context, catalog, view, state)
    local problems = restoreProblems(catalog, view, state)
    local attempts = 1
    while #problems == 0 do
        local problem = heldProblem(catalog, view)
        if problem == nil then break end
        local held = problem .. " after the view changed following the restore"
        problems = { held }
        if attempts == STOP_RESTORE_ATTEMPTS then break end
        attempts = attempts + 1
        state.switchedSource = not (view.sources and PhotoSources.showing(catalog, view.sources))
        problems = restoreProblems(catalog, view, state)
        if #problems > 0 then table.insert(problems, 1, held) end
    end
    DevelopSession.warnUnrestored(context, problems)
    return #problems == 0
end

function HandlerModules.startSlideshow(args, context)
    local catalog = LrApplication.activeCatalog()
    if captured and not captured.stopped then
        Reply.refuse("A slideshow started by start_slideshow was not stopped: call stop_slideshow first")
    end
    local photos, notFound = chosenPhotos(catalog, args.photo_ids)
    if not photos then
        return Reply.parts({
            not_found = notFound,
            problem = "no slideshow was started: every photo must be in the catalog",
        })
    end
    return DevelopSession.run(context, catalog, nil, function()
        local view, state = DevelopSession.captureView(catalog), {}
        local started, err = LrTasks.pcall(function()
            if not DevelopSession.selectTogether(catalog, photos, state) then
                Reply.refuse(
                    "the photos could not be selected alone: they must be visible in the active source or share one folder on disk"
                )
            end
            LrSlideshow.startSlideshow()
        end)
        if not started then
            if not restoring(context, catalog, view, state) then captured = { view = view, stopped = true } end
            error(err, 0)
        end
        captured = { view = view }
        local ids = {}
        for index, photo in ipairs(photos) do
            ids[index] = PhotoRecord.idOf(photo)
        end
        return { photo_ids = ids, source_changed = state.switchedSource == true, next_call = NEXT_CALL }
    end)
end

function HandlerModules.stopSlideshow(_, context)
    local catalog = LrApplication.activeCatalog()
    return DevelopSession.run(context, catalog, nil, function()
        local stopSent, err = LrTasks.pcall(LrSlideshow.stopSlideshow)
        if not stopSent then context:warn("Lightroom raised on stopSlideshow: " .. Reply.messageOf(err)) end
        local held = captured
        if not held then
            context:warn("no view captured by start_slideshow is held, so the view was left as it is")
            return { stop_sent = stopSent, restored = false }
        end
        held.stopped = true
        local view = held.view
        local state = { switchedSource = not (view.sources and PhotoSources.showing(catalog, view.sources)) }
        local restored = restoringHeld(context, catalog, view, state)
        if restored then captured = nil end
        return { stop_sent = stopSent, restored = restored }
    end)
end

return HandlerModules
