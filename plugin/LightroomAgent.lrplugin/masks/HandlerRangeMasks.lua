local LrApplication = import "LrApplication"

local PluginLoader = require "PluginLoader"
local PhotoLookup = PluginLoader.load "catalog/PhotoLookup"
local GuardedMaskWrite = PluginLoader.load "masks/GuardedMaskWrite"
local ImageFrame = PluginLoader.load "develop/ImageFrame"
local Log = PluginLoader.load "shared/Log"
local MaskAddressing = PluginLoader.load "masks/MaskAddressing"
local MaskTypes = PluginLoader.load "masks/MaskTypes"
local RangeMaskGeometry = PluginLoader.load "masks/RangeMaskGeometry"
local Reply = PluginLoader.load "shared/Reply"

local RangeMaskHandler = {}

local NO_DEPTH_MAP_PROBLEM = "Lightroom found no depth map on this photo, so a depth range would select nothing;"
    .. " depth range needs device depth such as an iPhone Portrait HEIC"

local function problemUnlessDepthMapFound(kind, component)
    if kind ~= "depth" or component.CorrectionRangeMask.LuminanceDepthSampleInfo ~= nil then return nil end
    return NO_DEPTH_MAP_PROBLEM
end

local function sourceComponent(photo, entries, copy)
    local maskIndex = GuardedMaskWrite.findCorrection(entries, copy.maskId)
    local entryIndex, _, component = GuardedMaskWrite.findComponent(entries, copy.toolId)
    if entryIndex ~= maskIndex then
        Reply.refuse(
            string.format(
                "copy_sample_from: tool %s is not in mask %s on photo %s",
                copy.toolId,
                copy.maskId,
                tostring(photo.localIdentifier)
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
    local sourcePhotoId = tostring(sourcePhoto.localIdentifier)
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
    local component = sourceComponent(sourcePhoto, sourceEntries, copy)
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

local function resultFor(photoId, entries, location, frame)
    local entry = entries[location.entry]
    local component = entry.CorrectionMasks[location.component]
    local kind, range = RangeMaskGeometry.rangeOf(component, frame)
    local result = {
        photo_id = photoId,
        mask_id = tostring(entry.CorrectionID),
        tool_id = tostring(component.MaskID),
        type = kind,
        mode = MaskTypes.operationOf(component),
        invert = MaskTypes.polarityOf(component),
    }
    if kind ~= nil then result[kind] = range end
    return result
end

function RangeMaskHandler.createRangeMask(args, context)
    local displayedRequest = RangeMaskGeometry.parseCreate(args)

    local catalog = LrApplication.activeCatalog()

    local photo = PhotoLookup.requireOne(catalog, args.photo_ids[1])

    local photoId = tostring(photo.localIdentifier)
    local copiedFrom
    if displayedRequest.copy ~= nil then
        copiedFrom = resolveCopiedSample(catalog, photo, photoId, displayedRequest, context)
    end
    local frame = ImageFrame.forPhoto(catalog, photo)
    if displayedRequest.kind == "color" and frame.warning then context:warn(frame.warning) end
    local request = RangeMaskGeometry.toStoredFrame(displayedRequest, frame)
    request.adjustments = args.adjustments

    local location
    local written = GuardedMaskWrite.apply(context, catalog, photo, {
        description = "Create range mask",
        build = function(entries)
            location = MaskAddressing.place(photo, entries, RangeMaskGeometry.newComponent(request), request)
            return entries
        end,
        readBackProblem = function(actual)
            return problemUnlessDepthMapFound(request.kind, actual[location.entry].CorrectionMasks[location.component])
        end,
    })

    local result = resultFor(photoId, written.entries, location, frame)
    result.new_mask = request.maskId == nil
    if copiedFrom ~= nil then
        result.copied_from = {
            photo_id = copiedFrom,
            mask_id = displayedRequest.copy.maskId,
            tool_id = displayedRequest.copy.toolId,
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
