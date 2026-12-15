local LrApplication = import "LrApplication"

local PluginLoader = require "PluginLoader"
local GuardedMaskWrite = PluginLoader.load "masks/GuardedMaskWrite"
local MaskWriteAdmission = PluginLoader.load "masks/MaskWriteAdmission"
local PhotoLookup = PluginLoader.load "catalog/PhotoLookup"
local PhotoRecord = PluginLoader.load "catalog/PhotoRecord"
local SpotFormats = PluginLoader.load "spots/SpotFormats"

local HandlerMaskAdmission = {}

local function photoAdmission(catalog, photoId, status)
    local photo = PhotoLookup.requireOne(catalog, photoId)
    local state = GuardedMaskWrite.inspect(catalog, photo)
    local decision = MaskWriteAdmission.decide(status, state.process_version, "masks")
    local spots = MaskWriteAdmission.decide(status, state.process_version, "spots")
    local strokes = MaskWriteAdmission.decide(status, state.process_version, "strokes")
    local formats = SpotFormats.of(catalog, photo)
    return {
        photo_id = PhotoRecord.idOf(photo),
        process_version = state.process_version,
        mask_count = state.mask_count,
        schema_problems = state.schema_problems,
        admitted = decision.admitted,
        reason = decision.reason,
        spots = {
            admitted = spots.admitted,
            reason = spots.reason,
            stroke_admitted = strokes.admitted,
            stroke_reason = strokes.reason,
            file_format = formats.file_format,
            dng_admission = formats.dng_admission,
            operations = formats.operations,
        },
    }
end

function HandlerMaskAdmission.get(args)
    local photoId = args.photo_ids and args.photo_ids[1]
    local catalog = LrApplication.activeCatalog()
    local status = MaskWriteAdmission.status(catalog)
    local result = {
        admitted = status.admitted,
        reason = status.reason,
        running = status.running,
        certified = status.certified,
        throwaway_catalog = status.throwaway_catalog,
        certification_file = status.certification_file,
    }
    if photoId ~= nil then result.photo = photoAdmission(catalog, photoId, status) end
    return result
end

return HandlerMaskAdmission
