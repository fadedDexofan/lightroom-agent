local PluginLoader = require "PluginLoader"
local PhotoId = PluginLoader.load "catalog/PhotoId"
local KeywordTree = PluginLoader.load "catalog/KeywordTree"
local PhotoMarks = PluginLoader.load "catalog/PhotoMarks"
local PhotoStack = PluginLoader.load "catalog/PhotoStack"

local PhotoRecord = {}

local CAPTURE_TIME_KEY = "dateTimeOriginalISO8601"
local RAW_KEYS = PhotoStack.withRawKeys(PhotoMarks.withRawKeys({
    "uuid",
    "path",
    "fileFormat",
    "isVirtualCopy",
    "masterPhoto",
    "virtualCopies",
    "stackInFolderMembers",
    "altTextAccessibility",
    "extDescrAccessibility",
    CAPTURE_TIME_KEY,
    "dimensions",
    "croppedDimensions",
    "keywords",
    "gps",
    "gpsAltitude",
}))
local FORMATTED_KEYS = {
    "fileName",
    "fileSize",
    "copyName",
    "title",
    "caption",
    "headline",
    "dateTimeOriginal",
    "dateTimeDigitized",
    "cameraMake",
    "cameraModel",
    "cameraSerialNumber",
    "lens",
    "isoSpeedRating",
    "focalLength",
    "focalLength35mm",
    "aperture",
    "shutterSpeed",
    "exposureBias",
    "exposureProgram",
    "meteringMode",
    "flash",
    "artist",
    "software",
    "creator",
    "copyright",
    "copyrightState",
    "rightsUsageTerms",
    "copyrightInfoUrl",
    "creatorUrl",
    "location",
    "city",
    "stateProvince",
    "country",
    "isoCountryCode",
}

function PhotoRecord.captureTimeOf(photo) return photo:getRawMetadata(CAPTURE_TIME_KEY) end

function PhotoRecord.nonEmptyText(value)
    if value == "" then return nil end
    return value
end

local function nonEmptyGroup(fields)
    for _, v in pairs(fields) do
        if PhotoRecord.nonEmptyText(v) ~= nil then return fields end
    end
    return nil
end

local function keywordReader()
    local known = {}
    local function entryOf(keyword)
        if not known[keyword] then
            local name = keyword:getName()
            local parent = keyword:getParent()
            known[keyword] = {
                name = name,
                path = parent and KeywordTree.join({ entryOf(parent).path, name }) or name,
            }
        end
        return known[keyword]
    end
    return function(keywords)
        local names, paths = {}, {}
        for _, keyword in ipairs(keywords or {}) do
            local entry = entryOf(keyword)
            names[#names + 1] = entry.name
            paths[#paths + 1] = entry.path
        end
        return names, paths
    end
end

PhotoRecord.idOf = PhotoId.of

local idOf = PhotoRecord.idOf

local function idsOf(photos)
    if not photos or #photos == 0 then return nil end
    local ids = {}
    for i, photo in ipairs(photos) do
        ids[i] = idOf(photo)
    end
    return ids
end

local function sizeOf(dimensions)
    if type(dimensions) ~= "table" then return nil end
    return { width = dimensions.width, height = dimensions.height }
end

local function virtualCopyOf(r, f)
    if r.isVirtualCopy == true then
        return nonEmptyGroup({
            master_photo_id = idOf(r.masterPhoto),
            copy_name = PhotoRecord.nonEmptyText(f.copyName),
        })
    end
    return nonEmptyGroup({ copy_photo_ids = idsOf(r.virtualCopies) })
end

local function rowOf(photo, r, f, readKeywords)
    local keywords, keywordPaths = readKeywords(r.keywords)
    local marks = PhotoMarks.of(r)
    return {
        photo_id = idOf(photo),
        uuid = r.uuid,
        path = r.path,
        filename = f.fileName,
        file_format = r.fileFormat,
        file_size = f.fileSize,
        is_virtual_copy = r.isVirtualCopy == true,
        virtual_copy = virtualCopyOf(r, f),
        stack = PhotoStack.of(r, r.isInStackInFolder and r.stackInFolderMembers),
        title = f.title,
        caption = f.caption,
        headline = f.headline,
        accessibility = nonEmptyGroup({
            alt_text = PhotoRecord.nonEmptyText(r.altTextAccessibility),
            extended_description = PhotoRecord.nonEmptyText(r.extDescrAccessibility),
        }),
        capture_time = r[CAPTURE_TIME_KEY],
        date_time_original = f.dateTimeOriginal,
        date_time_digitized = f.dateTimeDigitized,
        dimensions = sizeOf(r.dimensions),
        cropped_dimensions = sizeOf(r.croppedDimensions),
        camera_make = f.cameraMake,
        camera_model = f.cameraModel,
        camera_serial_number = f.cameraSerialNumber,
        lens = f.lens,
        iso_speed_rating = f.isoSpeedRating,
        focal_length = f.focalLength,
        focal_length_35mm = f.focalLength35mm,
        aperture = f.aperture,
        shutter_speed = f.shutterSpeed,
        exposure_bias = f.exposureBias,
        exposure_program = f.exposureProgram,
        metering_mode = f.meteringMode,
        flash = f.flash,
        artist = f.artist,
        software = f.software,
        copyright = nonEmptyGroup({
            creator = f.creator,
            notice = f.copyright,
            status = f.copyrightState,
            rights_usage_terms = f.rightsUsageTerms,
            info_url = f.copyrightInfoUrl,
            creator_url = f.creatorUrl,
        }),
        rating = marks.rating,
        flag = marks.flag,
        color_label = marks.color_label,
        keywords = keywords,
        keyword_paths = keywordPaths,
        gps = r.gps and nonEmptyGroup({
            latitude = r.gps.latitude,
            longitude = r.gps.longitude,
            altitude = r.gpsAltitude,
        }) or nil,
        location = nonEmptyGroup({
            sublocation = f.location,
            city = f.city,
            state_province = f.stateProvince,
            country = f.country,
            iso_country_code = f.isoCountryCode,
        }),
    }
end

function PhotoRecord.rows(catalog, photos)
    local raw = catalog:batchGetRawMetadata(photos, RAW_KEYS) or {}
    local formatted = catalog:batchGetFormattedMetadata(photos, FORMATTED_KEYS) or {}
    local rows = {}
    catalog:withReadAccessDo(function()
        local readKeywords = keywordReader()
        for i, photo in ipairs(photos) do
            rows[i] = rowOf(photo, raw[photo] or {}, formatted[photo] or {}, readKeywords)
        end
    end)
    return rows
end

return PhotoRecord
