local PluginLoader = require "PluginLoader"
local Contract = PluginLoader.load "Contract"
local FileKind = PluginLoader.load "develop/FileKind"
local JsonValue = PluginLoader.load "shared/JsonValue"
local PhotoRecord = PluginLoader.load "catalog/PhotoRecord"
local Reply = PluginLoader.load "shared/Reply"
local SettingsChanges = PluginLoader.load "develop/SettingsChanges"

local ProfileLook = {}

local FAMILY = {
    CameraProfile = true,
    CameraProfileDigest = true,
    Look = true,
    ConvertToGrayscale = true,
    ToggleStyleDigest = true,
    ToggleStyleAmount = true,
    MissingCameraProfile = true,
    AILook = true,
}

local AMOUNT_TOLERANCE = 1e-6
ProfileLook.ADAPTIVE_REASON = "requires per-photo AI data that set_profile cannot build"

function ProfileLook.inFamily(key) return FAMILY[key] == true or (type(key) == "string" and key:match("^Table_") ~= nil) end

local function isAdaptive(look) return type(look) == "table" and look.isAdobeAdaptive == true end

function ProfileLook.adaptiveProblem(look)
    if isAdaptive(look) then
        return "the photo's Adaptive profile " .. tostring(look.Name) .. " " .. ProfileLook.ADAPTIVE_REASON
    end
end

function ProfileLook.treatment(grayscale) return grayscale and "black_and_white" or "color" end

function ProfileLook.declared(settings)
    local look = settings.Look
    local parameters = type(look) == "table" and look.Parameters
    if settings.ConvertToGrayscale ~= nil or type(parameters) ~= "table" or parameters.ConvertToGrayscale == nil then
        return settings
    end
    local declared = JsonValue.of(settings)
    declared.ConvertToGrayscale = parameters.ConvertToGrayscale
    return declared
end

local function filled(value) return type(value) == "string" and value ~= "" end

local function expanded(look)
    return filled(look.UUID)
        and filled(look.Name)
        and type(look.Parameters) == "table"
        and next(look.Parameters) ~= nil
        and look.Stubbed ~= true
        and look.Stubbed ~= "true"
        and type(look.Amount) == "number"
        and look.Amount >= 0
end

function ProfileLook.requireAmountTarget(settings)
    local look = settings.Look
    if type(look) ~= "table" then Reply.refuse("The photo has no profile Look whose amount could be set") end
    local problem = ProfileLook.adaptiveProblem(look)
    if problem then Reply.refuse(problem) end
    if not expanded(look) then
        Reply.refuse(
            "The photo's Look "
                .. tostring(look.Name)
                .. " is not an active profile Look (a stub, or without its UUID, name, parameters or amount), so set_profile"
                .. " sets no amount on it"
        )
    end
    if look.SupportsAmount == false then Reply.refuse("The profile " .. tostring(look.Name) .. " has no amount") end
    return look
end

function ProfileLook.withAmount(look, amount)
    local written = JsonValue.of(look)
    written.Amount = amount
    return written
end

local function outsideProblem(before, after, excluded, label, fillIn)
    local result = SettingsChanges.compare(before, after, {
        fillIn = fillIn,
        skip = function(key) return ProfileLook.inFamily(key) or (excluded and excluded(key)) end,
    })
    if not fillIn and result.unavailableCount > 0 then return SettingsChanges.unverified(result) end
    if result.changeCount > 0 then
        return (label or "settings outside the profile changed") .. ": " .. SettingsChanges.listed(result.changes)
    end
end

