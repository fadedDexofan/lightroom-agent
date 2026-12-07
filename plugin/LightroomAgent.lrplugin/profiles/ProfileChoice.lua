local PluginLoader = require "PluginLoader"
local FileKind = PluginLoader.load "develop/FileKind"
local PhotoRecord = PluginLoader.load "catalog/PhotoRecord"
local ProfileLook = PluginLoader.load "profiles/ProfileLook"
local Reply = PluginLoader.load "shared/Reply"

local ProfileChoice = {}

local ADOBE_RAW_BASE = "Adobe Standard"
local LISTED_MISFITS = 3

local function cameraName(make, model)
    model = PhotoRecord.nonEmptyText(model)
    if type(model) ~= "string" then return nil end
    local brand = type(make) == "string" and make:match("^%s*(%S+)") or nil
    if brand and model:lower():sub(1, #brand) ~= brand:lower() then return brand .. " " .. model end
    return model
end

function ProfileChoice.photoOf(photo, settings)
    local make = photo:getFormattedMetadata("cameraMake")
    local camera = cameraName(make, photo:getFormattedMetadata("cameraModel"))
    local format = photo:getRawMetadata("fileFormat")
    return {
        id = tostring(photo.localIdentifier),
        kind = format == "DNG" and "unproven" or FileKind.of(format),
        camera = camera and camera:lower(),
        shownCamera = camera or PhotoRecord.nonEmptyText(make) or "an unknown camera",
        settings = settings,
    }
end

local function forCamera(name, photo) return photo.camera ~= nil and photo.camera == name:lower() end

local UNPROVEN_RAW = "whether this DNG holds raw data is not established"

local function misfit(profile, photo)
    if photo.kind == nil then return "the photo's file kind is unknown" end
    if photo.kind == "unproven" and not (profile.raw and profile.rendered) then
        return "made for one kind of input, and " .. UNPROVEN_RAW
    end
    if profile.kind == "dcp" then
        if photo.kind ~= "raw" then return "a camera profile applies only to a raw photo" end
        if not forCamera(profile.camera, photo) then return "a camera profile for the " .. profile.camera end
        return nil
    end
    if profile.restriction and not forCamera(profile.restriction, photo) then
        return "made for the " .. profile.restriction .. " only"
    end
    if photo.kind == "raw" and not profile.raw then return "made for rendered photos only" end
    if photo.kind == "rendered" and not profile.rendered then return "made for raw photos only" end
    return nil
end

local function basesFor(photo, cameraProfiles)
    local bases = {}
    for _, profile in ipairs(cameraProfiles) do
        if profile.kind == "dcp" and forCamera(profile.camera, photo) then bases[profile.name] = true end
    end
    return bases
end

local function notRawForProfiles(photo)
    if photo.kind == "unproven" then return "a profile on a DNG is not settable yet: " .. UNPROVEN_RAW end
    if photo.kind ~= "raw" then return "a profile on a rendered photo (JPEG, TIFF) is not settable yet" end
end

local function unsettable(profile, photo, bases)
    local settings = photo.settings
    local notRaw = notRawForProfiles(photo)
    if notRaw then return notRaw end
    if settings.ConvertToGrayscale == true then
        return "the photo is black and white: convert it with set_treatment first, then set its profile"
    end
    if ProfileLook.isAdaptive(settings.Look) then
        return "the photo has the Adaptive profile "
            .. tostring(settings.Look.Name)
            .. ", which set_profile leaves as it is"
    end
    if profile.adaptive then return "an Adaptive profile is not settable yet" end
    if profile.monochrome then return "a black and white profile is not settable yet" end
    if profile.kind == "dcp" then return nil end
    if profile.unbuilt then return profile.unbuilt end
    if profile.base then
        if bases[profile.base] then return nil end
        return "its base camera profile " .. profile.base .. " is not installed for this camera"
    end
    if settings.CameraProfile ~= ADOBE_RAW_BASE then
        return "a profile without a base camera profile is settable only on a photo on "
            .. ADOBE_RAW_BASE
            .. "; this photo is on "
            .. tostring(settings.CameraProfile)
    end
    return nil
end

local function cameraSpecific(profile) return profile.kind == "dcp" or profile.restriction ~= nil end

local function nameAndGroup(profile) return profile.name .. "\0" .. profile.group end

local function counted(fitting, key)
    local counts = {}
    for _, entry in ipairs(fitting) do
        local value = key(entry.profile)
        if value ~= nil then counts[value] = (counts[value] or 0) + 1 end
    end
    return counts
end

function ProfileChoice.choices(profiles, photo)
    local fitting, matched, bases = {}, false, basesFor(photo, profiles)
    for index, profile in ipairs(profiles) do
        if misfit(profile, photo) == nil then
            fitting[#fitting + 1] = { index = index, profile = profile }
            matched = matched or cameraSpecific(profile)
        end
    end
    local byName = counted(fitting, nameAndGroup)
    local byUuid = counted(fitting, function(profile) return profile.uuid end)
    local choices = {}
    for _, entry in ipairs(fitting) do
        local profile = entry.profile
        local reason = unsettable(profile, photo, bases)
        if
            reason == nil
            and byName[nameAndGroup(profile)] > 1
            and (profile.uuid == nil or byUuid[profile.uuid] > 1)
        then
            reason = "another profile listed for this photo has the same name and group, so set_profile cannot pick it"
        end
        choices[#choices + 1] = { index = entry.index, settable = reason == nil, reason = reason }
    end
    local reply = { photo_id = photo.id, camera = photo.shownCamera, choices = choices }
    if photo.kind == "raw" then reply.camera_matched = matched end
    return reply
end

local function described(profile)
    return string.format("%s in %s (%s)", profile.name, profile.group, profile.uuid or profile.camera)
end

function ProfileChoice.pick(candidates, cameraProfiles, photo)
    local fitting, misfits = {}, {}
    for _, candidate in ipairs(candidates) do
        local reason = misfit(candidate, photo)
        if reason == nil then
            fitting[#fitting + 1] = candidate
        else
            misfits[#misfits + 1] = described(candidate) .. ": " .. reason
        end
    end
    if #fitting == 0 then
        local shown = { unpack(misfits, 1, LISTED_MISFITS) }
        if #misfits > LISTED_MISFITS then shown[#shown + 1] = (#misfits - LISTED_MISFITS) .. " more" end
        Reply.refuse(
            "No profile of that name is listed for photo "
                .. photo.id
                .. " ("
                .. photo.shownCamera
                .. "): "
                .. table.concat(shown, "; ")
        )
    end
    if #fitting > 1 then
        local names = {}
        for _, candidate in ipairs(fitting) do
            names[#names + 1] = described(candidate)
        end
        Reply.refuse(
            #fitting
                .. " profiles of that name are listed for photo "
                .. photo.id
                .. ": "
                .. table.concat(names, "; ")
                .. "; name one by group or uuid"
        )
    end
    local chosen = fitting[1]
    local reason = unsettable(chosen, photo, basesFor(photo, cameraProfiles))
    if reason then Reply.refuse("set_profile does not set " .. described(chosen) .. ": " .. reason) end
    return chosen
end

return ProfileChoice
