local LrApplication = import "LrApplication"

local PluginLoader = require "PluginLoader"
local CatalogWrite = PluginLoader.load "catalog/CatalogWrite"
local PhotoLookup = PluginLoader.load "catalog/PhotoLookup"
local GradientGeometry = PluginLoader.load "masks/GradientGeometry"
local GuardedMaskWrite = PluginLoader.load "masks/GuardedMaskWrite"
local ImageFrame = PluginLoader.load "develop/ImageFrame"
local Log = PluginLoader.load "shared/Log"
local MaskAddressing = PluginLoader.load "masks/MaskAddressing"
local MaskFields = PluginLoader.load "masks/MaskFields"
local MaskTypes = PluginLoader.load "masks/MaskTypes"
local Reply = PluginLoader.load "shared/Reply"

local GradientMaskHandler = {}

local function placementFor(catalog, photo)
    local frame = ImageFrame.forPhoto(catalog, photo)
    return { frame = frame, storedAspect = frame.storedSize.width / frame.storedSize.height }
end

local function resultFor(context, photoId, entries, location, placement)
    local entry = entries[location.entry]
    local component = entry.CorrectionMasks[location.component]
    local shape, storedGeometry = GradientGeometry.geometryOf(component, placement.storedAspect)
    if not shape then
        Reply.refuse(
            string.format(
                "Tool %s is a %s mask, not a linear or radial gradient",
                tostring(component.MaskID),
                tostring(component.What)
            )
        )
    end
    local result = {
        photo_id = photoId,
        mask_id = tostring(entry.CorrectionID),
        tool_id = tostring(component.MaskID),
        shape = shape,
        mode = MaskTypes.operationOf(component),
    }
    local geometry = storedGeometry and GradientGeometry.toDisplayedFrame(shape, storedGeometry, placement.frame)
    result.geometry = MaskFields.toolValue(context, result, "geometry", geometry)
    return result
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
    local result = resultFor(context, photoId, written.entries, location, placement)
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

local function reshapeGradient(component, current, changes, placement)
    local shape = current.shape
    local merged = GradientGeometry.mergeChanges(shape, current.geometry, changes, current.mode)
    local stored = GradientGeometry.toStoredFrame(shape, merged, placement.frame)
    GradientGeometry.reshape(shape, component, stored, changes, placement.storedAspect)
end

function GradientMaskHandler.updateGradientMask(args, context)
    local request = GradientGeometry.parseUpdate(args)

    local catalog = LrApplication.activeCatalog()

    local photo = PhotoLookup.requireOne(catalog, args.photo_ids[1])

    local photoId = tostring(photo.localIdentifier)
    local placement = placementFor(catalog, photo)

    local location, failure
    local written = GuardedMaskWrite.apply(context, catalog, photo, {
        description = "Update gradient mask",
        build = function(entries)
            local entryIndex, componentIndex, component = MaskAddressing.tool(photo, entries, request.toolId)
            location = { entry = entryIndex, component = componentIndex }
            local current = resultFor(context, photoId, entries, location, placement)
            if current.unreadable then
                failure = current
                return CatalogWrite.NOTHING
            end
            reshapeGradient(component, current, request.changes, placement)
            local entry = entries[entryIndex]
            entry.CorrectionReferenceX = nil
            entry.CorrectionReferenceY = nil
            return entries
        end,
    })

    if failure then
        failure.reason = "Cannot reshape a gradient with unreadable stored geometry."
        return Reply.parts({ failed = { failure } })
    end
    if placement.frame.warning then context:warn(placement.frame.warning) end
    local result = resultFor(context, photoId, written.entries, location, placement)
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
