local helper = require "spec_helper"

local function setup(options)
    local first, second =
        helper.fakePhoto({ id = "1", path = "/1.jpg" }), helper.fakePhoto({ id = "2", path = "/2.jpg" })
    local catalog = helper.fakeCatalog({ photos = { first, second } })
    local active, selected = first, { first, second }
    local module, events = "library", {}
    catalog.getTargetPhoto = function() return active end
    catalog.getTargetPhotos = function() return selected end
    catalog.getActiveSources = function() return { "folder" } end
    catalog.setSelectedPhotos = function(_, photo, selection)
        active, selected = photo, selection
        events[#events + 1] = "select " .. photo.localIdentifier
    end
    helper.installImport({
        LrApplicationView = {
            getCurrentModuleName = function() return module end,
            switchToModule = function(name)
                if not (options and options.stuckIn) then module = name end
                events[#events + 1] = "module " .. name
            end,
        },
        LrDevelopController = {
            stopTracking = function(committed) events[#events + 1] = "flush " .. tostring(committed) end,
            setValue = function(key, value) events[#events + 1] = "set " .. key .. " " .. tostring(value) end,
        },
        LrSelection = { selectNone = function() end },
        LrTasks = { pcall = pcall, sleep = function() end },
    })
    package.loaded["develop/DevelopSession"] = nil
    package.loaded["catalog/CatalogWrite"] = nil
    local ctx =
        { catalog = catalog, first = first, second = second, events = events, write = require "catalog/CatalogWrite" }
    function ctx.state() return active, selected end
    return require "develop/DevelopSession", ctx
end

describe("DevelopSession.openPhoto", function()
    it("logs_photo_open_when_refused: the phase is logged when Develop never opens", function()
        local phases = helper.capturePhases(finally)
        local DevelopSession, ctx = setup({ stuckIn = true })
        local context = helper.requestContext(nil, { title = "tool" })

        local ok, err = pcall(
            DevelopSession.run,
            context,
            ctx.catalog,
            nil,
            function(state) DevelopSession.openPhoto(context, ctx.catalog, ctx.first, state) end
        )

        assert.is_false(ok)
        assert.truthy(require("shared/Reply").messageOf(err):find("Develop module did not open", 1, true))
        assert.are.same({ "photo_open (photo 1)" }, phases)
    end)

    it("leaves the photo alone selected before Develop acts on it", function()
        local DevelopSession, ctx = setup()
        local selection
        local context = helper.requestContext(nil, { title = "tool" })
        DevelopSession.run(context, ctx.catalog, nil, function(state)
            DevelopSession.openPhoto(context, ctx.catalog, ctx.first, state)
            local _, selected = ctx.state()
            selection = selected
        end)

        assert.are.same({ ctx.first }, selection)
    end)
end)

describe("DevelopSession.refuseWhileCropping", function()
    local function check(module, getSelectedTool)
        local calls = {}
        local controller = setmetatable({
            getSelectedTool = function()
                calls[#calls + 1] = "getSelectedTool"
                return getSelectedTool()
            end,
        }, {
            __index = function(_, name)
                return function() calls[#calls + 1] = name end
            end,
        })
        helper.installImport({
            LrApplicationView = {
                getCurrentModuleName = function() return module end,
                switchToModule = function(name) calls[#calls + 1] = "module " .. name end,
            },
            LrDevelopController = controller,
        })
        package.loaded["develop/DevelopSession"] = nil
        local DevelopSession = require "develop/DevelopSession"
        return DevelopSession.refuseWhileCropping, calls
    end

    it("crop_tool_check_reads_develop_only: reads nothing outside Develop", function()
        local requireClosed, calls = check("library", function() return "crop" end)

        requireClosed()

        assert.are.same({}, calls)
    end)

    it("crop_tool_check_reads_develop_only: passes another tool and only reads the tool", function()
        local requireClosed, calls = check("develop", function() return "loupe" end)

        requireClosed()

        assert.are.same({ "getSelectedTool" }, calls)
    end)

    for _, case in ipairs({
        {
            name = "the crop tool",
            read = function() return "crop" end,
            reason = "the crop tool is open in Develop: finish or cancel the crop in Lightroom, then call again",
        },
        {
            name = "an unreported tool",
            read = function() return nil end,
            reason = "Lightroom did not report which Develop tool is open, so the crop tool may be open: finish or cancel any crop in Lightroom, then call again",
        },
        {
            name = "a tool read that raises",
            read = function() error("read failed") end,
            reason = "Lightroom did not report which Develop tool is open, so the crop tool may be open: finish or cancel any crop in Lightroom, then call again",
        },
    }) do
        it("crop_tool_check_reads_develop_only: refuses " .. case.name, function()
            local requireClosed, calls = check("develop", case.read)

            assert.are.equal(case.reason, helper.failedOf(requireClosed))
            assert.are.same({ "getSelectedTool" }, calls)
        end)
    end
end)

describe("DevelopSession.readBack", function()
    local function readWhile(activeBefore, activeAfter, read)
        local DevelopSession, ctx = setup()
        ctx.catalog:setSelectedPhotos(ctx[activeBefore], { ctx[activeBefore] })
        local reads = 0
        local ok, value = pcall(DevelopSession.readBack, ctx.catalog, ctx.first, function(...)
            reads = reads + 1
            ctx.catalog:setSelectedPhotos(ctx[activeAfter], { ctx[activeAfter] })
            return read(...)
        end, "shown")
        return ok, ok and value or require("shared/Reply").messageOf(value), reads
    end

    it("answers what the read returns while its photo stays active", function()
        local ok, value, reads = readWhile("first", "first", function(text) return text end)

        assert.is_true(ok)
        assert.are.equal("shown", value)
        assert.are.equal(1, reads)
    end)

    for _, case in ipairs({
        { when = "before the read, without reading", before = "second", after = "second", reads = 0 },
        { when = "during the read", before = "first", after = "second", reads = 1 },
        { when = "during a read that raises", before = "first", after = "second", reads = 1, raises = true },
    }) do
        it("stops when another photo became active " .. case.when, function()
            local ok, message, reads = readWhile(case.before, case.after, function(text)
                if case.raises then error("no panel", 0) end
                return text
            end)

            assert.is_false(ok)
            assert.truthy(message:find("another photo became active", 1, true), message)
            assert.are.equal(case.reads, reads)
        end)
    end

    it("passes on what the read raises while its photo stays active", function()
        local ok, message = readWhile("first", "first", function() error("no panel", 0) end)

        assert.is_false(ok)
        assert.are.equal("no panel", message)
    end)
end)

describe("DevelopSession.run", function()
    it("restores a multi-photo selection when the last photo opened is the active one", function()
        local DevelopSession, ctx = setup()

        DevelopSession.run(
            helper.requestContext(nil, { title = "tool" }),
            ctx.catalog,
            DevelopSession.VIEW_RESTORE,
            function()
                ctx.catalog:setSelectedPhotos(ctx.second, { ctx.second })
                ctx.catalog:setSelectedPhotos(ctx.first, { ctx.first })
            end
        )

        local active, selected = ctx.state()
        assert.are.equal(ctx.first, active)
        assert.are.same({ ctx.first, ctx.second }, selected)
    end)

    it("makes the previous active photo active again when it is not the first one selected", function()
        local DevelopSession, ctx = setup()
        ctx.catalog:setSelectedPhotos(ctx.second, { ctx.first, ctx.second })
        local context = helper.requestContext(nil, { title = "tool" })

        DevelopSession.run(
            context,
            ctx.catalog,
            DevelopSession.VIEW_RESTORE,
            function() ctx.catalog:setSelectedPhotos(ctx.first, { ctx.first }) end
        )

        local active, selected = ctx.state()
        assert.are.equal(ctx.second, active)
        assert.are.same({ ctx.first, ctx.second }, selected)
    end)

    it("the_view_restore_skips_a_photo_that_left_the_catalog: the remaining photos are selected", function()
        local DevelopSession, ctx = setup()
        local removed = {}
        local setSelected, batch = ctx.catalog.setSelectedPhotos, ctx.catalog.batchGetRawMetadata
        ctx.catalog.setSelectedPhotos = function(self, photo, selection)
            local kept = {}
            for _, selected in ipairs(selection) do
                if not removed[selected] then kept[#kept + 1] = selected end
            end
            setSelected(self, photo, kept)
        end
        ctx.catalog.batchGetRawMetadata = function(self, list, keys)
            local raw = batch(self, list, keys)
            for photo in pairs(removed) do
                if raw[photo] then raw[photo].uuid = nil end
            end
            return raw
        end
        local context = helper.requestContext(nil, { title = "tool" })

        DevelopSession.run(context, ctx.catalog, DevelopSession.VIEW_RESTORE, function()
            ctx.catalog:setSelectedPhotos(ctx.second, { ctx.second })
            removed[ctx.second] = true
        end)

        local active, selected = ctx.state()
        assert.are.equal(ctx.first, active)
        assert.are.same({ ctx.first }, selected)
        assert.are.same({}, context.warnings)
    end)

    for _, case in ipairs({
        { ending = "returns", body = function() end },
        { ending = "raises", body = function() error("controller failed", 0) end },
    }) do
        it("commits its controller writes before it restores the view when the body " .. case.ending, function()
            local DevelopSession, ctx = setup()
            local context = helper.requestContext(nil, { title = "tool" })

            pcall(DevelopSession.run, context, ctx.catalog, DevelopSession.VIEW_RESTORE, function(state)
                DevelopSession.openPhoto(context, ctx.catalog, ctx.second, state)
                ctx.write.develop(context, ctx.catalog, ctx.second, "setValue", "Exposure", 1)
                case.body()
            end)

            assert.are.same(
                { "module develop", "select 2", "set Exposure 1", "flush true", "module library", "select 1" },
                ctx.events
            )
        end)
    end

    it("commits nothing when the session made no controller write", function()
        local DevelopSession, ctx = setup()
        local context = helper.requestContext(nil, { title = "tool" })
        context.ledger:record("Apply Develop Snapshot")

        DevelopSession.run(context, ctx.catalog, DevelopSession.VIEW_RESTORE, function(state)
            DevelopSession.openPhoto(context, ctx.catalog, ctx.second, state)
            context.ledger:record("Delete Develop Snapshot")
        end)

        assert.are.same({ "module develop", "select 2", "module library", "select 1" }, ctx.events)
    end)

    it("commits nothing when the session never opened Develop", function()
        local DevelopSession, ctx = setup()

        DevelopSession.run(
            helper.requestContext(nil, { title = "tool" }),
            ctx.catalog,
            DevelopSession.VIEW_RESTORE,
            function() end
        )

        assert.are.same({}, ctx.events)
    end)

    it("refuses a second session while one runs and releases the lock afterwards", function()
        local DevelopSession, ctx = setup()
        local blocked

        DevelopSession.run(helper.requestContext(nil, { title = "outer" }), ctx.catalog, nil, function()
            blocked = helper.failedOf(function()
                DevelopSession.run(helper.requestContext(nil, { title = "inner" }), ctx.catalog, nil, function() end)
            end)
        end)

        assert.matches("outer is already running", blocked, 1, true)
        assert.matches("wait for it to finish", blocked, 1, true)
        assert.matches("If it has stalled, check Lightroom", blocked, 1, true)
        assert.matches("if the operation never returns, restart Lightroom", blocked, 1, true)
        assert.is_true(
            DevelopSession.run(
                helper.requestContext(nil, { title = "after" }),
                ctx.catalog,
                nil,
                function() return true end
            )
        )
    end)
end)

describe("DevelopSession source steps", function()
    local function sourceSetup(opts)
        opts = opts or {}
        local now = { t = 0 }
        local events = {}
        local folders =
            { ["/A"] = { path = "/A" }, ["/B"] = { path = "/B" }, ["/C"] = { path = "/C" }, ["/D"] = { path = "/D" } }
        local onDisk = opts.onDisk or { ["/A"] = true, ["/B"] = true, ["/C"] = true, ["/D"] = true }
        local photos = {
            a = helper.fakePhoto({ id = "1", path = "/A/a.arw" }),
            b = helper.fakePhoto({ id = "2", path = "/B/b.arw" }),
            c = helper.fakePhoto({ id = "3", path = "/C/c.arw" }),
            d = helper.fakePhoto({ id = "4", path = "/D/d.arw" }),
        }
        local catalog = helper.fakeCatalog({ photos = { photos.a, photos.b, photos.c, photos.d } })
        if opts.rawRaises then catalog.batchGetRawMetadata = function() error("photo vanished", 0) end end
        local allShownAt
        catalog.kAllPhotos = { all = true }
        local sources = { folders["/A"] }
        local active, selected = photos.a, { photos.a }
        local pollsSinceSwitch = 0
        local function shows(photo)
            for _, source in ipairs(sources) do
                if source.all or photo:getRawMetadata("path"):sub(1, #source.path + 1) == source.path .. "/" then
                    return true
                end
            end
            return false
        end
        catalog.getActiveSources = function() return sources end
        catalog.setActiveSources = function(_, list)
            local name = list[1].all and "all" or list[1].path
            events[#events + 1] = "source " .. name
            if opts.folderFails and not list[1].all and list[1] ~= folders["/A"] then
                if opts.folderFails == "raise" then error("AgFolderSource assertion", 0) end
                return false
            end
            if opts.allFails and list[1].all then return false end
            if opts.restoreFails and list[1] == folders["/A"] then return false end
            if opts.restoreIgnored and list[1] == folders["/A"] then return true end
            if list[1].all then allShownAt = now.t end
            sources = list
            pollsSinceSwitch = 0
            return true
        end
        catalog.getFolderByPath = function(_, path) return folders[path] end
        catalog.getTargetPhoto = function()
            pollsSinceSwitch = pollsSinceSwitch + 1
            return active
        end
        catalog.getTargetPhotos = function() return selected end
        catalog.setSelectedPhotos = function(_, photo, selection)
            local after = (opts.selectableAfterAll or {})[photo.localIdentifier]
            if after and not (allShownAt and now.t - allShownAt >= after) then return end
            if shows(photo) and pollsSinceSwitch >= (opts.selectableAfterPolls or 0) then
                active, selected = photo, selection
            end
        end
        helper.installImport({
            LrApplicationView = {
                getCurrentModuleName = function() return "library" end,
                switchToModule = function() end,
            },
            LrFileUtils = { exists = function(path) return onDisk[path] and "directory" or false end },
            LrPathUtils = { parent = function(path) return path:match("^(.+)/[^/]+$") end },
            LrSelection = { selectNone = function() end },
            LrTasks = { pcall = pcall, sleep = function(seconds) now.t = now.t + seconds end },
        })
        package.loaded["catalog/PhotoSources"] = nil
        package.loaded["develop/DevelopSession"] = nil
        local DevelopSession = require "develop/DevelopSession"
        local context = helper.requestContext(nil, { title = "tool" })
        local function open(list)
            local opened = {}
            DevelopSession.run(context, catalog, DevelopSession.VIEW_RESTORE, function(state)
                for _, photo in ipairs(list) do
                    local started = now.t
                    opened[#opened + 1] = { pcall(DevelopSession.requireAlone, catalog, photo, state), now.t - started }
                end
            end)
            return opened
        end
        return photos, open, events, function() return sources end, context, function() return active, selected end
    end

    it(
        "shows a photo outside the source through its own folder after a short first try, then puts the source back",
        function()
            local photos, open, events, current = sourceSetup()

            local opened = open({ photos.b })

            assert.is_true(opened[1][1])
            assert.is_true(opened[1][2] <= 2.5)
            assert.are.same({ "source /B", "source /A" }, events)
            assert.are.equal("/A", current()[1].path)
        end
    )

    it("goes to All Photographs, never to a folder missing on disk", function()
        local photos, open, events = sourceSetup({ onDisk = { ["/A"] = true } })

        assert.is_true(open({ photos.b })[1][1])
        assert.are.same({ "source all", "source /A" }, events)
    end)

    for _, failure in ipairs({ "raise", "false" }) do
        it(
            "goes to All Photographs when the folder step "
                .. (failure == "raise" and "raises" or "reports false")
                .. ", and puts the source back",
            function()
                local photos, open, events, current =
                    sourceSetup({ folderFails = failure == "raise" and "raise" or true })

                assert.is_true(open({ photos.b })[1][1])
                assert.are.same({ "source /B", "source all", "source /A" }, events)
                assert.are.equal("/A", current()[1].path)
            end
        )
    end

    it("keeps polling after a switch until the grid can select the photo, then restores the selection", function()
        local photos, open, _, _, _, state = sourceSetup({ selectableAfterPolls = 15 })

        assert.is_true(open({ photos.b })[1][1])
        local active, selected = state()
        assert.are.equal(photos.a, active)
        assert.are.same({ photos.a }, selected)
    end)

    it("does not poll a folder Lightroom refused to show", function()
        local photos, open = sourceSetup({ folderFails = true })

        local opened = open({ photos.b })

        assert.is_true(opened[1][1])
        assert.is_true(opened[1][2] <= 2.5)
    end)

    it("warns when Lightroom refuses to put the previous source back", function()
        local photos, open, _, _, context = sourceSetup({ restoreFails = true })

        open({ photos.b })

        assert.matches("the previous source was not reopened", context.warnings[1], 1, true)
    end)

    it("reports the source not reopened when Lightroom accepts the switch but shows another source", function()
        local photos, open, _, current, context = sourceSetup({ restoreIgnored = true })

        open({ photos.b })

        assert.are.equal("/B", current()[1].path)
        assert.matches("the previous source was not reopened", context.warnings[1], 1, true)
    end)

    it("takes the folder step once per run, then All Photographs", function()
        local photos, open, events = sourceSetup()

        local opened = open({ photos.b, photos.c })

        assert.is_true(opened[1][1] and opened[2][1])
        assert.are.same({ "source /B", "source all", "source /A" }, events)
    end)

    it("polls All Photographs for the full deadline once it is the run's source, with no further switch", function()
        local photos, open, events = sourceSetup({ selectableAfterAll = { ["4"] = 3 } })

        local opened = open({ photos.b, photos.c, photos.d })

        assert.is_true(opened[1][1] and opened[2][1] and opened[3][1])
        assert.are.same({ "source /B", "source all", "source /A" }, events)
    end)

    it("switches back to no folder once All Photographs is the run's source", function()
        local photos, open, events =
            sourceSetup({ onDisk = { ["/A"] = true, ["/C"] = true }, selectableAfterAll = { ["3"] = 2.5 } })

        local opened = open({ photos.b, photos.c })

        assert.is_true(opened[1][1] and opened[2][1])
        assert.are.same({ "source all", "source /A" }, events)
    end)

    it("still takes a later photo's folder step when the switch to All Photographs was refused", function()
        local photos, open, events = sourceSetup({ onDisk = { ["/A"] = true, ["/C"] = true }, allFails = true })

        local opened = open({ photos.b, photos.c })

        assert.is_false(opened[1][1])
        assert.is_true(opened[2][1])
        assert.are.same({ "source all", "source /C", "source /A" }, events)
    end)

    it("goes to All Photographs when the photo's folder cannot be established", function()
        local photos, open, events = sourceSetup({ rawRaises = true })

        assert.is_true(open({ photos.b })[1][1])
        assert.are.same({ "source all", "source /A" }, events)
    end)

    it("changes no source for a photo already in it", function()
        local photos, open, events = sourceSetup()

        assert.is_true(open({ photos.a })[1][1])
        assert.are.same({}, events)
    end)
end)

describe("DevelopSession.viewProblem", function()
    local function viewOf(count, activeReads)
        local photos = {}
        for index = 1, count do
            photos[index] = helper.fakePhoto({ id = tostring(index), path = "/" .. index .. ".jpg" })
        end
        local catalog = helper.fakeCatalog({ photos = photos })
        local reads = 0
        catalog.getTargetPhoto = function()
            reads = reads + 1
            return activeReads(photos, reads)
        end
        catalog.getTargetPhotos = function() return { photos[1], photos[2] } end
        catalog.getActiveSources = function() return { "folder" } end
        helper.installImport({
            LrApplicationView = { getCurrentModuleName = function() return "library" end },
            LrTasks = { pcall = pcall, sleep = function() end },
        })
        package.loaded["develop/DevelopSession"] = nil
        local DevelopSession = require "develop/DevelopSession"
        return DevelopSession, catalog, photos
    end

    it("describes the one observation it compared", function()
        local DevelopSession, catalog, photos = viewOf(
            2,
            function(all, reads) return reads == 1 and all[2] or all[1] end
        )

        local problem = DevelopSession.viewProblem(
            catalog,
            { module = "library", active = photos[1], selection = { photos[1], photos[2] } }
        )

        assert.are.equal(
            "the previous selection is not showing: it had photo 1 active with 1, 2 selected,"
                .. " and Lightroom shows photo 2 active with 1, 2 selected",
            problem
        )
    end)

    it("names the first ten photos of a selection and counts the rest", function()
        local DevelopSession, catalog, photos = viewOf(12, function(all) return all[2] end)

        local problem =
            DevelopSession.viewProblem(catalog, { module = "library", active = photos[1], selection = photos })

        assert.matches(
            "it had photo 1 active with 1, 2, 3, 4, 5, 6, 7, 8, 9, 10 and 2 more selected,",
            problem,
            1,
            true
        )
    end)
end)

describe("DevelopSession.waitFor", function()
    local function waiting(opts)
        local clock = { t = 0 }
        helper.installImport({
            LrDate = { currentTime = function() return clock.t end },
            LrTasks = {
                pcall = pcall,
                sleep = function(seconds) clock.t = clock.t + seconds * (opts.wakeLate or 1) end,
            },
        })
        package.loaded["develop/DevelopSession"] = nil
        local DevelopSession = require "develop/DevelopSession"
        local met = DevelopSession.waitFor(function()
            clock.t = clock.t + (opts.readCost or 0)
            return clock.t >= opts.landsAt
        end, opts.timeout)
        return met, clock.t
    end

    for _, case in ipairs({
        { what = "late wake-ups", wakeLate = 1.25, landsAt = 9, timeout = 8 },
        { what = "costly reads", readCost = 0.4, landsAt = 8.3, timeout = 8 },
    }) do
        it("waits_by_elapsed_time: stops at the deadline under " .. case.what, function()
            local met, now = waiting(case)

            assert.is_false(met)
            assert.is_true(now <= case.timeout + 0.6, "stopped at " .. now)
        end)
    end

    it("waits_by_elapsed_time: rejects a sample whose read ends after the deadline", function()
        local met = waiting({ readCost = 0.3, landsAt = 8.05, timeout = 8 })

        assert.is_false(met)
    end)

    local function retrying(opts)
        local clock, polls, actions = { t = 0 }, {}, {}
        helper.installImport({
            LrDate = { currentTime = function() return clock.t end },
            LrTasks = {
                pcall = pcall,
                sleep = function(seconds) clock.t = clock.t + seconds * (opts.wakeLate or 1) end,
            },
        })
        package.loaded["develop/DevelopSession"] = nil
        local DevelopSession = require "develop/DevelopSession"
        local met = DevelopSession.retryUntil(function()
            polls[#polls + 1] = clock.t
            clock.t = clock.t + (opts.readCost or 0)
            return false
        end, function() actions[#actions + 1] = clock.t end, 2, 1)
        return met, polls, actions
    end

    for _, case in ipairs({
        { what = "a late wake-up", wakeLate = 10.1 },
        { what = "a done read that ends after it", readCost = 0.65 },
    }) do
        it("waits_by_elapsed_time: no poll or retry action starts after the deadline, past " .. case.what, function()
            local met, polls, actions = retrying(case)

            assert.is_false(met)
            for _, at in ipairs(polls) do
                assert.is_true(at <= 2, "polled at " .. at)
            end
            for _, at in ipairs(actions) do
                assert.is_true(at <= 2, "acted at " .. at)
            end
        end)
    end

    it("waits_by_elapsed_time: accepts a sample read before the deadline", function()
        local met, now = waiting({ wakeLate = 1.25, landsAt = 7.5, timeout = 8 })

        assert.is_true(met)
        assert.is_true(now < 8)
    end)
end)
