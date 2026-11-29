local Contract = require "Contract"
local DevelopReadBack = require "DevelopReadBack"
local FileKind = require "FileKind"
local Reply = require "Reply"
local SettingsChanges = require "SettingsChanges"

local WhiteBalance = {}

local PASTED_LABEL = "Custom"

local PASTED_VALUES = {
    RAW = { Temperature = true, Tint = true },
    JPG = { IncrementalTemperature = true, IncrementalTint = true },
}

local FAMILY = {}
for _, key in ipairs(Contract.WHITE_BALANCE_KEYS) do
    FAMILY[key] = true
    for _, derived in ipairs(DevelopReadBack.derivedFrom(key)) do
        FAMILY[derived] = true
    end
end

function WhiteBalance.inFamily(key) return FAMILY[key] == true end

local function outsideFamily(key) return not FAMILY[key] end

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

local function storedAsPasted(kind, settings)
    for key in pairs(FAMILY) do
        if key ~= "WhiteBalance" and (settings[key] ~= nil) ~= (PASTED_VALUES[kind][key] == true) then return false end
    end
    return settings.WhiteBalance == PASTED_LABEL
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
