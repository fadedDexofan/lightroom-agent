local LrDialogs = import "LrDialogs"

local PluginLoader = require "PluginLoader"
local ServerStatus = PluginLoader.load "bridge/ServerStatus"

LrDialogs.message("Lightroom Agent Status", ServerStatus.text(_G.LightroomAgent_State or {}), "info")
