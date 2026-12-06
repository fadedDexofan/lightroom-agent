local LrApplication = import "LrApplication"

local PluginLoader = require "PluginLoader"
local PhotoLookup = PluginLoader.load "catalog/PhotoLookup"
local GradientGeometry = PluginLoader.load "masks/GradientGeometry"
local GuardedMaskWrite = PluginLoader.load "masks/GuardedMaskWrite"
local ImageFrame = PluginLoader.load "develop/ImageFrame"
local Log = PluginLoader.load "shared/Log"
local MaskAddressing = PluginLoader.load "masks/MaskAddressing"
local MaskTypes = PluginLoader.load "masks/MaskTypes"
local Reply = PluginLoader.load "shared/Reply"

local GradientMaskHandler = {}

local function placementFor(catalog, photo)
    local frame = ImageFrame.forPhoto(catalog, photo)
    return { frame = frame, storedAspect = frame.storedSize.width / frame.storedSize.height }
end

local function resultFor(photoId, entries, location, placement)
    local entry = entries[location.entry]
    local component = entry.CorrectionMasks[location.component]
    local storedShape, storedGeometry = GradientGeometry.geometryOf(component, placement.storedAspect)
    local shape = storedShape
    local geometry = GradientGeometry.toDisplayedFrame(storedShape, storedGeometry, placement.frame)
    return {
        photo_id = photoId,
        mask_id = tostring(entry.CorrectionID),
        tool_id = tostring(component.MaskID),
        shape = shape,
        mode = MaskTypes.operationOf(component),
        geometry = geometry,
    }
end

local function newGradient(request, placement)
    local storedGeometry = GradientGeometry.toStoredFrame(request.shape, request.geometry, placement.frame)
    return GradientGeometry.newComponent(request.shape, storedGeometry, request.mode, placement.storedAspect)
end

function GradientMaskHandler.createGradientMask(args, context)
    local request = GradientGeometry.parseCreate(args)
    request.adjustments = args.adjustments

    local catalog = LrApplication.activeCatalog()

    local photo = PhotoLookup.requireOne(catalog, args.photo_ids[1])

    local photoId = tostring(photo.localIdentifier)
    local placement = placementFor(catalog, photo)

    local location
    local written = GuardedMaskWrite.apply(context, catalog, photo, {
        description = "Create gradient mask",
        build = function(entries)
            location = MaskAddressing.place(photo, entries, newGradient(request, placement), request)
            return entries
        end,
    })

    if placement.frame.warning then context:warn(placement.frame.warning) end
    local result = resultFor(photoId, written.entries, location, placement)
    result.new_mask = request.maskId == nil
    Log.info(
        string.format(
            "Placed %s gradient %s in mask %s on photo %s",
            request.shape,
            result.tool_id,
            result.mask_id,
            photoId
        )
    )
    return result
end

local function reshapeGradient(photo, entries, request, placement)
    local entryIndex, componentIndex, component = MaskAddressing.tool(photo, entries, request.toolId)
    local shape, storedGeometry = GradientGeometry.geometryOf(component, placement.storedAspect)
    if not shape then
        Reply.refuse(
            string.format(
                "Tool %s is a %s mask, not a linear or radial gradient",
                request.toolId,
                tostring(component.What)
            )
        )
    end
    local displayedGeometry = GradientGeometry.toDisplayedFrame(shape, storedGeometry, placement.frame)
    local merged =
        GradientGeometry.mergeChanges(shape, displayedGeometry, request.changes, MaskTypes.operationOf(component))
    local storedMerged = GradientGeometry.toStoredFrame(shape, merged, placement.frame)
    GradientGeometry.reshape(shape, component, storedMerged, request.changes, placement.storedAspect)
    local entry = entries[entryIndex]
    entry.CorrectionReferenceX = nil
    entry.CorrectionReferenceY = nil
    return { entry = entryIndex, component = componentIndex, shape = shape }
end

function GradientMaskHandler.updateGradientMask(args, context)
    local request = GradientGeometry.parseUpdate(args)

    local catalog = LrApplication.activeCatalog()

    local photo = PhotoLookup.requireOne(catalog, args.photo_ids[1])

    local photoId = tostring(photo.localIdentifier)
    local placement = placementFor(catalog, photo)

    local location
    local written = GuardedMaskWrite.apply(context, catalog, photo, {
        description = "Update gradient mask",
        build = function(entries)
            location = reshapeGradient(photo, entries, request, placement)
            return entries
        end,
    })

    if placement.frame.warning then context:warn(placement.frame.warning) end
    local result = resultFor(photoId, written.entries, location, placement)
    Log.info(
        string.format(
            "Reshaped %s gradient %s in mask %s on photo %s",
            result.shape,
            result.tool_id,
            result.mask_id,
            photoId
        )
    )
    return result
end

return GradientMaskHandler
