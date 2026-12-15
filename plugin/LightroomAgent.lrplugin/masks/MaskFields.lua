local PluginLoader = require "PluginLoader"
local JSON = PluginLoader.load "shared/JSON"

local MaskFields = {}

function MaskFields.unreadable(values, field)
    values.unreadable = values.unreadable or {}
    values.unreadable[#values.unreadable + 1] = field
    return JSON.null
end

function MaskFields.toolValue(context, tool, field, value)
    if value ~= nil then return value end
    local id = tool.tool_id or tool.id
    local subject = id and ("Tool " .. id) or "An unnamed tool"
    context:warn(subject .. " has unreadable stored values for " .. field)
    return MaskFields.unreadable(tool, field)
end

return MaskFields
