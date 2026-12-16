local helper = require "spec_helper"

-- Stub everything PluginInfoProvider / PluginInit pull in so requiring them
-- has no real side effects. The lifecycle logic under test lives in the
-- module body + resetForReload + PluginInit wiring; none of it binds a
-- socket at load time (binding happens only inside startServer).
-- opts (all optional) let a test drive the otherwise-async server task:
--   runTask        -- actually execute the postAsyncTaskWithContext body
--   cleanups       -- array; each registered cleanup handler is appended
--   socketOps      -- array; "close"/"reconnect" calls on bound sockets land here
--   stopLoopOnSleep -- flip running=false on the first LrTasks.sleep so the
--                      monitor loop exits after a single tick
--   capturedBinds  -- array; each LrSocket.bind opts table is appended, in
--                      bind order (request socket first, then response), so
--                      a test can invoke onConnected/onMessage/etc directly
--   onSleep        -- called with the shared state on each LrTasks.sleep, so a
--                      test can flip flags between monitor-loop ticks
--   sends          -- array; every line written to a bound socket lands here
local function installStubs(prefs, asyncTasks, opts)
    opts = opts or {}
    helper.installImport({
        LrProgressScope = function()
            return {
                setCancelable = function() end,
                setPortionComplete = function() end,
                setCaption = function() end,
                isCanceled = opts.isCanceled or function() return false end,
                done = function() end,
            }
        end,
        LrTasks = {
            startAsyncTask = function(fn)
                if asyncTasks then
                    table.insert(asyncTasks, fn)
                else
                    fn()
                end
            end,
            sleep = opts.sleep
                or function()
                    if opts.stopLoopOnSleep and _G.LightroomAgent_State then _G.LightroomAgent_State.running = false end
                    if opts.onSleep then opts.onSleep(_G.LightroomAgent_State) end
                end,
            pcall = pcall,
        },
        LrDate = opts.clock and {
            currentTime = function() return opts.clock.now end,
            timeFromPosixDate = function(posix) return posix - 978307200 end,
        },
        LrApplicationView = {
            getCurrentModuleName = function() return opts.module or (opts.develop and "develop" or "library") end,
        },
        LrDevelopController = {
            stopTracking = function(committed)
                if opts.develop then table.insert(opts.develop, "commit " .. tostring(committed)) end
            end,
            getSelectedTool = function()
                if opts.develop then table.insert(opts.develop, "read tool") end
                if opts.onToolRead then opts.onToolRead() end
                if opts.tool == "unreadable" then error("no tool", 0) end
                return opts.tool
            end,
        },
        LrApplication = {
            activeCatalog = function()
                return { getPath = function() return "/Users/me/Catalogs/Main.lrcat" end }
            end,
        },
        LrDialogs = { message = function() end },
        LrFunctionContext = {
            postAsyncTaskWithContext = function(_, fn)
                if not opts.runTask then return end
                local context = {
                    addCleanupHandler = function(_, handler)
                        if opts.cleanups then table.insert(opts.cleanups, handler) end
                    end,
                }
                if opts.spawn then
                    opts.spawn(function() fn(context) end)
                else
                    fn(context)
                end
            end,
        },
        LrSocket = {
            bind = function(bindOpts)
                if opts.capturedBinds then table.insert(opts.capturedBinds, bindOpts) end
                if opts.onBind then opts.onBind(bindOpts) end
                return {
                    close = function()
                        if opts.socketOps then table.insert(opts.socketOps, "close") end
                        if opts.onClose then opts.onClose(bindOpts) end
                    end,
                    reconnect = function()
                        if opts.socketOps then table.insert(opts.socketOps, "reconnect") end
                        if opts.onReconnect then opts.onReconnect() end
                        if opts.reconnectError then error(opts.reconnectError) end
                    end,
                    send = function(_, line)
                        if opts.sends then table.insert(opts.sends, line) end
                    end,
                }
            end,
        },
        LrPrefs = { prefsForPlugin = function() return prefs or {} end },
        LrView = { bind = function(binding) return type(binding) == "table" and binding or { key = binding } end },
        LrUUID = { generateUUID = function() return "0000-0000" end },
        LrPathUtils = {
            child = function(a, b) return a .. "/" .. b end,
            getStandardFilePath = function() return opts.documents or "/home" end,
            leafName = helper.leafName,
            removeExtension = helper.removeExtension,
        },
        LrFileUtils = {
            createAllDirectories = opts.createDirectories or function() end,
            exists = function() return false end,
        },
    })
    for name, fn in pairs(opts.fileUtils or {}) do
        import("LrFileUtils")[name] = fn
    end
    package.loaded["shared/JSON"] = {}
    package.loaded["bridge/HandlerLoads"] = nil
    for _, target in pairs(require("Contract").DISPATCH) do
        package.loaded[target[1]] = {}
    end
end

-- Simulate Lightroom loading the InfoProvider file fresh (panel render) or
-- PluginInit requiring it: clear the module cache and re-run its body while
-- _G persists across the load (same Lua state).
local function loadInfoProvider()
    package.loaded.PluginInfoProvider = nil
    return require "PluginInfoProvider"
end

local function pressPanelButton(mod, title)
    local button
    local factory = setmetatable({}, {
        __index = function(_, kind)
            return function(_, args)
                if kind == "push_button" and args.title == title then button = args end
                return args
            end
        end,
    })
    mod.sectionsForTopOfDialog(factory, { addObserver = function() end })
    button.action()
end

local function serving(opts, asyncTasks)
    local binds, sends = {}, {}
    local stubOpts = { runTask = true, stopLoopOnSleep = true, cleanups = {}, capturedBinds = binds, sends = sends }
    for key, value in pairs(opts or {}) do
        stubOpts[key] = value
    end
    installStubs(nil, asyncTasks, stubOpts)
    package.loaded["shared/JSON"] = nil
    package.loaded["shared/Reply"] = nil
    package.loaded["develop/DevelopSession"] = nil
    package.loaded["catalog/CatalogIdentity"] = nil
    package.loaded["bridge/RequestContext"] = nil
    if stubOpts.documents then
        package.loaded["shared/Log"] = dofile("plugin/LightroomAgent.lrplugin/shared/Log.lua")
    end
    local mod = loadInfoProvider()
    mod.startServer()
    local state = _G.LightroomAgent_State
    state.sendConnected = true
    return binds, sends, state
end

local function loadPluginInit()
    package.loaded.PluginInfoProvider = nil
    package.loaded.PluginInit = nil
    require "PluginInit"
end

describe("PluginInfoProvider lifecycle", function()
    before_each(function()
        _G.LightroomAgent_State = nil
        installStubs()
    end)

    it("creates fresh state on first load", function()
        loadInfoProvider()
        assert.is_not_nil(_G.LightroomAgent_State)
        assert.is_false(_G.LightroomAgent_State.running)
    end)

    it("preserves a running server across a Plug-in Manager render", function()
        loadInfoProvider()
        -- Simulate a live server, then a panel render that re-runs the body.
        _G.LightroomAgent_State.running = true
        local sock = { close = function() error("must not close on render") end }
        _G.LightroomAgent_State.requestSocket = sock
        local stateBefore = _G.LightroomAgent_State

        loadInfoProvider()

        assert.are.equal(stateBefore, _G.LightroomAgent_State)
        assert.is_true(_G.LightroomAgent_State.running)
        assert.are.equal(sock, _G.LightroomAgent_State.requestSocket)
    end)

    it("resetForReload stops a stale running instance", function()
        local mod = loadInfoProvider()
        local closed = { request = false, response = false }
        local s = _G.LightroomAgent_State
        s.running = true
        s.token = "tok"
        s.sendConnected = true
        s.receiveConnected = true
        s.requestSocket = { close = function() closed.request = true end }
        s.responseSocket = { close = function() closed.response = true end }

        mod.resetForReload()

        assert.is_false(s.running)
        assert.is_nil(s.requestSocket)
        assert.is_nil(s.responseSocket)
        assert.is_false(s.sendConnected)
        assert.is_false(s.receiveConnected)
        assert.is_nil(s.token)
        assert.is_true(closed.request)
        assert.is_true(closed.response)
    end)

    it("resetForReload is a no-op when nothing is running", function()
        local mod = loadInfoProvider()
        assert.has_no.errors(function() mod.resetForReload() end)
        assert.is_false(_G.LightroomAgent_State.running)
    end)
end)

