local helper = require "spec_helper"

local function setup(opts)
    opts = opts or {}
    local now = { t = 0 }
    local folders = {
        ["/A"] = helper.fakeFolder("/A"),
        ["/B"] = helper.fakeFolder("/B"),
        ["/C"] = helper.fakeFolder("/C"),
    }
    local photos = {
        a = helper.fakePhoto({ localIdentifier = 1, path = "/A/a.jpg" }),
        a2 = helper.fakePhoto({ localIdentifier = 2, path = "/A/a2.jpg" }),
        b = helper.fakePhoto({ localIdentifier = 3, path = "/B/b.jpg" }),
        b2 = helper.fakePhoto({ localIdentifier = 4, path = "/B/b2.jpg" }),
        c = helper.fakePhoto({ localIdentifier = 5, path = "/C/c.jpg" }),
    }
    local catalog = helper.fakeCatalog({ photos = { photos.a, photos.a2, photos.b, photos.b2, photos.c } })
    local ui = {
        module = opts.module or "library",
        sources = { folders["/A"] },
        active = photos.a,
        selected = { photos.a, photos.a2 },
        events = {},
        slideshow = nil,
        clock = now,
    }
    local function settle()
        if ui.reselectReads then
            ui.reselectReads = ui.reselectReads - 1
            if ui.reselectReads == 0 then
                ui.reselectReads = nil
                ui.active, ui.selected = photos.b, { photos.b }
                if opts.blocksAfterReselect then ui.selectBlocked = true end
            end
        end
        if ui.late and now.t >= ui.late then
            ui.late = nil
            ui.active, ui.selected = photos.b, { photos.b }
        end
    end
    ui.settle = settle
    local function event(text) ui.events[#ui.events + 1] = text end
    local function shows(photo)
        for _, source in ipairs(ui.sources) do
            if photo:getRawMetadata("path"):sub(1, #source:getPath() + 1) == source:getPath() .. "/" then
                return true
            end
        end
        return false
    end
    catalog.getActiveSources = function() return ui.sources end
    catalog.setActiveSources = function(_, list)
        event("source " .. list[1]:getPath())
        if opts.sourceStuck == list[1]:getPath() then return false end
        ui.sources = list
        return true
    end
    catalog.getFolderByPath = function(_, path) return folders[path] end
    catalog.getTargetPhoto = function()
        if ui.raiseAt and now.t >= ui.raiseAt then
            ui.raiseAt = nil
            error("AgLibrarySelection read failed", 0)
        end
        settle()
        return ui.active
    end
    catalog.getTargetPhotos = function()
        settle()
        return ui.selected
    end
    catalog.setSelectedPhotos = function(_, photo, selection)
        if opts.selectRaisesIn == ui.sources[1]:getPath() then error("AgLibrarySelection assertion", 0) end
        if ui.selectRaises then error("AgLibrarySelection assertion", 0) end
        if ui.selectBlocked then return end
        for _, each in ipairs(selection) do
            if not shows(each) then return end
        end
        ui.active, ui.selected = photo, selection
        if ui.reselects and ui.reselects > 0 then
            ui.reselects = ui.reselects - 1
            ui.reselectReads = 3
        end
    end
    local function selectedIds()
        local ids = {}
        for _, photo in ipairs(ui.selected) do
            ids[#ids + 1] = photo.localIdentifier
        end
        return table.concat(ids, ",")
    end
    helper.installImport({
        LrApplication = { activeCatalog = function() return catalog end },
        LrApplicationView = {
            getCurrentModuleName = function() return ui.module end,
            switchToModule = function(name)
                event("module " .. name)
                if not opts.moduleStuck then ui.module = name end
            end,
            showView = function(name)
                event("view " .. name)
                ui.module = "library"
                ui.active, ui.selected = nil, {}
            end,
        },
        LrSlideshow = {
            startSlideshow = function()
                event("start " .. selectedIds())
                ui.slideshow = true
            end,
            stopSlideshow = function()
                event("stop")
                if opts.stopRaises then error("SlideshowToolkit assertion", 0) end
                ui.slideshow = false
                ui.module = "library"
                ui.active, ui.selected = photos.c, { photos.c }
                if opts.lateSelect then ui.late = now.t + opts.lateSelect end
                ui.reselects = opts.reselectsAfterRestore
                if opts.raiseReadAfter then ui.raiseAt = now.t + opts.raiseReadAfter end
            end,
        },
        LrDate = { currentTime = function() return now.t end },
        LrDevelopController = { stopTracking = function() end },
        LrFileUtils = { exists = function() return "directory" end },
        LrPathUtils = { parent = function(path) return path:match("^(.+)/[^/]+$") end },
        LrSelection = {
            selectNone = function()
                if opts.onSelectNone then opts.onSelectNone(ui, folders) end
                if opts.reselectsAfterClear then ui.late = now.t + opts.lateSelect end
                if not ui.selectBlocked then
                    ui.active, ui.selected = nil, {}
                end
            end,
        },
        LrTasks = { pcall = pcall, sleep = function(seconds) now.t = now.t + seconds end },
    })
    package.loaded["catalog/PhotoSources"] = nil
    package.loaded["develop/DevelopSession"] = nil
    package.loaded["views/HandlerModules"] = nil
    return require "views/HandlerModules", ui, photos, folders
end

local function answered(call)
    local class, result = helper.outcomeOf(call)
    assert.are.equal("answered", class, tostring(result))
    return result
end

describe("show_module", function()
    it("switches to the module asked and confirms it by reading it back", function()
        local Handler, ui = setup()

        local result = answered(function(context) return Handler.showModule({ module = "develop" }, context) end)

        assert.are.same({ module = "develop", switched = true }, result.data)
        assert.are.same({ "module develop" }, ui.events)
        assert.are.equal("develop", ui.module)
    end)

    it("confirms the module already showing without a switch", function()
        local Handler, ui = setup()

        local result = answered(function(context) return Handler.showModule({ module = "library" }, context) end)

        assert.are.same({ module = "library", switched = false }, result.data)
        assert.are.same({}, ui.events)
    end)

    it("refuses when Lightroom does not report the module asked", function()
        local Handler = setup({ moduleStuck = true })

        local reason = helper.failedOf(
            function() return Handler.showModule({ module = "print" }, helper.requestContext()) end
        )

        assert.matches("reports the library module, not print", reason, 1, true)
    end)

    it("confirms the People view's module, reports the view only requested and the selection cleared", function()
        local Handler, ui = setup({ module = "develop" })

        local result = answered(function(context) return Handler.showModule({ view = "people" }, context) end)

        assert.are.same({ module = "library", view = "people", view_confirmed = false, switched = true }, result.data)
        assert.are.same({ "view people" }, ui.events)
        assert.matches("can clear the selection", result.warnings[1], 1, true)
    end)
end)

describe("start_slideshow and stop_slideshow", function()
    it("plays the chosen photos selected alone, then brings back the source, selection and module", function()
        local Handler, ui, photos = setup({ module = "develop" })

        local started = answered(
            function(context) return Handler.startSlideshow({ photo_ids = { "3", "4" } }, context) end
        )

        assert.are.same({ "source /B", "start 3,4" }, ui.events)
        assert.are.same({ "3", "4" }, started.data.photo_ids)
        assert.is_true(started.data.source_changed)
        assert.matches("stop_slideshow", started.data.next_call, 1, true)

        local stopped = answered(function(context) return Handler.stopSlideshow({}, context) end)

        assert.are.same({ stop_sent = true, restored = true }, stopped.data)
        assert.are.same({ "source /B", "start 3,4", "stop", "module develop", "source /A" }, ui.events)
        assert.are.equal(photos.a, ui.active)
        assert.are.same({ photos.a, photos.a2 }, ui.selected)
        assert.are.equal("develop", ui.module)
    end)

    it(
        "restores a single Develop selection when Lightroom reselects the slideshow photo right after the restore",
        function()
            local Handler, ui, photos = setup({ module = "develop", reselectsAfterRestore = 1 })
            ui.selected = { photos.a }
            answered(function(context) return Handler.startSlideshow({ photo_ids = { "3", "4" } }, context) end)

            local stopped = answered(function(context) return Handler.stopSlideshow({}, context) end)

            assert.are.same({ stop_sent = true, restored = true }, stopped.data)
            assert.is_nil(stopped.warnings)
            assert.are.equal(photos.a, ui.active)
            assert.are.same({ photos.a }, ui.selected)
            assert.are.equal("develop", ui.module)
        end
    )

    it("names the captured and the showing selection when Lightroom keeps reselecting the slideshow photo", function()
        local Handler, ui, photos = setup({ module = "develop", reselectsAfterRestore = 2 })
        ui.selected = { photos.a }
        answered(function(context) return Handler.startSlideshow({ photo_ids = { "3", "4" } }, context) end)

        local stopped = answered(function(context) return Handler.stopSlideshow({}, context) end)

        assert.are.same({ stop_sent = true, restored = false }, stopped.data)
        assert.matches(
            "the previous selection is not showing: it had photo 1 active with 1 selected,"
                .. " and Lightroom shows photo 3 active with 3 selected after the view changed following the restore",
            stopped.warnings[1],
            1,
            true
        )
        assert.are.equal(photos.b, ui.active)
    end)

    it("names what Lightroom shows when the restored selection does not take before the deadline", function()
        local Handler, ui, photos = setup({ module = "develop" })
        ui.selected = { photos.a }
        answered(function(context) return Handler.startSlideshow({ photo_ids = { "3", "4" } }, context) end)
        ui.selectBlocked = true

        local stopped = answered(function(context) return Handler.stopSlideshow({}, context) end)

        assert.are.same({ stop_sent = true, restored = false }, stopped.data)
        assert.matches(
            "the previous selection was not restored: it asked for photo 1 active with 1 selected,"
                .. " and the last read showed photo 5 active with 5 selected;"
                .. " the requested selection was not confirmed within 10 s",
            stopped.warnings[1],
            1,
            true
        )
    end)

    it("names Lightroom's error when selecting the previous photo raises", function()
        local Handler, ui, photos = setup({ module = "develop" })
        ui.selected = { photos.a }
        answered(function(context) return Handler.startSlideshow({ photo_ids = { "3", "4" } }, context) end)
        ui.selectRaises = true

        local stopped = answered(function(context) return Handler.stopSlideshow({}, context) end)

        assert.are.same({ stop_sent = true, restored = false }, stopped.data)
        assert.matches(
            "restoring the previous selection raised: AgLibrarySelection assertion",
            stopped.warnings[1],
            1,
            true
        )
    end)

    it("keeps the change the watch saw first when the second restore fails", function()
        local Handler, ui, photos = setup({ module = "develop", reselectsAfterRestore = 1, blocksAfterReselect = true })
        ui.selected = { photos.a }
        answered(function(context) return Handler.startSlideshow({ photo_ids = { "3", "4" } }, context) end)

        local stopped = answered(function(context) return Handler.stopSlideshow({}, context) end)

        assert.are.same({ stop_sent = true, restored = false }, stopped.data)
        assert.matches(
            "could not restore the view: the previous selection is not showing: it had photo 1 active with 1 selected,"
                .. " and Lightroom shows photo 3 active with 3 selected after the view changed following the restore;"
                .. " the previous selection was not restored: it asked for photo 1 active with 1 selected,"
                .. " and the last read showed photo 3 active with 3 selected;"
                .. " the requested selection was not confirmed within 10 s",
            stopped.warnings[1],
            1,
            true
        )
    end)

    it("restores a single Library selection", function()
        local Handler, ui, photos = setup()
        ui.selected = { photos.a }
        answered(function(context) return Handler.startSlideshow({ photo_ids = { "3", "4" } }, context) end)

        local stopped = answered(function(context) return Handler.stopSlideshow({}, context) end)

        assert.are.same({ stop_sent = true, restored = true }, stopped.data)
        assert.are.equal(photos.a, ui.active)
        assert.are.same({ photos.a }, ui.selected)
        assert.are.equal("library", ui.module)
    end)

    it("plays photos the source already shows without changing it", function()
        local Handler, ui = setup()

        local started = answered(
            function(context) return Handler.startSlideshow({ photo_ids = { "2", "1" } }, context) end
        )

        assert.are.same({ "start 2,1" }, ui.events)
        assert.is_false(started.data.source_changed)
    end)

    for _, ids in ipairs({ { "3" }, { "3", "/B/b.jpg" } }) do
        it("refuses fewer than two different photos: " .. table.concat(ids, " and "), function()
            local Handler, ui = setup()

            local reason = helper.failedOf(
                function() return Handler.startSlideshow({ photo_ids = ids }, helper.requestContext()) end
            )

            assert.matches("at least two different photos", reason, 1, true)
            assert.matches("whole filmstrip", reason, 1, true)
            assert.are.same({}, ui.events)
        end)
    end

    it("starts nothing when a photo is not in the catalog", function()
        local Handler, ui = setup()

        local result = answered(
            function(context) return Handler.startSlideshow({ photo_ids = { "3", "99" } }, context) end
        )

        assert.are.same({ "99" }, result.not_found)
        assert.matches("no slideshow was started", result.problem, 1, true)
        assert.are.same({}, ui.events)
    end)

    it("refuses photos neither the source shows nor one folder holds, and keeps the view", function()
        local Handler, ui, photos = setup()

        local reason = helper.failedOf(
            function() return Handler.startSlideshow({ photo_ids = { "3", "5" } }, helper.requestContext()) end
        )

        assert.matches("visible in the active source or share one folder", reason, 1, true)
        assert.are.same({}, ui.events)
        assert.are.equal(photos.a, ui.active)
    end)

    it("refuses a second start until stop_slideshow, which still restores the first view", function()
        local Handler, ui, photos = setup()
        answered(function(context) return Handler.startSlideshow({ photo_ids = { "3", "4" } }, context) end)

        local reason = helper.failedOf(
            function() return Handler.startSlideshow({ photo_ids = { "1", "2" } }, helper.requestContext()) end
        )

        assert.matches("call stop_slideshow first", reason, 1, true)
        answered(function(context) return Handler.stopSlideshow({}, context) end)
        assert.are.equal("/A", ui.sources[1]:getPath())
        assert.are.equal(photos.a, ui.active)
    end)

    it("brings the earlier source back when a selection error follows the switch to the photos' folder", function()
        local Handler, ui, photos = setup({ selectRaisesIn = "/B" })

        local reason = helper.failedOf(
            function() return Handler.startSlideshow({ photo_ids = { "3", "4" } }, helper.requestContext()) end
        )

        assert.matches("AgLibrarySelection assertion", reason, 1, true)
        assert.are.same({ "source /B", "source /A" }, ui.events)
        assert.are.equal("/A", ui.sources[1]:getPath())
        assert.are.equal(photos.a, ui.active)
        answered(function(context) return Handler.startSlideshow({ photo_ids = { "1", "2" } }, context) end)
    end)

    it("brings back the earlier source when another was opened during the slideshow", function()
        local Handler, ui, _, folders = setup()
        answered(function(context) return Handler.startSlideshow({ photo_ids = { "1", "2" } }, context) end)
        ui.sources = { folders["/C"] }

        local stopped = answered(function(context) return Handler.stopSlideshow({}, context) end)

        assert.are.same({ stop_sent = true, restored = true }, stopped.data)
        assert.are.equal("/A", ui.sources[1]:getPath())
    end)

    it("never reports the view restored while another source stays open, and restores it on the next stop", function()
        local Handler, ui, photos, folders = setup({ sourceStuck = "/A" })
        answered(function(context) return Handler.startSlideshow({ photo_ids = { "1", "2" } }, context) end)
        ui.sources = { folders["/C"] }

        local first = answered(function(context) return Handler.stopSlideshow({}, context) end)

        assert.are.same({ stop_sent = true, restored = false }, first.data)
        assert.matches("the previous source", first.warnings[1], 1, true)
        ui.sources = { folders["/A"] }
        local second = answered(function(context) return Handler.stopSlideshow({}, context) end)
        assert.are.same({ stop_sent = true, restored = true }, second.data)
        assert.are.equal(photos.a, ui.active)
    end)

    it("keeps the capture when the selection cannot be restored, and a later stop restores it", function()
        local Handler, ui, photos = setup()
        answered(function(context) return Handler.startSlideshow({ photo_ids = { "1", "2" } }, context) end)
        ui.selectBlocked = true

        local first = answered(function(context) return Handler.stopSlideshow({}, context) end)

        assert.is_false(first.data.restored)
        ui.selectBlocked = false
        local second = answered(function(context) return Handler.stopSlideshow({}, context) end)
        assert.is_true(second.data.restored)
        assert.are.same({ photos.a, photos.a2 }, ui.selected)
    end)

    it("keeps an empty captured selection empty when Lightroom selects a photo late after the stop", function()
        local Handler, ui = setup({ lateSelect = 2 })
        answered(function(context) return Handler.showModule({ module = "library", view = "people" }, context) end)
        answered(function(context) return Handler.startSlideshow({ photo_ids = { "1", "2" } }, context) end)

        local stopped = answered(function(context) return Handler.stopSlideshow({}, context) end)

        ui.clock.t = ui.clock.t + 10
        ui.settle()
        assert.is_true(stopped.data.restored)
        assert.is_nil(ui.active)
        assert.are.same({}, ui.selected)
    end)

    it("keeps watching through a failed read and restores a selection Lightroom makes later in the window", function()
        local Handler, ui = setup({ lateSelect = 2, raiseReadAfter = 1.5 })
        answered(function(context) return Handler.showModule({ module = "library", view = "people" }, context) end)
        answered(function(context) return Handler.startSlideshow({ photo_ids = { "1", "2" } }, context) end)

        local stopped = answered(function(context) return Handler.stopSlideshow({}, context) end)

        assert.is_nil(ui.raiseAt)
        assert.is_true(stopped.data.restored)
        assert.is_nil(stopped.warnings)
        ui.clock.t = ui.clock.t + 10
        ui.settle()
        assert.is_nil(ui.active)
        assert.are.same({}, ui.selected)
    end)

    it("answers restored false, with the reason, when Lightroom keeps selecting a photo after the clear", function()
        local Handler, ui = setup({ lateSelect = 2, reselectsAfterClear = true })
        answered(function(context) return Handler.showModule({ module = "library", view = "people" }, context) end)
        answered(function(context) return Handler.startSlideshow({ photo_ids = { "1", "2" } }, context) end)

        local stopped = answered(function(context) return Handler.stopSlideshow({}, context) end)

        assert.is_false(stopped.data.restored)
        assert.matches("the selection is not cleared", table.concat(stopped.warnings or {}, "; "), 1, true)
        assert.is_not_nil(ui.late or ui.active)
    end)

    it("lets a new slideshow start after a stop whose restore failed", function()
        local Handler, ui = setup()
        answered(function(context) return Handler.startSlideshow({ photo_ids = { "1", "2" } }, context) end)
        ui.selectBlocked = true
        answered(function(context) return Handler.stopSlideshow({}, context) end)
        ui.selectBlocked = false

        answered(function(context) return Handler.startSlideshow({ photo_ids = { "3", "4" } }, context) end)
    end)

    it("restores the view when Lightroom raises on the stop, and admits the next start", function()
        local Handler, ui, photos = setup({ stopRaises = true })
        answered(function(context) return Handler.startSlideshow({ photo_ids = { "3", "4" } }, context) end)

        local stopped = answered(function(context) return Handler.stopSlideshow({}, context) end)

        assert.are.same({ stop_sent = false, restored = true }, stopped.data)
        assert.matches("SlideshowToolkit assertion", stopped.warnings[1], 1, true)
        assert.are.equal("/A", ui.sources[1]:getPath())
        assert.are.equal(photos.a, ui.active)
        answered(function(context) return Handler.startSlideshow({ photo_ids = { "1", "2" } }, context) end)
    end)

    it(
        "keeps the capture when the source changes while the selection is restored, and a later stop restores it",
        function()
            local opts = {}
            local Handler, ui = setup(opts)
            ui.active, ui.selected = nil, {}
            answered(function(context) return Handler.startSlideshow({ photo_ids = { "1", "2" } }, context) end)
            local interferences = 2
            opts.onSelectNone = function(state, folders)
                interferences = interferences - 1
                if interferences == 0 then opts.onSelectNone = nil end
                state.sources = { folders["/C"] }
            end

            local first = answered(function(context) return Handler.stopSlideshow({}, context) end)

            assert.are.same({ stop_sent = true, restored = false }, first.data)
            assert.matches("the previous source", first.warnings[1], 1, true)
            local second = answered(function(context) return Handler.stopSlideshow({}, context) end)
            assert.are.same({ stop_sent = true, restored = true }, second.data)
            assert.are.equal("/A", ui.sources[1]:getPath())
            assert.are.same({}, ui.selected)
        end
    )

    it(
        "keeps the capture when another module opens while the selection is restored, and a later stop restores it",
        function()
            local opts = {}
            local Handler, ui = setup(opts)
            ui.active, ui.selected = nil, {}
            answered(function(context) return Handler.startSlideshow({ photo_ids = { "1", "2" } }, context) end)
            local interferences = 2
            opts.onSelectNone = function(state)
                interferences = interferences - 1
                if interferences == 0 then opts.onSelectNone = nil end
                state.module = "print"
            end

            local first = answered(function(context) return Handler.stopSlideshow({}, context) end)

            assert.are.same({ stop_sent = true, restored = false }, first.data)
            assert.matches("the library module", first.warnings[1], 1, true)
            local second = answered(function(context) return Handler.stopSlideshow({}, context) end)
            assert.are.same({ stop_sent = true, restored = true }, second.data)
            assert.are.equal("library", ui.module)
        end
    )

    it("keeps a failed start's view when its rollback fails, so stop_slideshow can restore it", function()
        local opts = { selectRaisesIn = "/B", sourceStuck = "/A" }
        local Handler, ui, photos = setup(opts)

        helper.failedOf(
            function() return Handler.startSlideshow({ photo_ids = { "3", "4" } }, helper.requestContext()) end
        )
        opts.sourceStuck = nil

        local stopped = answered(function(context) return Handler.stopSlideshow({}, context) end)
        assert.are.same({ stop_sent = true, restored = true }, stopped.data)
        assert.are.equal("/A", ui.sources[1]:getPath())
        assert.are.equal(photos.a, ui.active)
    end)

    it("lets a new start supersede a failed start whose rollback failed", function()
        local opts = { selectRaisesIn = "/B", sourceStuck = "/A" }
        local Handler = setup(opts)
        helper.failedOf(
            function() return Handler.startSlideshow({ photo_ids = { "3", "4" } }, helper.requestContext()) end
        )
        opts.selectRaisesIn, opts.sourceStuck = nil, nil

        answered(function(context) return Handler.startSlideshow({ photo_ids = { "3", "4" } }, context) end)
    end)

    it("stops a slideshow it did not start and leaves the view, saying so", function()
        local Handler, ui = setup()

        local result = answered(function(context) return Handler.stopSlideshow({}, context) end)

        assert.are.same({ stop_sent = true, restored = false }, result.data)
        assert.matches("no view captured by start_slideshow", result.warnings[1], 1, true)
        assert.are.same({ "stop" }, ui.events)
    end)
end)
