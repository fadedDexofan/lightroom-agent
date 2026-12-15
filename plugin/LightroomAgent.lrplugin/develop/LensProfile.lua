local LrDate = import "LrDate"
local LrTasks = import "LrTasks"

local PluginLoader = require "PluginLoader"
local CatalogWrite = PluginLoader.load "catalog/CatalogWrite"
local Contract = PluginLoader.load "Contract"
local DevelopReadBack = PluginLoader.load "develop/DevelopReadBack"
local DevelopSession = PluginLoader.load "develop/DevelopSession"
local FreshThumbnail = PluginLoader.load "export/FreshThumbnail"
local PhotoRecord = PluginLoader.load "catalog/PhotoRecord"

local LensProfile = {}

local RENDER_EDGE = 256
local RENDERED_PHOTO = "the photo"
local RESOLVE_SECONDS = Contract.LENS_PROFILE_RESOLVE_SECONDS
local POLL_SECONDS = 0.1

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

LensProfile.IDENTITY = { LensProfileName = true, LensProfileFilename = true, LensProfileDigest = true }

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

local function scalesOf(written)
    local scales = {}
    for _, key in ipairs(SCALES) do
        scales[key] = written[key]
    end
    return next(scales) and scales or nil
end

local function named(value) return type(value) == "string" and value ~= "" end

local function resolved(settings)
    return enabled(settings.LensProfileEnable)
        and (named(settings.LensProfileName) or named(settings.LensProfileFilename))
end

local function resolvedIn(reading) return reading:state("LensProfileEnable") == "settled" and resolved(reading.settings) end

local function turnsOn(written) return written.LensProfileEnable ~= nil and enabled(written.LensProfileEnable) end

local function turnsOff(written) return written.LensProfileEnable ~= nil and not enabled(written.LensProfileEnable) end

function LensProfile.mayResolve(written) return turnsOn(written) or scalesOf(written) ~= nil end

function LensProfile.derivedBy(written, key, resolution)
    if LensProfile.IDENTITY[key] then
        return written.LensProfileEnable ~= nil or written.LensProfileSetup ~= nil or resolution ~= nil
    end
    return key == "LensProfileSetup" and (written.LensProfileEnable ~= nil or scalesOf(written) ~= nil)
end

local function awaits(written, reading)
    if written.LensProfileEnable ~= nil then
        if not enabled(written.LensProfileEnable) then return false end
    elseif
        not (
            scalesOf(written)
            and reading:state("LensProfileEnable") == "settled"
            and enabled(reading.settings.LensProfileEnable)
        )
    then
        return false
    end
    return not resolvedIn(reading)
end

local FULL_CORRECTION = 100

local function heldScales(written)
    if not turnsOn(written) then return nil end
    local held = {}
    for _, key in ipairs(SCALES) do
        if written[key] ~= nil and written[key] ~= FULL_CORRECTION then held[key] = written[key] end
    end
    return next(held) and held or nil
end

function LensProfile.planWrite(written, readingOf)
    if not LensProfile.mayResolve(written) or not awaits(written, readingOf()) then return written, nil end
    local held = heldScales(written)
    if not held then return written, {} end
    local now = {}
    for key, value in pairs(written) do
        if held[key] == nil then now[key] = value end
    end
    return now, { held = held }
end

function LensProfile.planPreset(settings, readingOf)
    if turnsOn(settings) then return { held = heldScales(settings) } end
    return select(2, LensProfile.planWrite(settings, readingOf))
end

local function render(context, catalog, photo, resolvedNow)
    local deadline = LrDate.currentTime()
        + math.min(RESOLVE_SECONDS, context:timeLeft() - DevelopReadBack.REPLY_SECONDS)
    local got = FreshThumbnail.request(context, catalog, photo, RENDER_EDGE, deadline, RENDERED_PHOTO)
    local rendering = got.state == FreshThumbnail.RENDERED or got.state == FreshThumbnail.OPEN_IN_DEVELOP
    local left = deadline - LrDate.currentTime()
    if resolvedNow and rendering and left > 0 then
        context:timed(
            "lens_profile",
            "photo " .. PhotoRecord.idOf(photo),
            DevelopSession.waitFor,
            resolvedNow,
            left,
            POLL_SECONDS
        )
    end
    return { state = got.state, reason = got.reason }
end

function LensProfile.resolve(context, catalog, photo, plan, title)
    if not plan then return nil end
    local wroteAt = LrDate.currentTime()
    local resolution = {
        first = render(
            context,
            catalog,
            photo,
            function() return resolvedIn(DevelopReadBack.readIn(catalog, photo)) end
        ),
    }
    if plan.held then
        local wait = wroteAt + DevelopReadBack.NORMALISE_SECONDS - LrDate.currentTime()
        if wait > 0 then context:timed("settle", nil, LrTasks.sleep, wait) end
        CatalogWrite.developSettings(context, catalog, photo, title, function() return plan.held end)
        resolution.held = plan.held
        resolution.second = render(context, catalog, photo)
    end
    return resolution
end

local function confirmed(outcome) return outcome ~= nil and outcome.state == FreshThumbnail.RENDERED end

local function unresolvedWhy(resolution)
    if not resolution then return "Lightroom resolved no lens profile for it" end
    if confirmed(resolution.first) or confirmed(resolution.second) then
        return "Lightroom resolved no lens profile for it, even after Lightroom rendered it"
    end
    if resolution.first.state == FreshThumbnail.OPEN_IN_DEVELOP then
        return "Lightroom resolved no lens profile for it while it was open in Develop"
    end
    return "Lightroom resolved no lens profile for it, and its render was not confirmed: " .. resolution.first.reason
end

local function scalesIn(written)
    local scales = {}
    for _, key in ipairs(SCALES) do
        if written[key] ~= nil then scales[#scales + 1] = key end
    end
    return scales
end

function LensProfile.warning(written, reading, photoId, resolution)
    if reading:state("LensProfileEnable") == "unavailable" or turnsOff(written) then return nil end
    local settings = reading.settings
    local scales = scalesIn(written)
    if not resolved(settings) then
        local on = enabled(settings.LensProfileEnable)
        local why = on and unresolvedWhy(resolution) or "Lightroom shows no enabled lens profile for it"
        if #scales > 0 then
            return string.format(
                "%s on photo %s has no effect until a lens profile resolves: %s",
                table.concat(scales, ", "),
                photoId,
                why
            )
        end
        if on and turnsOn(written) then
            return string.format(
                "LensProfileEnable on photo %s corrects nothing until a lens profile resolves: %s",
                photoId,
                why
            )
        end
        return nil
    end
    local second = resolution and resolution.second
    if not second or confirmed(second) or settings.LensProfileSetup == "Custom" then return nil end
    return string.format(
        "Lightroom resolved the lens profile of photo %s but did not confirm a render after %s was written,"
            .. " so LensProfileSetup can still change at its next render: %s",
        photoId,
        table.concat(scalesIn(resolution.held), ", "),
        second.state == FreshThumbnail.OPEN_IN_DEVELOP
                and "the photo was open in Develop, so its render after the write could not be confirmed"
            or second.reason
    )
end

return LensProfile