describe("PluginInfoProvider start removes stale detail render folders", function()
    local BASE = "/home/lightroom-agent-detail"
    local STALE_MS = 360000
    local NOW_MS = 800000000000
    local realOpen
    before_each(function()
        _G.LightroomAgent_State = nil
        realOpen = io.open
        io.open = function(path, mode, ...)
            if mode and mode:find("w", 1, true) then return { write = function() end, close = function() end } end
            return realOpen(path, mode, ...)
        end
    end)
    after_each(function() io.open = realOpen end)

    local function startedOver(entries, links)
        local disk = {}
        for path, kind in pairs(entries) do
            disk[path] = kind
        end
        local function children(directory)
            local list = {}
            for path in pairs(disk) do
                if path:match("^(.+)/[^/]+$") == directory then list[#list + 1] = path end
            end
            table.sort(list)
            local index = 0
            return function()
                index = index + 1
                return list[index]
            end
        end
        installStubs(nil, nil, {
            clock = { now = NOW_MS / 1000 },
            fileUtils = {
                exists = function(path) return disk[path] or false end,
                directoryEntries = function(directory) return children(directory) end,
                resolveAllAliases = function(path)
                    for link, target in pairs(links) do
                        if path == link then return target end
                        if path:sub(1, #link + 1) == link .. "/" then return target .. path:sub(#link + 1) end
                    end
                    return path
                end,
                delete = function(path)
                    for found in pairs(disk) do
                        if found:sub(1, #path + 1) == path .. "/" then disk[found] = nil end
                    end
                    disk[path] = nil
                    return true
                end,
            },
        })
        loadInfoProvider().startServer()
        return disk
    end

    it("removes only its own subfolders named past the threshold by LrDate's clock", function()
        local past = string.format("%s/%d-1", BASE, NOW_MS - STALE_MS - 1)
        local at = string.format("%s/%d-2", BASE, NOW_MS - STALE_MS)
        local younger = string.format("%s/%d-3", BASE, NOW_MS - 1000)
        local foreign = BASE .. "/old-render"
        local file = string.format("%s/%d-4", BASE, NOW_MS - STALE_MS - 1)
        local linked = string.format("%s/%d-5", BASE, NOW_MS - STALE_MS - 1)
        local entries = {
            [BASE] = "directory",
            [past] = "directory",
            [past .. "/render.jpg"] = "file",
            [at] = "directory",
            [at .. "/render.jpg"] = "file",
            [younger] = "directory",
            [foreign] = "directory",
            [foreign .. "/render.jpg"] = "file",
            [file] = "file",
            [linked] = "directory",
            [linked .. "/photo.jpg"] = "file",
        }

        local disk = startedOver(entries, { [linked] = "/Users/me/Pictures/Shoot" })

        local expected = {}
        for path, kind in pairs(entries) do
            if path ~= past and path ~= past .. "/render.jpg" then expected[path] = kind end
        end
        assert.are.same(expected, disk)
    end)

    it("removes nothing when its parent folder resolves outside Lightroom's temporary folder", function()
        local entries = {
            [BASE] = "directory",
            [string.format("%s/%d-1", BASE, NOW_MS - STALE_MS - 1)] = "directory",
            [string.format("%s/%d-1/photo.jpg", BASE, NOW_MS - STALE_MS - 1)] = "file",
            [string.format("%s/%d-2", BASE, NOW_MS - 7 * 86400000)] = "directory",
        }

        local disk = startedOver(entries, { [BASE] = "/Users/me/Pictures" })

        assert.are.same(entries, disk)
    end)

    it("still removes its stale subfolders when Lightroom's temporary folder is itself a link", function()
        local stale = string.format("%s/%d-1", BASE, NOW_MS - STALE_MS - 1)
        local entries = { [BASE] = "directory", [stale] = "directory", [stale .. "/render.jpg"] = "file" }

        local disk = startedOver(entries, { ["/home"] = "/private/home" })

        assert.are.same({ [BASE] = "directory" }, disk)
    end)

    it("leaves names its own renders never take", function()
        local old = NOW_MS - 7 * 86400000
        local entries = { [BASE] = "directory" }
        for _, leaf in ipairs({
            "2024-12",
            "99999999999-1",
            string.format("0%d-1", old),
            string.format("%d-0", old),
            string.format("%d-01", old),
            string.format("%d-", old),
        }) do
            entries[BASE .. "/" .. leaf] = "directory"
        end

        local disk = startedOver(entries, {})

        assert.are.same(entries, disk)
    end)
end)

-- Auto-start scheduling itself is covered by PluginInit_spec.lua; here we
-- only assert that PluginInit wires the reload teardown into the real module.
describe("PluginInit reload reset", function()
    before_each(function() _G.LightroomAgent_State = nil end)

    it("resets a surviving running instance on reload", function()
        installStubs({ autoStartServer = false })
        local closed = false
        _G.LightroomAgent_State = {
            running = true,
            requestSocket = { close = function() closed = true end },
            responseSocket = nil,
            sendConnected = true,
            receiveConnected = false,
            requestsProcessed = 7,
            lastEvent = "12:00:00",
            requestPort = 12345,
            responseNeedsRebind = true,
            log = {},
            token = "tok",
        }

        loadPluginInit()

        assert.is_false(_G.LightroomAgent_State.running)
        assert.is_nil(_G.LightroomAgent_State.requestSocket)
        assert.is_true(closed)
        -- Transient state returns to fresh-state defaults.
        assert.are.equal(0, _G.LightroomAgent_State.requestsProcessed)
        assert.is_nil(_G.LightroomAgent_State.lastEvent)
        assert.is_nil(_G.LightroomAgent_State.requestPort)
        assert.is_false(_G.LightroomAgent_State.responseNeedsRebind)
    end)
end)

describe("PluginInfoProvider server task", function()
    local realOpen
    before_each(function()
        _G.LightroomAgent_State = nil
        -- startServer writes a token file; stub ONLY the write so it never
        -- touches disk. Delegate every other open to the real io.open --
        -- under CI's luarocks `require` loader, manifest reads call
        -- io.open(path):read(), and a fake handle there breaks module loading.
        realOpen = io.open
        io.open = function(path, mode, ...)
            if mode and mode:find("w", 1, true) then return { write = function() end, close = function() end } end
            return realOpen(path, mode, ...)
        end
    end)
    after_each(function() io.open = realOpen end)

    local function pluginModules()
        local names = {}
        for _, file in ipairs(helper.pluginLuaFiles()) do
            names[#names + 1] = file:match("^(.+)%.lua$")
        end
        return names
    end

    local function permissiveImports()
        local installed = _G.import
        local function anything()
            return setmetatable({}, {
                __index = function()
                    return function() end
                end,
                __call = function() end,
            })
        end
        _G.import = function(name)
            local found, module = pcall(installed, name)
            if found then return module end
            return anything()
        end
    end

    it("loads every module a call can run when the plug-in initialises, before any request names it", function()
        installStubs({ autoStartServer = false })
        permissiveImports()
        for _, name in ipairs(pluginModules()) do
            package.loaded[name] = nil
        end

        loadPluginInit()

        for _, target in pairs(require("Contract").DISPATCH) do
            assert.is_table(package.loaded[target[1]], target[1])
        end
        assert.is_table(package.loaded["masks/HandlerAiMasks"])
    end)

    it(
        "modules_load_only_through_the_loader: require names only PluginLoader, and modules load at the top level",
        function()
            local inside, required = {}, {}
            for _, name in ipairs(pluginModules()) do
                local number = 0
                for line in io.lines("plugin/LightroomAgent.lrplugin/" .. name .. ".lua") do
                    number = number + 1
                    local code = line:gsub("%-%-.*$", "")
                    for start in code:gmatch("()%f[%w_]require%f[^%w_]") do
                        local member = code:sub(start - 1, start - 1):match("[%.:]")
                        if not member and not code:sub(start):match("^require%s*%(?%s*['\"]PluginLoader['\"]") then
                            required[#required + 1] = name .. ".lua:" .. number
                        end
                    end
                    local loads = code:match("%f[%w_]require%s*%(?%s*['\"]")
                        or code:match("%f[%w_]PluginLoader%.load%s*%(?%s*['\"]")
                    if code:match("^%s+") and loads then inside[#inside + 1] = name .. ".lua:" .. number end
                end
            end
            assert.are.same({ inside = {}, required = {} }, { inside = inside, required = required })
        end
    )

    it("binds the contract's default ports when the Plug-in Manager sets none", function()
        local contract = require "Contract"
        finally(function() package.loaded.Contract = contract end)
        package.loaded.Contract = setmetatable(
            { DEFAULT_REQUEST_PORT = 50001, DEFAULT_RESPONSE_PORT = 50002 },
            { __index = contract }
        )

        local binds = serving()

        assert.are.same({ 50001, 50002 }, { binds[1].port, binds[2].port })
    end)

    it("plugin_manager_fields_are_bound_to_the_property_table: saved values shown, typed port saved", function()
        local prefs = { requestPort = 50011, responsePort = 50012, autoStartServer = false }
        local binds = {}
        installStubs(prefs, nil, { runTask = true, stopLoopOnSleep = true, cleanups = {}, capturedBinds = binds })
        local mod = loadInfoProvider()
        local values, observers = {}, {}
        local properties = setmetatable({
            addObserver = function(_, key, observer) observers[key] = observer end,
        }, {
            __index = values,
            __newindex = function(self, key, value)
                values[key] = value
                if observers[key] then observers[key](self, key, value) end
            end,
        })
        local factory = setmetatable({}, {
            __index = function(_, kind)
                return function(_, args)
                    args.kind = kind
                    return args
                end
            end,
        })
        local controls = {}
        local function collect(view, object)
            object = view.bind_to_object or object
            local label
            for _, child in ipairs(view) do
                if child.kind == "static_text" then label = child.title end
                if type(child.value) == "table" then
                    controls[child.kind == "checkbox" and child.title or label] = {
                        object = child.value.bind_to_object or child.bind_to_object or object,
                        key = child.value.key,
                    }
                end
                collect(child, object)
            end
        end
        for _, section in ipairs(mod.sectionsForTopOfDialog(factory, properties)) do
            collect(section, nil)
        end

        local shown = {}
        for label, control in pairs(controls) do
            assert.are.equal(properties, control.object, label .. " is not bound to the section's property table")
            shown[label] = control.object[control.key]
        end
        assert.are.same({
            ["Auto-start server on Lightroom launch"] = false,
            ["Request port:"] = 50011,
            ["Response port:"] = 50012,
        }, shown)

        local requestField = controls["Request port:"]
        requestField.object[requestField.key] = 50021
        pressPanelButton(mod, "Start Server")

        assert.are.equal(50021, prefs.requestPort)
        assert.are.same({ 50021, 50012 }, { binds[1].port, binds[2].port })
    end)

    it("shows the same status in the Plug-in Manager panel and the Library menu item", function()
        local shown = {}
        installStubs({ requestPort = 50011, responsePort = 50012 }, nil, {
            runTask = true,
            stopLoopOnSleep = true,
            cleanups = {},
        })
        local stubbed = _G.import
        _G.import = function(name)
            if name == "LrDialogs" then
                return { message = function(title, text) shown[#shown + 1] = { title, text } end }
            end
            return stubbed(name)
        end
        local mod = loadInfoProvider()
        mod.startServer()
        local panelText
        local factory = setmetatable({}, {
            __index = function(_, kind)
                return function(_, args)
                    if kind == "static_text" and type(args.title) == "string" and args.title:find("^Running:") then
                        panelText = args.title
                    end
                    return args
                end
            end,
        })
        mod.sectionsForTopOfDialog(factory, { addObserver = function() end })

        dofile("plugin/LightroomAgent.lrplugin/MenuShowStatus.lua")

        assert.truthy(panelText:find("Request port: 50011 (mode=receive)", 1, true))
        assert.are.same({ { "Lightroom Agent Status", panelText } }, shown)
    end)

    it("exports only what Lightroom and the plug-in's own scripts read", function()
        local entrypoints = { "resetForReload", "sectionsForTopOfDialog", "startServer" }
        local allowed = {}
        for _, key in ipairs(entrypoints) do
            allowed[key] = true
        end
        local readers = {}
        for _, name in ipairs(pluginModules()) do
            if name ~= "PluginInfoProvider" then
                local file = io.open("plugin/LightroomAgent.lrplugin/" .. name .. ".lua")
                local source = "\n" .. file:read("*a")
                file:close()
                local function collect(pattern)
                    for key in source:gmatch(pattern) do
                        if not allowed[key] then readers[#readers + 1] = name .. ".lua reads " .. key end
                    end
                end
                collect('%.load%s*%(?%s*"PluginInfoProvider"%s*%)%.([%a_]+)')
                for binding in
                    source:gmatch('local%s+([%a_][%w_]*)%s*=%s*PluginLoader%.load%s*%(?%s*"PluginInfoProvider"')
                do
                    collect("%f[%w_]" .. binding .. "%.([%a_]+)")
                end
            end
        end
        local info = io.open("plugin/LightroomAgent.lrplugin/Info.lua"):read("*a")
        assert.truthy(info:find('LrPluginInfoProvider = "PluginInfoProvider.lua"', 1, true))
        assert.are.same({}, readers)

        installStubs()
        local keys = {}
        for key in pairs(loadInfoProvider()) do
            keys[#keys + 1] = key
        end
        table.sort(keys)
        assert.are.same(entrypoints, keys)
    end)

    it(
        "progress_titles_are_gerunds: every progress report and batch names a gerund title, apart from silent saved settings reads",
        function()
            local OPENS = { ["("] = true, ["{"] = true, ["["] = true }
            local CLOSES = { [")"] = true, ["}"] = true, ["]"] = true }
            local function walk(text, from, visit)
                local depth, index = 0, from
                while index <= #text do
                    local char = text:sub(index, index)
                    if char == '"' or char == "'" then
                        index = index + 1
                        while index <= #text and text:sub(index, index) ~= char do
                            if text:sub(index, index) == "\\" then index = index + 1 end
                            index = index + 1
                        end
                    elseif text:sub(index, index + 1) == "--" then
                        index = text:find("\n", index, true) or #text
                    else
                        if CLOSES[char] then depth = depth - 1 end
                        if visit(index, char, depth) then return index end
                        if OPENS[char] then depth = depth + 1 end
                    end
                    index = index + 1
                end
            end
            local function argumentsAt(text, open)
                local parts, start = {}, open + 1
                local close = walk(text, open, function(index, char, depth)
                    if depth == 1 and (char == "," or char == ";") then
                        parts[#parts + 1] = text:sub(start, index - 1)
                        start = index + 1
                    end
                    return depth == 0 and CLOSES[char]
                end)
                parts[#parts + 1] = text:sub(start, (close or #text + 1) - 1)
                return parts
            end
            local function gerund(expression)
                local title = expression
                    and (expression:match('^%s*"([^"]*)"%s*$') or expression:match("^%s*'([^']*)'%s*$"))
                local word = title and title:match("^(%a+)")
                return word ~= nil and word:sub(-3) == "ing"
            end

            local problems, silent = {}, {}
            local calls, references = { PhotoBatch = 0, DevelopBatch = 0 }, { PhotoBatch = 0, DevelopBatch = 0 }
            for _, name in ipairs(pluginModules()) do
                local file = name .. ".lua"
                local source = assert(io.open("plugin/LightroomAgent.lrplugin/" .. file)):read("*a")
                local function site(position)
                    local _, breaks = source:sub(1, position):gsub("\n", "")
                    return file .. ":" .. (breaks + 1)
                end
                for start, open in source:gmatch("()[%w_.]*:report%s*()%(") do
                    if not source:sub(1, start - 1):match("function%s*$") then
                        if name ~= "catalog/PhotoBatch" and not gerund(argumentsAt(source, open)[4]) then
                            problems[#problems + 1] = site(start) .. ": report names no gerund title"
                        end
                    end
                end
                if name ~= "catalog/PhotoBatch" and name ~= "develop/DevelopBatch" then
                    for module in pairs(calls) do
                        for _ in source:gmatch("%f[%w_]" .. module .. "%.run%f[^%w_]") do
                            references[module] = references[module] + 1
                        end
                        for start, open in source:gmatch("()%f[%w_]" .. module .. "%.run%s*()%(") do
                            calls[module] = calls[module] + 1
                            local operation = argumentsAt(source, open)[3] or ""
                            if not operation:match("^%s*{") then
                                problems[#problems + 1] = site(start)
                                    .. ": "
                                    .. module
                                    .. ".run takes no operation table"
                            else
                                local progress
                                for _, field in ipairs(argumentsAt(operation, operation:find("{", 1, true))) do
                                    progress = progress or field:match("^%s*progress%s*=%s*(.-)%s*$")
                                end
                                if progress == nil then
                                    silent[file] = true
                                elseif not gerund(progress) then
                                    problems[#problems + 1] = site(start) .. ": progress is no gerund literal"
                                end
                            end
                        end
                    end
                end
            end
            table.sort(problems)

            assert.is_true(calls.PhotoBatch > 0 and calls.DevelopBatch > 0)
            assert.are.same(
                { references = calls, problems = {}, silent = { ["develop/SavedSettingsBatch.lua"] = true } },
                { references = references, problems = problems, silent = silent }
            )
        end
    )

    describe("a handler module's load result", function()
        local binds, sends
        local function initialised(prefs)
            binds, sends = {}, {}
            installStubs(
                prefs or { autoStartServer = false },
                nil,
                { runTask = true, stopLoopOnSleep = true, cleanups = {}, capturedBinds = binds, sends = sends }
            )
            package.loaded["shared/JSON"], package.loaded["shared/Reply"], package.loaded["develop/DevelopSession"] =
                nil, nil, nil
        end
        local function startFromPanel()
            pressPanelButton(loadInfoProvider(), "Start Server")
            _G.LightroomAgent_State.sendConnected = true
        end
        local function answer(action)
            local state = _G.LightroomAgent_State
            binds[1].onMessage(
                nil,
                '{"budget_ms":30000,"expires_at_ms":9999999999999,"hello":"'
                    .. state.token
                    .. '","id":"'
                    .. action
                    .. '","action":"'
                    .. action
                    .. '"}'
            )
            return require("shared/JSON"):decode(sends[#sends])
        end
        local function failingOnce(name, cause, module)
            local attempts = 0
            package.loaded[name] = nil
            package.preload[name] = function()
                attempts = attempts + 1
                if attempts == 1 then error(cause, 0) end
                return module or {}
            end
            return function() return attempts end
        end
        after_each(function()
            for _, name in ipairs({ "catalog/HandlerSearch", "masks/HandlerBrushMasks", "develop/DevelopCurves" }) do
                package.preload[name] = nil
            end
        end)

        it(
            "is the module loaded at init, even when its source changes before the server starts from the panel",
            function()
                initialised()
                package.loaded["catalog/HandlerSearch"] = nil
                package.preload["catalog/HandlerSearch"] = function()
                    return { searchPhotos = function() return { loaded = "at init" } end }
                end
                loadPluginInit()
                package.preload["catalog/HandlerSearch"] = function()
                    return { searchPhotos = function() return { loaded = "later" } end }
                end

                startFromPanel()

                assert.are.equal("at init", answer("search_photos").result.data.loaded)
            end
        )

        local function loadErrors()
            local log = require "shared/Log"
            local original = log.error
            local errors = {}
            log.error = function(message) errors[#errors + 1] = message end
            finally(function() log.error = original end)
            return errors
        end

        it("answers every action of a module whose first load failed with that cause, loading it once", function()
            initialised()
            local errors = loadErrors()
            local healthy = { searchPhotos = function() return { healthy = true } end }
            package.loaded["catalog/HandlerSearch"] = healthy
            local attempts = failingOnce(
                "masks/HandlerBrushMasks",
                "HandlerBrushMasks.lua:7: broken",
                { createBrushMask = function() return {} end, addBrushStrokes = function() return {} end }
            )
            loadPluginInit()
            assert.are.same({ "Could not load masks/HandlerBrushMasks: HandlerBrushMasks.lua:7: broken" }, errors)
            startFromPanel()

            for _, action in ipairs({ "create_brush_mask", "add_brush_strokes" }) do
                local refusal = answer(action)
                assert.matches("HandlerBrushMasks.lua:7: broken", refusal.error, 1, true)
                assert.are.equal("none", refusal.effect)
                assert.are.equal(0, _G.LightroomAgent_State.inFlightRequests)
            end
            loadInfoProvider()
            assert.matches("HandlerBrushMasks.lua:7: broken", answer("add_brush_strokes").error, 1, true)
            assert.is_true(answer("ping").result.data.pong)
            assert.is_true(answer("search_photos").result.data.healthy)
            assert.are.equal(healthy, package.loaded["catalog/HandlerSearch"])
            assert.are.equal(1, attempts())
        end)

        it("answers a module's actions with the cause a dependency raised during its first load", function()
            initialised()
            permissiveImports()
            package.loaded["develop/HandlerDevelop"] = nil
            local attempts = failingOnce("develop/DevelopCurves", "DevelopCurves.lua:4: broken")
            loadPluginInit()
            startFromPanel()

            for _, action in ipairs({ "copy_develop_settings", "list_develop_presets" }) do
                assert.matches("DevelopCurves.lua:4: broken", answer(action).error, 1, true)
            end
            assert.are.equal(1, attempts())
        end)

        it("logs both independent failures at each init and keeps the first results across a stopped reload", function()
            initialised()
            local errors = loadErrors()
            local search = failingOnce("catalog/HandlerSearch", "search unavailable")
            local attempts = failingOnce("masks/HandlerBrushMasks", "HandlerBrushMasks.lua:7: broken")
            local first = "Could not load catalog/HandlerSearch: search unavailable"
            local second = "Could not load masks/HandlerBrushMasks: HandlerBrushMasks.lua:7: broken"
            loadPluginInit()
            assert.are.same({ first, second }, errors)
            loadPluginInit()
            assert.are.same({ first, second, first, second }, errors)
            startFromPanel()

            assert.are.equal(first, answer("search_photos").error)
            assert.matches("HandlerBrushMasks.lua:7: broken", answer("create_brush_mask").error, 1, true)
            assert.are.equal(1, search())
            assert.are.equal(1, attempts())
        end)
    end)

    it("catalog_info_commits_no_pending_edit: nor do ping, previews, focus reads or mask status", function()
        local events = {}
        local binds, _, state = serving({ develop = events })
        package.loaded["catalog/HandlerSearch"] = {
            searchPhotos = function()
                events[#events + 1] = "search"
                return {}
            end,
        }
        package.loaded["catalog/HandlerCatalogInfo"] = {
            get = function()
                events[#events + 1] = "catalog info"
                return {}
            end,
        }
        package.loaded["export/HandlerPreview"] = {
            renderPreview = function()
                events[#events + 1] = "preview"
                return {}
            end,
            renderDuplicatePreview = function()
                events[#events + 1] = "duplicate preview"
                return {}
            end,
        }
        package.loaded["catalog/HandlerMetadata"] = {
            getFocusSources = function()
                events[#events + 1] = "focus sources"
                return {}
            end,
            projectFocusSubjects = function()
                events[#events + 1] = "projection"
                return {}
            end,
        }

        package.loaded["masks/HandlerMasks"] = {
            getMaskStatus = function()
                events[#events + 1] = "mask status"
                return {}
            end,
        }

        for _, action in ipairs({
            "get_catalog_info",
            "ping",
            "render_preview",
            "render_duplicate_preview",
            "read_focus_sources",
            "project_focus_subjects",
            "get_mask_status",
            "search_photos",
        }) do
            binds[1].onMessage(
                nil,
                '{"budget_ms":30000,"expires_at_ms":9999999999999,"hello":"'
                    .. state.token
                    .. '","id":"'
                    .. action
                    .. '","action":"'
                    .. action
                    .. '"}'
            )
        end

        assert.are.same({
            "catalog info",
            "preview",
            "duplicate preview",
            "focus sources",
            "projection",
            "mask status",
            "commit true",
            "search",
        }, events)
    end)

    it("rotate_photos_commits_no_pending_edit_at_dispatch: its crop step reads before any commit", function()
        local events = {}
        local binds, _, state = serving({ develop = events })
        package.loaded["develop/HandlerRotate"] = {
            rotate = function()
                events[#events + 1] = "rotate"
                return {}
            end,
        }

        binds[1].onMessage(
            nil,
            '{"budget_ms":30000,"expires_at_ms":9999999999999,"hello":"'
                .. state.token
                .. '","id":"rotate","action":"rotate_photos","params":{"photo_ids":["1"],"direction":"left"}}'
        )

        assert.are.same({ "rotate" }, events)
    end)

    describe("while Develop shows the crop tool", function()
        local CROPPING = "the crop tool is open in Develop: finish or cancel the crop in Lightroom, then call again"

        local function calling(opts)
            local events = {}
            local binds, sends, state = serving({
                develop = events,
                tool = opts.tool or "crop",
                module = opts.module,
                clock = opts.clock,
                onToolRead = opts.onToolRead,
            })
            local function handler(name)
                return function()
                    events[#events + 1] = name
                    return { ran = name }
                end
            end
            package.loaded["spots/HandlerSpots"] = {
                create = handler("create_spot"),
                list = handler("list_spots"),
                drivesDevelop = { create = function(args) return args.generative == true end },
            }
            package.loaded["develop/HandlerDevelop"] = { applyDenoise = handler("apply_denoise") }
            package.loaded["catalog/HandlerOrganization"] = { setRatingAndFlag = handler("set_rating_and_flag") }
            package.loaded["export/HandlerExport"] = { renderSaved = handler("render_saved") }
            package.loaded["masks/HandlerRangeMasks"] = nil
            local ranges = require "masks/HandlerRangeMasks"
            ranges.createRangeMask = handler("create_range_mask")
            local JSON = require "shared/JSON"
            return function(action, params, cancelled)
                local RequestContext = require "bridge/RequestContext"
                local new = RequestContext.new
                RequestContext.new = function(...)
                    local context = new(...)
                    context.cancelled = cancelled
                    return context
                end
                binds[1].onMessage(
                    nil,
                    JSON:encode({
                        hello = state.token,
                        id = "c1",
                        action = action,
                        params = params or {},
                        budget_ms = 30000,
                        expires_at_ms = helper.FAR_EXPIRY_MS,
                    })
                )
                RequestContext.new = new
                return JSON:decode(sends[#sends]), events
            end
        end

        for _, case in ipairs({
            {
                what = "a depth range",
                action = "create_range_mask",
                params = { photo_ids = { "2" }, type = "depth", depth = { min = 0, max = 0.3 } },
            },
            {
                what = "a colour range Lightroom samples, which may open the photo",
                action = "create_range_mask",
                params = { photo_ids = { "2" }, type = "color", color = { sample_point = { x = 0.2, y = 0.5 } } },
            },
            {
                what = "a call that opens Remove",
                action = "create_spot",
                params = { type = "remove", generative = true },
            },
            { what = "a read that switches Develop's photo", action = "list_spots", params = { photo_ids = { "2" } } },
            {
                what = "a write that switches Develop's photo",
                action = "apply_denoise",
                params = { photo_ids = { "2" } },
            },
        }) do
            it("refuses " .. case.what .. ", failed with nothing committed", function()
                local call = calling({})

                local answer, events = call(case.action, case.params)

                assert.are.same({ "read tool" }, events)
                assert.are.same({ CROPPING, "none" }, { answer.error, answer.effect })
            end)
        end

        for _, case in ipairs({
            {
                what = "a luminance range",
                params = { photo_ids = { "2" }, type = "luminance", luminance = { min = 0.3, max = 0.6 } },
            },
            {
                what = "a colour range with a given sample",
                params = {
                    photo_ids = { "2" },
                    type = "color",
                    color = { sample = { x = 0.2, y = 0.5, l = 0.4, a = 0.5, b = 0.5 } },
                },
            },
            {
                what = "a colour range copied with copy_sample_from",
                params = { photo_ids = { "2" }, type = "color", copy_sample_from = { mask_id = "C1", tool_id = "T1" } },
            },
        }) do
            it("allows " .. case.what .. " without checking the crop tool", function()
                local call = calling({})

                local answer, events = call("create_range_mask", case.params)

                assert.are.same({ "commit true", "create_range_mask" }, events)
                assert.are.same({ ran = "create_range_mask" }, answer.result.data)
            end)
        end

        it("leaves a saved-settings render to its handler, which renders a warm photo while cropping", function()
            local call = calling({})

            local answer, events = call("render_saved", { photo_id = "2", long_edge = 864, tool = "render_photo" })

            assert.are.same({ "commit true", "render_saved" }, events)
            assert.are.same({ ran = "render_saved" }, answer.result.data)
        end)

        it("refuses a Develop tool it cannot read as one that may be the crop tool", function()
            local call = calling({ tool = "unreadable" })

            local answer, events = call("list_spots", { photo_ids = { "2" } })

            assert.are.same({ "read tool" }, events)
            assert.are.same({
                "Lightroom did not report which Develop tool is open, so the crop tool may be open: finish or cancel any crop in Lightroom, then call again",
                "none",
            }, { answer.error, answer.effect })
        end)

        it(
            "answers a cancelled call as cancelled, not with the crop instruction, while the crop tool is open",
            function()
                local call = calling({ tool = "crop" })

                local answer, events = call("list_spots", { photo_ids = { "2" } }, true)

                assert.are.same({ "read tool" }, events)
                assert.are.same(
                    { "the call was cancelled before list_spots started", "none" },
                    { answer.error, answer.effect }
                )
            end
        )

        it("answers a cancelled call as cancelled with neither a commit nor the handler", function()
            local call = calling({ tool = "loupe" })

            local answer, events = call("list_spots", { photo_ids = { "2" } }, true)

            assert.are.same({ "read tool" }, events)
            assert.are.same(
                { "the call was cancelled before list_spots started", "none" },
                { answer.error, answer.effect }
            )
        end)

        it("runs a call that switches no photo in Develop: a plain spot and a catalog write", function()
            local call = calling({})

            local spot = call("create_spot", { type = "heal" })
            local rating, events = call("set_rating_and_flag", {})

            assert.are.same(
                { { ran = "create_spot" }, { ran = "set_rating_and_flag" } },
                { spot.result.data, rating.result.data }
            )
            assert.are.same({ "commit true", "create_spot", "commit true", "set_rating_and_flag" }, events)
        end)

        it("runs neither the commit nor the handler when the time runs out during the tool read", function()
            local clock = { now = 0 }
            local call = calling({ tool = "loupe", clock = clock, onToolRead = function() clock.now = 31 end })

            local answer, events = call("list_spots", { photo_ids = { "2" } })

            assert.are.same({ "read tool" }, events)
            assert.are.same(
                { "the call's time ran out before list_spots started", "none" },
                { answer.error, answer.effect }
            )
        end)

        it("refuses nothing outside Develop", function()
            local call = calling({ module = "library" })

            local answer = call("list_spots", { photo_ids = { "2" } })

            assert.are.same({ ran = "list_spots" }, answer.result.data)
        end)
    end)

    describe("phase timings", function()
        local documents
        after_each(function()
            package.loaded["shared/Log"] = nil
            os.execute('rm -rf "' .. documents .. '"')
        end)

        it("logs_each_phase_of_a_call: one millisecond-stamped line per phase with the call's id, in order", function()
            documents = io.popen("mktemp -d"):read("*l")
            local clock = { now = 0 }
            local asyncTasks = {}
            local binds = serving({
                clock = clock,
                documents = documents,
                createDirectories = function(dir) os.execute('mkdir -p "' .. dir .. '"') end,
                sleep = function(seconds)
                    clock.now = clock.now + seconds
                    _G.LightroomAgent_State.running = false
                end,
            }, asyncTasks)
            local state = _G.LightroomAgent_State
            local catalog = {
                withWriteAccessDo = function(_, _, fn)
                    clock.now = clock.now + 0.25
                    fn()
                    return "executed"
                end,
                withReadAccessDo = function(_, fn) fn() end,
            }
            local photo = { localIdentifier = 7, getDevelopSettings = function() return {} end }
            package.loaded["develop/DevelopReadBack"] = nil
            package.loaded["develop/DevelopCurves"] = nil
            package.loaded["catalog/HandlerOrganization"] = {
                setRatingAndFlag = function(_, context)
                    require("catalog/CatalogWrite").run(context, catalog, "Set Rating", function() end)
                    require("develop/DevelopReadBack").readAfterWrite(context, catalog, photo)
                    return { ran = true }
                end,
            }
            local JSON = require "shared/JSON"
            local posix = 1765283696
            clock.now = posix - 978307200 + 0.125

            binds[1].onMessage(
                nil,
                JSON:encode({
                    hello = state.token,
                    id = "r1",
                    action = "set_rating_and_flag",
                    params = {},
                    budget_ms = 30000,
                    expires_at_ms = helper.FAR_EXPIRY_MS,
                })
            )
            binds[1].onMessage(
                nil,
                JSON:encode({
                    hello = state.token,
                    id = "heartbeat",
                    action = "ping",
                    params = {},
                    budget_ms = 30000,
                    expires_at_ms = helper.FAR_EXPIRY_MS,
                })
            )
            clock.now = clock.now + 0.1
            while #asyncTasks > 0 do
                table.remove(asyncTasks, 1)()
            end

            local lines = {}
            for line in io.lines(documents .. "/LrClassicLogs/LightroomAgent.log") do
                assert.is_nil(line:find("id=heartbeat", 1, true))
                if line:find("id=r1", 1, true) then lines[#lines + 1] = line end
            end
            local function at(seconds)
                return os.date("%Y-%m-%d %H:%M:%S", posix + math.floor(seconds))
                    .. string.format(".%03d [info] ", (seconds % 1) * 1000)
            end
            local phase = "Phase id=r1 action=set_rating_and_flag phase="
            assert.are.same({
                at(0.225) .. "Request id=r1 action=set_rating_and_flag",
                at(0.225) .. phase .. "task_wait ms=100",
                at(0.225) .. phase .. "commit ms=0",
                at(0.475) .. phase .. "gate_wait ms=250 (Set Rating)",
                at(2.475) .. phase .. "settle ms=2000",
                at(2.475) .. phase .. "handler ms=2250",
                at(2.475) .. phase .. "reply ms=0",
            }, lines)
        end)
    end)

    describe("a stopped request", function()
        it("lets Lightroom Cancel during view restoration override a time stop", function()
            local clock, cancelled = { now = 0 }, false
            local binds, sends, state = serving({
                clock = clock,
                isCanceled = function() return cancelled end,
            })
            local photos = { helper.fakePhoto({ id = "1" }), helper.fakePhoto({ id = "2" }) }
            local catalog = helper.fakeCatalog({ photos = photos })
            catalog.getActiveSources = function() return {} end
            catalog.getTargetPhoto = function()
                if clock.now > 0 then cancelled = true end
                return photos[1]
            end
            package.loaded["catalog/PhotoBatch"] = nil
            package.loaded["develop/DevelopBatch"] = nil
            package.loaded["develop/HandlerDevelop"] = {
                applyDenoise = function(args, context)
                    return require("develop/DevelopBatch").run(context, catalog, {
                        inputs = args.photo_ids,
                        progress = "Applying Denoise",
                        restoreView = true,
                        reserveSeconds = 60,
                        each = function()
                            clock.now = 245
                            return { status = "applied" }
                        end,
                    })
                end,
            }
            local JSON = require "shared/JSON"
            binds[1].onMessage(
                nil,
                JSON:encode({
                    hello = state.token,
                    id = "r1",
                    action = "apply_denoise",
                    params = { photo_ids = { 1, 2 } },
                    budget_ms = 300000,
                    expires_at_ms = helper.FAR_EXPIRY_MS,
                })
            )
            local answer = JSON:decode(sends[#sends])
            assert.is_true(cancelled)
            assert.is_nil(answer.error)
            assert.are.same({ { photo_id = "1", status = "applied" } }, answer.result.data.results)
            assert.are.same({ 2 }, answer.result.remaining)
            assert.are.equal("cancelled", answer.result.stop_cause)
        end)

        local function dispatching(budgetMs, duringCommit, expiresAtMs)
            local events = {}
            local clock = { now = 0 }
            local asyncTasks = {}
            local binds, sends, state = serving({ develop = events, clock = clock }, asyncTasks)
            package.loaded["catalog/HandlerOrganization"] = {
                setRatingAndFlag = function()
                    events[#events + 1] = "handler"
                    return { ran = true }
                end,
            }
            package.loaded["export/HandlerPreview"] = {
                renderPreview = function()
                    events[#events + 1] = "handler"
                    return { ran = true }
                end,
            }
            local DevelopSession = require "develop/DevelopSession"
            local commit = DevelopSession.commitPendingEdits
            DevelopSession.commitPendingEdits = function()
                commit()
                if duringCommit then duringCommit(state.activeRequests.r1, clock, binds, state) end
            end
            local JSON = require "shared/JSON"
            local function request(action)
                binds[1].onMessage(
                    nil,
                    JSON:encode({
                        hello = state.token,
                        id = "r1",
                        action = action,
                        params = {},
                        budget_ms = budgetMs,
                        expires_at_ms = expiresAtMs or helper.FAR_EXPIRY_MS,
                    })
                )
            end
            local function run()
                while #asyncTasks > 0 do
                    table.remove(asyncTasks, 1)()
                end
                return JSON:decode(sends[#sends]), events
            end
            local function cancel()
                binds[1].onMessage(
                    nil,
                    JSON:encode({ hello = state.token, action = "cancel", params = { request_id = "r1" } })
                )
            end
            return request, run, cancel
        end

        for _, case in ipairs({
            {
                what = "was cancelled while queued",
                budget = 30000,
                cancelled = true,
                reason = "the call was cancelled",
            },
            { what = "has spent its budget", budget = 0, cancelled = false, reason = "the call's time ran out" },
        }) do
            for _, action in ipairs({ "set_rating_and_flag", "render_preview" }) do
                it(
                    "dispatch_refuses_a_stopped_request: runs no commit and no handler when "
                        .. action
                        .. " "
                        .. case.what,
                    function()
                        local request, run, cancel = dispatching(case.budget)

                        request(action)
                        if case.cancelled then cancel() end
                        local answer, events = run()

                        assert.are.same({}, events)
                        assert.are.equal("none", answer.effect)
                        assert.is_nil(answer.result)
                        assert.are.equal(case.reason .. " before " .. action .. " started", answer.error)
                        assert.are.equal(case.cancelled or nil, answer.cancelled_before_start)
                    end
                )
            end
        end

        for _, case in ipairs({
            {
                what = "is cancelled during the commit",
                cancelled = true,
                stop = function(_, _, binds, state)
                    binds[1].onMessage(
                        nil,
                        '{"hello":"' .. state.token .. '","action":"cancel","params":{"request_id":"r1"}}'
                    )
                end,
                reason = "the call was cancelled before set_rating_and_flag started",
            },
            {
                what = "runs out of time during the commit",
                stop = function(_, clock) clock.now = clock.now + 31 end,
                reason = "the call's time ran out before set_rating_and_flag started",
            },
        }) do
            it(
                "dispatch_refuses_after_the_commit: runs no handler, failed with nothing written, when it " .. case.what,
                function()
                    local request, run = dispatching(30000, case.stop)

                    request("set_rating_and_flag")
                    local answer, events = run()

                    assert.are.same({ "commit true" }, events)
                    assert.are.same({ case.reason, "none" }, { answer.error, answer.effect })
                    assert.are.equal(case.cancelled, answer.cancelled_before_start)
                end
            )

            it(
                "dispatch_refuses_after_the_commit: answers unknown, naming a live entry, when it " .. case.what,
                function()
                    local request, run = dispatching(30000, function(context, ...)
                        context.ledger:record("the crop of photo 1")
                        case.stop(context, ...)
                    end)

                    request("set_rating_and_flag")
                    local answer, events = run()

                    assert.are.same({ "commit true" }, events)
                    assert.are.same(
                        { case.reason .. "; written before this stopped: the crop of photo 1", "unknown" },
                        { answer.error, answer.effect }
                    )
                end
            )
        end

        it("dispatch_refuses_a_stopped_request: runs nothing when it arrives after the server's expiry", function()
            local request, run = dispatching(30000, nil, 978307200 * 1000 - 1)

            request("set_rating_and_flag")
            local answer, events = run()

            assert.are.same({}, events)
            assert.are.same(
                { "the call's time ran out before set_rating_and_flag started", "none" },
                { answer.error, answer.effect }
            )
        end)

        it("dispatch_runs_a_request_with_time_left: commits, then runs the handler", function()
            local request, run = dispatching(30000, function(_, clock) clock.now = clock.now + 29 end)

            request("set_rating_and_flag")
            local answer, events = run()

            assert.are.same({ "commit true", "handler" }, events)
            assert.are.same({ ran = true }, answer.result.data)
        end)
    end)

    describe("progress", function()
        it("drops a progress event at once while the response socket is down, and still answers", function()
            local sleeps, reporting = 0, false
            local binds, sends, state = serving({
                onSleep = function()
                    if reporting then sleeps = sleeps + 1 end
                end,
            })
            package.loaded["catalog/HandlerSearch"] = {
                searchPhotos = function(_, context)
                    state.sendConnected = false
                    reporting = true
                    context:report(1, 2, "half")
                    reporting = false
                    state.sendConnected = true
                    return { done = true }
                end,
            }

            binds[1].onMessage(
                nil,
                '{"budget_ms":30000,"expires_at_ms":9999999999999,"hello":"'
                    .. state.token
                    .. '","id":"p1","action":"search_photos","reportProgress":true}'
            )

            assert.are.equal(0, sleeps)
            assert.are.same({ done = true }, require("shared/JSON"):decode(sends[#sends]).result.data)
        end)
    end)

    describe("undecodable requests", function()
        local function malformed(token)
            return '{"budget_ms":30000,"expires_at_ms":9999999999999,"hello":"'
                .. token
                .. '","id":"req_1","action":"ping","params":{"x":"\\q"}}'
        end

        it("answers an authenticated client instead of leaving it to time out", function()
            local binds, sends, state = serving()

            binds[1].onMessage(nil, malformed(state.token))

            assert.is_not_nil(sends[1])
            assert.is_nil(sends[2])
            assert.is_not_nil(sends[1]:find('"id":"req_1"', 1, true))
            assert.is_not_nil(sends[1]:find("Malformed request", 1, true))
        end)

        it("answers a well-formed request with a wrong token", function()
            local binds, sends = serving()

            binds[1].onMessage(
                nil,
                '{"budget_ms":30000,"expires_at_ms":9999999999999,"hello":"not-the-token","id":"req_1","action":"ping"}'
            )

            assert.is_not_nil(sends[1])
            assert.is_not_nil(sends[1]:find('"id":"req_1"', 1, true))
            assert.is_not_nil(sends[1]:find("token does not match", 1, true))
        end)

        it("stays silent when the salvaged token does not match", function()
            local binds, sends = serving()

            binds[1].onMessage(nil, malformed("not-the-token"))

            assert.is_nil(sends[1])
        end)

        it("stays silent when no id can be salvaged", function()
            local binds, sends, state = serving()

            binds[1].onMessage(
                nil,
                '{"budget_ms":30000,"expires_at_ms":9999999999999,"hello":"' .. state.token .. '","action":"ping"'
            )

            assert.is_nil(sends[1])
        end)
    end)

    describe("handler errors", function()
        local function dispatchError(message, level)
            local binds, sends, state = serving()
            package.loaded["catalog/HandlerSearch"] = {
                searchPhotos = function() error(message, level) end,
            }
            binds[1].onMessage(
                nil,
                '{"budget_ms":30000,"expires_at_ms":9999999999999,"hello":"'
                    .. state.token
                    .. '","id":"e1","action":"search_photos"}'
            )
            return require("shared/JSON"):decode(sends[1]).error
        end

        it(
            "removes only the leading Lua position from a raised handler error",
            function() assert.are.equal("photo_ids is required", dispatchError("photo_ids is required", 1)) end
        )

        it("removes abbreviated Lua source paths containing spaces", function()
            local compile = loadstring or load
            local handler = assert(
                compile(
                    'error("photo_ids is required")',
                    "@/Users/person/Documents/Lightroom Plug-ins/LightroomAgent.lrplugin/HandlerOrganization.lua"
                )
            )
            local _, message = pcall(handler)
            assert.is_not_nil(message:match("^%.%.%."))
            assert.are.equal("photo_ids is required", dispatchError(message, 0))
        end)

        it(
            "removes the position Lightroom gives a plug-in chunk",
            function()
                assert.are.equal(
                    "Include every virtual copy when removing its master",
                    dispatchError(
                        '[string "HandlerRemoveFromCatalog.lua"]:144: Include every virtual copy when removing its master',
                        0
                    )
                )
            end
        )

        it("keeps plain messages and embedded Lua file names unchanged", function()
            for _, message in ipairs({
                "photo_ids is required",
                "Cannot read settings.lua:42: invalid file",
                "file.jpg:42: missing",
            }) do
                assert.are.equal(message, dispatchError(message, 0))
            end
        end)

        it("gives every handler the request's deadline and lets the server cancel it", function()
            local binds, _, state = serving()
            local seen = {}
            package.loaded["catalog/HandlerSearch"] = {
                searchPhotos = function(_, context)
                    seen.left = context:timeLeft()
                    seen.before = context:isCanceled()
                    binds[1].onMessage(
                        nil,
                        '{"budget_ms":30000,"expires_at_ms":9999999999999,"hello":"'
                            .. state.token
                            .. '","action":"cancel","params":{"request_id":"c1"}}'
                    )
                    seen.after = context:isCanceled()
                    return {}
                end,
            }

            binds[1].onMessage(
                nil,
                '{"budget_ms":30000,"expires_at_ms":9999999999999,"hello":"'
                    .. state.token
                    .. '","id":"c1","action":"search_photos"}'
            )

            assert.are.same({ left = 30, before = false, after = true }, seen)
        end)

        for _, case in ipairs({
            { name = "the provider that started the server", redraw = false },
            { name = "a provider evaluated again for a redraw", redraw = true },
        }) do
            it("stop_server_cancels_in_flight_request: pressed on " .. case.name, function()
                local binds, _, state = serving({
                    stopLoopOnSleep = false,
                    spawn = function(task) coroutine.resume(coroutine.create(task)) end,
                    sleep = function() coroutine.yield() end,
                })
                local first = package.loaded.PluginInfoProvider
                local seen = {}
                package.loaded["catalog/HandlerSearch"] = {
                    searchPhotos = function(_, context)
                        seen.before = context:isCanceled()
                        local panel = case.redraw and loadInfoProvider() or first
                        seen.fresh = panel ~= first
                        pressPanelButton(panel, "Stop Server")
                        seen.after = context:isCanceled()
                        return {}
                    end,
                }

                binds[1].onMessage(
                    nil,
                    '{"budget_ms":30000,"expires_at_ms":9999999999999,"hello":"'
                        .. state.token
                        .. '","id":"s1","action":"search_photos"}'
                )

                assert.are.same({ before = false, fresh = case.redraw, after = true }, seen)
                assert.is_false(state.running)
            end)
        end

        it("sends a handler's parts as the result and wraps a plain return as data", function()
            local binds, sends, state = serving()
            local Reply = require "shared/Reply"
            package.loaded["catalog/HandlerSearch"] = {
                searchPhotos = function() return { photos = {} } end,
            }
            package.loaded["catalog/HandlerCollections"] = {
                listCollections = function() return Reply.parts({ data = { collections = {} }, not_found = { "x" } }) end,
            }

            binds[1].onMessage(
                nil,
                '{"budget_ms":30000,"expires_at_ms":9999999999999,"hello":"'
                    .. state.token
                    .. '","id":"p1","action":"search_photos"}'
            )
            binds[1].onMessage(
                nil,
                '{"budget_ms":30000,"expires_at_ms":9999999999999,"hello":"'
                    .. state.token
                    .. '","id":"p2","action":"list_collections"}'
            )

            local JSON = require "shared/JSON"
            assert.are.same({ data = { photos = {} } }, JSON:decode(sends[1]).result)
            assert.are.same({ data = { collections = {} }, not_found = { "x" } }, JSON:decode(sends[2]).result)
        end)

        local function gates(outcomes)
            return {
                withWriteAccessDo = function(_, _, fn)
                    local outcome = table.remove(outcomes, 1)
                    if outcome == "aborted" then return "aborted" end
                    fn()
                    return "executed"
                end,
            }
        end

        local function answers(handlersFrom)
            local binds, sends, state = serving()
            package.loaded["catalog/HandlerOrganization"] =
                handlersFrom(require "shared/Reply", require "catalog/CatalogWrite")
            binds[1].onMessage(
                nil,
                '{"budget_ms":30000,"expires_at_ms":9999999999999,"hello":"'
                    .. state.token
                    .. '","id":"r1","action":"set_rating_and_flag"}'
            )
            binds[1].onMessage(
                nil,
                '{"budget_ms":30000,"expires_at_ms":9999999999999,"hello":"'
                    .. state.token
                    .. '","id":"r2","action":"set_color_label"}'
            )
            local JSON = require "shared/JSON"
            return JSON:decode(sends[1]), JSON:decode(sends[2])
        end

        it("answers failed for any error raised before anything was written", function()
            local refused, failed = answers(function(Reply)
                return {
                    setRatingAndFlag = function() Reply.refuse("rating out of range") end,
                    setColorLabel = function() error("Lightroom threw", 0) end,
                }
            end)

            assert.are.same({ "rating out of range", "none" }, { refused.error, refused.effect })
            assert.are.same({ "Lightroom threw", "none" }, { failed.error, failed.effect })
        end)

        it("answers unknown, naming what was written, for any error raised after a gate returned", function()
            local refused, failed = answers(function(Reply, CatalogWrite)
                return {
                    setRatingAndFlag = function(_, context)
                        CatalogWrite.run(context, gates({ "executed" }), "Set Rating", function() end)
                        Reply.refuse("the rating did not read back")
                    end,
                    setColorLabel = function(_, context)
                        CatalogWrite.run(context, gates({ "executed" }), "Create Keywords", function() end)
                        CatalogWrite.run(context, gates({ "aborted" }), "Set Keywords", function() end)
                    end,
                }
            end)
            local CatalogWrite = require "catalog/CatalogWrite"

            assert.are.same(
                { "the rating did not read back; written before this stopped: Set Rating", "unknown" },
                { refused.error, refused.effect }
            )
            assert.are.same({
                "The catalog stayed busy with another write for "
                    .. CatalogWrite.WAIT_SECONDS
                    .. " s, so Lightroom did not run Set Keywords; written before this stopped: Create Keywords",
                "unknown",
            }, { failed.error, failed.effect })
        end)

        it("answers unknown rather than not_found when a photo goes missing after a write", function()
            local missing = answers(function(Reply, CatalogWrite)
                return {
                    setRatingAndFlag = function(_, context)
                        CatalogWrite.run(context, gates({ "executed" }), "Set Rating", function() end)
                        Reply.notFound(404)
                    end,
                    setColorLabel = function() end,
                }
            end)

            assert.are.same(
                { "Photo not found: 404; written before this stopped: Set Rating", "unknown" },
                { missing.error, missing.effect }
            )
        end)

        it("answers a photo a handler could not find with not_found", function()
            local binds, sends, state = serving()
            local Reply = require "shared/Reply"
            package.loaded["masks/HandlerMasks"] = { listMasks = function(params) Reply.notFound(params.photo_id) end }

            binds[1].onMessage(
                nil,
                '{"budget_ms":30000,"expires_at_ms":9999999999999,"hello":"'
                    .. state.token
                    .. '","id":"n1","action":"list_masks","params":{"photo_id":404}}'
            )

            local reply = require("shared/JSON"):decode(sends[1])
            assert.is_nil(reply.error)
            assert.are.same({ not_found = { 404 } }, reply.result)
        end)

        it("adds the request's warnings to the parts of a result and to the text of an error", function()
            local binds, sends, state = serving()
            local Reply = require "shared/Reply"
            package.loaded["catalog/HandlerOrganization"] = {
                setRatingAndFlag = function(_, context)
                    context:warn("view not restored")
                    return Reply.parts({ data = { done = true }, warnings = { "own warning" } })
                end,
                setColorLabel = function(_, context)
                    context:warn("view not restored")
                    Reply.refuse(
                        "The catalog stayed busy with another write for 10 s, so Lightroom did not run Set Color Label"
                    )
                end,
            }

            binds[1].onMessage(
                nil,
                '{"budget_ms":30000,"expires_at_ms":9999999999999,"hello":"'
                    .. state.token
                    .. '","id":"w1","action":"set_rating_and_flag"}'
            )
            binds[1].onMessage(
                nil,
                '{"budget_ms":30000,"expires_at_ms":9999999999999,"hello":"'
                    .. state.token
                    .. '","id":"w2","action":"set_color_label"}'
            )

            local JSON = require "shared/JSON"
            assert.are.same(
                { data = { done = true }, warnings = { "own warning", "view not restored" } },
                JSON:decode(sends[1]).result
            )
            local refused = JSON:decode(sends[2])
            assert.are.same({
                "The catalog stayed busy with another write for 10 s, so Lightroom did not run Set Color Label"
                    .. " Warnings: view not restored",
                "none",
            }, { refused.error, refused.effect })
        end)

        it("answers with an error for the request when its result cannot be encoded", function()
            local binds, sends, state = serving()
            package.loaded["export/HandlerExport"] = {
                renderSource = function(_, context)
                    context.ledger:record("/tmp/lightroom-agent-detail/1-1")
                    context.ledger:deferFolderRemoval({ after = context.ledger:mark() })
                    return { score = 0 / 0 }
                end,
            }

            binds[1].onMessage(
                nil,
                '{"budget_ms":30000,"expires_at_ms":9999999999999,"hello":"'
                    .. state.token
                    .. '","id":"e2","action":"render_source"}'
            )

            assert.are.equal(1, #sends)
            local reply = require("shared/JSON"):decode(sends[1])
            assert.are.equal("e2", reply.id)
            assert.is_nil(reply.result)
            assert.are.equal("unknown", reply.effect)
            assert.are.same({ "/tmp/lightroom-agent-detail/1-1" }, reply.created_folders)
            assert.truthy(reply.error:find("could not be encoded", 1, true))
        end)
    end)

    it("can start again after a stop, without a reload in between", function()
        installStubs(nil, nil, { runTask = false, cleanups = {} })
        local mod = loadInfoProvider()

        mod.startServer()
        assert.is_true(_G.LightroomAgent_State.running)

        pressPanelButton(mod, "Stop Server")
        assert.is_false(_G.LightroomAgent_State.running)

        pressPanelButton(mod, "Start Server")
        assert.is_true(_G.LightroomAgent_State.running)
    end)

    it("bumps instanceId on every start", function()
        installStubs(nil, nil, { runTask = true, stopLoopOnSleep = true, cleanups = {} })
        local mod = loadInfoProvider()

        mod.startServer()
        assert.are.equal(1, _G.LightroomAgent_State.instanceId)
        mod.startServer()
        assert.are.equal(2, _G.LightroomAgent_State.instanceId)
    end)

    it("ignores a superseded instance's cleanup handler", function()
        local cleanups = {}
        installStubs(nil, nil, { runTask = true, stopLoopOnSleep = true, cleanups = cleanups })
        local mod = loadInfoProvider()

        mod.startServer() -- instance 1: binds, loop exits (stopLoopOnSleep)
        local staleCleanup = cleanups[1]

        mod.startServer() -- instance 2 supersedes
        local liveReq = _G.LightroomAgent_State.requestSocket
        local liveResp = _G.LightroomAgent_State.responseSocket
        local liveToken = _G.LightroomAgent_State.token

        -- Old context cleanup fires late (after the new instance rebound).
        staleCleanup()

        assert.are.equal(liveReq, _G.LightroomAgent_State.requestSocket)
        assert.are.equal(liveResp, _G.LightroomAgent_State.responseSocket)
        assert.are.equal(liveToken, _G.LightroomAgent_State.token)
    end)

    it("tears down its own sockets when not superseded", function()
        local cleanups = {}
        installStubs(nil, nil, { runTask = true, stopLoopOnSleep = true, cleanups = cleanups })
        local mod = loadInfoProvider()

        mod.startServer()
        cleanups[1]()

        assert.is_nil(_G.LightroomAgent_State.requestSocket)
        assert.is_nil(_G.LightroomAgent_State.responseSocket)
        assert.is_nil(_G.LightroomAgent_State.token)
    end)

    it("does not churn freshly bound sockets when recovery flags are stale", function()
        local ops = {}
        installStubs(nil, nil, { runTask = true, stopLoopOnSleep = true, cleanups = {}, socketOps = ops })
        local mod = loadInfoProvider()

        -- Simulate flags left true by a client disconnect just before reload.
        _G.LightroomAgent_State.requestNeedsReconnect = true
        _G.LightroomAgent_State.responseNeedsRebind = true
        _G.LightroomAgent_State.responseNeedsReconnect = true

        mod.startServer()

        assert.are.equal(0, #ops)
        assert.is_false(_G.LightroomAgent_State.requestNeedsReconnect)
        assert.is_false(_G.LightroomAgent_State.responseNeedsRebind)
        assert.is_false(_G.LightroomAgent_State.responseNeedsReconnect)
    end)

    local function bindsInMode(binds, mode)
        local found = {}
        for _, b in ipairs(binds) do
            if b.mode == mode then found[#found + 1] = b end
        end
        return found
    end

    local function runTicks(opts, onTick, lastTick)
        local binds, ops, cleanups, ticks = {}, {}, {}, 0
        installStubs(nil, nil, {
            runTask = true,
            cleanups = cleanups,
            capturedBinds = binds,
            socketOps = ops,
            reconnectError = opts.reconnectError,
            onSleep = function(state)
                ticks = ticks + 1
                onTick(ticks, binds, cleanups, state)
                if ticks >= lastTick then state.running = false end
            end,
        })
        loadInfoProvider().startServer()
        return binds, ops
    end

    local function contains(list, value)
        for _, v in ipairs(list) do
            if v == value then return true end
        end
        return false
    end

    it("rebinds the request listener after Lightroom closes both listeners with no client", function()
        local binds, ops = runTicks({}, function(tick, b)
            if tick == 1 then
                b[2].onClosed()
                b[1].onClosed()
            end
        end, 6)

        local requests = bindsInMode(binds, "receive")
        assert.are.equal(2, #requests)
        assert.are.equal(58763, requests[2].port)
        assert.is_true(#bindsInMode(binds, "send") >= 2)
        assert.is_true(contains(ops, "close"))
        assert.is_false(contains(ops, "reconnect"))
        assert.is_false(_G.LightroomAgent_State.requestNeedsRebind)
        assert.is_false(_G.LightroomAgent_State.responseNeedsRebind)

        requests[1].onClosed()
        assert.is_false(_G.LightroomAgent_State.requestNeedsRebind)
    end)

    it("rebinds the request listener when reconnecting it fails", function()
        local binds, ops = runTicks({ reconnectError = "socket closed" }, function(tick, b)
            if tick == 1 then b[1].onError(nil, "timeout") end
        end, 6)

        assert.are.equal(2, #bindsInMode(binds, "receive"))
        assert.is_true(contains(ops, "reconnect"))
        assert.is_false(_G.LightroomAgent_State.requestNeedsRebind)
    end)

    it("rebinds the response listener when reconnecting it fails", function()
        local binds, ops = runTicks({ reconnectError = "socket closed" }, function(tick)
            if tick == 1 then _G.LightroomAgent_State.responseNeedsReconnect = true end
        end, 6)

        assert.are.equal(2, #bindsInMode(binds, "send"))
        assert.is_true(contains(ops, "reconnect"))
    end)

    describe("listener recovery over simulated time", function()
        local SIDES = { receive = "REQUEST", send = "RESPONSE" }
        local PORTS = { receive = "58763", send = "58764" }
        local clock, ops, bound, sends, tasks, asyncTasks, cleanups
        before_each(function()
            clock, ops, bound, sends = { now = 1000 }, {}, { receive = {}, send = {} }, {}
            tasks, asyncTasks, cleanups = {}, {}, {}
        end)

        local function spawn(task) tasks[#tasks + 1] = { thread = coroutine.create(task), wakeAt = clock.now } end

        local function advance(seconds)
            local stopAt = clock.now + seconds
            while true do
                local due
                for _, task in ipairs(tasks) do
                    if
                        coroutine.status(task.thread) ~= "dead"
                        and task.wakeAt <= stopAt
                        and (not due or task.wakeAt < due.wakeAt)
                    then
                        due = task
                    end
                end
                if not due then break end
                clock.now = math.max(clock.now, due.wakeAt)
                local ok, wait = coroutine.resume(due.thread)
                assert(ok, wait)
                due.wakeAt = clock.now + (wait or 0)
            end
            clock.now = stopAt
        end

        local function loadServer(hooks)
            installStubs(nil, asyncTasks, {
                runTask = true,
                spawn = spawn,
                cleanups = cleanups,
                clock = clock,
                socketOps = ops,
                sends = sends,
                onClose = hooks.onClose,
                reconnectError = hooks.reconnectError,
                onReconnect = hooks.onReconnect,
                createDirectories = hooks.createDirectories,
                sleep = function(seconds)
                    coroutine.yield(seconds)
                    if hooks.onSleep then hooks.onSleep() end
                end,
                onBind = function(listener)
                    local binds = bound[listener.mode]
                    binds[#binds + 1] = { at = clock.now, listener = listener }
                    if hooks.onBind then hooks.onBind(listener, #binds) end
                end,
            })
            package.loaded["shared/JSON"], package.loaded["shared/Reply"] = nil, nil
            return loadInfoProvider()
        end

        local function runFor(seconds, onBind, onSleep)
            loadServer({ onBind = onBind, onSleep = onSleep }).startServer()
            advance(seconds)
        end

        local function stop(mod) pressPanelButton(mod, "Stop Server") end

        local function start(mod)
            spawn(function() pressPanelButton(mod, "Start Server") end)
        end

        local function pausedInRebind(mode, hooks)
            local mod = loadServer(hooks)
            mod.startServer()
            advance(0.1)
            bound[mode][1].listener.onClosed()
            advance(0.15)
            assert.are.same({ "close" }, ops)
            assert.are.equal(1, #bound[mode])
            return mod
        end

        local function once(action)
            local ran = false
            return function()
                if ran then return end
                ran = true
                action()
            end
        end

        local function logged(...)
            local count = 0
            for _, line in ipairs(_G.LightroomAgent_State.log) do
                local all = true
                for _, text in ipairs({ ... }) do
                    all = all and line:find(text, 1, true) ~= nil
                end
                if all then count = count + 1 end
            end
            return count
        end

        local function assertRetryLogged(mode, reason, times)
            assert.are.equal(times, logged(SIDES[mode], PORTS[mode], reason, " 1 s"))
        end

        local function assertAboutASecondApart(earlier, later)
            local elapsed = later.at - earlier.at
            assert.is_true(elapsed >= 0.8 and elapsed <= 1.5, "bound again after " .. elapsed .. " s")
        end

        local function assertAtOnce(eventAt, later)
            local elapsed = later.at - eventAt
            assert.is_true(elapsed < 0.5, "bound again after " .. elapsed .. " s")
        end

        it("request_rebinds_after_close_during_rebind: binds a third time about a second later", function()
            local closedAt
            runFor(
                5,
                function(listener, generation)
                    if listener.mode == "receive" and generation == 2 then listener.onClosed() end
                end,
                once(function()
                    closedAt = clock.now
                    bound.receive[1].listener.onClosed()
                end)
            )

            assert.are.equal(3, #bound.receive)
            assertAtOnce(closedAt, bound.receive[2])
            assertAboutASecondApart(bound.receive[2], bound.receive[3])
            assert.are.equal(3, _G.LightroomAgent_State.requestGen)
            assertRetryLogged("receive", "socket closed", 1)
            assert.are.equal(1, #bound.send)
        end)

        it("response_rebinds_after_error_during_rebind: binds a third time about a second later", function()
            local failedAt
            runFor(
                5,
                function(listener, generation)
                    if listener.mode == "send" and generation == 2 then listener.onError(nil, "connection reset") end
                end,
                once(function()
                    failedAt = clock.now
                    bound.send[1].listener.onError(nil, "connection reset")
                end)
            )

            assert.are.equal(3, #bound.send)
            assertAtOnce(failedAt, bound.send[2])
            assertAboutASecondApart(bound.send[2], bound.send[3])
            assert.are.equal(3, _G.LightroomAgent_State.responseGen)
            assertRetryLogged("send", "connection reset", 1)
            assert.are.equal(1, #bound.receive)
        end)

        for _, mode in ipairs({ "receive", "send" }) do
            it("first_bind_close_is_retried: rebinds the " .. mode .. " listener about a second later", function()
                runFor(5, function(listener, generation)
                    if listener.mode == mode and generation == 1 then listener.onClosed() end
                end)

                assert.are.equal(2, #bound[mode])
                assertAboutASecondApart(bound[mode][1], bound[mode][2])
                assertRetryLogged(mode, "socket closed", 1)
                assert.are.equal(0, logged(SIDES[mode] .. " bound on "))
            end)
        end

        it("new_session_during_response_bind_is_not_a_failure: rebinds the response listener at once", function()
            runFor(5, function(listener, generation)
                if listener.mode == "send" and generation == 2 then bound.receive[1].listener.onConnected() end
            end, once(function() bound.send[1].listener.onClosed() end))

            assert.are.equal(0, logged("RESPONSE", "failed"))
            assert.are.equal(3, #bound.send)
            assertAtOnce(bound.send[2].at, bound.send[3])
            assert.are.equal(1, #bound.receive)
        end)

        for _, reported in ipairs({ "inside the bind", "repeatedly after the bind" }) do
            it("held_port_is_rebound_not_reconnected: when the failure is reported " .. reported, function()
                local function report(listener) listener.onError(nil, "failed to open localhost") end
                runFor(12, function(listener)
                    if listener.mode == "send" and reported == "inside the bind" then report(listener) end
                end, function()
                    if reported == "repeatedly after the bind" then report(bound.send[#bound.send].listener) end
                end)

                assert.is_true(#bound.send >= 8, "bound " .. #bound.send .. " times")
                for index = 2, #bound.send do
                    assertAboutASecondApart(bound.send[index - 1], bound.send[index])
                end
                assert.is_false(contains(ops, "reconnect"))
                assert.are.equal(1, #bound.receive)
                assertRetryLogged("send", "failed to open localhost", 2)
                assert.is_true(logged("RESPONSE") <= 3)
            end)
        end

        it("idle_timeout_reconnects: reconnects a listener with no client and does not rebind it", function()
            runFor(3, nil, once(function() bound.receive[1].listener.onError(nil, "timeout") end))

            assert.are.same({ "reconnect" }, ops)
            assert.are.equal(1, #bound.receive)
            assert.are.equal(1, #bound.send)
        end)

        for _, mode in ipairs({ "receive", "send" }) do
            it("stale_generation_requests_no_rebind: from the older " .. mode .. " listener", function()
                local closeFirst = once(function() bound[mode][1].listener.onClosed() end)
                runFor(5, nil, function()
                    closeFirst()
                    if #bound[mode] < 2 then return end
                    local older = bound[mode][1].listener
                    older.onClosed()
                    for _, err in ipairs({ "connection reset", "failed to open localhost", "timeout" }) do
                        older.onError(nil, err)
                    end
                end)

                assert.are.equal(2, #bound[mode])
                assert.is_false(contains(ops, "reconnect"))
            end)
        end

        it("stop_and_start_during_rebind_keeps_the_new_retry: the paused run binds nothing", function()
            local mod = pausedInRebind("receive", {
                onBind = function(listener, count)
                    if listener.mode == "receive" and count == 2 then listener.onClosed() end
                end,
            })
            stop(mod)
            start(mod)
            advance(0)
            assert.are.equal(2, #bound.receive)
            local replacement = _G.LightroomAgent_State.requestSocket

            advance(0.1)
            assert.are.equal(2, #bound.receive)
            assert.are.equal(replacement, _G.LightroomAgent_State.requestSocket)

            advance(2)
            assert.are.equal(3, #bound.receive)
            assertAboutASecondApart(bound.receive[2], bound.receive[3])
        end)

        it("superseded_run_leaves_the_response_listener_alone: after its request rebind wait", function()
            local mod = pausedInRebind("receive", {})
            stop(mod)
            start(mod)
            advance(0)
            bound.send[2].listener.onClosed()
            advance(0.1)

            assert.are.same({ "close" }, ops)
            assert.are.equal(2, _G.LightroomAgent_State.responseGen)
        end)

        it("superseded_run_leaves_a_restart_request_alone: after its response rebind wait", function()
            local mod = pausedInRebind("send", {})
            stop(mod)
            start(mod)
            advance(0)
            _G.LightroomAgent_State.needsFullRestart = true
            advance(0.1)

            assert.is_true(_G.LightroomAgent_State.needsFullRestart)
            assert.are.same({}, asyncTasks)
        end)

        for _, mode in ipairs({ "receive", "send" }) do
            it("callback_during_close_is_ignored: from the " .. mode .. " listener being closed", function()
                loadServer({
                    onClose = function(listener)
                        if listener.mode == mode then listener.onClosed() end
                    end,
                }).startServer()
                advance(0.1)
                bound[mode][1].listener.onClosed()
                advance(2)

                assert.are.equal(2, #bound[mode])
                assert.are.equal(1, logged(SIDES[mode] .. " socket closed"))
            end)
        end

        it("stopped_run_binds_nothing_after_its_rebind_wait: when no new run starts", function()
            local mod = pausedInRebind("receive", {})
            stop(mod)
            advance(2)

            assert.are.equal(1, #bound.receive)
        end)

        for _, mode in ipairs({ "receive", "send" }) do
            it("late_callback_of_a_finished_run_requests_nothing: from its " .. mode .. " listener", function()
                local mod = loadServer({})
                mod.startServer()
                advance(0.1)
                stop(mod)
                advance(0.5)
                cleanups[1]()
                start(mod)
                advance(0.1)
                assert.are.equal(2, #bound[mode])

                local late = bound[mode][1].listener
                late.onConnected()
                late.onClosed()
                for _, err in ipairs({ "connection reset", "failed to open localhost", "timeout" }) do
                    late.onError(nil, err)
                end
                advance(3)

                assert.are.equal(2, #bound.receive)
                assert.are.equal(2, #bound.send)
                assert.is_false(contains(ops, "reconnect"))
                assert.is_false(_G.LightroomAgent_State.receiveConnected)
                assert.is_false(_G.LightroomAgent_State.sendConnected)
            end)
        end

        it("held_port_is_rebound_after_a_connected_run: retries both ports about once a second", function()
            local held = false
            local mod = loadServer({
                onBind = function(listener)
                    if held then listener.onError(nil, "failed to open localhost") end
                end,
            })
            mod.startServer()
            advance(0.1)
            bound.receive[1].listener.onConnected()
            advance(0.5)
            bound.send[2].listener.onConnected()
            local state = _G.LightroomAgent_State
            assert.are.same({ true, true }, { state.receiveConnected, state.sendConnected })
            local before = { receive = #bound.receive, send = #bound.send }
            local boundLines = { receive = logged("REQUEST bound on "), send = logged("RESPONSE bound on ") }

            held = true
            stop(mod)
            start(mod)
            advance(5)

            for mode, count in pairs(before) do
                assert.is_true(#bound[mode] >= count + 4, mode .. " bound " .. #bound[mode] - count .. " times")
                for index = count + 2, #bound[mode] do
                    assertAboutASecondApart(bound[mode][index - 1], bound[mode][index])
                end
                assert.are.equal(boundLines[mode], logged(SIDES[mode] .. " bound on "))
            end
        end)

        it("new_start_owns_the_state_before_its_token_is_written: the paused run binds nothing", function()
            local wait = 0
            local mod = pausedInRebind("receive", {
                createDirectories = function()
                    if wait > 0 then coroutine.yield(wait) end
                end,
            })
            wait = 0.3
            stop(mod)
            start(mod)
            advance(0.2)
            assert.are.equal(1, #bound.receive)

            advance(0.5)
            assert.are.equal(2, #bound.receive)
            assert.are.equal(2, #bound.send)
        end)

        it("new_start_owns_the_state_before_its_token_is_written: a late cleanup leaves it running", function()
            local wait = 0
            local mod = loadServer({
                createDirectories = function()
                    if wait > 0 then coroutine.yield(wait) end
                end,
            })
            mod.startServer()
            advance(0.1)
            stop(mod)
            advance(0.5)
            wait = 0.3
            start(mod)
            advance(0.1)
            cleanups[1]()
            advance(3)

            assert.is_true(_G.LightroomAgent_State.running)
            assert.is_not_nil(_G.LightroomAgent_State.token)
        end)

        it("server_task_that_starts_after_a_stop_binds_nothing: its start took the generations", function()
            local mod = loadServer({})
            mod.startServer()
            stop(mod)
            advance(1)

            assert.are.same({ 0, 0 }, { #bound.receive, #bound.send })
            assert.are.equal(1, _G.LightroomAgent_State.requestGen)
            assert.are.equal(1, _G.LightroomAgent_State.responseGen)
        end)

        it("reply_during_a_new_start_waits_for_its_listener: while its token is being written", function()
            local wait = 0
            local mod = loadServer({
                createDirectories = function()
                    if wait > 0 then coroutine.yield(wait) end
                end,
            })
            mod.startServer()
            advance(0.1)
            bound.receive[1].listener.onConnected()
            advance(0.5)
            bound.send[2].listener.onConnected()
            bound.receive[1].listener.onMessage(
                nil,
                '{"budget_ms":30000,"expires_at_ms":9999999999999,"hello":"'
                    .. _G.LightroomAgent_State.token
                    .. '","id":"p1","action":"ping"}'
            )

            wait = 0.4
            stop(mod)
            start(mod)
            advance(0.3)
            cleanups[1]()
            spawn(asyncTasks[1])
            advance(0.05)
            assert.are.equal(2, #bound.send)
            assert.are.same({}, sends)

            advance(0.2)
            assert.are.equal(3, #bound.send)
            bound.send[3].listener.onConnected()
            advance(0.2)
            assert.are.equal(1, #sends)
            assert.are.equal("p1", require("shared/JSON"):decode(sends[1]).id)
        end)

        for _, mode in ipairs({ "receive", "send" }) do
            it("callback_before_the_first_bind_requests_nothing: from the old " .. mode .. " listener", function()
                local wait = 0
                local mod = loadServer({
                    createDirectories = function()
                        if wait > 0 then coroutine.yield(wait) end
                    end,
                })
                mod.startServer()
                advance(0.1)
                stop(mod)
                wait = 0.4
                start(mod)
                advance(0.1)
                local state = _G.LightroomAgent_State
                state.freshRestart = true
                local function shared()
                    return {
                        connected = { state.receiveConnected, state.sendConnected },
                        rebind = { state.requestNeedsRebind, state.responseNeedsRebind },
                        reconnect = { state.requestNeedsReconnect, state.responseNeedsReconnect },
                        freshRestart = state.freshRestart,
                        connectedAt = state.lastConnectedTime,
                    }
                end
                local before = shared()
                local late = bound[mode][1].listener
                for _, callback in ipairs({
                    late.onConnected,
                    function() late.onError(nil, "timeout") end,
                    function() late.onError(nil, "connection reset") end,
                    late.onClosed,
                }) do
                    callback()
                    assert.are.same(before, shared())
                end

                advance(2)
                assert.are.same({ 2, 2 }, { #bound.receive, #bound.send })
                assert.are.same({}, ops)
            end)
        end

        it("restart_request_is_not_carried_into_the_next_run: when Start comes long after Stop", function()
            local mod = loadServer({})
            mod.startServer()
            advance(0.1)
            _G.LightroomAgent_State.needsFullRestart = true
            stop(mod)
            advance(59)
            cleanups[1]()
            start(mod)
            advance(2)

            assert.are.same({}, asyncTasks)
            assert.is_true(_G.LightroomAgent_State.running)
            assert.are.equal(2, _G.LightroomAgent_State.instanceId)
        end)

        it("failed_reconnect_of_a_stopped_run_requests_nothing: after the call returns", function()
            local mod
            mod = loadServer({ reconnectError = "socket closed", onReconnect = function() stop(mod) end })
            mod.startServer()
            advance(0.1)
            bound.receive[1].listener.onError(nil, "timeout")
            advance(1)

            assert.are.same({ "reconnect" }, ops)
            assert.is_false(_G.LightroomAgent_State.requestNeedsRebind)
        end)

        it("stale_connection_restarts_the_server: a new run binds both ports", function()
            loadServer({}).startServer()
            advance(0.1)
            bound.receive[1].listener.onConnected()
            _G.LightroomAgent_State.lastConnectedTime = os.time() - 1000
            advance(0.5)
            assert.are.equal(1, #asyncTasks)
            local receiveBinds, sendBinds = #bound.receive, #bound.send
            spawn(asyncTasks[1])
            advance(0.4)
            assert.is_false(_G.LightroomAgent_State.running)
            cleanups[1]()
            advance(2)

            assert.are.equal(2, _G.LightroomAgent_State.instanceId)
            assert.is_true(_G.LightroomAgent_State.running)
            assert.are.equal(receiveBinds + 1, #bound.receive)
            assert.are.equal(sendBinds + 1, #bound.send)
        end)

        for _, case in ipairs({
            { pressed = "Stop", running = false, instance = 1 },
            { pressed = "Stop and Start", running = true, instance = 2 },
        }) do
            it("restart_task_of_an_older_run_leaves_the_new_run_alone: after " .. case.pressed, function()
                local mod = loadServer({})
                mod.startServer()
                advance(0.1)
                _G.LightroomAgent_State.needsFullRestart = true
                advance(0.2)
                stop(mod)
                if case.running then start(mod) end
                advance(0.5)
                spawn(asyncTasks[1])
                advance(2)

                assert.are.equal(case.running, _G.LightroomAgent_State.running)
                assert.are.equal(case.instance, _G.LightroomAgent_State.instanceId)
            end)
        end

        it("reply_during_a_rebind_waits_for_the_new_listener: instead of using the closed socket", function()
            loadServer({}).startServer()
            advance(0.1)
            bound.receive[1].listener.onConnected()
            bound.send[1].listener.onConnected()
            advance(0.15)
            assert.are.same({ "close" }, ops)
            assert.are.equal(1, #bound.send)

            local token = _G.LightroomAgent_State.token
            bound.receive[1].listener.onMessage(
                nil,
                '{"budget_ms":30000,"expires_at_ms":9999999999999,"hello":"' .. token .. '","id":"p1","action":"ping"}'
            )
            spawn(asyncTasks[1])
            advance(0.2)
            assert.are.equal(2, #bound.send)
            assert.are.same({}, sends)

            bound.send[2].listener.onConnected()
            advance(0.2)
            assert.are.equal(1, #sends)
            assert.are.equal("p1", require("shared/JSON"):decode(sends[1]).id)
        end)

        it("token_check_of_an_older_run_leaves_the_new_run_alone: when its read returns late", function()
            local stubbed, reading = io.open, false
            io.open = function(path, mode, ...)
                if path:find("lightroom-agent/token", 1, true) and not mode:find("w", 1, true) then
                    if reading then return nil end
                    reading = true
                    coroutine.yield(0.3)
                    return { read = function() return "the new run's token" end, close = function() end }
                end
                return stubbed(path, mode, ...)
            end
            local mod = loadServer({})
            mod.startServer()
            advance(0.9)
            assert.is_true(reading)
            stop(mod)
            start(mod)
            advance(2)

            assert.is_true(_G.LightroomAgent_State.running)
            assert.are.equal(0, logged("Superseded"))
        end)

        for _, mode in ipairs({ "receive", "send" }) do
            local failures = {
                close = function(listener) listener.onClosed() end,
                error = function(listener) listener.onError(nil, "connection reset") end,
            }
            for kind, fail in pairs(failures) do
                it(
                    "persistent_bind_failures_do_not_flood_the_log: a " .. kind .. " in every " .. mode .. " bind",
                    function()
                        runFor(36, function(listener)
                            if listener.mode == mode then fail(listener) end
                        end)

                        assert.is_true(#bound[mode] >= 24, "bound " .. #bound[mode] .. " times")
                        assert.are.equal(4, logged(SIDES[mode]))
                        assertRetryLogged(mode, kind == "close" and "socket closed" or "connection reset", 4)
                    end
                )
            end
        end

        it("persistent_bind_failures_do_not_flood_the_log: a failure after a healthy period shows at once", function()
            local failing = { [2] = true, [4] = true }
            local mod = loadServer({
                onBind = function(listener, count)
                    if listener.mode == "send" and failing[count] then listener.onClosed() end
                end,
            })
            mod.startServer()
            advance(0.1)
            bound.send[1].listener.onClosed()
            advance(2.5)
            assert.are.equal(3, #bound.send)
            assertRetryLogged("send", "socket closed", 1)

            bound.send[3].listener.onClosed()
            advance(0.5)
            assert.are.equal(4, #bound.send)
            assertRetryLogged("send", "socket closed", 2)
        end)

        it("persistent_bind_failures_do_not_flood_the_log: a different failure shows at once", function()
            runFor(3, function(listener, count)
                if listener.mode ~= "send" then return end
                if count == 1 then
                    listener.onClosed()
                elseif count == 2 then
                    listener.onError(nil, "connection reset")
                end
            end)

            assertRetryLogged("send", "socket closed", 1)
            assertRetryLogged("send", "connection reset", 1)
        end)

        for mode, connected in pairs({ receive = "receiveConnected", send = "sendConnected" }) do
            it("client_connecting_during_the_wait_is_kept: on the " .. mode .. " listener", function()
                loadServer({}).startServer()
                advance(0.1)
                local listener = bound[mode][1].listener
                listener.onError(nil, "failed to open localhost")
                listener.onError(nil, "timeout")
                advance(0.4)
                listener.onConnected()
                advance(5)

                assert.are.equal(1, #bound[mode])
                assert.is_false(contains(ops, "reconnect"))
                assert.is_true(_G.LightroomAgent_State[connected])
            end)
        end

        it("client_connecting_during_the_wait_is_kept: a new session's response rebind survives", function()
            loadServer({}).startServer()
            advance(0.1)
            bound.send[1].listener.onError(nil, "failed to open localhost")
            advance(0.2)
            bound.receive[1].listener.onConnected()
            local connectedAt = clock.now
            bound.send[1].listener.onConnected()
            advance(5)

            assert.are.equal(2, #bound.send)
            assertAtOnce(connectedAt, bound.send[2])
        end)

        for mode, connected in pairs({ receive = "receiveConnected", send = "sendConnected" }) do
            for _, err in ipairs({ "failed to open localhost", "timeout" }) do
                it(
                    "listener_with_a_client_ignores_listen_errors: " .. err .. " on the " .. mode .. " listener",
                    function()
                        loadServer({}).startServer()
                        advance(0.1)
                        bound[mode][1].listener.onConnected()
                        bound[mode][1].listener.onError(nil, err)
                        advance(3)

                        assert.are.equal(1, #bound[mode])
                        assert.is_false(contains(ops, "reconnect"))
                        assert.is_true(_G.LightroomAgent_State[connected])
                        assert.are.equal(0, logged(SIDES[mode], "failed"))
                    end
                )
            end
        end
    end)

    it("leaves the running flag alone when a newer instance replaced this loop", function()
        runTicks({}, function(tick)
            if tick == 1 then _G.LightroomAgent_State.instanceId = _G.LightroomAgent_State.instanceId + 1 end
        end, 50)

        assert.is_true(_G.LightroomAgent_State.running)
    end)

    it("clears running when the live server task's context is cleaned up", function()
        local runningAfterCleanup
        runTicks({}, function(tick, _, cleanups, state)
            if tick == 1 then
                cleanups[1]()
                runningAfterCleanup = state.running
            end
        end, 3)

        assert.is_false(runningAfterCleanup)
    end)
end)

describe("idle clock on a fresh request connection", function()
    local realOpen
    before_each(function()
        _G.LightroomAgent_State = nil
        realOpen = io.open
        io.open = function(path, mode, ...)
            if mode and mode:find("w", 1, true) then return { write = function() end, close = function() end } end
            return realOpen(path, mode, ...)
        end
    end)
    after_each(function() io.open = realOpen end)

    it(
        "clears a stale lastRequestTime on a fresh REQUEST connect so it doesn't leak into the new idle clock",
        function()
            local binds = {}
            installStubs(nil, nil, { runTask = true, stopLoopOnSleep = true, cleanups = {}, capturedBinds = binds })
            local mod = loadInfoProvider()

            mod.startServer()
            -- Simulate a prior session's activity timestamp surviving past a
            -- manual Stop/Start (or any reconnect) that happens long after it
            -- sat idle. Without clearing it here, the monitor loop's very next
            -- tick would see a huge idle value and restart immediately.
            _G.LightroomAgent_State.lastRequestTime = os.time() - 999
            binds[1].onConnected()

            assert.is_nil(_G.LightroomAgent_State.lastRequestTime)
            assert.is_not_nil(_G.LightroomAgent_State.lastConnectedTime)
        end
    )

    it(
        "request_in_flight_until_its_reply_is_sent: still counted after the handler returns, while the reply is sent",
        function()
            local binds, _, state = serving()
            local counted = {}
            state.responseSocket = {
                send = function()
                    -- If inFlightRequests were decremented right after the
                    -- handler returns (the pre-fix behavior), the monitor loop
                    -- could see 0 in-flight and restart the server while this
                    -- send is still happening — defeating the blast-radius fix.
                    counted[#counted + 1] = state.inFlightRequests
                end,
            }

            binds[1].onMessage(
                nil,
                '{"budget_ms":30000,"expires_at_ms":9999999999999,"id":1,"action":"ping","hello":"'
                    .. state.token
                    .. '"}'
            )

            assert.are.same({ 1 }, counted)
            assert.are.equal(0, state.inFlightRequests)
        end
    )
end)

describe("superseded instance after Reload Plug-in", function()
    local realOpen
    local fileToken
    local writeFails

    before_each(function()
        _G.LightroomAgent_State = nil
        fileToken = nil
        writeFails = false
        realOpen = io.open
        io.open = function(path, mode, ...)
            if mode and mode:find("w", 1, true) then
                if writeFails then return nil, "permission denied" end
                return { write = function(_, data) fileToken = data end, close = function() end }
            end
            if path:find("lightroom-agent/token", 1, true) then
                if fileToken == nil then return nil end
                return { read = function() return fileToken end, close = function() end }
            end
            return realOpen(path, mode, ...)
        end
    end)
    after_each(function() io.open = realOpen end)

    -- Drives the monitor loop for up to maxTicks sleeps; `swapAt` rewrites the
    -- token file mid-run the way a reloaded instance's startServer does.
    local function runLoop(maxTicks, swapAt)
        local ticks = 0
        local cleanups = {}
        installStubs(nil, nil, {
            runTask = true,
            cleanups = cleanups,
            onSleep = function(state)
                ticks = ticks + 1
                if swapAt and ticks == swapAt then fileToken = "newer-instance" end
                if ticks >= maxTicks then state.running = false end
            end,
        })
        local mod = loadInfoProvider()
        mod.startServer()
        return ticks, cleanups
    end

    it("stops the loop once a newer instance rewrites the token file", function()
        local ticks = runLoop(50, 2)
        assert.is_true(ticks < 50)
        assert.is_false(_G.LightroomAgent_State.running)
        local log = _G.LightroomAgent_State.log
        local found = false
        for _, line in ipairs(log) do
            if line:find("Superseded by a newer plugin instance", 1, true) then found = true end
        end
        assert.is_true(found)
    end)

    it("keeps serving while the token file still holds its own token", function()
        local ticks = runLoop(50, nil)
        assert.are.equal(50, ticks)
        assert.are.equal(_G.LightroomAgent_State.token, fileToken)
    end)

    it("never stops itself when its own token write failed", function()
        writeFails = true
        fileToken = "predecessor"
        local ticks = runLoop(50, nil)
        assert.are.equal(50, ticks)
    end)
end)

describe("ping, bind failures and their log", function()
    local realOpen
    before_each(function()
        _G.LightroomAgent_State = nil
        realOpen = io.open
        io.open = function(path, mode, ...)
            if mode and mode:find("w", 1, true) then return { write = function() end, close = function() end } end
            return realOpen(path, mode, ...)
        end
    end)
    after_each(function() io.open = realOpen end)

    it("ping handler answers pong with the plug-in's version and build", function()
        local binds, sends, state = serving()
        local Contract = require("Contract")

        binds[1].onMessage(
            nil,
            '{"budget_ms":30000,"expires_at_ms":9999999999999,"id":"p","action":"ping","hello":"' .. state.token .. '"}'
        )

        assert.are.same(
            { pong = true, version = Contract.VERSION, build = Contract.BUILD },
            require("shared/JSON"):decode(sends[#sends]).result.data
        )
        assert.is_string(Contract.VERSION)
        assert.is_string(Contract.BUILD)
    end)

    describe("a listener that fails to open", function()
        local function bindFailureLines()
            local lines = {}
            for _, line in ipairs(_G.LightroomAgent_State.log) do
                if line:find("failed to open (", 1, true) then lines[#lines + 1] = line:match("^%S+ %- (.*)$") end
            end
            return lines
        end

        local function fail(bind) bind.onError(nil, "failed to open localhost") end

        it("names the port so a foreign listener is visible in the log", function()
            local binds, _, state = serving()
            state.sendConnected = false
            fail(binds[2])
            assert.truthy(bindFailureLines()[1]:find("RESPONSE port 58764 failed to open", 1, true))
        end)

        it("throttles repeats per side within the interval", function()
            local binds, _, state = serving()
            state.sendConnected = false
            fail(binds[2])
            fail(binds[2])
            fail(binds[1])
            local sides = {}
            for _, line in ipairs(bindFailureLines()) do
                sides[#sides + 1] = line:match("^(%u+) port")
            end
            assert.are.same({ "RESPONSE", "REQUEST" }, sides)
        end)
    end)
end)

describe("cooperative shutdown at Lightroom quit", function()
    local realOpen
    local logOpens
    before_each(function()
        _G.LightroomAgent_State = nil
        logOpens = 0
        realOpen = io.open
        io.open = function(path, mode, ...)
            if path and path:find("LightroomAgent.log", 1, true) then logOpens = logOpens + 1 end
            if mode and mode:find("w", 1, true) then return { write = function() end, close = function() end } end
            return realOpen(path, mode, ...)
        end
    end)
    after_each(function()
        io.open = realOpen
        package.preload.PluginInfoProvider = nil
    end)

    local function requestFor(state, action)
        return '{"budget_ms":30000,"expires_at_ms":9999999999999,"id":1,"action":"'
            .. action
            .. '","hello":"'
            .. state.token
            .. '"}'
    end

    local function quit() return dofile("plugin/LightroomAgent.lrplugin/PluginShutdown.lua") end

    it("clears connection state without blocking on sockets or the log file", function()
        local ops = {}
        installStubs(nil, nil, { runTask = true, stopLoopOnSleep = true, cleanups = {}, socketOps = ops })
        local mod = loadInfoProvider()

        mod.startServer()
        logOpens = 0
        quit()

        local state = _G.LightroomAgent_State
        assert.is_true(state.shuttingDown)
        assert.is_false(state.running)
        assert.is_false(state.sendConnected)
        assert.is_false(state.receiveConnected)
        assert.is_nil(state.token)
        assert.are.same({}, ops)
        assert.are.equal(0, logOpens)
    end)

    it("leaves the sockets for the server task to release", function()
        local ops, cleanups = {}, {}
        installStubs(nil, nil, { runTask = true, stopLoopOnSleep = true, cleanups = cleanups, socketOps = ops })
        local mod = loadInfoProvider()

        mod.startServer()
        quit()

        assert.is_not_nil(_G.LightroomAgent_State.requestSocket)
        assert.is_not_nil(_G.LightroomAgent_State.responseSocket)

        cleanups[1]()

        assert.are.same({ "close", "close" }, ops)
        assert.is_nil(_G.LightroomAgent_State.requestSocket)
        assert.is_nil(_G.LightroomAgent_State.responseSocket)
    end)

    it("is a cheap no-op when the server never started", function()
        local ops = {}
        installStubs(nil, nil, { socketOps = ops })
        loadInfoProvider()

        assert.has_no.errors(quit)
        assert.are.same({}, ops)
        assert.is_true(_G.LightroomAgent_State.shuttingDown)
    end)

    it("PluginShutdown.lua stops the server and reports done at once", function()
        installStubs(nil, nil, { runTask = true, stopLoopOnSleep = true, cleanups = {} })
        local mod = loadInfoProvider()
        mod.startServer()
        local state = _G.LightroomAgent_State
        state.running = true
        state.requestNeedsRebind = true

        package.loaded.PluginShutdown = nil
        local shutdownModule = require "PluginShutdown"
        local done = false
        shutdownModule.LrShutdownFunction(function() done = true end)

        assert.is_true(done)
        assert.is_true(state.shuttingDown)
        assert.is_false(state.running)
        assert.is_false(state.requestNeedsRebind)
    end)

    it(
        "shutdown_stops_without_loading: PluginShutdown.lua stops the running server where no module can load",
        function()
            installStubs(nil, nil, { runTask = true, stopLoopOnSleep = true, cleanups = {} })
            loadInfoProvider().startServer()
            local state = _G.LightroomAgent_State
            local loader, importer = package.preload.PluginLoader, _G.import
            finally(function()
                package.preload.PluginLoader = loader
                _G.import = importer
            end)
            package.loaded.PluginLoader = nil
            package.preload.PluginLoader = function() error("no PluginLoader in the shutdown script", 0) end
            _G.import = function(name) error("no " .. name .. " in the shutdown script", 0) end
            _G._PLUGIN = nil

            local done = false
            dofile("plugin/LightroomAgent.lrplugin/PluginShutdown.lua").LrShutdownFunction(function() done = true end)

            assert.is_true(done)
            assert.is_true(state.shuttingDown)
            assert.is_false(state.running)
        end
    )

    it(
        "shutdown_stops_an_older_server: PluginShutdown.lua stops a server whose state carries no shutdown function",
        function()
            _G.LightroomAgent_State = {
                running = true,
                shuttingDown = false,
                instanceId = 1,
                token = "older-token",
                sendConnected = true,
                receiveConnected = true,
                requestNeedsReconnect = true,
                requestNeedsRebind = true,
                responseNeedsRebind = true,
                responseNeedsReconnect = true,
                needsFullRestart = true,
                freshRestart = true,
                log = {},
            }

            quit()

            local state = _G.LightroomAgent_State
            assert.are.same({
                running = false,
                shuttingDown = true,
                instanceId = 1,
                sendConnected = false,
                receiveConnected = false,
                requestNeedsReconnect = false,
                requestNeedsRebind = false,
                responseNeedsRebind = false,
                responseNeedsReconnect = false,
                needsFullRestart = false,
                freshRestart = false,
                log = {},
            }, state)
        end
    )

    it("PluginShutdown.lua tolerates Lightroom omitting the callbacks", function()
        installStubs(nil, nil, { runTask = false })
        loadInfoProvider()

        package.loaded.PluginShutdown = nil
        local shutdownModule = require "PluginShutdown"

        assert.has_no.errors(function() shutdownModule.LrShutdownFunction() end)
    end)

    it("PluginShutdown.lua leaves a plugin that never built its state alone", function()
        _G.LightroomAgent_State = nil
        package.loaded.PluginShutdown = nil
        package.loaded.PluginInfoProvider = nil

        local shutdownModule = require "PluginShutdown"
        local done = false
        shutdownModule.LrShutdownFunction(function() done = true end)

        assert.is_true(done)
        assert.is_nil(_G.LightroomAgent_State)
        assert.is_nil(package.loaded.PluginInfoProvider)
    end)

    it("Info.lua runs PluginShutdown.lua at quit and when Lightroom unloads the plug-in for a reload", function()
        local info = dofile("plugin/LightroomAgent.lrplugin/Info.lua")

        assert.are.equal("PluginShutdown.lua", info.LrShutdownApp)
        assert.are.equal("PluginShutdown.lua", info.LrShutdownPlugin)
    end)

    it("leaves the monitor loop on the first tick after quit begins", function()
        local ticks = 0
        installStubs(nil, {}, {
            runTask = true,
            cleanups = {},
            onSleep = function(state)
                ticks = ticks + 1
                if ticks == 1 then
                    state.shuttingDown = true
                else
                    state.running = false
                end
            end,
        })
        local mod = loadInfoProvider()

        mod.startServer()

        assert.are.equal(1, ticks)
    end)

    it("does not bind a new response listener when quit lands inside the rebind yield", function()
        local binds = {}
        local ticks = 0
        installStubs(nil, {}, {
            runTask = true,
            cleanups = {},
            capturedBinds = binds,
            onSleep = function(state)
                ticks = ticks + 1
                if ticks == 1 then
                    state.responseNeedsRebind = true
                elseif ticks == 2 then
                    state.shuttingDown = true
                else
                    state.running = false
                end
            end,
        })
        local mod = loadInfoProvider()

        mod.startServer()

        assert.is_table(binds[2])
        assert.is_nil(binds[3])
    end)

    it("queues no dispatch task for a message that arrives during quit", function()
        local asyncTasks = {}
        local binds, _, state = serving(nil, asyncTasks)
        state.shuttingDown = true
        binds[1].onMessage(nil, requestFor(state, "ping"))

        assert.is_nil(asyncTasks[1])
    end)

    it("does not run a handler whose dispatch task was queued before quit", function()
        local asyncTasks = {}
        local handlerCalls = 0
        local binds, _, state = serving(nil, asyncTasks)
        package.loaded["catalog/HandlerSearch"] = {
            searchPhotos = function()
                handlerCalls = handlerCalls + 1
                return { photos = {} }
            end,
        }
        binds[1].onMessage(nil, requestFor(state, "search_photos"))
        state.shuttingDown = true
        asyncTasks[1]()

        assert.are.equal(0, handlerCalls)
    end)

    it("drops the response of a handler that finished after quit began", function()
        local sent = {}
        local binds, _, state = serving()
        package.loaded["catalog/HandlerSearch"] = {
            searchPhotos = function()
                state.shuttingDown = true
                return { photos = {} }
            end,
        }
        state.responseSocket = { send = function() table.insert(sent, true) end }

        binds[1].onMessage(nil, requestFor(state, "search_photos"))

        assert.are.same({}, sent)
    end)

    it("stops waiting for the send socket as soon as quit begins", function()
        local waitSleeps = 0
        local waiting = false
        local binds, _, state = serving({
            onSleep = function(current)
                if not waiting then return end
                waitSleeps = waitSleeps + 1
                if waitSleeps == 2 then current.shuttingDown = true end
            end,
        })
        state.sendConnected = false
        waiting = true

        binds[1].onMessage(nil, requestFor(state, "ping"))

        assert.are.equal(2, waitSleeps)
    end)

    it("abandons a pending stale-connection restart", function()
        local asyncTasks = {}
        local ticks = 0
        installStubs(nil, asyncTasks, {
            runTask = true,
            cleanups = {},
            onSleep = function(state)
                ticks = ticks + 1
                if ticks == 1 then
                    state.needsFullRestart = true
                else
                    state.running = false
                end
            end,
        })
        local mod = loadInfoProvider()

        mod.startServer()
        local instanceBefore = _G.LightroomAgent_State.instanceId
        _G.LightroomAgent_State.shuttingDown = true
        local pendingRestart = asyncTasks[1]
        assert.is_function(pendingRestart)
        pendingRestart()

        assert.are.equal(instanceBefore, _G.LightroomAgent_State.instanceId)
    end)

    it("refuses an auto-start that wakes after quit began", function()
        installStubs(nil, nil, { runTask = true, stopLoopOnSleep = true, cleanups = {} })
        local mod = loadInfoProvider()

        quit()
        mod.startServer()

        assert.is_false(_G.LightroomAgent_State.running)
        assert.is_nil(_G.LightroomAgent_State.token)
    end)

    it("lets the Plug-in Manager Start button supersede an earlier shutdown", function()
        installStubs(nil, nil, { runTask = true, stopLoopOnSleep = true, cleanups = {} })
        local mod = loadInfoProvider()

        mod.startServer()
        quit()
        pressPanelButton(mod, "Start Server")

        assert.is_false(_G.LightroomAgent_State.shuttingDown)
        assert.is_not_nil(_G.LightroomAgent_State.token)
    end)

    it("clears the shutdown flag on reload so the fresh instance can bind", function()
        installStubs(nil, nil, { runTask = true, stopLoopOnSleep = true, cleanups = {} })
        local mod = loadInfoProvider()

        mod.startServer()
        quit()
        mod.resetForReload()
        mod.startServer()

        assert.is_false(_G.LightroomAgent_State.shuttingDown)
        assert.is_not_nil(_G.LightroomAgent_State.token)
    end)
end)
