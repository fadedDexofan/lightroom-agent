local PluginLoader = require "PluginLoader"
local Contract = PluginLoader.load "Contract"
local DevelopReadBack = PluginLoader.load "develop/DevelopReadBack"
local FileKind = PluginLoader.load "develop/FileKind"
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

function WhiteBalance.inFamily(key) return key == LABEL.key or key == "AutoWhiteVersion" or SLIDERS[key] == true end

local function outsideFamily(key) return not WhiteBalance.inFamily(key) end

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

local function valuePair(kind, stored)
    if kind == "DNG" then
        if hasOnlyPair(stored, INCREMENTAL) then return INCREMENTAL end
        if hasOnlyPair(stored, ABSOLUTE) then return ABSOLUTE end
        return nil
    end
    if INCREMENT_KINDS[kind] then return INCREMENTAL end
    if FileKind.of(kind) == "raw" then return ABSOLUTE end
end

function WhiteBalance.refusal(kind, saved, written, merged)
    local missing, given = missingAndGiven(written)
    local temperature, tint = written.IncrementalTemperature, written.IncrementalTint
    local label = written[LABEL.key]
    local increments = temperature ~= nil or tint ~= nil
    local mode = label == "Auto" or label == "As Shot"
    if #given == 0 and not increments and not mode and label ~= LABEL.value then return nil end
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
    if #given == 0 and mode then
        if label == "As Shot" then return nil end
        return 'WhiteBalance "Auto" alone may leave the current values unchanged.'
            .. " Use apply_auto_adjustments with white_balance true"
    end
    if #missing == 0 or #missingAndGiven(stored) == 0 then return nil end
    return unpairedReason(missing, given)
end

local function storedAsPasted(kind, settings)
    return settings.WhiteBalance == PASTED_LABEL and hasOnlyPair(settings, PASTED_VALUES[kind])
end

WhiteBalance.UNIT = {
    name = "white balance",
    groups = { whiteBalance = true },
    refusesUnpasted = function(_, named) return named end,
    requirePasted = function(target, after)
        local outside = SettingsChanges.between(target.settings, after, WhiteBalance.inFamily)
        if #outside > 0 then
            Reply.refuse("settings outside the white balance changed: " .. SettingsChanges.listed(outside))
        end
        local inside = SettingsChanges.differences(target.settings, after, outsideFamily)
        if #inside > 0 and not storedAsPasted(target.kind, after) then
            Reply.refuse(
                "the white balance changed, but not as Lightroom's paste stores it on a "
                    .. target.kind
                    .. " photo: "
                    .. SettingsChanges.listed(inside)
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
