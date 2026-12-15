local LrApplication = import "LrApplication"
local LrApplicationView = import "LrApplicationView"
local LrDate = import "LrDate"
local LrStringUtils = import "LrStringUtils"
local LrTasks = import "LrTasks"

local PluginLoader = require "PluginLoader"
local Contract = PluginLoader.load "Contract"
local DevelopReadBack = PluginLoader.load "develop/DevelopReadBack"
local DevelopHandler = PluginLoader.load "develop/HandlerDevelop"
local ImageFrame = PluginLoader.load "develop/ImageFrame"
local PhotoLookup = PluginLoader.load "catalog/PhotoLookup"
local PhotoRecord = PluginLoader.load "catalog/PhotoRecord"
local PrivateNegative = PluginLoader.load "develop/PrivateNegative"
local Log = PluginLoader.load "shared/Log"
local ProfileChoice = PluginLoader.load "profiles/ProfileChoice"
local ProfileLook = PluginLoader.load "profiles/ProfileLook"
local Reply = PluginLoader.load "shared/Reply"
local WhiteBalance = PluginLoader.load "develop/WhiteBalance"

local PreviewHandler = {}

local DUPLICATE_SIZE = Contract.DUPLICATE_PREVIEW_EDGE
local REPLY_RESERVE_SECONDS = Contract.PREVIEW_REPLY_RESERVE_SECONDS
local POLL_SECONDS = 0.05
local NO_PIXELS_ANSWER = "error loading thumb"
local NO_PIXELS_RETRY_SECONDS = 1
local OPEN_IN_DEVELOP = "active_in_develop"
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
    request = photo:requestJpegThumbnail(size, size, function(jpegData, errorMessage)
        if delivery.done or LrDate.currentTime() > deadline then return end
        delivery.done, delivery.data, delivery.failure = true, jpegData, errorMessage
        inspect()
    end)
    returned = true
    inspect()

    if request then pollUntil(function() return delivery.done end, deadline) end
    return delivery
end

local function declineKeptCopy(photo, outcome)
    Reply.refuse(
        string.format(
            "Lightroom's thumbnail of photo %s was the copy it kept from Develop,"
                .. " which can predate the photo's latest edits, and %s",
            PhotoRecord.idOf(photo),
            outcome
        ),
        KEPT_FROM_DEVELOP
    )
end

local function declineUnreadable(photo, unreadable)
    local photoId = PhotoRecord.idOf(photo)
    Log.warn(
        string.format(
            "Thumbnail of photo %s: reading %s raised: %s",
            photoId,
            unreadable.step,
            tostring(unreadable.problem)
        )
    )
    Reply.refuse(
        string.format(
            "Could not tell whether Lightroom's thumbnail of photo %s is the copy it kept from Develop,"
                .. " which can predate the photo's latest edits",
            photoId
        ),
        KEPT_FROM_DEVELOP
    )
end

local function refreshKeptCopy(photo, set, size, deadline)
    if LrDate.currentTime() >= deadline then declineKeptCopy(photo, TIME_RAN_OUT) end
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
        declineKeptCopy(photo, "refreshing it failed")
    end
    if REFRESH_ENDED[state] then declineKeptCopy(photo, string.format('Lightroom ended its refresh as "%s"', state)) end
    if state ~= REFRESH_DONE then declineKeptCopy(photo, TIME_RAN_OUT) end
end

local function isNoPixels(failure) return type(failure) == "string" and failure:find(NO_PIXELS_ANSWER, 1, true) ~= nil end

local function stillNoPixels(photo)
    return string.format(
        'Lightroom still had no preview pixels for photo %s (it answered "%s" until the time ran'
            .. " out); ask again later",
        PhotoRecord.idOf(photo),
        NO_PIXELS_ANSWER
    )
end

local function openInDevelop(photo)
    return LrApplicationView.getCurrentModuleName() == "develop"
        and LrApplication.activeCatalog():getTargetPhoto() == photo
end

local function declineOpenInDevelop(photo)
    if not openInDevelop(photo) then return end
    Reply.refuse(
        string.format(
            "This tool takes no thumbnail of photo %s while it is the photo open in Develop:"
                .. " Lightroom's thumbnail there can be stale or an enlarged low-resolution copy",
            PhotoRecord.idOf(photo)
        ),
        OPEN_IN_DEVELOP
    )
