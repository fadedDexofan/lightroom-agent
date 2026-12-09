local PluginLoader = require "PluginLoader"
local Contract = PluginLoader.load "Contract"

local BIND_FAILURE_LOG_INTERVAL_SECONDS = 10

local STALE_RECONNECT_SECONDS = Contract.HEARTBEAT_INTERVAL_SECONDS * 3
local STALE_RESTART_HARD_CAP_SECONDS = STALE_RECONNECT_SECONDS + 30

local PluginServerPolicy = { BIND_RETRY_SECONDS = 1 }

function PluginServerPolicy.isSuperseded(myToken, fileToken)
    return myToken ~= nil and fileToken ~= nil and fileToken ~= "" and fileToken ~= myToken
end

function PluginServerPolicy.staleRestart(idleSeconds, inFlightRequests)
    local inFlight = (inFlightRequests or 0) > 0
    local pastSoft = idleSeconds > STALE_RECONNECT_SECONDS
    local pastHard = idleSeconds > STALE_RESTART_HARD_CAP_SECONDS
    local restart = pastSoft and (not inFlight or pastHard)
    local suffix = (inFlight and pastHard) and " [hard cap, request still in flight]" or ""
    return restart, suffix
end

function PluginServerPolicy.rebindDue(bindFailedAt, now)
    return bindFailedAt == nil or now - bindFailedAt >= PluginServerPolicy.BIND_RETRY_SECONDS
end

function PluginServerPolicy.bindFailureLogDue(lastLoggedAt, now)
    return lastLoggedAt == nil or now - lastLoggedAt >= BIND_FAILURE_LOG_INTERVAL_SECONDS
end

return PluginServerPolicy
