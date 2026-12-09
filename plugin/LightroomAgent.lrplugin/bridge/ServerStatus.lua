local PluginLoader = require "PluginLoader"
local Log = PluginLoader.load "shared/Log"

local ServerStatus = {}

local RECENT_LOG_LINES = 15

function ServerStatus.text(state)
    local log = state.log or {}
    local lines = {
        "Running: " .. tostring(state.running),
        "Request socket connected: " .. tostring(state.receiveConnected),
        "Response socket connected: " .. tostring(state.sendConnected),
        "Last event: " .. tostring(state.lastEvent or "Never"),
        "Requests processed: " .. tostring(state.requestsProcessed or 0),
        "Request port: " .. tostring(state.requestPort or "not bound") .. " (mode=receive)",
        "Response port: " .. tostring(state.responsePort or "not bound") .. " (mode=send)",
        "Log file: " .. Log.filePath(),
        "",
        "Recent logs:",
    }
    for i = math.max(1, #log - RECENT_LOG_LINES + 1), #log do
        table.insert(lines, "  " .. log[i])
    end
    return table.concat(lines, "\n")
end

return ServerStatus
