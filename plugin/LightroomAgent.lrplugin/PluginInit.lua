local LrPrefs = import "LrPrefs"
local LrTasks = import "LrTasks"
local LrFunctionContext = import "LrFunctionContext"

local PluginLoader = require "PluginLoader"
local PluginInfoProvider = PluginLoader.load "PluginInfoProvider"
local HandlerLoads = PluginLoader.load "bridge/HandlerLoads"
local Contract = PluginLoader.load "Contract"
local Log = PluginLoader.load "shared/Log"

PluginInfoProvider.resetForReload()
for _, problem in ipairs(HandlerLoads.loadAll(Contract.DISPATCH)) do
    Log.error(problem)
end

local prefs = LrPrefs.prefsForPlugin()
local autoStart = prefs.autoStartServer
if autoStart == nil then
    autoStart = true
    prefs.autoStartServer = true
end
Log.info("Plugin initialized, auto-start " .. (autoStart and "on" or "off"))

if autoStart then
    LrFunctionContext.postAsyncTaskWithContext("LightroomAgentAutoStart", function()
        LrTasks.sleep(0.5)
        local ok, err = LrTasks.pcall(PluginInfoProvider.startServer)
        if not ok then Log.error("Auto-start failed: " .. tostring(err)) end
    end)
end
