local helper = require "spec_helper"

local function setup(opts)
    opts = opts or {}
    local photos = {}
    for i = 1, 4 do
        photos[i] = helper.fakePhoto({ id = tostring(i), path = "/" .. i .. ".jpg" })
    end
    local catalog = helper.fakeCatalog({ photos = photos })
    local selected = opts.selected or { photos[4], photos[1] }
    local active = selected[1]
    local module = "develop"
    local sources = { "original source" }
    local alive = {}
    for _, p in ipairs(photos) do
        alive[p] = true
    end
    catalog.getAllPhotos = function()
        local current = {}
        for _, photo in ipairs(photos) do
            if alive[photo] then table.insert(current, photo) end
        end
        return current
    end
    if opts.masterSelf then photos[3]:setRawMetadata("masterPhoto", photos[3]) end
    if opts.virtualCopies then
        photos[1]:setRawMetadata("virtualCopies", opts.loseSibling and { photos[2], photos[3] } or { photos[2] })
        photos[2]:setRawMetadata("masterPhoto", photos[1])
        photos[2]:setRawMetadata("isVirtualCopy", true)
    end
    local calls = { selections = {}, removes = 0, sources = {}, grids = 0, restores = {}, logged = {} }
    local now, autoSelectAt = 0, nil
    local function advance(seconds)
        now = now + seconds
        if opts.familyLag and not alive[photos[2]] and now >= opts.familyLag then
            photos[1]:setRawMetadata("virtualCopies", {})
        end
        if autoSelectAt and now >= autoSelectAt then
            active, selected, autoSelectAt = photos[3], { photos[3] }, nil
        end
    end
    catalog.getTargetPhoto = function() return active end
    catalog.getTargetPhotos = function() return selected end
    catalog.getActiveSources = function() return sources end
    catalog.setActiveSources = function(_, value)
        calls.sources[#calls.sources + 1] = value
        local name = value[1] == "all" and "all" or value[1] == "original source" and "original" or "folder"
        if (opts.refuseSources or {})[name] then return false end
        sources = value
    end
    catalog.kAllPhotos = "all"
    calls.folderLookups = {}
    catalog.getFolderByPath = function(_, path)
        calls.folderLookups[#calls.folderLookups + 1] = path
        if opts.unknownFolder then return nil end
        return { folder = path }
    end
    catalog.setSelectedPhotos = function(_, p, value)
        calls.selections[#calls.selections + 1] = value
        if calls.removes > 0 then
            calls.restores[#calls.restores + 1] = now
            if opts.restoreRaises then error("selection failed") end
            if #calls.restores <= (opts.ignoreRestores or 0) then return end
        end
        if opts.ignoreSelection then return end
        if opts.ignoreSelections and #calls.selections <= opts.ignoreSelections then return end
        active, selected = p, value
        if opts.extraSelection and p ~= photos[4] then selected = { p, photos[4] } end
    end
    local batch = catalog.batchGetRawMetadata
    catalog.batchGetRawMetadata = function(self, list, keys)
        local raw = batch(self, list, keys)
        for _, p in ipairs(list) do
            if not alive[p] and not opts.stale then raw[p].uuid = nil end
            if opts.stack and p.localIdentifier <= "3" then
                raw[p].isInStackInFolder = true
                raw[p].stackInFolderIsCollapsed = opts.stack == "collapsed"
                raw[p].stackInFolderMembers = { photos[1], photos[2], photos[3] }
                raw[p].stackPositionInFolder = tonumber(p.localIdentifier)
                raw[p].topOfStackInFolderContainingPhoto = photos[1]
            end
        end
        return raw
    end
    local selection = {
        selectNone = function()
            if opts.ignoreClears then return end
            active, selected = nil, {}
        end,
        removeFromCatalog = function()
            assert.are.equal("library", module)
            assert.are.equal(1, calls.grids)
            calls.removes = calls.removes + 1
            calls.removed = selected
            calls.land = function()
                for _, photo in ipairs(selected) do
                    alive[photo] = nil
                end
            end
            if opts.failRemoval then error("removal failed") end
            if opts.ignoreRemoval then return end
            calls.land()
            if opts.extra then alive[photos[3]] = nil end
            if opts.wrong then
                alive[photos[2]], alive[photos[3]] = true, nil
            end
            if opts.loseOthers then
                alive[photos[4]], alive[photos[1]] = nil, nil
            end
            active, selected = nil, {}
            if opts.autoSelectAfter then autoSelectAt = now + opts.autoSelectAfter end
        end,
    }
    helper.installImport({
        LrApplication = { activeCatalog = function() return catalog end },
        LrApplicationView = {
            getCurrentModuleName = function() return module end,
            switchToModule = function(value)
                if value == "develop" and opts.developSwitch == "raises" then error("switch failed") end
                if value == "develop" and opts.developSwitch == "ignored" then return end
                module = value
            end,
            gridView = function() calls.grids = calls.grids + 1 end,
        },
        LrPathUtils = { parent = function(path) return (path:gsub("/[^/]*$", "")) end },
        LrFileUtils = { exists = function() return not opts.missingFolder and "directory" or false end },
        LrSelection = selection,
        LrTasks = { pcall = pcall, sleep = advance },
    })
    package.loaded["shared/Log"] = {
        info = function() end,
        warn = function(message) calls.logged[#calls.logged + 1] = message end,
    }
    package.loaded["develop/DevelopSession"] = nil
    package.loaded["catalog/PhotoSources"] = nil
    package.loaded["catalog/HandlerRemoveFromCatalog"] = nil
    local handler = require "catalog/HandlerRemoveFromCatalog"
    calls.state = function() return selected, active, module, sources end
    calls.advance = advance
    calls.elapsed = function() return now end
    return handler, calls, photos, alive, catalog
end

local function removeWithWarning(handler, ids, expected, named)
    local class, reply = helper.outcomeOf(
        function(context) return handler.removePhotos({ photo_ids = ids }, context) end
    )
    assert.are.equal("answered", class, reply)
    local warnings = reply.warnings or {}
    reply.warnings = nil
    assert.are.same(expected, reply)
    assert.are.equal(1, #warnings)
    for _, part in ipairs({ "module", "source", "selection" }) do
        assert.are.equal(part == named, warnings[1]:find(part, 1, true) ~= nil, warnings[1])
    end
end

local function assertLogged(calls, cause) assert.matches(cause, table.concat(calls.logged, "\n"), 1, true) end

describe("remove_photos_from_catalog by path", function()
    it("refuses a path shared with a virtual copy and removes nothing", function()
        local handler, calls = setup({ virtualCopies = true })
        assert.matches(
            "numeric id",
            helper.failedOf(function() handler.removePhotos({ photo_ids = { "/1.jpg" } }) end),
            1,
            true
        )
        assert.are.equal(0, calls.removes)
    end)
end)

describe("HandlerRemoveFromCatalog.removePhotos", function()
    it("confirms the count drop despite stale UUIDs and never restores a removed input", function()
        local handler, calls, photos = setup({ stale = true })
        local class, reply = helper.outcomeOf(
            function(context) return handler.removePhotos({ photo_ids = { "1", "2" } }, context) end
        )
        assert.are.equal("answered", class, tostring(reply))
        assert.are.equal(2, reply.data.removed)
        local selection = calls.state()
        assert.are.same({ photos[4] }, selection)
    end)

    it("waits for the family after the count drops when removing a virtual copy", function()
        local handler, calls = setup({ virtualCopies = true, familyLag = 0.8 })
        local result = handler.removePhotos({ photo_ids = { "2" } })
        assert.are.equal(1, result.data.removed)
        assert.is_true(calls.elapsed() >= 0.8)
    end)

    it("names a missing sibling even if the overall count dropped by exactly one", function()
        local handler = setup({ virtualCopies = true, familyLag = 0.5, loseSibling = true })
        local class, reason = helper.outcomeOf(
            function(context) return handler.removePhotos({ photo_ids = { "2" } }, context) end
        )
        assert.are.equal("unknown", class)
        assert.matches("missing from the catalog: 3", reason, 1, true)
    end)

    for _, change in ipairs({ "extra", "wrong" }) do
        it("does not confirm a different catalog delta: " .. change, function()
            local handler, calls = setup({ [change] = true })
            local class = helper.outcomeOf(
                function(context) return handler.removePhotos({ photo_ids = { "2" } }, context) end
            )
            assert.are.equal("unknown", class)
            assert.are.equal(0, #calls.restores)
        end)
    end

    it("reserves ten seconds before posting a public removal", function()
        local handler, calls = setup()
        local class, reason = helper.outcomeOf(
            function(context) return handler.removePhotos({ photo_ids = { "2" } }, context) end,
            helper.requestContext(9)
        )
        assert.are.equal("failed", class, tostring(reason))
        assert.are.equal(0, calls.removes)
    end)

    it("accepts a path for a master reporting itself without any virtual copies", function()
        local handler = setup({ masterSelf = true })
        local class, reply = helper.outcomeOf(
            function(context) return handler.removePhotos({ photo_ids = { "/3.jpg" } }, context) end
        )
        assert.are.equal("answered", class, tostring(reply))
        assert.are.equal(1, reply.data.removed)
    end)

    it("selects only resolved unique photos and restores surviving selection and module", function()
        local handler, calls, photos, alive, catalog = setup()
        local result = handler.removePhotos({ photo_ids = { "1", "/1.jpg", 2, "999", "999" } })
        assert.are.same({ data = { removed = 2 }, not_found = { "999" } }, result)
        assert.are.same({ photos[1], photos[2] }, calls.removed)
        assert.are.same({ photos[1], photos[2] }, calls.selections[1])
        local selected, active, module, sources = calls.state()
        assert.are.same({ photos[4] }, selected)
        assert.are.equal(photos[4], active)
        assert.are.equal("develop", module)
        assert.are.same({ "original source" }, sources)
        assert.is_nil(alive[photos[1]])
        assert.is_true(alive[photos[3]])
        assert.is_false(catalog.getQueriedInsideReadAccess())
    end)

    it("selects in the photos' own folders instead of All Photographs", function()
        local handler, calls, photos = setup()
        handler.removePhotos({ photo_ids = { "1", "2" } })
        assert.are.same({ { folder = "" } }, calls.sources[1])
        assert.are.same({ "" }, calls.folderLookups)
        assert.are.same({ photos[1], photos[2] }, calls.removed)
    end)

    it("shows All Photographs when Lightroom refuses the photos' folders, and removes", function()
        local handler, calls, photos = setup({ refuseSources = { folder = true } })
        handler.removePhotos({ photo_ids = { "1" } })
        assert.are.same({ "all" }, calls.sources[2])
        assert.are.same({ photos[1] }, calls.removed)
    end)

    it("removes nothing when Lightroom refuses both the folders and All Photographs", function()
        local handler, calls = setup({ refuseSources = { folder = true, all = true } })
        local class, message = helper.outcomeOf(
            function(context) handler.removePhotos({ photo_ids = { "1" } }, context) end
        )
        assert.are.equal("failed", class)
        assert.matches("nothing was removed", message, 1, true)
        assert.are.equal(0, calls.removes)
    end)

    for _, case in ipairs({
        { "restore", ids = { "1" }, ignoreRestores = math.huge },
        { "clear", ids = { "1", "4" }, ignoreClears = true, autoSelectAfter = 0 },
    }) do
        it("restore_failure_is_a_warning: Lightroom refuses to " .. case[1] .. " the selection for 30 s", function()
            local handler, calls = setup(case)
            removeWithWarning(handler, case.ids, { data = { removed = #case.ids } }, "selection")
            assert.is_true(math.abs(calls.elapsed() - 30) < 0.15)
        end)
    end

    it("restore_failure_is_a_warning: selecting raises, and the log names the cause", function()
        local handler, calls = setup({ restoreRaises = true })
        removeWithWarning(handler, { "1" }, { data = { removed = 1 } }, "selection")
        assertLogged(calls, "selection failed")
    end)

    it("source_restore_failure_is_a_warning: the surviving selection is still restored", function()
        local handler, calls, photos = setup({ refuseSources = { original = true } })
        removeWithWarning(handler, { "1" }, { data = { removed = 1 } }, "source")
        local selected, active = calls.state()
        assert.are.same({ photos[4] }, selected)
        assert.are.equal(photos[4], active)
    end)

    for _, developSwitch in ipairs({ "raises", "ignored" }) do
        it("module_restore_failure_is_a_warning: the switch back is " .. developSwitch, function()
            local handler, calls, photos = setup({ developSwitch = developSwitch })
            removeWithWarning(handler, { "1" }, { data = { removed = 1 } }, "module")
            local selected, _, _, sources = calls.state()
            assert.are.same({ photos[4] }, selected)
            assert.are.same({ "original source" }, sources)
            if developSwitch == "raises" then assertLogged(calls, "switch failed") end
        end)
    end

    it(
        "partial_removal_keeps_not_found_with_warning: the missing input stays beside the removal",
        function()
            removeWithWarning(
                setup({ ignoreRestores = math.huge }),
                { "1", "999" },
                { data = { removed = 1 }, not_found = { "999" } },
                "selection"
            )
        end
    )

    it("keeps the class of a removal that stopped when the view is not restored", function()
        for _, case in ipairs({
            { "failed", "nothing was removed", ignoreSelection = true },
            { "unknown", "did not remove every requested photo", ignoreRemoval = true },
        }) do
            case.refuseSources = { original = true }
            local handler = setup(case)
            local context = helper.requestContext()
            local class, message = helper.outcomeOf(
                function() handler.removePhotos({ photo_ids = { "1" } }, context) end,
                context
            )
            assert.are.equal(case[1], class)
            assert.matches(case[2], message, 1, true)
            assert.are.equal(1, #context.warnings)
            assert.matches("source", context.warnings[1], 1, true)
            assert.matches(context.warnings[1], message, 1, true)
        end
    end)

    it("falls back to All Photographs when a folder is not found", function()
        local handler, calls, photos = setup({ unknownFolder = true })
        handler.removePhotos({ photo_ids = { "1" } })
        assert.are.same({ "all" }, calls.sources[1])
        assert.are.same({ photos[1] }, calls.removed)
    end)

    it("falls back to All Photographs, never setting a folder missing on disk", function()
        local handler, calls, photos = setup({ missingFolder = true })
        handler.removePhotos({ photo_ids = { "1" } })
        assert.are.same({ "all" }, calls.sources[1])
        assert.are.same({}, calls.folderLookups)
        assert.are.same({ photos[1] }, calls.removed)
    end)

    it("repeats the selection until Lightroom keeps it", function()
        local handler, calls, photos = setup({ ignoreSelections = 4 })
        local result = handler.removePhotos({ photo_ids = { "1", "2" } })
        assert.are.equal(2, result.data.removed)
        assert.is_true(#calls.selections >= 5)
        assert.are.same({ photos[1], photos[2] }, calls.removed)
    end)

    it("gives up after 30 seconds without removing anything", function()
        local handler, calls = setup({ ignoreSelection = true })
        assert.matches(
            "did not select exactly",
            helper.failedOf(function() handler.removePhotos({ photo_ids = { "1" } }) end),
            1,
            true
        )
        assert.are.equal(15, #calls.selections)
        assert.is_true(calls.elapsed() <= 30.2)
        assert.are.equal(0, calls.removes)
    end)

    it("accepts a selection that sticks on the last attempt", function()
        local handler, calls, photos = setup({ ignoreSelections = 14 })
        local result = handler.removePhotos({ photo_ids = { "1" } })
        assert.are.equal(1, result.data.removed)
        assert.is_true(#calls.selections >= 15)
        assert.are.same({ photos[1] }, calls.removed)
    end)

    it("restores_surviving_selection: the survivor becomes active when the active photo was removed", function()
        local handler, calls, photos = setup()
        handler.removePhotos({ photo_ids = { "4" } })
        local selected, active, module, sources = calls.state()
        assert.are.same({ photos[1] }, selected)
        assert.are.equal(photos[1], active)
        assert.are.equal("develop", module)
        assert.are.same({ "original source" }, sources)
    end)

    for _, dropped in ipairs({ 2, 14 }) do
        it("restore_retries_within_its_timeouts: Lightroom drops " .. dropped .. " selections", function()
            local handler, calls, photos = setup({ ignoreRestores = dropped })
            assert.are.same({ data = { removed = 1 } }, handler.removePhotos({ photo_ids = { "1" } }))
            assert.are.equal(dropped + 1, #calls.restores)
            for i = 2, #calls.restores do
                assert.is_true(math.abs(calls.restores[i] - calls.restores[i - 1] - 2) < 0.15)
            end
            local selected, active = calls.state()
            assert.are.same({ photos[4] }, selected)
            assert.are.equal(photos[4], active)
        end)
    end

    it("clears_selection_when_all_removed: Lightroom selects another photo after the removal", function()
        local handler, calls = setup({ autoSelectAfter = 1.5 })
        local class, reply = helper.outcomeOf(
            function(context) return handler.removePhotos({ photo_ids = { "1", "4" } }, context) end
        )
        assert.are.same({ "answered", { data = { removed = 2 } } }, { class, reply })
        calls.advance(2)
        local selected, active = calls.state()
        assert.are.same({}, selected)
        assert.is_nil(active)
    end)

    it("restores an empty selection", function()
        local handler, calls = setup({ selected = {} })
        handler.removePhotos({ photo_ids = { "1" } })
        local selected, active = calls.state()
        assert.are.same({}, selected)
        assert.is_nil(active)
    end)

    it("answers not_found without touching selection when no IDs resolve", function()
        local handler, calls = setup()
        local reply = handler.removePhotos({ photo_ids = { "999" } })
        assert.is_nil(reply.data)
        assert.are.same({ "999" }, reply.not_found)
        assert.are.same({}, calls.selections)
        assert.are.equal(0, calls.removes)
    end)

    it("refuses_when_selection_not_exact: a rejected selection and one containing extra photos", function()
        for _, opts in ipairs({ { ignoreSelection = true }, { extraSelection = true } }) do
            local handler, calls, photos = setup(opts)
            local class, message = helper.outcomeOf(
                function(context) handler.removePhotos({ photo_ids = { "1", "2" } }, context) end
            )
            assert.are.equal("failed", class)
            assert.matches("did not select exactly", message, 1, true)
            assert.are.equal(0, calls.removes)
            local selected, active, module, sources = calls.state()
            assert.are.same({ photos[4], photos[1] }, selected)
            assert.are.equal(photos[4], active)
            assert.are.equal("develop", module)
            assert.are.same({ "original source" }, sources)
        end
    end)

    for _, case in ipairs({
        { "failRemoval", "removal failed" },
        {
            "ignoreRemoval",
            "did not remove every requested photo",
        },
    }) do
        it("leaves only the requested selection for a late command after " .. case[1], function()
            local handler, calls, photos, alive = setup({ [case[1]] = true })
            local class, reason = helper.outcomeOf(
                function(context) return handler.removePhotos({ photo_ids = { "2" } }, context) end
            )
            assert.are.equal("unknown", class)
            calls.land()
            assert.is_true(alive[photos[1]])
            assert.is_true(alive[photos[4]])
            assert.is_nil(alive[photos[2]])
            assert.are.equal(1, #calls.sources)
            assert.are.equal(0, #calls.restores)
            assert.is_true(calls.elapsed() >= 10)
            assert.matches(case[2], reason, 1, true)
            assert.matches("before changing", reason, 1, true)
            assert.matches("written before this stopped: Remove from Catalog", reason, 1, true)
        end)
    end

    it("names every previously selected photo lost outside the requested removal", function()
        local handler = setup({ loseOthers = true })
        local class, reason = helper.outcomeOf(
            function(context) return handler.removePhotos({ photo_ids = { "2" } }, context) end
        )
        assert.are.equal("unknown", class)
        assert.matches("4, 1", reason, 1, true)
    end)

    it("refuses a master whose virtual copies were not explicitly requested", function()
        local handler, calls = setup({ virtualCopies = true })
        assert.matches(
            "Include every virtual copy",
            helper.failedOf(function() handler.removePhotos({ photo_ids = { "1" } }) end),
            1,
            true
        )
        assert.are.same({}, calls.selections)
        assert.are.equal(0, calls.removes)
    end)

    it("refuses any photo of a collapsed stack at once, naming the top photo, before changing the selection", function()
        for _, ids in ipairs({ { "1" }, { "2", "3" }, { "1", "2", "3" } }) do
            local handler, calls = setup({ stack = "collapsed" })
            assert.matches(
                "collapsed stack whose top photo is 1; expand the stack in Lightroom first",
                helper.failedOf(function() handler.removePhotos({ photo_ids = ids }) end),
                1,
                true
            )
            assert.are.same({}, calls.selections)
            assert.are.same({}, calls.sources)
            assert.are.equal(0, calls.removes)
        end
    end)

    it("removes one photo of an expanded stack", function()
        local handler, calls = setup({ stack = "expanded" })
        handler.removePhotos({ photo_ids = { "2" } })
        assert.are.equal(1, calls.removes)
    end)
end)
