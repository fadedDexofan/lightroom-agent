local PluginLoader = require "PluginLoader"
local Contract = PluginLoader.load "Contract"

local DevelopCurves = {}

local EXTENDED, BASE = {}, {}
for _, key in ipairs(Contract.DEVELOP_KEYS) do
    if key.extended then
        EXTENDED[key.name] = key.extended
        BASE[key.extended] = key.name
    end
end

function DevelopCurves.isCompanion(settings, key) return BASE[key] ~= nil and settings[BASE[key]] ~= nil end

function DevelopCurves.read(settings, key)
    local extended = EXTENDED[key]
    if extended and settings[extended] ~= nil then return settings[extended] end
    return settings[key]
end

function DevelopCurves.carriesCurve(settings)
    for key in pairs(EXTENDED) do
        if DevelopCurves.read(settings, key) ~= nil then return true end
    end
    return false
end

local function targetHolds(target, extended) return target:state(extended) ~= "absent" end

local function hdrAfterWrite(settings, target)
    if settings.HDREditMode ~= nil then return settings.HDREditMode == 1 end
    local state = target:state("HDREditMode")
    return state == "unavailable" or state == "settled" and target.settings.HDREditMode == 1
end

local function sourceHolds(source, extended) return source ~= nil and source:state(extended) == "settled" end

function DevelopCurves.forWrite(settings, target, source)
    local written = {}
    for key, value in pairs(settings) do
        written[key] = value
    end
    local everyField = target == nil or hdrAfterWrite(settings, target)
    for key, extended in pairs(EXTENDED) do
        local value = DevelopCurves.read(settings, key)
        if value ~= nil then
            written[key] = value
            if
                everyField
                or settings[extended] ~= nil
                or targetHolds(target, extended)
                or sourceHolds(source, extended)
            then
                written[extended] = value
            end
        end
    end
    return written
end

return DevelopCurves
