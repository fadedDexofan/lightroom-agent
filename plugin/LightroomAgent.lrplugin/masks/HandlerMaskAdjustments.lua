local LrApplication = import "LrApplication"

local PluginLoader = require "PluginLoader"
local PhotoLookup = PluginLoader.load "catalog/PhotoLookup"
local Log = PluginLoader.load "shared/Log"
local MaskValues = PluginLoader.load "masks/MaskValues"
local PhotoRecord = PluginLoader.load "catalog/PhotoRecord"

local MaskAdjustmentsHandler = {}

function MaskAdjustmentsHandler.setMaskAdjustments(args, context)
    local maskId = args.mask_id
    local catalog = LrApplication.activeCatalog()
    local photo = PhotoLookup.requireOne(catalog, args.photo_ids[1])
    local photoId = PhotoRecord.idOf(photo)

    local result = MaskValues.write(context, catalog, photo, maskId, { adjustments = args.adjustments })

    local adjustments, changed, unchanged = MaskValues.changes(result, "adjustments", args.adjustments, "slider")

    Log.info(
        string.format(
            "Mask %s on photo %s: %d sliders changed, %d already at the value",
            maskId,
            photoId,
            #changed,
            #unchanged
        )
    )

    return { photo_id = photoId, mask_id = maskId, adjustments = adjustments, changed = changed, unchanged = unchanged }
end

return MaskAdjustmentsHandler
