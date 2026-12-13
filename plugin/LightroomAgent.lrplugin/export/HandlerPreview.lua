local LrApplication = import "LrApplication"
local LrApplicationView = import "LrApplicationView"
local LrDate = import "LrDate"
local LrStringUtils = import "LrStringUtils"
local LrTasks = import "LrTasks"

local PluginLoader = require "PluginLoader"
local Contract = PluginLoader.load "Contract"
local ImageFrame = PluginLoader.load "develop/ImageFrame"
local PhotoLookup = PluginLoader.load "catalog/PhotoLookup"
local PhotoRecord = PluginLoader.load "catalog/PhotoRecord"
local Log = PluginLoader.load "shared/Log"
local Reply = PluginLoader.load "shared/Reply"

local PreviewHandler = {}

local DUPLICATE_SIZE = 64
local REPLY_RESERVE_SECONDS = Contract.PREVIEW_REPLY_RESERVE_SECONDS
local POLL_SECONDS = 0.05
local NO_PIXELS_ANSWER = "error loading thumb"
local NO_PIXELS_RETRY_SECONDS = 1
local OPEN_IN_DEVELOP = "active_in_develop"

local function requestThumbnail(photo, size, deadline)
    local done, data, failure = false, nil, nil
    local request = photo:requestJpegThumbnail(size, size, function(jpegData, errorMessage)
        if done then return end
        done, data, failure = true, jpegData, errorMessage
    end)

    while request and not done and LrDate.currentTime() < deadline do
        LrTasks.sleep(POLL_SECONDS)
    end
    return done, data, failure
end

local function isNoPixels(failure) return type(failure) == "string" and failure:find(NO_PIXELS_ANSWER, 1, true) ~= nil end

local function stillNoPixels(photo)
    return string.format(
        'Lightroom still had no preview pixels for photo %s (it answered "%s" until the time ran'
            .. " out); ask again later",
        tostring(photo.localIdentifier),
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
            tostring(photo.localIdentifier)
        ),
        OPEN_IN_DEVELOP
    )
end

local function thumbnailOf(context, photo, size, deadline)
    local detail = "photo " .. tostring(photo.localIdentifier)
    local answeredNoPixels = false
    local done, data, failure
    while true do
        declineOpenInDevelop(photo)
        done, data, failure = context:timed("thumbnail", detail, requestThumbnail, photo, size, deadline)
        if data then break end
        if not done and answeredNoPixels then error(stillNoPixels(photo), 0) end
        if not done then error("Preview not ready before the request's time ran out", 0) end
        if not isNoPixels(failure) then error("Preview failed: " .. tostring(failure or "no image data"), 0) end
        answeredNoPixels = true
        if LrDate.currentTime() + NO_PIXELS_RETRY_SECONDS >= deadline then error(stillNoPixels(photo), 0) end
        context:timed("thumbnail_retry_wait", detail, LrTasks.sleep, NO_PIXELS_RETRY_SECONDS)
    end
    return data
end

local function previewOf(photo, data)
    local photoId = tostring(photo.localIdentifier)
    Log.info(string.format("Rendered preview for photo %s (%d bytes)", photoId, #data))
    return {
        photo_id = photoId,
        image = {
            mime_type = "image/jpeg",
            data = LrStringUtils.encodeBase64(data),
        },
    }
end

function PreviewHandler.privateRender(photo, edge, quality)
    local request, negative
    local ok, result = LrTasks.pcall(function()
        request = photo:requestJpegThumbnail(edge, edge, function() end)
        local info = request.requestSet:loadNegativeInfo(edge, edge)
        negative = info and info.negative
        if not negative or negative:isFinalQuality() ~= true then return end
        local frame = ImageFrame.read(LrApplication.activeCatalog(), photo)
        if not frame.orientation then return end
        local parameters = negative:makeParametersFromSettings(frame.settings, true)
        if not parameters then return end
        local blob, width, height = negative:renderToJPEGBlob({
            parameters = parameters,
            orientation = frame.orientation,
            width = edge,
            height = edge,
            colorSpace = "sRGB",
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
    local invalidated = not negative or LrTasks.pcall(function() negative:invalidateReference() end)
    local cancelled = LrTasks.pcall(function()
        if request and request.cancel then request:cancel() end
    end)
    if ok and invalidated and cancelled then return result end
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
                photo_id = tostring(photo.localIdentifier),
                reason = Reply.messageOf(value),
                cause = Reply.causeOf(value),
            },
        },
    })
end

function PreviewHandler.renderPreview(args, context) return onePhoto(preview, args, context) end

function PreviewHandler.renderDuplicatePreview(args, context) return onePhoto(duplicatePreview, args, context) end

return PreviewHandler
