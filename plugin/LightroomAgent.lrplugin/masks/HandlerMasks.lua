local LrApplication = import "LrApplication"
local LrTasks = import "LrTasks"

local PluginLoader = require "PluginLoader"
local AIMaskData = PluginLoader.load "masks/AIMaskData"
local AiMaskParts = PluginLoader.load "masks/AiMaskParts"
local BrushStrokes = PluginLoader.load "masks/BrushStrokes"
local DevelopReadBack = PluginLoader.load "develop/DevelopReadBack"
local GradientGeometry = PluginLoader.load "masks/GradientGeometry"
local ImageFrame = PluginLoader.load "develop/ImageFrame"
local Log = PluginLoader.load "shared/Log"
local MaskFields = PluginLoader.load "masks/MaskFields"
local MaskTypes = PluginLoader.load "masks/MaskTypes"
local PhotoLookup = PluginLoader.load "catalog/PhotoLookup"
local PhotoRecord = PluginLoader.load "catalog/PhotoRecord"
local RangeMaskGeometry = PluginLoader.load "masks/RangeMaskGeometry"
local Reply = PluginLoader.load "shared/Reply"
local SavedSettingsBatch = PluginLoader.load "develop/SavedSettingsBatch"

local MaskHandler = {}

local AI_SELECTION = "aiSelection"
local BRUSH = "brush"
local RANGE = "rangeMask"
local TYPE_OF_GRADIENT_SHAPE = { linear = "gradient", radial = "radialGradient" }

local function frameOf(context, catalog, photo)
    local ok, frame = LrTasks.pcall(ImageFrame.forPhoto, catalog, photo)
    if not ok then
        context:warn(
            string.format(
                "The colour samples of photo %s could not be placed, so colour ranges are listed"
                    .. " without range: %s",
                PhotoRecord.idOf(photo),
                Reply.messageOf(frame)
            )
        )
        return nil
    end
    if frame.warning then context:warn(frame.warning) end
    return frame
end

local function toolOf(component)
    local tool = { id = component.MaskID }
    local name, part = MaskTypes.nameOf(component), AiMaskParts.partOf(component)
    local shape, range = GradientGeometry.shapeOf(component), RangeMaskGeometry.kindOf(component)
    if name ~= nil then
        tool.type, tool.subtype = AI_SELECTION, name
    elseif part ~= nil then
        tool.type, tool.subtype, tool.part = AI_SELECTION, part.kind, part.name
    elseif BrushStrokes.isBrush(component) then
        tool.type = BRUSH
    elseif shape ~= nil then
        tool.type = TYPE_OF_GRADIENT_SHAPE[shape]
    elseif range ~= nil then
        tool.type, tool.subtype = RANGE, range
    else
        tool.type = component.What
    end
    return tool
end

local function masksOf(settings, describe)
    local entries = settings.MaskGroupBasedCorrections or {}
    local masks = {}
    for index = #entries, 1, -1 do
        local entry = entries[index]
        local tools = {}
        for _, component in ipairs(entry.CorrectionMasks or {}) do
            local tool = toolOf(component)
            describe(tool, component)
            tools[#tools + 1] = tool
        end
        masks[#masks + 1] = {
            id = entry.CorrectionID,
            name = entry.CorrectionName,
            hidden = entry.CorrectionActive == false,
            tools = tools,
        }
    end
    return masks
end

local function addState(tool, component)
    if component.What ~= AIMaskData.KIND then return end
    tool.state = AIMaskData.componentState(component)
    if tool.state == "failed" then tool.error_reason = component.ErrorReason end
end

function MaskHandler.getMaskStatus(args, context)
    return SavedSettingsBatch.run(context, LrApplication.activeCatalog(), {
        inputs = args.photo_ids,
        field = "results",
        project = function(reading) return { masks = masksOf(reading.settings, addState) } end,
        tooLarge = "The mask status of this photo takes %d bytes, over the %d-byte limit",
    })
end

function MaskHandler.listMasks(args, context)
    local catalog = LrApplication.activeCatalog()
    local photo = PhotoLookup.requireOne(catalog, args.photo_ids[1])
    local photoId = PhotoRecord.idOf(photo)
    local read, frame = false, nil
    local masks = masksOf(DevelopReadBack.readIn(catalog, photo).settings, function(tool, component)
        tool.operation = MaskTypes.operationOf(component)
        tool.inverted = MaskTypes.invertedOf(component)
        if tool.type ~= RANGE then return end
        if tool.subtype == RangeMaskGeometry.COLOR then
            if not read then
                read, frame = true, frameOf(context, catalog, photo)
            end
            if not frame then return end
        end
        local _, range = RangeMaskGeometry.rangeOf(component, frame)
        tool.range = MaskFields.toolValue(context, tool, "range", range)
    end)
    Log.info(string.format("Listed %d masks on photo %s", #masks, photoId))
    return { photo_id = photoId, count = #masks, masks = masks }
end

return MaskHandler