end

local function thumbnailOf(context, photo, size, deadline)
    local detail = "photo " .. PhotoRecord.idOf(photo)
    local answeredNoPixels, refreshed = false, false
    while true do
        declineOpenInDevelop(photo)
        local delivery = context:timed("thumbnail", detail, requestThumbnail, photo, size, deadline)
        if delivery.data then
            if delivery.unreadable then declineUnreadable(photo, delivery.unreadable) end
            if not delivery.kept then return delivery.data end
            if refreshed then declineKeptCopy(photo, "Lightroom handed it over again after a refresh") end
            context:timed("thumbnail_refresh", detail, refreshKeptCopy, photo, delivery.set, size, deadline)
            refreshed = true
        else
            if not delivery.done and refreshed then declineKeptCopy(photo, TIME_RAN_OUT) end
            if not delivery.done and answeredNoPixels then error(stillNoPixels(photo), 0) end
            if not delivery.done then error("Preview not ready before the request's time ran out", 0) end
            if not isNoPixels(delivery.failure) then
                error("Preview failed: " .. tostring(delivery.failure or "no image data"), 0)
            end
            answeredNoPixels = true
            if LrDate.currentTime() + NO_PIXELS_RETRY_SECONDS >= deadline then error(stillNoPixels(photo), 0) end
            context:timed("thumbnail_retry_wait", detail, LrTasks.sleep, NO_PIXELS_RETRY_SECONDS)
        end
    end
end

