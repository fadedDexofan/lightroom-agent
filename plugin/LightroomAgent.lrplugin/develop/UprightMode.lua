local PluginLoader = require "PluginLoader"
local Reply = PluginLoader.load "shared/Reply"

local UprightMode = {
    KEY = "PerspectiveUpright",
    OFF = 0,
    GUIDED = 5,
    GUIDE_COUNT = "UprightFourSegmentsCount",
    GUIDE_PREFIX = "UprightFourSegments_",
}

local TRANSFORM_PREFIX = "UprightTransform_"
local PREVIEW = "UprightPreview"

function UprightMode.isTransform(key) return type(key) == "string" and key:find("^" .. TRANSFORM_PREFIX) ~= nil end

function UprightMode.isDerived(key, resulting)
    if key ~= PREVIEW and not UprightMode.isTransform(key) then return false end
    if resulting:state(UprightMode.KEY) ~= "settled" then return false end
    local mode = resulting.settings[UprightMode.KEY]
    return mode == 1 or mode == 2 or mode == 3 or mode == 4
end

function UprightMode.isGuide(key)
    return key == UprightMode.GUIDE_COUNT or tostring(key):find("^" .. UprightMode.GUIDE_PREFIX) ~= nil
end

function UprightMode.isGuided(settings) return settings[UprightMode.KEY] == UprightMode.GUIDED end

function UprightMode.refuseWithoutGuides(settings, keys, nextStep)
    for _, key in ipairs(keys) do
        if key == UprightMode.KEY and UprightMode.isGuided(settings) then
            Reply.refuse(
                "The source is in Guided Upright, and "
                    .. UprightMode.KEY
                    .. " alone leaves its guides behind"
                    .. nextStep
            )
        end
    end
end

return UprightMode
