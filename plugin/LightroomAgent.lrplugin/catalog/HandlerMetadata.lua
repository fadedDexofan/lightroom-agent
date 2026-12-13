local LrApplication = import "LrApplication"

local PluginLoader = require "PluginLoader"
local ImageFrame = PluginLoader.load "develop/ImageFrame"
local PhotoBatch = PluginLoader.load "catalog/PhotoBatch"
local PhotoRecord = PluginLoader.load "catalog/PhotoRecord"
local PhotoLookup = PluginLoader.load "catalog/PhotoLookup"
local PhotoWrites = PluginLoader.load "catalog/PhotoWrites"
local Log = PluginLoader.load "shared/Log"
local PathForms = PluginLoader.load "shared/PathForms"
local Reply = PluginLoader.load "shared/Reply"
local SavedSettingsBatch = PluginLoader.load "develop/SavedSettingsBatch"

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

function MetadataHandler.projectFocusSubjects(args, context)
    local catalog = LrApplication.activeCatalog()
    local ids = {}
    for index, source in ipairs(args.photos) do
        ids[index] = source.photo_id
    end
    local batch = PhotoBatch.run(context, catalog, {
        inputs = ids,
        progress = "Locating birds in saved frames",
        reserveSeconds = SavedSettingsBatch.REPLY_RESERVE_SECONDS,
        each = function(photo, entry)
            local source = args.photos[entry.index]
            local read
            catalog:withReadAccessDo(function()
                if PathForms.same(photo:getRawMetadata("path"), source.path) then
                    read = ImageFrame.readInGate(photo)
                end
            end)
            if not read then return { subject = { absent = "source_changed" } } end
            local frame = ImageFrame.of(read)
            if frame.storedSize.width ~= source.frame_size[1] or frame.storedSize.height ~= source.frame_size[2] then
                return { subject = { absent = "unregistered_crop" } }
            end
            local left, top, right, bottom = unpack(source.bounds)
            local bounds = { left = left, top = top, right = right, bottom = bottom }
            local eye = source.eye and { x = source.eye[1], y = source.eye[2] }
            local subject = ImageFrame.projectSubject(frame, bounds, eye)
            subject.stored_size = source.frame_size
            return { subject = subject }
        end,
    })
    local problem = #batch.remaining > 0 and context:isCanceled() and "cancelled" or nil
    return PhotoBatch.reply(batch, function(rows) return { results = rows } end, { problem = problem })
end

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

local LOCATION_FIELDS = {
    { arg = "sublocation", key = "location" },
    { arg = "city", key = "city" },
    { arg = "state_province", key = "stateProvince" },
    { arg = "country", key = "country" },
    { arg = "iso_country_code", key = "isoCountryCode" },
}

local function writeFields(args, context, title, fieldsTable)
    local changes = {}
    local fields = {}
    for _, field in ipairs(fieldsTable) do
        local value = args[field.arg]
        if value ~= nil then
            changes[#changes + 1] = { key = field.key, value = value }
            fields[#fields + 1] = field.arg
        end
    end

    return PhotoWrites.each(context, LrApplication.activeCatalog(), {
        photo_ids = args.photo_ids,
        title = title,
        data = { fields = fields },
        write = function(call)
            for _, change in ipairs(changes) do
                call("setRawMetadata", change.key, change.value)
            end
        end,
    })
end

function MetadataHandler.setLocation(args, context) return writeFields(args, context, "Set Location", LOCATION_FIELDS) end

function MetadataHandler.setMetadata(args, context) return writeFields(args, context, "Set Metadata", TEXT_FIELDS) end

return MetadataHandler
