local LrApplication = import "LrApplication"

local PluginLoader = require "PluginLoader"
local AIMaskCompute = PluginLoader.load "masks/AIMaskCompute"
local Log = PluginLoader.load "shared/Log"
local MaskAddressing = PluginLoader.load "masks/MaskAddressing"
local MaskTypes = PluginLoader.load "masks/MaskTypes"
local PhotoLookup = PluginLoader.load "catalog/PhotoLookup"
local PhotoRecord = PluginLoader.load "catalog/PhotoRecord"

local MaskCombineHandler = {}

local VERB_OF_OPERATION = {
    add = "add to",
    subtract = "subtract from",
    intersect = "intersect with",
}
local HISTORY_STEP_OF_OPERATION = {
    add = "Add to Mask",
    subtract = "Subtract from Mask",
    intersect = "Intersect with Mask",
}

function MaskCombineHandler.combineMask(args, context)
    local maskId = tostring(args.mask_id)
    local operation, typeName = args.operation, args.type
    local catalog = LrApplication.activeCatalog()
    local photo = PhotoLookup.requireOne(catalog, args.photo_ids[1])
    local photoId = PhotoRecord.idOf(photo)

    local verb = VERB_OF_OPERATION[operation]
    local result = AIMaskCompute.run(context, catalog, photo, {
        description = HISTORY_STEP_OF_OPERATION[operation],
        subject = string.format("the %s to %s mask %s", typeName, verb, maskId),
        target = maskId,
        expected = 1,
        build = function(entries)
            local _, entry = MaskAddressing.mask(photo, entries, maskId)
            entry.CorrectionMasks[#entry.CorrectionMasks + 1] = MaskTypes.component(typeName, operation)
            return entries
        end,
    })
    local toolId = tostring(result.components[1].MaskID)

    Log.info(
        string.format(
            "Combined mask %s on photo %s (%s %s) -> component %s",
            maskId,
            photoId,
            operation,
            typeName,
            toolId
        )
    )

    return { photo_id = photoId, mask_id = maskId, operation = operation, type = typeName, tool_id = toolId }
end

return MaskCombineHandler
