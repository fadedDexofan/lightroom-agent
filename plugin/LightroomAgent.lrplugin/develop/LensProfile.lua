local LensProfile = {}

local function enabled(value) return value == 1 or value == true end

local FIELDS = {
    { "LensProfileEnable", "enabled", enabled },
    { "LensProfileSetup", "setup" },
    { "LensProfileName", "name" },
    { "LensProfileFilename", "filename" },
    { "LensProfileIsEmbedded", "embedded" },
    { "LensProfileDistortionScale", "distortion_scale" },
    { "LensProfileVignettingScale", "vignetting_scale" },
}

function LensProfile.of(settings)
    local profile = {}
    for _, field in ipairs(FIELDS) do
        local value = settings[field[1]]
        if value ~= nil then
            if field[3] then value = field[3](value) end
            profile[field[2]] = value
        end
    end
    return profile
end

function LensProfile.correctsDistortion(settings)
    if not enabled(settings.LensProfileEnable) then return false end
    local scale = settings.LensProfileDistortionScale
    return scale ~= 0, scale
end

local SCALES = { "LensProfileDistortionScale", "LensProfileVignettingScale" }

local function named(value) return type(value) == "string" and value ~= "" end

local function resolved(settings)
    return enabled(settings.LensProfileEnable)
        and (named(settings.LensProfileName) or named(settings.LensProfileFilename))
end

function LensProfile.scaleWarning(written, reading, photoId)
    local scales = {}
    for _, key in ipairs(SCALES) do
        if written[key] ~= nil then scales[#scales + 1] = key end
    end
    if #scales == 0 or reading:state("LensProfileEnable") == "unavailable" or resolved(reading.settings) then
        return nil
    end
    return string.format(
        "%s on photo %s has no effect until a lens profile resolves: Lightroom shows no enabled lens profile for it",
        table.concat(scales, ", "),
        photoId
    )
end

return LensProfile
