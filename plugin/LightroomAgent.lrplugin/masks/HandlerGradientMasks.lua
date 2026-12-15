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
local PhotoRecord = PluginLoader.load "catalog/PhotoRecord"
local Reply = PluginLoader.load "shared/Reply"

local GradientMaskHandler = {}

local function aspectOf(frame) return frame.storedSize.width / frame.storedSize.height end

local function resultFor(context, photoId, entries, location, frame)
    local entry = entries[location.entry]
    local component = entry.CorrectionMasks[location.component]
    local storedShape, storedGeometry = GradientGeometry.geometryOf(component, aspectOf(frame))
    local result = {
        photo_id = photoId,
        mask_id = tostring(entry.CorrectionID),
        tool_id = tostring(component.MaskID),
        shape = storedShape,
        mode = MaskTypes.operationOf(component),
    }
    local geometry = storedGeometry and GradientGeometry.toDisplayedFrame(storedShape, storedGeometry, frame)
    result.geometry = MaskFields.toolValue(context, result, "geometry", geometry)
    return result
end

local function writeGradient(args, context, description, geometry, place)
    local catalog = LrApplication.activeCatalog()
    local photo = PhotoLookup.requireOne(catalog, args.photo_ids[1])
    local photoId = PhotoRecord.idOf(photo)
    local function map(frame) return GradientGeometry.toStoredFrame(geometry, frame) end
    local original = ImageFrame.forPhoto(catalog, photo)
    local planned = map(original)

    local location, frame, failure
    local written = GuardedMaskWrite.apply(context, catalog, photo, {
        description = description,
        build = function(entries)
            frame = ImageFrame.confirmInGate(planned, photo, map)
            local unreadable
            location, unreadable = place(photo, entries, frame, planned, original)
            if unreadable then
                failure = resultFor(context, photoId, entries, location, frame)
                return CatalogWrite.NOTHING
            end
            return entries
        end,
    })
    if failure then return nil, failure end
    if frame.warning then context:warn(frame.warning) end
    return resultFor(context, photoId, written.entries, location, frame)
end

function GradientMaskHandler.createGradientMask(args, context)
    local request = GradientGeometry.parseCreate(args)
    request.adjustments = args.adjustments
    local result = writeGradient(
        args,
        context,
        "Create gradient mask",
        request.geometry,
        function(photo, entries, frame, stored)
            local component = GradientGeometry.newComponent(request.shape, stored, request.mode, aspectOf(frame))
            return MaskAddressing.place(photo, entries, component, request)
        end
    )
    result.new_mask = request.maskId == nil
    Log.info(
        string.format(
            "Placed %s gradient %s in mask %s on photo %s",
            request.shape,
            result.tool_id,
            result.mask_id,
            result.photo_id
        )
    )
    return result
end

local function reshapeGradient(photo, entries, request, frame, planned, original)
    local entryIndex, componentIndex, component = MaskAddressing.tool(photo, entries, request.toolId)
    local location = { entry = entryIndex, component = componentIndex }
    local shape, storedGeometry = GradientGeometry.geometryOf(component, aspectOf(frame))
    if not shape then
        Reply.refuse(
            string.format(
                "Tool %s is a %s mask, not a linear or radial gradient",
                request.toolId,
                tostring(component.What)
            )
        )
    end
    if not storedGeometry then return location, true end
    local storedMerged
    if shape == "radial" and not planned.rotation and (planned.width or planned.height) then
        storedMerged = GradientGeometry.storedResize(component, planned, frame)
        ImageFrame.requireSameMapping(GradientGeometry.storedResize(component, planned, original), storedMerged)
    else
        local displayed = GradientGeometry.toDisplayedFrame(shape, storedGeometry, frame)
        local merged =
            GradientGeometry.mergeChanges(shape, displayed, request.changes, MaskTypes.operationOf(component))
        storedMerged = GradientGeometry.toStoredFrame(merged, frame)
    end
    GradientGeometry.reshape(shape, component, storedMerged, request.changes, aspectOf(frame))
    local entry = entries[entryIndex]
    entry.CorrectionReferenceX = nil
    entry.CorrectionReferenceY = nil
    return location
end

function GradientMaskHandler.updateGradientMask(args, context)
    local request = GradientGeometry.parseUpdate(args)
    local result, failure = writeGradient(
        args,
        context,
        "Update gradient mask",
        request.changes,
        function(photo, entries, frame, planned, original)
            return reshapeGradient(photo, entries, request, frame, planned, original)
        end
    )
    if failure then
        failure.reason = "Cannot reshape a gradient with unreadable stored geometry."
        return Reply.parts({ failed = { failure } })
    end
    Log.info(
        string.format(
            "Reshaped %s gradient %s in mask %s on photo %s",
            result.shape,
            result.tool_id,
            result.mask_id,
            result.photo_id
        )
    )
    return result
end

return GradientMaskHandler