local function present(...)
    local found = {}
    for index = 1, select("#", ...) do
        local problem = select(index, ...)
        if problem ~= nil then found[#found + 1] = problem end
    end
    return found
end

local function settle(problems)
    if #problems > 0 then Reply.refuse(table.concat(problems, "; ")) end
end

local function mixerSwitch(before, after)
    local removable = SettingsChanges.removable(before, after) or { keys = {}, switched = {} }
    local switched = {}
    for _, key in ipairs(removable.keys) do
        if after:state(key) == "absent" then switched[key] = true end
    end
    if removable.switched.ConvertToGrayscale == true then
        for _, key in ipairs(Contract.GRAY_MIXER_KEYS) do
            if before:state(key) == "absent" then switched[key] = true end
        end
    end
    return function(key) return switched[key] end
end

function ProfileLook.requireNamed(previous, current, written)
    local before, after = previous.settings, current.settings
    local look = type(after.Look) == "table" and after.Look or {}
    local cameraProfile = written.CameraProfile or before.CameraProfile
    local name = written.Look.Name or written.CameraProfile
    local problems = {}
    if after.CameraProfile ~= cameraProfile then
        problems[#problems + 1] = "CameraProfile reads "
            .. tostring(after.CameraProfile)
            .. ", not "
            .. tostring(cameraProfile)
    end
    if after.MissingCameraProfile == true then
        problems[#problems + 1] = "Lightroom reports the camera profile missing"
    end
    if look.UUID ~= written.Look.UUID or look.Name ~= written.Look.Name then
        problems[#problems + 1] = "the photo shows the profile "
            .. tostring(ProfileLook.nameOf(after))
            .. ", not "
            .. tostring(name)
    end
    local expected = written.ConvertToGrayscale
    if expected == nil then expected = before.ConvertToGrayscale end
    if after.ConvertToGrayscale ~= expected then
        problems[#problems + 1] = "the treatment flag ConvertToGrayscale reads "
            .. tostring(after.ConvertToGrayscale)
            .. ", expected "
            .. tostring(expected)
    end
    problems[#problems + 1] = outsideProblem(previous, current, mixerSwitch(previous, current), nil, true)
    settle(problems)
end

local function withoutLookAmount(settings, key)
    if key ~= "Look" or type(settings.Look) ~= "table" then return SettingsChanges.stored(settings, key) end
    local look = JsonValue.of(settings.Look)
    look.Amount = nil
    return look
end

function ProfileLook.requireAmount(before, after, amount)
    local look = type(after.settings.Look) == "table" and after.settings.Look or {}
    local problems = {}
    if type(look.Amount) ~= "number" or math.abs(look.Amount - amount) > AMOUNT_TOLERANCE then
        problems[#problems + 1] = "the profile's amount reads " .. tostring(look.Amount) .. ", not " .. tostring(amount)
    end
    local changed = SettingsChanges.compare(before, after, { values = withoutLookAmount, fillIn = true })
    if changed.changeCount > 0 then
        problems[#problems + 1] = "settings other than the profile's amount changed: "
            .. SettingsChanges.listed(changed.changes)
    end
    settle(problems)
end

local function folded(text) return (text:lower():gsub("[%s_]", "")) end

function ProfileLook.camera(make, model)
    model = PhotoRecord.nonEmptyText(model)
    if type(model) ~= "string" then return nil end
    local brand = type(make) == "string" and make:match("^%s*(%S+)") or nil
    local name = model
    if brand and model:lower():sub(1, #brand) ~= brand:lower() then name = brand .. " " .. model end
    local spellings = { [folded(name)] = true, [folded(model)] = true }
    if type(make) == "string" then spellings[folded(make .. model)] = true end
    return { name = name, spellings = spellings }
end

function ProfileLook.sameCamera(text, camera) return camera ~= nil and camera.spellings[folded(text)] == true end

function ProfileLook.leftReason(source, target)
    local relation, unknown = FileKind.relation(source.kind, target.kind)
    if not relation then return unknown end
    if source.kind == "DNG" or target.kind == "DNG" then
        return "a DNG's profile is not copied: whether it holds raw data is not established"
    end
    if relation == "across" then return "a profile moves only between two raw or two non-raw photos" end
    if relation == "raw" then
        if source.camera == nil or target.camera == nil then
            return "the camera model of one of the photos is unknown"
        end
        if not ProfileLook.sameCamera(source.camera.name, target.camera) then
            return "another camera body ("
                .. source.camera.name
                .. ", "
                .. target.camera.name
                .. "): a raw profile is copied only within one camera model"
        end
    end
    if isAdaptive(source.settings.Look) or isAdaptive(target.settings.Look) then
        return "an Adaptive profile is neither copied nor replaced"
    end
    if (source.settings.ConvertToGrayscale == true) ~= (target.settings.ConvertToGrayscale == true) then
        return "the treatments differ (colour and black and white): convert the target with set_treatment first"
    end
    local restriction = type(source.settings.Look) == "table"
        and PhotoRecord.nonEmptyText(source.settings.Look.CameraModelRestriction)
    if restriction and not ProfileLook.sameCamera(restriction, target.camera) then
        return "the profile is made for " .. tostring(restriction) .. " only"
    end
    return nil
end

function ProfileLook.identity(settings)
    local look = type(settings.Look) == "table" and settings.Look or {}
    return { CameraProfile = settings.CameraProfile, Name = look.Name, UUID = look.UUID, Amount = look.Amount }
end

function ProfileLook.nameOf(settings)
    local look = type(settings.Look) == "table" and settings.Look or {}
    return look.Name or settings.CameraProfile
end

function ProfileLook.sameProfile(left, right)
    return JsonValue.equal(JsonValue.of(ProfileLook.identity(left)), JsonValue.of(ProfileLook.identity(right)))
end

local function profileProblem(after, expected)
    if ProfileLook.sameProfile(after, expected) then return nil end
    return "the photo shows the profile "
        .. tostring(ProfileLook.nameOf(after))
        .. " (amount "
        .. tostring((type(after.Look) == "table" and after.Look or {}).Amount)
        .. "), not "
        .. tostring(ProfileLook.nameOf(expected))
end

local function treatmentProblem(before, after)
    if (before.ConvertToGrayscale == true) ~= (after.ConvertToGrayscale == true) then return "the treatment changed" end
end

ProfileLook.UNIT = {
    name = "profile",
    groups = { look = true },
    refusesUnpasted = function(result) return result.notCopied == true end,
    requirePasted = function(target, after, source)
        local before = target.reading
        settle(
            present(
                profileProblem(after.settings, source),
                treatmentProblem(before.settings, after.settings),
                outsideProblem(before, after, nil, nil, true)
            )
        )
    end,
}

function ProfileLook.finalProblem(before, after, written, unchanged)
    local problems = present(
        profileProblem(after.settings, before.settings),
        treatmentProblem(before.settings, after.settings),
        outsideProblem(before, after, written, "settings the copy did not write changed", not unchanged)
    )
    if #problems > 0 then return table.concat(problems, "; ") end
end

function ProfileLook.answer(settings)
    local look = type(settings.Look) == "table" and settings.Look or {}
    return {
        profile = ProfileLook.nameOf(settings),
        treatment = ProfileLook.treatment(settings.ConvertToGrayscale),
        amount = type(look.Amount) == "number" and math.floor(look.Amount * 100 + 0.5) or nil,
    }
end

return ProfileLook
