local LrTasks = import "LrTasks"

local PluginLoader = require "PluginLoader"
local CatalogWrite = PluginLoader.load "catalog/CatalogWrite"
local Contract = PluginLoader.load "Contract"
local DevelopReadBack = PluginLoader.load "develop/DevelopReadBack"
local FileKind = PluginLoader.load "develop/FileKind"
local GuardedSettingsWrite = PluginLoader.load "develop/GuardedSettingsWrite"
local JsonValue = PluginLoader.load "shared/JsonValue"
local Reply = PluginLoader.load "shared/Reply"
local SettingsChanges = PluginLoader.load "develop/SettingsChanges"

local WhiteBalance = {}

local INCREMENT_KINDS = { JPG = true, TIFF = true, PNG = true, HEIC = true }

local PASTED_LABEL = "Custom"

local ABSOLUTE = { Temperature = true, Tint = true }
local INCREMENTAL = { IncrementalTemperature = true, IncrementalTint = true }
local PASTED_VALUES = { RAW = ABSOLUTE, JPG = INCREMENTAL }

local SLIDERS, PAIR, LABEL = {}, {}, nil
for _, key in ipairs(Contract.WHITE_BALANCE_KEYS) do
    local label = DevelopReadBack.writtenWith(key)
    if label then
        SLIDERS[key] = true
        PAIR[#PAIR + 1] = key
        LABEL = label
    end
    for _, derived in ipairs(DevelopReadBack.derivedFrom(key)) do
        SLIDERS[derived] = true
    end
end

WhiteBalance.SLIDER_KEYS = JsonValue.sortedKeys(SLIDERS)
WhiteBalance.KEYS = { LABEL.key, "AutoWhiteVersion", unpack(WhiteBalance.SLIDER_KEYS) }

function WhiteBalance.inFamily(key) return key == LABEL.key or key == "AutoWhiteVersion" or SLIDERS[key] == true end

local function namedCount(names)
    local count = 0
    for _, key in ipairs(Contract.WHITE_BALANCE_KEYS) do
        for _, name in ipairs(names) do
            if name == key then
                count = count + 1
                break
            end
        end
    end
    return count
end

local function unpastedKind(source, target)
    if not PASTED_VALUES[source] then return source end
    if not PASTED_VALUES[target] then return target end
end

function WhiteBalance.decide(source, target, names)
    local named = names and namedCount(names)
    if named == 0 then return { disposition = "ordinary" } end
    local relation, reason = FileKind.relation(source, target)
    if relation and relation ~= "across" then return { disposition = "ordinary" } end
    local kind = relation and unpastedKind(source, target)
    if kind then
        reason = "between raw and non-raw, white balance is copied only between camera raw and JPEG, not " .. kind
    elseif relation and named and named < #Contract.WHITE_BALANCE_KEYS then
        reason = "between raw and non-raw, white balance moves as a whole: name all of "
            .. table.concat(Contract.WHITE_BALANCE_KEYS, ", ")
            .. " or none"
    end
    if not reason then return { disposition = "pasted" } end
    return { disposition = names and "refused" or "left", reason = reason }
end

local function missingAndGiven(settings)
    local missing, given = {}, {}
    for _, key in ipairs(PAIR) do
        local keys = settings[key] == nil and missing or given
        keys[#keys + 1] = key
    end
    return missing, given
end

local function outsideRawReason(kind)
    return "leave "
        .. table.concat(PAIR, " and ")
        .. " out and send the rest again: "
        .. (
            kind and "their result on this kind of photo (" .. kind .. ") is not predictable"
            or "the photo's file kind is unknown, so their result is not predictable"
        )
end

local function unpairedReason(missing, given)
    local label = LABEL.key .. ' "' .. LABEL.value .. '"'
    return "add "
        .. table.concat(missing, " and ")
        .. " to give both values, or leave out "
        .. (given[1] and given[1] .. ", and also " .. label .. " if you named it" or label)
        .. ": on a raw photo, this needs both values in the write or both already stored"
end

local function hasOnlyPair(settings, pair)
    for key in pairs(SLIDERS) do
        if (settings[key] ~= nil) ~= (pair[key] == true) then return false end
    end
    return true
end

local function storedPair(stored)
    if hasOnlyPair(stored, INCREMENTAL) then return INCREMENTAL end
    if hasOnlyPair(stored, ABSOLUTE) then return ABSOLUTE end
end

local function valuePair(kind, stored)
    if kind == "DNG" then return storedPair(stored) end
    if INCREMENT_KINDS[kind] then return INCREMENTAL end
    if FileKind.of(kind) == "raw" then return ABSOLUTE end
end

function WhiteBalance.modeOf(settings)
    local label = settings[LABEL.key]
    if label == "Auto" or label == "As Shot" then return label end
end

function WhiteBalance.takeMode(settings)
    local mode = WhiteBalance.modeOf(settings)
    if mode then
        for _, key in ipairs(WhiteBalance.KEYS) do
            settings[key] = nil
        end
    end
    return mode
end

function WhiteBalance.derivedMode(settings)
    local mode = WhiteBalance.modeOf(settings)
    if not mode then return nil end
    for key in pairs(SLIDERS) do
        if settings[key] ~= nil then
            Reply.refuse('Give WhiteBalance "' .. mode .. '" alone or use "Custom" with slider values')
        end
    end
    return mode
end

function WhiteBalance.refusal(kind, saved, written, merged)
    local missing, given = missingAndGiven(written)
    local temperature, tint = written.IncrementalTemperature, written.IncrementalTint
    local label = written[LABEL.key]
    local increments = temperature ~= nil or tint ~= nil
    if #given == 0 and not increments and label ~= LABEL.value then return nil end
    local pair = valuePair(kind, saved)
    if kind == "DNG" and not pair then
        return "this DNG's WhiteBalance type is unknown: expected either Temperature and Tint or"
            .. " IncrementalTemperature and IncrementalTint in the saved settings, with no values from the other pair"
    end
    local stored = merged or saved
    if increments then
        if #given > 0 then return "do not mix IncrementalTemperature or IncrementalTint with Temperature or Tint" end
        if pair ~= INCREMENTAL then
            return "IncrementalTemperature and IncrementalTint are for JPEG, TIFF, PNG and HEIC photos"
                .. " and DNGs that store increments"
        end
        if temperature == nil or tint == nil then return "give IncrementalTemperature and IncrementalTint together" end
        local _, absolute = missingAndGiven(stored)
        if #absolute > 0 then
            return "this photo stores absolute Temperature or Tint, so the increments may have no effect."
                .. " Please reset its white balance first and read the settings again"
        end
        return nil
    end
    if pair ~= ABSOLUTE then
        if #given == 0 then return nil end
        if kind == "DNG" then return "this DNG uses IncrementalTemperature and IncrementalTint" end
        return outsideRawReason(FileKind.of(kind) and kind)
    end
    if #missing == 0 or #missingAndGiven(stored) == 0 then return nil end
    return unpairedReason(missing, given)
end

local MODE_PART = {
    noun = "white balance",
    requiredKeys = WhiteBalance.KEYS,
    readBackSeconds = DevelopReadBack.WRITE_SETTLE_SECONDS,
    read = function(settings)
        local balance = { WhiteBalance = settings.WhiteBalance, AutoWhiteVersion = settings.AutoWhiteVersion }
        for key in pairs(SLIDERS) do
            balance[key] = settings[key]
        end
        return balance
    end,
}

local function modeProblems(mode, pair, before, after)
    if after.WhiteBalance ~= mode then return { 'expected WhiteBalance "' .. mode .. '"' } end
    local actual = storedPair(after)
    if not actual or (pair and actual ~= pair) then
        return { "the white balance slider pair is missing or incompatible" }
    end
    if mode == "Auto" then return after.AutoWhiteVersion and {} or { "AutoWhiteVersion is missing" } end
    if actual == INCREMENTAL then
        if after.IncrementalTemperature ~= 0 or after.IncrementalTint ~= 0 then
            return { "As Shot needs both white balance increments at zero" }
        end
        return {}
    end
    if not before then return {} end
    for key in pairs(actual) do
        if before[key] ~= after[key] then return {} end
    end
    return {
        "the slider values equal those stored before the write. The photo may already be at As Shot, so read the photo before any retry",
    }
end

function WhiteBalance.writeMode(context, catalog, photo, mode, check)
    local function submit(label, build, mismatches)
        local result = GuardedSettingsWrite.submit(context, catalog, photo, MODE_PART, {
            description = "Set White Balance " .. label,
            write = CatalogWrite.nativeDevelopSettings,
            build = function(previous, _, reading)
                if check then check(reading) end
                return build(previous)
            end,
            mismatches = mismatches,
        })
        if #result.problems > 0 then
            Reply.refuse(
                "Lightroom did not confirm " .. label .. " white balance. " .. table.concat(result.problems, ", ")
            )
        end
        return result
    end

    local custom = submit(LABEL.value, function(previous)
        if previous.WhiteBalance == mode then return { WhiteBalance = LABEL.value } end
    end, function(actual) return actual.WhiteBalance == LABEL.value and {} or { "expected WhiteBalance Custom" } end)
    local before, pair
    local ok, result = LrTasks.pcall(submit, mode, function(previous)
        if not custom.written then before = previous end
        local kind = photo:getRawMetadata("fileFormat")
        pair = FileKind.of(kind) == "rendered" and INCREMENTAL or valuePair(kind, before or custom.previous)
        return { WhiteBalance = mode }
    end, function(actual) return modeProblems(mode, pair, before, actual) end)
    if not ok then
        if not custom.written then error(result, 0) end
        local advice = #context.ledger:since(custom.written) == 0
                and "The photo is at Custom. Please request " .. mode .. " again"
            or "The mode may have landed. Please read the photo before any retry"
        Reply.refuse(Reply.messageOf(result) .. ". " .. advice)
    end
    local balance = DevelopReadBack.fromValues(result.actual)
    return function(stored)
        local resultOfMode = SettingsChanges.compare(balance, stored, { scope = WhiteBalance.inFamily })
        if resultOfMode.unavailableCount > 0 then return SettingsChanges.unverified(resultOfMode) end
        if resultOfMode.changeCount > 0 then
            return "The white balance changed after the mode check. " .. SettingsChanges.listed(resultOfMode.changes)
        end
    end
end

local function storedAsPasted(kind, settings)
    return settings.WhiteBalance == PASTED_LABEL and hasOnlyPair(settings, PASTED_VALUES[kind])
end

WhiteBalance.UNIT = {
    name = "white balance",
    requiredKeys = WhiteBalance.KEYS,
    groups = { whiteBalance = true },
    refusesUnpasted = function(_, named) return named end,
    requirePasted = function(target, after)
        local outside = SettingsChanges.compare(target.reading, after, { skip = WhiteBalance.inFamily, fillIn = true })
        if outside.changeCount > 0 then
            Reply.refuse("settings outside the white balance changed: " .. SettingsChanges.listed(outside.changes))
        end
        local inside = SettingsChanges.compare(target.reading, after, { scope = WhiteBalance.inFamily })
        if inside.changeCount > 0 and not storedAsPasted(target.kind, after.settings) then
            Reply.refuse(
                "the white balance changed, but not as Lightroom's paste stores it on a "
                    .. target.kind
                    .. " photo: "
                    .. SettingsChanges.listed(inside.changes)
            )
        end
    end,
}

function WhiteBalance.changedNothingText(photoIds)
    return "Lightroom's paste changed nothing on photo "
        .. table.concat(photoIds, ", ")
        .. ": either the white balance already matched or Lightroom did not apply the paste, and the plug-in"
        .. " cannot tell which; check the photo if that matters"
end

return WhiteBalance
