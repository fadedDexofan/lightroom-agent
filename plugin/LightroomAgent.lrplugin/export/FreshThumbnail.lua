local LrDate = import "LrDate"
local LrTasks = import "LrTasks"

local PluginLoader = require "PluginLoader"
local DevelopSession = PluginLoader.load "develop/DevelopSession"
local Log = PluginLoader.load "shared/Log"
local PhotoRecord = PluginLoader.load "catalog/PhotoRecord"
local Reply = PluginLoader.load "shared/Reply"

local FreshThumbnail = {}

FreshThumbnail.RENDERED = "rendered"
FreshThumbnail.OPEN_IN_DEVELOP = "active_in_develop"

local KEPT = "kept"
local FAILED = "failed"
local TIMED_OUT = "timed_out"
local POLL_SECONDS = 0.05
local NO_PIXELS_ANSWER = "error loading thumb"
local NO_PIXELS_RETRY_SECONDS = 1
local KEPT_FROM_DEVELOP = "live_thumbnail"
local REFRESH_REASON = "slideshow_high"
local REFRESH_DONE = "done"
local REFRESH_ENDED = { error = true, canceled = true }
local TIME_RAN_OUT = "the call's time ran out before a fresh one arrived"

local function pollUntil(ready, untilTime)
    while not ready() do
        local left = untilTime - LrDate.currentTime()
        if left <= 0 then return false end
        LrTasks.sleep(math.min(POLL_SECONDS, left))
    end
    return true
end

local function mayBeKeptCopy(request, at)
    at.step = "requestSet"
    local set = request.requestSet
    if set == nil then error("no requestSet on the thumbnail request", 0) end
    at.step = "hasLivePreviewData"
    if not set:hasLivePreviewData() then return false, set end
    at.step = "preview"
    local preview = request.preview
    return not (preview ~= nil and preview.isLivePreview ~= true and preview.validated == true), set
end

local function requestThumbnail(photo, size, deadline)
    local delivery = { done = false }
    if LrDate.currentTime() > deadline then return delivery end
    local request, returned = nil, false
    local function inspect()
        if delivery.inspected or not (returned and delivery.data) then return end
        delivery.inspected = true
        local at = {}
        local read, kept, set = pcall(mayBeKeptCopy, request, at)
        if read then
            delivery.kept, delivery.set = kept, set
        else
            delivery.unreadable = { step = at.step, problem = kept }
        end
    end
    local requested, problem = LrTasks.pcall(function()
        request = photo:requestJpegThumbnail(size, size, function(jpegData, errorMessage)
            if delivery.done or LrDate.currentTime() > deadline then return end
            delivery.done, delivery.data, delivery.failure = true, jpegData, errorMessage
            inspect()
        end)
    end)
    if not requested then
        delivery.raised = problem
        return delivery
    end
    returned = true
    inspect()

    if request then pollUntil(function() return delivery.done end, deadline) end
    return delivery
end

local function outcome(state, reason, cause) return { state = state, reason = reason, cause = cause } end

local function keptCopy(named, what)
    return outcome(
        KEPT,
        string.format(
            "Lightroom's thumbnail of %s was the copy it kept from Develop,"
                .. " which can predate the photo's latest edits, and %s",
            named,
            what
        ),
        KEPT_FROM_DEVELOP
    )
end

local function unreadable(photo, named, problem)
    Log.warn(
        string.format(
            "Thumbnail of photo %s: reading %s raised: %s",
            PhotoRecord.idOf(photo),
            problem.step,
            tostring(problem.problem)
        )
    )
    return outcome(
        KEPT,
        string.format(
            "Could not tell whether Lightroom's thumbnail of %s is the copy it kept from Develop,"
                .. " which can predate the photo's latest edits",
            named
        ),
        KEPT_FROM_DEVELOP
    )
end

local function refreshKeptCopy(photo, named, set, size, deadline)
    if LrDate.currentTime() >= deadline then return keptCopy(named, TIME_RAN_OUT) end
    local step, held, state = "makeRequest", nil, nil
    local ok, problem = LrTasks.pcall(function()
        held = set:makeRequest({ image = set.image, width = size, height = size, reason = REFRESH_REASON })
        step = "getState"
        pollUntil(function()
            state = held:getState()
            return state == REFRESH_DONE or REFRESH_ENDED[state] ~= nil
        end, deadline)
    end)
    if held then
        local cancelled, cancelProblem = LrTasks.pcall(function() held:cancelRequest() end)
        if ok and not cancelled then
            ok, problem, step = false, cancelProblem, "cancelRequest"
        end
    end
    if not ok then
        Log.warn(
            string.format(
                "Thumbnail refresh of photo %s raised at %s: %s",
                PhotoRecord.idOf(photo),
                step,
                tostring(problem)
            )
        )
        return keptCopy(named, "refreshing it failed")
    end
    if REFRESH_ENDED[state] then return keptCopy(named, string.format('Lightroom ended its refresh as "%s"', state)) end
    if state ~= REFRESH_DONE then return keptCopy(named, TIME_RAN_OUT) end
    return nil
end

local function isNoPixels(failure) return type(failure) == "string" and failure:find(NO_PIXELS_ANSWER, 1, true) ~= nil end

local function stillNoPixels(named)
    return outcome(
        TIMED_OUT,
        string.format(
            'Lightroom still had no preview pixels for %s (it answered "%s" until the time ran'
                .. " out); ask again later",
            named,
            NO_PIXELS_ANSWER
        )
    )
end

local function openInDevelop(named)
    return outcome(
        FreshThumbnail.OPEN_IN_DEVELOP,
        string.format(
            "This tool takes no thumbnail of %s while it is the photo open in Develop:"
                .. " Lightroom's thumbnail there can be stale or an enlarged low-resolution copy",
            named
        ),
        FreshThumbnail.OPEN_IN_DEVELOP
    )
end

function FreshThumbnail.request(context, catalog, photo, size, deadline, named)
    local detail = "photo " .. PhotoRecord.idOf(photo)
    local answeredNoPixels, refreshed = false, false
    while true do
        if DevelopSession.showsInDevelop(catalog, photo) then return openInDevelop(named) end
        local delivery = context:timed("thumbnail", detail, requestThumbnail, photo, size, deadline)
        if delivery.raised then return outcome(FAILED, Reply.messageOf(delivery.raised)) end
        if delivery.data then
            if delivery.unreadable then return unreadable(photo, named, delivery.unreadable) end
            if not delivery.kept then return { state = FreshThumbnail.RENDERED, data = delivery.data } end
            if refreshed then return keptCopy(named, "Lightroom handed it over again after a refresh") end
            local declined =
                context:timed("thumbnail_refresh", detail, refreshKeptCopy, photo, named, delivery.set, size, deadline)
            if declined then return declined end
            refreshed = true
        else
            if not delivery.done and refreshed then return keptCopy(named, TIME_RAN_OUT) end
            if not delivery.done and answeredNoPixels then return stillNoPixels(named) end
            if not delivery.done then
                return outcome(TIMED_OUT, "Preview not ready before the request's time ran out")
            end
            if not isNoPixels(delivery.failure) then
                return outcome(FAILED, "Preview failed: " .. tostring(delivery.failure or "no image data"))
            end
            answeredNoPixels = true
            if LrDate.currentTime() + NO_PIXELS_RETRY_SECONDS >= deadline then return stillNoPixels(named) end
            context:timed("thumbnail_retry_wait", detail, LrTasks.sleep, NO_PIXELS_RETRY_SECONDS)
        end
    end
end

return FreshThumbnail
