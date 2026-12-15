local LrApplication = import "LrApplication"

local PluginLoader = require "PluginLoader"
local PhotoLookup = PluginLoader.load "catalog/PhotoLookup"
local DevelopReadBack = PluginLoader.load "develop/DevelopReadBack"
local DevelopSession = PluginLoader.load "develop/DevelopSession"
local GuardedMaskWrite = PluginLoader.load "masks/GuardedMaskWrite"
local ImageFrame = PluginLoader.load "develop/ImageFrame"
local Log = PluginLoader.load "shared/Log"
local MaskAddressing = PluginLoader.load "masks/MaskAddressing"
local MaskTypes = PluginLoader.load "masks/MaskTypes"
local PhotoRecord = PluginLoader.load "catalog/PhotoRecord"
local PrivateNegative = PluginLoader.load "develop/PrivateNegative"
local RangeMaskGeometry = PluginLoader.load "masks/RangeMaskGeometry"
local Reply = PluginLoader.load "shared/Reply"

local RangeMaskHandler = {}

local SAMPLE_EDGE = 1600
local STORED_PIN_TOLERANCE = 0.01 + 1e-9
local NEGATIVE_LOAD_SECONDS = 10
local NEGATIVE_POLL_SECONDS = 0.25
local OPEN_AND_WRITE_SECONDS = DevelopSession.PHOTO_OPEN_SECONDS
    + GuardedMaskWrite.RESERVE_SECONDS
    + DevelopSession.VIEW_RESTORE.timeoutSeconds
    + DevelopReadBack.REPLY_SECONDS
local SAMPLE_OPEN_RESERVE_SECONDS = OPEN_AND_WRITE_SECONDS + NEGATIVE_LOAD_SECONDS

local function isDepth(args) return args.type == RangeMaskGeometry.DEPTH end

local function samplesPoint(args) return args.type == RangeMaskGeometry.COLOR and (args.color or {}).sample_point ~= nil end

RangeMaskHandler.drivesDevelop = {
    createRangeMask = function(args) return isDepth(args) or samplesPoint(args) end,
}

local NO_DEPTH_MAP_PROBLEM = "Lightroom read no depth map for this photo, so a depth range would select nothing;"
    .. " it reads one only from a depth photo such as an iPhone Portrait HEIC"

local function sourceComponent(entries, maskId, toolId)
    local maskIndex = MaskAddressing.findMask(entries, maskId)
    local entryIndex, _, component = MaskAddressing.findTool(entries, toolId)
    if maskIndex == entryIndex then return component end
end

local function copiedComponent(photo, entries, copy)
    local component = sourceComponent(entries, copy.maskId, copy.toolId)
    if not component then
        Reply.refuse(
            string.format(
                "copy_sample_from: tool %s is not in mask %s on photo %s",
                copy.toolId,
                copy.maskId,
                PhotoRecord.idOf(photo)
            )
        )
    end
    return component
end

local function resolveCopiedSample(catalog, photo, photoId, request, context)
    local copy = request.copy
    local sourcePhoto = photo
    if copy.photoId ~= nil and copy.photoId ~= photoId then
        sourcePhoto = PhotoLookup.requireOne(LrApplication.activeCatalog(), copy.photoId)
    end
    local sourcePhotoId = PhotoRecord.idOf(sourcePhoto)
    local sourceEntries = GuardedMaskWrite.readEntries(catalog, sourcePhoto)
    local source = { photo = sourcePhoto, entries = sourceEntries, masks = { copy.maskId }, tools = { copy.toolId } }
    local addresses = { source }
    if request.maskId ~= nil then
        if sourcePhotoId == photoId then
            source.masks[2] = request.maskId
        else
            addresses[2] =
                { photo = photo, entries = GuardedMaskWrite.readEntries(catalog, photo), masks = { request.maskId } }
        end
    end
    MaskAddressing.require(addresses)
    local component = copiedComponent(sourcePhoto, sourceEntries, copy)
    local sourceFrame = ImageFrame.forPhoto(catalog, sourcePhoto)
    local range, problem = RangeMaskGeometry.copiableColorRange(component, sourceFrame)
    if not range then Reply.refuse(string.format("copy_sample_from: tool %s %s", copy.toolId, problem)) end
    if sourceFrame.warning and sourcePhotoId ~= photoId then
        context:warn("On the source photo " .. sourcePhotoId .. ": " .. sourceFrame.warning)
    end
    request.range.sample = range.sample
    if request.range.amount == nil then request.range.amount = range.amount end
    return sourcePhotoId
end

local function sampleFinal(photo, source, range)
    local point = range.samplePoint
    local settings = source.reading:full()
    return PrivateNegative.withFinal(photo, SAMPLE_EDGE, function(negative)
        local component = RangeMaskGeometry.newComponent({
            kind = RangeMaskGeometry.COLOR,
            mode = MaskTypes.ADD,
            range = range,
        })
        local entry = MaskTypes.newCorrection(component.MaskName, { component })
        settings.MaskGroupBasedCorrections = { entry }
        GuardedMaskWrite.nameAdded(settings.MaskGroupBasedCorrections)
        local params = negative:makeParametersFromSettings(settings, false)
        local rotation = negative:computeUserRotation(source.orientation)
        if not params or type(rotation) ~= "number" then return end
        local correctionId, maskId = entry.CorrectionID, component.MaskID
        negative:addPointToRangeMask(
            params,
            rotation,
            point.x,
            point.y,
            correctionId,
            maskId,
            false,
            component.CorrectionRangeMask.Type
        )
        local entries = params:getSettingsForNegative(negative).MaskGroupBasedCorrections
        local sampled = sourceComponent(entries, correctionId, maskId)
        return sampled and RangeMaskGeometry.sampledPoint(sampled)
    end)
