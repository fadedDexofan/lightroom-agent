local LrApplication = import "LrApplication"

local PluginLoader = require "PluginLoader"
local PhotoLookup = PluginLoader.load "catalog/PhotoLookup"
local BrushStrokes = PluginLoader.load "masks/BrushStrokes"
local GuardedMaskWrite = PluginLoader.load "masks/GuardedMaskWrite"
local ImageFrame = PluginLoader.load "develop/ImageFrame"
local Log = PluginLoader.load "shared/Log"
local MaskAddressing = PluginLoader.load "masks/MaskAddressing"
local PhotoRecord = PluginLoader.load "catalog/PhotoRecord"
local Reply = PluginLoader.load "shared/Reply"

local BrushMaskHandler = {}

local function resultFor(photoId, entries, location, strokesAdded)
    local entry = entries[location.entry]
    local component = entry.CorrectionMasks[location.component]
    return {
        photo_id = photoId,
        mask_id = tostring(entry.CorrectionID),
        tool_id = tostring(component.MaskID),
        strokes_added = strokesAdded,
        stroke_count = #component.Masks,
    }
end

local function placeBrush(photo, entries, strokes, args)
    return MaskAddressing.place(photo, entries, BrushStrokes.newAggregate(strokes), {
        maskId = args.mask_id,
        name = args.name,
        adjustments = args.adjustments,
    })
end

local function appendToBrush(photo, entries, strokes, args)
    local entryIndex, componentIndex, component = MaskAddressing.tool(photo, entries, args.tool_id)
    if not BrushStrokes.isBrush(component) then
        Reply.refuse(string.format("Tool %s is a %s mask, not a brush", args.tool_id, tostring(component.What)))
    end
    BrushStrokes.appendStrokes(component, strokes)
    return { entry = entryIndex, component = componentIndex }
end

local function paint(args, context, description, place)
    local strokes = BrushStrokes.parseStrokes(args.strokes)
    local catalog = LrApplication.activeCatalog()
    local photo = PhotoLookup.requireOne(catalog, args.photo_ids[1])
    local function map(frame) return BrushStrokes.toStoredFrame(strokes, frame) end
    local planned = map(ImageFrame.forPhoto(catalog, photo))
    BrushStrokes.requirePaintableStrokes(planned)

    local location, frame
    local written = GuardedMaskWrite.apply(context, catalog, photo, {
        description = description,
        build = function(entries)
            frame = ImageFrame.confirmInGate(planned, photo, map)
            location = place(photo, entries, planned, args)
            return entries
        end,
    })
    if frame.warning then context:warn(frame.warning) end
    return resultFor(PhotoRecord.idOf(photo), written.entries, location, #strokes)
end

function BrushMaskHandler.createBrushMask(args, context)
    local result = paint(args, context, "Create brush mask", placeBrush)
    result.new_mask = args.mask_id == nil
    Log.info(
        string.format(
            "Painted %d brush stroke(s) as tool %s in mask %s on photo %s",
            result.strokes_added,
            result.tool_id,
            result.mask_id,
            result.photo_id
        )
    )
    return result
end

function BrushMaskHandler.addBrushStrokes(args, context)
    local result = paint(args, context, "Add brush strokes", appendToBrush)
    Log.info(
        string.format(
            "Added %d brush stroke(s) to tool %s in mask %s on photo %s",
            result.strokes_added,
            result.tool_id,
            result.mask_id,
            result.photo_id
        )
    )
    return result
end

return BrushMaskHandler
