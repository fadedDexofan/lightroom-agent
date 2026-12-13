local LensProfile = {}

local FIELDS = {
    { "LensProfileEnable", "enabled", function(value) return value == 1 or value == true end },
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
    local profile = LensProfile.of(settings)
    return profile.enabled == true and profile.distortion_scale ~= 0, profile.distortion_scale
end

local SCALES = { "LensProfileDistortionScale", "LensProfileVignettingScale" }

local function named(value) return type(value) == "string" and value ~= "" end

local function resolved(settings)
    local profile = LensProfile.of(settings)
    return profile.enabled == true and (named(profile.name) or named(profile.filename))
end

function LensProfile.scaleWarning(written, stored, photoId)
    local scales = {}
    for _, key in ipairs(SCALES) do
        if written[key] ~= nil then scales[#scales + 1] = key end
    end
    if #scales == 0 or resolved(stored) then return nil end
    return string.format(
        "%s on photo %s has no effect until a lens profile resolves: Lightroom shows no enabled lens profile for it",
        table.concat(scales, ", "),
        photoId
    )
end

return LensProfile