end

local function refuseSample(problem) Reply.refuse(problem .. " Give color.sample or copy_sample_from instead.") end

local function requireSampled(sample, problem)
    if not sample then refuseSample(problem) end
    return sample
end

local function sampleInDevelop(context, catalog, photo, source, range)
    if context:timeLeft() < SAMPLE_OPEN_RESERVE_SECONDS then
        Reply.refuse(
            "Lightroom holds no full-quality negative for color.sample_point, and too little time is left"
                .. " to open the photo in Develop to load one"
        )
    end
    local sample
    local loaded = DevelopSession.withPhoto(context, catalog, photo, function()
        return DevelopSession.waitFor(function()
            local acquired
            sample, acquired = sampleFinal(photo, source, range)
            return acquired
        end, NEGATIVE_LOAD_SECONDS, NEGATIVE_POLL_SECONDS)
    end)
    if not loaded then
        refuseSample(
            string.format(
                "Lightroom loaded no full-quality negative for color.sample_point,"
                    .. " even with the photo open in Develop for %d s.",
                NEGATIVE_LOAD_SECONDS
            )
        )
    end
    return requireSampled(
        sample,
        "The photo was opened in Develop and Lightroom loaded its full-quality negative,"
            .. " but could not sample color.sample_point there."
    )
end

local function sampleAt(context, catalog, photo, source, range)
    local sample, acquired = sampleFinal(photo, source, range)
    if acquired then return requireSampled(sample, "Lightroom could not sample color.sample_point on this photo.") end
    context:warn(PrivateNegative.DEFAULT_FILL_WARNING)
    return sampleInDevelop(context, catalog, photo, source, range)
end

local function requirePin(sample, expected)
    if math.max(math.abs(sample.x - expected.x), math.abs(sample.y - expected.y)) > STORED_PIN_TOLERANCE then
        Reply.refuse(
            "Lightroom sampled a different position from color.sample_point."
                .. " Use copy_sample_from to reuse an existing single-sample color range."
        )
    end
end

local function resultFor(photoId, entries, location, frame)
    local entry = entries[location.entry]
    local component = entry.CorrectionMasks[location.component]
    local kind, range = RangeMaskGeometry.rangeOf(component, frame)
    return {
        photo_id = photoId,
        mask_id = tostring(entry.CorrectionID),
        tool_id = tostring(component.MaskID),
        type = kind,
        [kind] = range,
        mode = MaskTypes.operationOf(component),
        invert = MaskTypes.polarityOf(component),
    }
end

function RangeMaskHandler.createRangeMask(args, context)
    local request = RangeMaskGeometry.parseCreate(args)

    local catalog = LrApplication.activeCatalog()

    local photo = PhotoLookup.requireOne(catalog, args.photo_ids[1])

    local photoId = PhotoRecord.idOf(photo)
    local copiedFrom
    if request.copy ~= nil then copiedFrom = resolveCopiedSample(catalog, photo, photoId, request, context) end
    local source = ImageFrame.read(catalog, photo)
    local frame = ImageFrame.of(source)
    local point = request.range.samplePoint or request.range.sample
    local function map(current) return RangeMaskGeometry.storedSample(point, current) end
    local planned
    if point then
        planned = map(frame)
        if request.range.samplePoint then
            request.range.sample = sampleAt(context, catalog, photo, source, request.range)
        else
            request.range.sample = planned
        end
    end
    request.adjustments = args.adjustments

    local location
    local spec = {
        description = "Create range mask",
        build = function(entries)
            if planned then
                frame = ImageFrame.confirmInGate(planned, photo, map)
                if frame.warning then
                    context:warn(frame.warning)
                elseif request.range.samplePoint then
                    requirePin(request.range.sample, planned)
                end
            end
            location = MaskAddressing.place(photo, entries, RangeMaskGeometry.newComponent(request), request)
            return entries
        end,
    }
    local function write() return GuardedMaskWrite.apply(context, catalog, photo, spec) end
    local written
    if isDepth(args) then
        if context:timeLeft() < OPEN_AND_WRITE_SECONDS then
            Reply.refuse("too little time is left to open the photo in Develop and confirm the depth range")
        end
        spec.requirePhoto = DevelopSession.requireDevelopPhoto
        spec.readBackProblem = function(actual)
            local component = actual[location.entry].CorrectionMasks[location.component]
            if component.CorrectionRangeMask.LuminanceDepthSampleInfo == nil then return NO_DEPTH_MAP_PROBLEM end
        end
        written = DevelopSession.withPhoto(context, catalog, photo, write)
    else
        written = write()
    end

    local result = resultFor(photoId, written.entries, location, frame)
    result.new_mask = request.maskId == nil
    if copiedFrom ~= nil then
        result.copied_from = {
            photo_id = copiedFrom,
            mask_id = request.copy.maskId,
            tool_id = request.copy.toolId,
        }
    end
    Log.info(
        string.format(
            "Placed %s range mask %s in mask %s on photo %s",
            request.kind,
            result.tool_id,
            result.mask_id,
            photoId
        )
    )
    return result
end

return RangeMaskHandler
