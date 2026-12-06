local state = _G.LightroomAgent_State
if state and state.shutdown then state.shutdown() end

return {
    LrShutdownFunction = function(doneFunction)
        if doneFunction then doneFunction() end
    end,
}
