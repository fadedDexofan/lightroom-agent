local PluginLoader = require "PluginLoader"
local Reply = PluginLoader.load "shared/Reply"

local UprightMode = { KEY = "PerspectiveUpright", OFF = 0, GUIDED = 5 }

function UprightMode.isGuided(settings) return settings[UprightMode.KEY] == UprightMode.GUIDED end

function UprightMode.refuseWithoutGuides(settings, keys, nextStep)
    if not UprightMode.isGuided(settings) then return end
    for _, key in ipairs(keys) do
        if key == UprightMode.KEY then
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
