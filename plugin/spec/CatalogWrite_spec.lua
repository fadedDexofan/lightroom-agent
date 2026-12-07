local helper = require "spec_helper"

local function catalogAnswering(outcome)
    local calls = {}
    return {
        withWriteAccessDo = function(_, title, fn, timeoutParams)
            calls[#calls + 1] = { title = title, timeoutParams = timeoutParams }
            if outcome == "aborted" then return "aborted" end
            fn()
            return "executed"
        end,
    },
        calls
end

local function load(imports)
    helper.installImport(imports or {})
    package.loaded["catalog/CatalogWrite"] = nil
    package.loaded["develop/DevelopSession"] = nil
    package.loaded["shared/Ledger"] = nil
    return require "catalog/CatalogWrite", helper.requestContext()
end

describe("CatalogWrite.developSettings", function()
    local function developing()
        local events = {}
        local photo = {
            applyDevelopSettings = function(_, settings, historyName)
                events[#events + 1] = { apply = settings, history = historyName }
            end,
        }
        local CatalogWrite, context = load()
        return CatalogWrite, context, catalogAnswering("executed"), photo, events
    end

    it("applies the settings under the gate's title and records the gate", function()
        local CatalogWrite, context, catalog, photo, events = developing()

        CatalogWrite.developSettings(
            context,
            catalog,
            photo,
            "Set Develop Settings",
            function() return { Exposure2012 = 1 } end
        )

        assert.are.same({ { apply = { Exposure2012 = 1 }, history = "Set Develop Settings" } }, events)
        assert.are.same({ "Set Develop Settings" }, context.ledger:live())
    end)
end)

describe("CatalogWrite's settings writes", function()
    for _, write in ipairs({ "developSettings", "nativeDevelopSettings" }) do
        it(
            "settings_writes_send_nothing_without_settings: " .. write .. " records no gate and sends nothing",
            function()
                local CatalogWrite, context = load()
                local sent = 0
                local photo = { applyDevelopSettings = function() sent = sent + 1 end }

                CatalogWrite[write](context, catalogAnswering("executed"), photo, "Set Mask", function() return nil end)

                assert.are.equal(0, sent)
                assert.are.same({}, context.ledger:live())
            end
        )
    end
end)

describe("CatalogWrite.nativeDevelopSettings", function()
    it("sends a native-backed write recorded before it is sent, kept when it raises", function()
        local CatalogWrite, context = load()
        local sent
        local photo = {
            applyDevelopSettings = function(_, ...)
                sent = { ... }
                error("raised after the submission", 0)
            end,
        }

        assert.is_false(
            pcall(
                CatalogWrite.nativeDevelopSettings,
                context,
                catalogAnswering("executed"),
                photo,
                "Restore Spots",
                function() return { RetouchAreas = {} } end
            )
        )

        assert.are.same({ { RetouchAreas = {} }, "Restore Spots", false, true }, sent)
        assert.are.same({ "Restore Spots" }, context.ledger:live())
    end)
end)

describe("CatalogWrite's writes", function()
    for _, case in ipairs({
        {
            write = "run",
            act = function(CatalogWrite, context, events)
                CatalogWrite.run(
                    context,
                    catalogAnswering("executed"),
                    "Gate",
                    function() events[#events + 1] = "write" end
                )
            end,
        },
        {
            write = "invoke",
            act = function(CatalogWrite, context, events)
                CatalogWrite.invoke(context, "Call", function() events[#events + 1] = "write" end)
            end,
        },
    }) do
        it("commit Develop's pending edit before " .. case.write .. " writes, whichever photo Develop shows", function()
            for _, module in ipairs({ "develop", "library" }) do
                package.loaded["develop/DevelopSession"] = nil
                local events = {}
                local CatalogWrite, context = load({
                    LrApplicationView = { getCurrentModuleName = function() return module end },
                    LrDevelopController = {
                        stopTracking = function(committed) events[#events + 1] = "commit " .. tostring(committed) end,
                    },
                })

                case.act(CatalogWrite, context, events)

                assert.are.same(module == "develop" and { "commit true", "write" } or { "write" }, events)
            end
        end)
    end
end)

describe("Committing Develop's pending edits", function()
    local function calls(source, pattern)
        local count = 0
        for _ in source:gmatch(pattern) do
            count = count + 1
        end
        return count
    end

    it(
        "happens at its named homes only: dispatch, CatalogWrite's three writes, the crop tool's close, Auto, reset and Guided Upright, and a session's end",
        function()
            local directory = "plugin/LightroomAgent.lrplugin/"
            local found = { commit = {}, stopTracking = {}, releaseTracking = {} }
            for _, file in ipairs(helper.pluginLuaFiles()) do
                local source = assert(io.open(directory .. file)):read("*a"):gsub("%-%-[^\n]*", "")
                local name = file:gsub("%.lua$", "")
                local counts = {
                    commit = calls(source, "DevelopSession%.commitPendingEdits")
                        - calls(source, "function DevelopSession%.commitPendingEdits"),
                    stopTracking = calls(source, "LrDevelopController%.stopTracking"),
                    releaseTracking = calls(source, "DevelopSession%.releaseTracking")
                        - calls(source, "function DevelopSession%.releaseTracking"),
                }
                for kind, count in pairs(counts) do
                    if count > 0 then found[kind][name] = count end
                end
            end
            assert.are.same({
                commit = {
                    PluginInfoProvider = 1,
                    ["catalog/CatalogWrite"] = 3,
                    ["develop/CropTool"] = 1,
                    ["develop/HandlerDevelop"] = 2,
                    ["develop/HandlerGuidedUpright"] = 1,
                    ["develop/DevelopSession"] = 1,
                },
                stopTracking = { ["develop/DevelopSession"] = 2 },
                releaseTracking = { ["develop/HandlerLensBlur"] = 1 },
            }, found)
        end
    )
end)

describe("CatalogWrite.run", function()
    it("waits for write access for WAIT_SECONDS, runs the write and records the gate", function()
        local CatalogWrite, context = load()
        local catalog, calls = catalogAnswering("executed")
        local ran = false

        CatalogWrite.run(context, catalog, "Set Rating", function() ran = true end)

        assert.is_true(ran)
        assert.are.same({ { title = "Set Rating", timeoutParams = { timeout = CatalogWrite.WAIT_SECONDS } } }, calls)
        assert.are.same({ "Set Rating" }, context.ledger:live())
    end)

    it("records nothing for a gate whose function raised", function()
        local CatalogWrite, context = load()
        local catalog = catalogAnswering("executed")

        assert.is_false(pcall(CatalogWrite.run, context, catalog, "Set Rating", function() error("raised", 0) end))
        assert.are.same({}, context.ledger:live())
    end)

    it("records nothing for a gate that wrote nothing", function()
        local CatalogWrite, context = load()
        local catalog = catalogAnswering("executed")

        CatalogWrite.run(context, catalog, "Set Mask", function() return CatalogWrite.NOTHING end)

        assert.are.same({}, context.ledger:live())
    end)

    it("stops with the busy text and records nothing when the catalog stays busy", function()
        local CatalogWrite, context = load()
        local catalog = catalogAnswering("aborted")

        local message = helper.failedOf(function()
            CatalogWrite.run(context, catalog, "Set Rating", function() end)
        end)

        assert.are.equal(
            "The catalog stayed busy with another write for "
                .. CatalogWrite.WAIT_SECONDS
                .. " s, so Lightroom did not run Set Rating",
            message
        )
        assert.are.equal(helper.catalogBusy("Set Rating"), message)
        assert.are.same({}, context.ledger:live())
    end)
end)

describe("CatalogWrite.call", function()
    local function target(log)
        local object = {}
        setmetatable(object, {
            __index = function(_, method)
                return function(self, ...)
                    assert.are.equal(object, self)
                    log[#log + 1] = { method, ... }
                    return method .. " done"
                end
            end,
        })
        return object
    end

    for _, case in ipairs({
        { method = "applyDevelopSettings", recorded = {} },
        { method = "setRawMetadata", recorded = {} },
        { method = "createCollectionSet", recorded = {} },
        { method = "addPhotos", recorded = {} },
        { method = "createKeyword", recorded = {} },
        { method = "createDevelopSnapshot", recorded = {} },
        { method = "addPhoto", recorded = { "addPhoto" } },
        { method = "applyDevelopPreset", recorded = { "applyDevelopPreset" } },
        { method = "deleteAllEmptyMasks", recorded = { "deleteAllEmptyMasks" } },
        { method = "removeKeyword", recorded = {} },
        { method = "setAttributes", recorded = {} },
        { method = "createCollection", recorded = {} },
        { method = "createSmartCollection", recorded = {} },
        { method = "removePhotos", recorded = {} },
        { method = "addKeyword", recorded = {} },
        { method = "setPropertyForPlugin", recorded = {} },
        { method = "applyDevelopSnapshot", recorded = { "applyDevelopSnapshot" } },
        { method = "deleteDevelopSnapshot", recorded = { "deleteDevelopSnapshot" } },
        { method = "updateAISettings", recorded = { "updateAISettings" } },
        { method = "delete", recorded = { "delete" } },
    }) do
        local how = #case.recorded == 0 and "leaves " .. case.method .. " to its gate's record"
            or "records " .. case.method .. " before it is made"
        it(how, function()
            local CatalogWrite, context = load()
            local log = {}

            assert.are.equal(case.method .. " done", CatalogWrite.call(context, target(log), case.method, 1, "two"))

            assert.are.same({ { case.method, 1, "two" } }, log)
            assert.are.same(case.recorded, context.ledger:live())
        end)
    end

    it("keeps the record of a call the transaction does not cover when the call raises", function()
        local CatalogWrite, context = load()
        local photo = { addPhoto = function() error("raised", 0) end }

        assert.is_false(pcall(CatalogWrite.call, context, photo, "addPhoto"))
        assert.are.same({ "addPhoto" }, context.ledger:live())
    end)
end)

describe("CatalogWrite.invoke and CatalogWrite.develop", function()
    local selectedAlone = {}
    local catalogWithOneSelected = {
        getTargetPhoto = function() return selectedAlone end,
        getTargetPhotos = function() return { selectedAlone } end,
    }

    for name, call in pairs({
        invoke = function(CatalogWrite, context, ...) return CatalogWrite.invoke(context, ...) end,
        invokeAlone = function(CatalogWrite, context, ...)
            return CatalogWrite.invokeAlone(context, catalogWithOneSelected, selectedAlone, ...)
        end,
    }) do
        it(
            "invoke_alone_records_before_call: "
                .. name
                .. " records what a call outside a gate writes before making it, and keeps the record when it raises",
            function()
                local CatalogWrite, context = load()

                assert.are.equal(3, call(CatalogWrite, context, "Undo", function(a, b) return a + b end, 1, 2))
                assert.is_false(
                    pcall(call, CatalogWrite, context, "copy to /out/a.jpg", function() error("disk full", 0) end)
                )

                assert.are.same({ "Undo", "copy to /out/a.jpg" }, context.ledger:live())
                assert.is_false(context.ledger:controllerWroteSince(0))
            end
        )
    end

    it("records a controller write as one before calling Develop's controller", function()
        local calls, photo = {}, {}
        local catalog =
            { getTargetPhoto = function() return photo end, getTargetPhotos = function() return { photo } end }
        local CatalogWrite, context = load({
            LrDevelopController = {
                setValue = function(key, value)
                    calls[#calls + 1] = { key, value }
                    return "set"
                end,
            },
        })
        local mark = context.ledger:mark()

        assert.are.equal("set", CatalogWrite.develop(context, catalog, photo, "setValue", "Exposure", 1))

        assert.are.same({ { "Exposure", 1 } }, calls)
        assert.are.same({ "setValue" }, context.ledger:live())
        assert.is_true(context.ledger:controllerWroteSince(mark))
    end)

    it("develop_refuses_inactive_photo: names the function, records nothing and calls nothing", function()
        local photoA, photoB, calls = {}, {}, 0
        local CatalogWrite, context = load({
            LrDevelopController = { setValue = function() calls = calls + 1 end },
        })
        local catalog = { getTargetPhoto = function() return photoB end }

        local class, message = helper.outcomeOf(
            function() CatalogWrite.develop(context, catalog, photoA, "setValue", "Exposure", 1) end,
            context
        )

        assert.are.equal(0, calls)
        assert.are.same({}, context.ledger:live())
        assert.are.equal("failed", class)
        assert.are.equal("another photo became active before setValue", message)
    end)

    it("develop_refuses_a_missing_function: records and calls nothing when Lightroom lacks it", function()
        local photo = {}
        local CatalogWrite, context = load({ LrDevelopController = {} })
        local catalog =
            { getTargetPhoto = function() return photo end, getTargetPhotos = function() return { photo } end }

        local class, message = helper.outcomeOf(
            function() CatalogWrite.develop(context, catalog, photo, "setSelectedSpotType", "heal_patchmatch", true) end,
            context
        )

        assert.are.same({}, context.ledger:live())
        assert.are.equal("failed", class)
        assert.is_truthy(message:find("LrDevelopController.setSelectedSpotType", 1, true), message)
    end)

    it("develop_refuses_shared_selection: records and calls nothing while another photo is selected too", function()
        local photo, other, calls = { localIdentifier = 7 }, {}, 0
        local CatalogWrite, context = load({
            LrDevelopController = { setValue = function() calls = calls + 1 end },
        })
        local catalog = {
            getTargetPhoto = function() return photo end,
            getTargetPhotos = function() return { photo, other } end,
        }

        local class, message = helper.outcomeOf(
            function() CatalogWrite.develop(context, catalog, photo, "setValue", "Exposure", 1) end,
            context
        )

        assert.are.equal(0, calls)
        assert.are.same({}, context.ledger:live())
        assert.are.equal("failed", class)
        assert.are.equal("photo 7 was no longer the only one selected before setValue", message)
    end)

    for _, case in ipairs({
        { change = "another photo became the only one selected", active = "other", selected = { "other" } },
        { change = "another photo joined it", active = "photo", selected = { "photo", "other" } },
    }) do
        it("invoke_alone_refuses_changed_selection: records and calls nothing when " .. case.change, function()
            local photos, calls = { photo = { localIdentifier = 7 }, other = {} }, 0
            local active, selected = photos.photo, { photos.photo }
            local CatalogWrite, context = load({
                LrApplicationView = { getCurrentModuleName = function() return "develop" end },
                LrDevelopController = {
                    stopTracking = function()
                        active, selected = photos[case.active], {}
                        for index, name in ipairs(case.selected) do
                            selected[index] = photos[name]
                        end
                    end,
                },
            })
            local catalog = {
                getTargetPhoto = function() return active end,
                getTargetPhotos = function() return selected end,
            }

            local class, message = helper.outcomeOf(function()
                CatalogWrite.invokeAlone(context, catalog, photos.photo, "command", function() calls = calls + 1 end)
            end, context)

            assert.are.equal(0, calls)
            assert.are.same({}, context.ledger:live())
            assert.are.equal("failed", class)
            assert.are.equal("photo 7 was no longer the only one selected before command", message)
        end)
    end
end)

describe("CatalogWrite.createFolder", function()
    local function folders(present, refused)
        local created = {}
        return {
            LrFileUtils = {
                exists = function(path) return present[path] or false end,
                createAllDirectories = function(path)
                    created[#created + 1] = path
                    local folder = path
                    while folder and not present[folder] do
                        if not refused[folder] then present[folder] = "directory" end
                        folder = folder:match("^(.+)/[^/]+$")
                    end
                end,
            },
            LrPathUtils = { parent = function(path) return path:match("^(.+)/[^/]+$") end },
        },
            created
    end

    it(
        "records a folder it creates, and nothing for a path that already exists or a folder still missing after",
        function()
            local imports, created = folders(
                { ["/out"] = "directory", ["/file"] = "file" },
                { ["/readonly"] = true, ["/readonly/new"] = true }
            )
            local CatalogWrite, context = load(imports)

            for _, path in ipairs({ "/out", "/file", "/out/new", "/readonly/new" }) do
                CatalogWrite.createFolder(context, path)
            end

            assert.are.same({ "/out/new", "/readonly/new" }, created)
            assert.are.same({ "/out/new" }, context.ledger:live())
        end
    )

    it(
        "keeps the record of a folder still missing after it created a missing parent, and answers the topmost folder"
            .. " it created",
        function()
            local imports = folders({ ["/out"] = "directory" }, { ["/out/set/day"] = true })
            local CatalogWrite, context = load(imports)

            local topmost = CatalogWrite.createFolder(context, "/out/set/day")

            assert.are.same({ "/out/set/day" }, context.ledger:live())
            assert.are.equal("/out/set", topmost)
        end
    )
end)

describe("Develop controller writes", function()
    local READS_AND_VIEW = {
        stopTracking = true,
        setSelectedSpotIndex = true,
        countAllSpots = true,
        hasFilterWithName = true,
        detectDistractingPeople = true,
    }

    local function isReadOrView(name)
        return READS_AND_VIEW[name] or name:match("^get") or name:match("^select") or name:match("^goTo")
    end

    it("go only through CatalogWrite.develop", function()
        local directory = "plugin/LightroomAgent.lrplugin/"
        local direct = {}
        for _, file in ipairs(helper.pluginLuaFiles()) do
            if file ~= "catalog/CatalogWrite.lua" then
                local source = assert(io.open(directory .. file)):read("*a"):gsub("%-%-[^\n]*", "")
                for name in source:gmatch("LrDevelopController%.([%w_]+)") do
                    if not isReadOrView(name) then direct[#direct + 1] = file .. ": " .. name end
                end
                if source:find("LrDevelopController[", 1, true) then
                    direct[#direct + 1] = file .. ": LrDevelopController[...]"
                end
            end
        end
        assert.are.same({}, direct)
    end)
end)
