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

function DevelopCurves.forWrite(settings)
    local written = {}
    for key, value in pairs(settings) do
        written[key] = value
    end
    for key, extended in pairs(EXTENDED) do
        local value = DevelopCurves.read(settings, key)
        if value ~= nil then
            written[key] = value
            written[extended] = value
        end
    end
    return written
end

return DevelopCurves
