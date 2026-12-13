local PluginLoader = require "PluginLoader"
local BrushStrokes = PluginLoader.load "masks/BrushStrokes"
local Reply = PluginLoader.load "shared/Reply"

local SpotFormats = {}

SpotFormats.ELLIPSE = "Mask/Ellipse"

function SpotFormats.firstMaskOf(entry)
    local masks = type(entry) == "table" and entry.Masks
    return type(masks) == "table" and type(masks[1]) == "table" and masks[1] or nil
end

function SpotFormats.shapeOf(entry)
    local mask = SpotFormats.firstMaskOf(entry)
    if not mask then return nil end
    if mask.What == SpotFormats.ELLIPSE and type(mask.SizeX) == "number" and mask.SizeX == mask.SizeY then
        return "circle", mask
    end
    if mask.What == BrushStrokes.PAINT_WHAT and type(mask.Radius) == "number" and type(mask.Dabs) == "table" then
        return "stroke", mask
    end
    return nil
end

local OPERATIONS = { "heal", "remove", "generative_remove" }
local NAMES = { heal = "heal", remove = "remove", generative_remove = "generative remove" }
local SERVED = {
    RAW = { heal = true, remove = true, generative_remove = true },
    DNG = { heal = true, remove = true, generative_remove = true },
    JPG = { heal = true },
}
local ADMISSION = { DNG = "whole_format" }

local function formatOf(catalog, photo)
    local format
    catalog:withReadAccessDo(function() format = photo:getRawMetadata("fileFormat") end)
    return format
end

local function refusalOf(format, operation)
    if SERVED[format] and SERVED[format][operation] then return nil end
    return string.format(
        "A %s spot on a photo of format %s was not tested; create_spot writes a Heal on camera raw, DNG and JPEG"
            .. " photos and a Remove, generative or not, on camera raw and DNG photos",
        NAMES[operation],
        tostring(format)
    )
end

function SpotFormats.of(catalog, photo)
    local format = formatOf(catalog, photo)
    local operations = {}
    for _, operation in ipairs(OPERATIONS) do
        local reason = refusalOf(format, operation)
        operations[operation] = reason == nil and { eligible = true } or { eligible = false, reason = reason }
    end
    return { file_format = format, dng_admission = ADMISSION[format], operations = operations }
end

function SpotFormats.requireServed(catalog, photo, request)
    local operation = request.generative and "generative_remove" or request.type
    local reason = refusalOf(formatOf(catalog, photo), operation)
    if reason ~= nil then Reply.refuse(reason) end
end

return SpotFormats