local function previewOf(photo, data)
    local photoId = PhotoRecord.idOf(photo)
    Log.info(string.format("Rendered preview for photo %s (%d bytes)", photoId, #data))
    return {
        photo_id = photoId,
        image = {
            mime_type = "image/jpeg",
            data = LrStringUtils.encodeBase64(data),
        },
    }
end

local PRIVATE_PROFILES = false
local COPY_SETTINGS = {
    MaskGroupBasedCorrections = true,
    GradientBasedCorrections = true,
    CircularGradientBasedCorrections = true,
    PaintBasedCorrections = true,
    FilterList = true,
    RetouchAreas = true,
    RemoveAreas = true,
    LensBlur = true,
    AutoTone = true,
    Look = true,
    CameraProfile = true,
}

local function needsCopy(settings)
    for key in pairs(settings) do
        if COPY_SETTINGS[key] or key:match("^Table_") then return true end
    end
    return false
end

local function overlay(settings, values)
    for key, value in pairs(values) do
        settings[key] = value
    end
end

local function presetFor(selector)
    if not selector then return end
    local ok, selected, settings = LrTasks.pcall(DevelopHandler.resolvePreset, selector)
    if not ok then Reply.refuse((selector.preset_name or selector.preset_uuid) .. ": " .. Reply.messageOf(selected)) end
    return settings
end

local function preparedRow(photo, selection, preset)
    if not photo then return { not_found = true } end
    local row = { photo_id = PhotoRecord.idOf(photo) }
    local base = {}
    local saved = (selection.keys or selection.profile) and DevelopReadBack.read(photo).settings
    if selection.profile then
        local profile = ProfileChoice.pick(
            selection.profile.candidates,
            selection.profile.bases,
            ProfileChoice.photoOf(photo, saved)
        )
        overlay(base, profile.settings)
    end
    if preset then overlay(base, preset) end
    if (selection.profile and not PRIVATE_PROFILES) or (preset and needsCopy(preset)) then
        row.copy = true
    elseif next(base) then
        row.base = base
    end
    if selection.keys then
        local declared = ProfileLook.declared(base)
        row.companions = {}
        for index, key in ipairs(selection.keys) do
            local value = declared[key]
            if value == nil then value = saved[key] end
            row.companions[index] = { key = key, value = value }
        end
    end
    return row
end

function PreviewHandler.prepareRenders(args)
    local catalog = LrApplication.activeCatalog()
    local entries = PhotoLookup.resolveMany(catalog, args.photo_ids)
    local rows, presets = {}, {}
    for index, selection in ipairs(args.developments) do
        presets[index] = presetFor(selection.preset)
    end
    catalog:withReadAccessDo(function()
        for index, selection in ipairs(args.developments) do
            for _, entry in ipairs(entries) do
                local ok, row = LrTasks.pcall(preparedRow, entry.photo, selection, presets[index])
                if not ok then row = { photo_id = PhotoRecord.idOf(entry.photo), failed = Reply.messageOf(row) } end
                rows[#rows + 1] = row
            end
        end
    end)
    return { rows = rows }
end

local function frameFor(photo, develop)
    local frame, problem
    LrApplication.activeCatalog():withReadAccessDo(function()
        frame = ImageFrame.readInGate(photo)
        local merged
        merged, problem = frame.reading:available()
        if problem then return end
        if develop.base then overlay(merged, develop.base) end
        DevelopHandler.checkCompanions(merged, develop.companions)
        if develop.settings then
            local written = DevelopHandler.settingsPlan(develop.settings).writtenOn(DevelopReadBack.fromValues(merged))
            local refusal = WhiteBalance.refusal(photo:getRawMetadata("fileFormat"), frame.settings, written, merged)
            if refusal then Reply.refuse(refusal) end
            overlay(merged, written)
        end
        frame.settings = merged
    end)
    return frame, problem
end

function PreviewHandler.privateRender(photo, edge, quality, develop)
    local prepared, problem
    if develop then
        prepared, problem = frameFor(photo, develop)
        if problem then return nil, problem end
    end
    local rendered, _, reason = PrivateNegative.withFinal(photo, edge, function(negative)
        local frame, settings = prepared, prepared and prepared.settings
        if not frame then
            local missing
            frame = ImageFrame.read(LrApplication.activeCatalog(), photo)
            settings, missing = frame.reading:available()
            if missing then return nil, missing end
        end
        if not frame.orientation then return end
        local parameters = negative:makeParametersFromSettings(settings, true)
        if not parameters then return end
        local blob, width, height = negative:renderToJPEGBlob({
            parameters = parameters,
            orientation = frame.orientation,
            width = edge,
            height = edge,
            colorSpace = Contract.RENDER_COLOR_SPACE,
            bitDepth = 8,
            quality = quality,
            includeMetadata = false,
            includeColorProfile = true,
            allowUpsampling = false,
        })
        if not blob or not (width > 0 and height > 0 and width <= edge and height <= edge) then return end
        local jpeg = tostring(blob)
        if #jpeg > Contract.MAX_IMAGE_BYTES then return end
        local data = previewOf(photo, jpeg)
        data.width, data.height = width, height
        data.route, data.left_on_photo = "private", {}
        return data
    end)
    return rendered, reason
end

local function preview(photo, args, deadline, context)
    return previewOf(photo, thumbnailOf(context, photo, args.size, deadline))
end

local function duplicatePreview(photo, _, deadline, context)
    local captureSeconds, captureTime
    LrApplication.activeCatalog():withReadAccessDo(function()
        captureSeconds = photo:getRawMetadata("dateTimeOriginal")
        captureTime = PhotoRecord.captureTimeOf(photo)
    end)
    if type(captureSeconds) ~= "number" then error("No raw capture time", 0) end
    local result = previewOf(photo, thumbnailOf(context, photo, DUPLICATE_SIZE, deadline))
    result.capture_seconds = captureSeconds
    result.capture_time = captureTime
    return result
end

local function onePhoto(render, args, context)
    local input = args.photo_ids[1]
    local photo = PhotoLookup.resolveOne(LrApplication.activeCatalog(), input)
    if not photo then return Reply.parts({ not_found = { input } }) end
    local ok, value = LrTasks.pcall(render, photo, args, context.deadline - REPLY_RESERVE_SECONDS, context)
    if ok then return Reply.parts({ data = value }) end
    return Reply.parts({
        failed = {
            {
                photo_id = PhotoRecord.idOf(photo),
                reason = Reply.messageOf(value),
                cause = Reply.causeOf(value),
            },
        },
    })
end

function PreviewHandler.renderPreview(args, context) return onePhoto(preview, args, context) end

function PreviewHandler.renderDuplicatePreview(args, context) return onePhoto(duplicatePreview, args, context) end

return PreviewHandler
