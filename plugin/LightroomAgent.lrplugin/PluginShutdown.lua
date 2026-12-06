if _G.LightroomAgent_State then require("PluginLoader").load("PluginInfoProvider").shutdown() end

return {
    LrShutdownFunction = function(doneFunction)
        if doneFunction then doneFunction() end
    end,
}
