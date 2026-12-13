std = "lua51"
max_line_length = false
exclude_files = { "plugin/LightroomAgent.lrplugin/shared/JSON.lua", "lua_modules" }

read_globals = {}
for line in io.lines("lightroom.yml") do
    local name = line:match("^  ([%w_]+):")
    if name then read_globals[#read_globals + 1] = name end
end

files["plugin/spec"] = { std = "+busted" }
files["plugin/spec/spec_helper.lua"] = {
    globals = { "require" },
    read_globals = { package = { fields = { "searchpath" } } },
}
files["plugin/spec/HandlerKeywords_spec.lua"] = { globals = { table = { fields = { "sort" } } } }
for _, name in ipairs({ "HandlerExport", "PluginInfoProvider" }) do
    files["plugin/spec/" .. name .. "_spec.lua"] = { globals = { io = { fields = { "open" } } } }
end
