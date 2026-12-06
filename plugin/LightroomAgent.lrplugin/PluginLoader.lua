local LrPathUtils = import "LrPathUtils"

local PluginLoader = {}

local loaded = {}
local loading = {}

local function fileOf(path)
    local file = _PLUGIN.path
    local parts = {}
    for part in path:gmatch("[^/]+") do
        parts[#parts + 1] = part
    end
    parts[#parts] = parts[#parts] .. ".lua"
    for _, part in ipairs(parts) do
        file = LrPathUtils.child(file, part)
    end
    return file
end

local function requireNoCycle(path)
    for at, entry in ipairs(loading) do
        if entry == path then
            local cycle = { unpack(loading, at) }
            cycle[#cycle + 1] = path
            error("Module cycle: " .. table.concat(cycle, " -> "), 0)
        end
    end
end

function PluginLoader.load(path)
    if loaded[path] == nil then
        requireNoCycle(path)
        local file = fileOf(path)
        loading[#loading + 1] = path
        local ran, module = pcall(dofile, file)
        loading[#loading] = nil
        if not ran then error(module, 0) end
        loaded[path] = module
    end
    return loaded[path]
end

return PluginLoader
