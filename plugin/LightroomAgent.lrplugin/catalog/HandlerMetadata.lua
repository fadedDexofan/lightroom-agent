local LrApplication = import "LrApplication"

local PluginLoader = require "PluginLoader"
local PhotoRecord = PluginLoader.load "catalog/PhotoRecord"
local PhotoLookup = PluginLoader.load "catalog/PhotoLookup"
local PhotoWrites = PluginLoader.load "catalog/PhotoWrites"
local Log = PluginLoader.load "shared/Log"
local Reply = PluginLoader.load "shared/Reply"

local MetadataHandler = {}

local TEXT_FIELDS = {
    { arg = "title", key = "title" },
    { arg = "caption", key = "caption" },
    { arg = "headline", key = "headline" },
    { arg = "creator", key = "creator" },
    { arg = "copyright", key = "copyright" },
    { arg = "rights_usage_terms", key = "rightsUsageTerms" },
    { arg = "copyright_info_url", key = "copyrightInfoUrl" },
    { arg = "creator_url", key = "creatorUrl" },
    { arg = "alt_text", key = "altTextAccessibility" },
    { arg = "extended_description", key = "extDescrAccessibility" },
}

function MetadataHandler.getPhotoMetadata(args)
    local catalog = LrApplication.activeCatalog()
    local resolved = PhotoLookup.resolveMany(catalog, args.photo_ids)

    local found, missing = {}, {}
    for _, entry in ipairs(resolved) do
        if entry.photo then
            found[#found + 1] = entry.photo
        else
            missing[#missing + 1] = entry.id
        end
    end
    local photos = #found > 0 and PhotoRecord.rows(catalog, found) or {}

    Log.info(string.format("Retrieved metadata for %d photos (%d ids not found)", #photos, #missing))
    return Reply.parts({
        data = #photos > 0 and { photos = photos } or nil,
        not_found = #missing > 0 and missing or nil,
    })
end

local FOCUS_SOURCE_KEYS = { "path", "orientation", "dateTimeOriginal", "isVirtualCopy", "masterPhoto" }

local function masterOf(values) return values.isVirtualCopy == true and values.masterPhoto or nil end

local function mastersOf(raw, entries)
    local masters, listed = {}, {}
    for _, entry in ipairs(entries) do
        local master = masterOf(raw[entry.photo])
        if master and not listed[master] then
            listed[master] = true
            masters[#masters + 1] = master
        end
    end
    return masters
end

function MetadataHandler.getFocusSources(args)
    local catalog = LrApplication.activeCatalog()
    local entries, notFound = PhotoLookup.resolveDistinct(catalog, args.photo_ids)
    local rows
    if #entries > 0 then
        local photos = {}
        for i, entry in ipairs(entries) do
            photos[i] = entry.photo
        end
        local raw = catalog:batchGetRawMetadata(photos, FOCUS_SOURCE_KEYS)
        local masters = mastersOf(raw, entries)
        local masterValues = #masters > 0 and catalog:batchGetRawMetadata(masters, { "orientation" }) or {}
        rows = {}
        for i, entry in ipairs(entries) do
            local values = raw[entry.photo]
            local master = masterOf(values)
            local orientation = values.orientation
            if master then orientation = masterValues[master].orientation end
            rows[i] = {
                input = entry.id,
                photo_id = tostring(entry.photo.localIdentifier),
                path = values.path,
                orientation = orientation,
                capture_seconds = values.dateTimeOriginal,
                master_photo_id = master and tostring(master.localIdentifier) or nil,
            }
        end
    end
    return Reply.parts({
        data = rows and { photos = rows },
        not_found = #notFound > 0 and notFound or nil,
    })
end

-- Writes a GPS position (decimal degrees) to photos, replacing any position
-- they already have. Altitude is only touched when given or cleared.
function MetadataHandler.setGps(args, context)
    local clearAltitude = args.clear_altitude == true

    return PhotoWrites.each(context, LrApplication.activeCatalog(), {
        photo_ids = args.photo_ids,
        title = "Set GPS",
        write = function(call)
            call("setRawMetadata", "gps", { latitude = args.latitude, longitude = args.longitude })
            if args.altitude ~= nil then
                call("setRawMetadata", "gpsAltitude", args.altitude)
            elseif clearAltitude then
                call("setRawMetadata", "gpsAltitude", nil)
            end
        end,
    })
end

-- "Sublocation" is the SDK `location` field.
local LOCATION_FIELDS = {
    { arg = "sublocation", key = "location" },
    { arg = "city", key = "city" },
    { arg = "state_province", key = "stateProvince" },
    { arg = "country", key = "country" },
    { arg = "iso_country_code", key = "isoCountryCode" },
}

-- Writes the IPTC location fields of photos. Fields left out are unchanged;
-- an empty string clears a field. GPS is set_gps's job and is not touched.
function MetadataHandler.setLocation(args, context)
    local changes = {}
    for _, field in ipairs(LOCATION_FIELDS) do
        local value = args[field.arg]
        if value ~= nil then
            -- An empty string is passed through: it is what clears the
            -- field. Lightroom stores nil on these fields as the text "nil".
            changes[#changes + 1] = { arg = field.arg, key = field.key, value = value }
        end
    end
    local fields = {}
    for i, change in ipairs(changes) do
        fields[i] = change.arg
    end

    return PhotoWrites.each(context, LrApplication.activeCatalog(), {
        photo_ids = args.photo_ids,
        title = "Set Location",
        data = { fields = fields },
        write = function(call)
            for _, change in ipairs(changes) do
                call("setRawMetadata", change.key, change.value)
            end
        end,
    })
end

-- Writes IPTC description and rights fields of photos. Fields left out are
-- unchanged; an empty string clears a field. Copyright status is left out on
-- purpose: Lightroom accepted "copyrighted" for copyrightState but rolled the
-- whole write back for "unknown" and "public domain", after reporting success.
function MetadataHandler.setMetadata(args, context)
    local changes = {}
    local fields = {}
    for _, field in ipairs(TEXT_FIELDS) do
        local value = args[field.arg]
        if value ~= nil then
            -- An empty string is passed through: it is what clears the
            -- field. Lightroom stores nil on these fields as the text "nil".
            changes[#changes + 1] = { key = field.key, value = value }
            fields[#fields + 1] = field.arg
        end
    end

    return PhotoWrites.each(context, LrApplication.activeCatalog(), {
        photo_ids = args.photo_ids,
        title = "Set Metadata",
        data = { fields = fields },
        write = function(call)
            for _, change in ipairs(changes) do
                call("setRawMetadata", change.key, change.value)
            end
        end,
    })
end

return MetadataHandler
