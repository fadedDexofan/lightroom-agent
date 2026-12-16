local LrApplication = import "LrApplication"
local LrStringUtils = import "LrStringUtils"
local LrTasks = import "LrTasks"

local PluginLoader = require "PluginLoader"
local Contract = PluginLoader.load "Contract"
local DevelopReadBack = PluginLoader.load "develop/DevelopReadBack"
local DevelopHandler = PluginLoader.load "develop/HandlerDevelop"
local FreshThumbnail = PluginLoader.load "export/FreshThumbnail"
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

local function thumbnailOf(context, photo, size, deadline)
    local got = FreshThumbnail.request(
        context,
        LrApplication.activeCatalog(),
        photo,
        size,
        deadline,
        "photo " .. PhotoRecord.idOf(photo)
    )
    if got.state == FreshThumbnail.RENDERED then return got.data end
    if got.cause then Reply.refuse(got.reason, got.cause) end
    error(got.reason, 0)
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

function PreviewHandler.privateJpeg(photo, edge, quality, develop)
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
        return { jpeg = tostring(blob), width = width, height = height }
    end)
    return rendered, reason
end

function PreviewHandler.privateRender(photo, edge, quality, develop)
    local rendered, reason = PreviewHandler.privateJpeg(photo, edge, quality, develop)
    if not rendered or #rendered.jpeg > Contract.MAX_IMAGE_BYTES then return nil, reason end
    local data = previewOf(photo, rendered.jpeg)
    data.width, data.height = rendered.width, rendered.height
    data.route, data.left_on_photo = "private", {}
    return data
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
