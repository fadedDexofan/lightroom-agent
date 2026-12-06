local LrApplication = import "LrApplication"

local PluginLoader = require "PluginLoader"
local PhotoLookup = PluginLoader.load "catalog/PhotoLookup"
local JsonValue = PluginLoader.load "shared/JsonValue"
local Log = PluginLoader.load "shared/Log"
local MaskCurves = PluginLoader.load "masks/MaskCurves"
local MaskValues = PluginLoader.load "masks/MaskValues"

local MaskCurvesHandler = {}

function MaskCurvesHandler.setMaskCurves(args, context)
    local maskId = args.mask_id
    local catalog = LrApplication.activeCatalog()
    local photo = PhotoLookup.requireOne(catalog, args.photo_ids[1])
    local photoId = tostring(photo.localIdentifier)

    local result = MaskValues.write(context, catalog, photo, maskId, { curves = args.curves })

    local curves, changed, unchanged = {}, {}, {}
    for _, channel in ipairs(MaskCurves.channels) do
        if args.curves[channel.name] ~= nil then
            local from, to = result.before.curves[channel.name], result.after.curves[channel.name]
            curves[channel.name] = to
            if JsonValue.equal(from, to) then
                unchanged[#unchanged + 1] = channel.name
            else
                changed[#changed + 1] = { channel = channel.name, from = from, to = to }
            end
        end
    end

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
