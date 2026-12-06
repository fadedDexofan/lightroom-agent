local LrApplication = import "LrApplication"

local PluginLoader = require "PluginLoader"
local JsonValue = PluginLoader.load "shared/JsonValue"

local RunningLightroom = {}

function RunningLightroom.describe()
    local version = LrApplication.versionTable()
    local label = tostring(version.major) .. "." .. tostring(version.minor)
    local build
    if version.build ~= nil then
        build = string.format("%s.%s build %s", label, tostring(version.revision or 0), tostring(version.build))
    end
    return { version = label, build = build, version_table = JsonValue.of(version) }
end

function RunningLightroom.versionAndBuild()
    local running = RunningLightroom.describe()
    return { version = running.version, build = running.build }
end

return RunningLightroom
