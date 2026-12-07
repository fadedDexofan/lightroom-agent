local state = _G.LightroomAgent_State
if state then
    state.shuttingDown = true
    state.running = false
    state.requestNeedsReconnect = false
    state.requestNeedsRebind = false
    state.responseNeedsRebind = false
    state.responseNeedsReconnect = false
    state.needsFullRestart = false
    state.freshRestart = false
    state.sendConnected = false
    state.receiveConnected = false
    state.token = nil
end

return {
    LrShutdownFunction = function(doneFunction)
        if doneFunction then doneFunction() end
    end,
}
