local LrApplication = import "LrApplication"

local PluginLoader = require "PluginLoader"
local PhotoLookup = PluginLoader.load "catalog/PhotoLookup"
local Log = PluginLoader.load "shared/Log"
local MaskValues = PluginLoader.load "masks/MaskValues"

local MaskCurvesHandler = {}

function MaskCurvesHandler.setMaskCurves(args, context)
    local maskId = args.mask_id
    local catalog = LrApplication.activeCatalog()
    local photo = PhotoLookup.requireOne(catalog, args.photo_ids[1])
    local photoId = tostring(photo.localIdentifier)

    local result = MaskValues.write(context, catalog, photo, maskId, { curves = args.curves })

    local curves, changed, unchanged = MaskValues.changes(result, "curves", args.curves, "channel")

    Log.info(
        string.format(
            "Mask %s on photo %s: %d curves changed, %d already at the value",
            maskId,
            photoId,
            #changed,
            #unchanged
        )
    )

    return { photo_id = photoId, mask_id = maskId, curves = curves, changed = changed, unchanged = unchanged }
end

return MaskCurvesHandler
