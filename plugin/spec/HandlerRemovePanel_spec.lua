local helper = require "spec_helper"

local PEOPLE_PANEL = "distractingPeopleRemoval"

local function setup(opts)
    opts = opts or {}
    local photos = { helper.fakePhoto({ id = "1", path = "/1.arw" }), helper.fakePhoto({ id = "2", path = "/2.arw" }) }
    local catalog = helper.fakeCatalog({ photos = photos })
    local state = {
        clock = 0,
        active = photos[2],
        selection = { photos[2] },
        sources = { "collection" },
        module = "library",
        tool = "loupe",
        filters = opts.filters or {},
        enabled = false,
    }
    local calls = { opens = {}, detects = {}, applies = {}, resets = {}, tools = {} }
    local counts = opts.counts or { { at = 15.2, count = 2 } }

    local function hasPeopleFilter()
        for _, filter in ipairs(state.filters) do
            if filter.FilterID == 4 then return true end
        end
        return false
    end

    local function since(event) return event and state.clock - event end

    local function settle()
        local detected = since(calls.detects[1])
        if opts.committedDuringDetection and detected and detected >= opts.committedDuringDetection then
            if not hasPeopleFilter() then
                state.filters[#state.filters + 1] = { FilterID = 4, Name = "People Removal" }
            end
        end
        local applied = since(calls.applies[1])
        if applied and applied >= (opts.commitAfter or 9.1) and not opts.neverCommits and not hasPeopleFilter() then
            state.filters[#state.filters + 1] = { FilterID = 4, Name = "People Removal" }
        end
        local reset = since(calls.resets[1])
        if reset and not opts.resetIgnored then
            for index, filter in ipairs(state.filters) do
                if filter.FilterID == 4 then table.remove(state.filters, index) end
            end
        end
    end

    catalog.getTargetPhoto = function() return state.active end
    catalog.getTargetPhotos = function() return state.selection end
    catalog.setSelectedPhotos = function(_, photo, selected)
        state.active, state.selection = photo, selected
    end
    catalog.getActiveSources = function() return state.sources end
    catalog.setActiveSources = function(_, sources) state.sources = sources end
    photos[1].getDevelopSettings = function()
        settle()
        return { FilterList = { Filters = state.filters }, EnableDistractionRemoval = state.enabled }
    end

    local controller = {
        getSelectedTool = function() return state.tool end,
        selectTool = function(tool)
            calls.tools[#calls.tools + 1] = tool
            state.tool = tool
        end,
        goToRemove = function(_, panel)
            calls.opens[#calls.opens + 1] = panel
            if not opts.removeUnavailable then state.tool = "dust" end
        end,
        detectDistractingPeople = function() calls.detects[#calls.detects + 1] = state.clock end,
        countAllSpots = function(kind)
            assert.are.equal(PEOPLE_PANEL, kind)
            local detected = since(calls.detects[1])
            local count = 0
            for _, step in ipairs(counts) do
                if detected and detected >= step.at then count = step.count end
            end
            return count
        end,
        hasFilterWithName = function(name)
            assert.are.equal("remove_people", name)
            if state.cancelOnFilterRead then state.cancelOnFilterRead.cancelled = true end
            settle()
            return hasPeopleFilter() or (opts.shownUnsaved == true and #calls.applies > 0)
        end,
        applyRemovalOnDetectedDistractingPeople = function()
            calls.applies[#calls.applies + 1] = state.clock
            state.enabled = true
        end,
        resetFilterWithName = function(name)
            assert.are.equal("remove_people", name)
            calls.resets[#calls.resets + 1] = state.clock
        end,
        stopTracking = function() end,
    }
    helper.installImport({
        LrApplication = { activeCatalog = function() return catalog end },
        LrApplicationView = {
            getCurrentModuleName = function() return state.module end,
            switchToModule = function(module) state.module = module end,
        },
        LrDate = { currentTime = function() return state.clock end },
        LrDevelopController = controller,
        LrSelection = {
            selectNone = function()
                state.active, state.selection = nil, {}
            end,
        },
        LrTasks = {
            pcall = pcall,
            sleep = function(seconds)
                state.clock = state.clock + seconds
                local detected = since(calls.detects[1])
                local cancel = state.cancel
                if cancel and detected and detected >= cancel.at then cancel.context.cancelled = true end
                if opts.stall and detected and detected >= opts.stall.at and not state.stalled then
                    state.stalled = true
                    state.clock = state.clock + opts.stall.seconds
                end
                if opts.alsoSelectedAt and detected and detected >= opts.alsoSelectedAt then
                    state.selection = { photos[1], photos[2] }
                end
            end,
        },
    })
    for _, name in ipairs({ "develop/DevelopSession", "spots/RemoveTool", "spots/HandlerRemovePanel" }) do
        package.loaded[name] = nil
    end
    local handler = require "spots/HandlerRemovePanel"
    local function assertRestored()
        assert.are.equal(photos[2], state.active)
        assert.are.same({ photos[2] }, state.selection)
        assert.are.same({ "collection" }, state.sources)
        assert.are.equal("library", state.module)
        assert.are.equal("loupe", state.tool)
    end
    return handler, state, calls, assertRestored
end

local function remove(handler, args, context)
    return handler.removeDistractingPeople(args, context or helper.requestContext(nil, { title = "test" }))
end

describe("HandlerRemovePanel remove_distracting_people", function()
    it(
        "people_removal_commits_the_filter: applies once a non-zero count holds, and reports the filter and the count",
        function()
            local handler, state, calls, assertRestored = setup({
                counts = { { at = 0.8, count = 1 }, { at = 2, count = 2 } },
            })

            local result = remove(handler, { photo_ids = { "1" } })

            assert.are.same({ photo_id = "1", detections = 2, people_filter = "applied" }, result)
            assert.are.same({ PEOPLE_PANEL }, calls.opens)
            assert.are.equal(1, #calls.detects)
            assert.are.equal(1, #calls.applies)
            assert.is_true(calls.applies[1] - calls.detects[1] >= 2 + 3)
            assert.are.same({ { FilterID = 4, Name = "People Removal" } }, state.filters)
            assertRestored()
        end
    )

    it("no_detection_is_unknown: a count still zero at the end of the wait writes nothing", function()
        local handler, state, calls, assertRestored = setup({ counts = {} })
        local context = helper.requestContext(nil, { title = "test" })

        local class, result = helper.outcomeOf(function() return remove(handler, { photo_ids = { "1" } }, context) end)

        assert.are.equal("answered", class)
        assert.is_nil(result.data)
        assert.are.equal("1", result.unknown[1].photo_id)
        assert.truthy(result.unknown[1].reason:find("no people detected within 30 s", 1, true))
        assert.are.same({}, context.ledger:live())
        assert.are.equal(0, #calls.applies)
        assert.is_true(state.clock - calls.detects[1] >= 30)
        assertRestored()
    end)

    it(
        "a_count_that_does_not_hold_is_unknown: a count that keeps changing until the wait ends writes nothing",
        function()
            local changing = {}
            for second = 1, 40, 2 do
                changing[#changing + 1] = { at = second, count = second }
            end
            local handler, _, calls = setup({ counts = changing })
            local context = helper.requestContext(nil, { title = "test" })

            local class, result = helper.outcomeOf(
                function() return remove(handler, { photo_ids = { "1" } }, context) end
            )

            assert.are.equal("answered", class)
            assert.truthy(result.unknown[1].reason:find("did not hold", 1, true))
            assert.are.same({}, context.ledger:live())
            assert.are.equal(0, #calls.applies)
        end
    )

    it("an_uncommitted_apply_is_unknown: names the apply and what the end of the wait read", function()
        local handler, state, calls, assertRestored = setup({ neverCommits = true })

        local class, message = helper.outcomeOf(
            function(context) return remove(handler, { photo_ids = { "1" } }, context) end
        )

        assert.are.equal("unknown", class)
        assert.truthy(message:find("written before this stopped: applyRemovalOnDetectedDistractingPeople", 1, true))
        assert.truthy(message:find("EnableDistractionRemoval", 1, true), message)
        assert.is_true(state.clock - calls.applies[1] >= 30)
        assertRestored()
    end)

    it("an_uncommitted_apply_is_unknown: Develop showing the filter while the saved list lacks it", function()
        local handler = setup({ neverCommits = true, shownUnsaved = true })

        local class, message = helper.outcomeOf(
            function(context) return remove(handler, { photo_ids = { "1" } }, context) end
        )

        assert.are.equal("unknown", class)
        assert.truthy(message:find("hasFilterWithName answered true", 1, true), message)
    end)

    it("a_photo_with_a_people_filter_is_refused: before detection, with nothing sent", function()
        local handler, _, calls = setup({ filters = { { FilterID = 4 } } })

        local message = helper.failedOf(function() remove(handler, { photo_ids = { "1" } }) end)

        assert.truthy(message:find("undo", 1, true), message)
        assert.are.equal(0, #calls.detects)
        assert.are.equal(0, #calls.applies)
    end)

    it("a_photo_without_remove_is_refused: nothing is sent when Lightroom does not open Remove", function()
        local handler, _, calls, assertRestored = setup({ removeUnavailable = true })

        helper.failedOf(function() remove(handler, { photo_ids = { "1" } }) end)

        assert.are.equal(0, #calls.detects)
        assertRestored()
    end)

    it("a_cancel_during_detection_sends_nothing: the call is failed and apply is never called", function()
        local handler, state, calls, assertRestored = setup()
        local context = helper.requestContext(nil, { title = "test" })
        state.cancel = { context = context, at = 2 }

        local class, message = helper.outcomeOf(
            function() return remove(handler, { photo_ids = { "1" } }, context) end,
            context
        )

        assert.are.equal("failed", class)
        assert.truthy(message:find("cancelled", 1, true), message)
        assert.are.equal(0, #calls.applies)
        assert.is_true(state.clock - calls.detects[1] < 3)
        assertRestored()
    end)

    it("a_cancel_before_apply_sends_nothing: a cancel during the last read before apply stops it", function()
        local handler, state, calls = setup()
        local context = helper.requestContext(nil, { title = "test" })
        state.cancelOnFilterRead = context

        local class = helper.outcomeOf(function() return remove(handler, { photo_ids = { "1" } }, context) end, context)

        assert.are.equal("failed", class)
        assert.are.equal(0, #calls.applies)
    end)

    it("a_short_budget_sends_nothing: neither apply nor the undo's reset is sent without time to confirm it", function()
        local handler, state, calls, assertRestored = setup()
        local context = helper.requestContext(60, { title = "test" })

        local class, message = helper.outcomeOf(
            function() return remove(handler, { photo_ids = { "1" } }, context) end,
            context
        )

        assert.are.equal("failed", class)
        assert.truthy(message:find("too little time", 1, true), message)
        assert.are.equal(0, #calls.applies)
        assert.is_true(state.clock - calls.detects[1] < 15.2)
        assertRestored()

        state.filters = { { FilterID = 4 } }
        local undoContext = helper.requestContext(15, { title = "test" })
        local undoClass = helper.outcomeOf(
            function() return remove(handler, { photo_ids = { "1" }, undo = true }, undoContext) end,
            undoContext
        )
        assert.are.equal("failed", undoClass)
        assert.are.equal(0, #calls.resets)
    end)

    it("a_late_detection_does_not_admit_apply: a read after a late wake-up past the wait counts for nothing", function()
        local handler, state, calls, assertRestored = setup({
            counts = { { at = 27.2, count = 2 } },
            stall = { at = 29, seconds = 2 },
        })
        local context = helper.requestContext(nil, { title = "test" })

        local class, result = helper.outcomeOf(function() return remove(handler, { photo_ids = { "1" } }, context) end)

        assert.are.equal("answered", class)
        assert.truthy(result.unknown[1].reason:find("did not hold", 1, true), result.unknown[1].reason)
        assert.are.same({}, context.ledger:live())
        assert.are.equal(0, #calls.applies)
        assert.is_true(state.stalled)
        assertRestored()
    end)

    it("a_selection_change_before_apply_sends_nothing: apply needs the photo selected alone", function()
        local handler, _, calls = setup({ alsoSelectedAt = 5 })

        local message = helper.failedOf(function() remove(handler, { photo_ids = { "1" } }) end)

        assert.truthy(message:find("no longer the only one selected", 1, true), message)
        assert.are.equal(0, #calls.applies)
    end)

    it("a_filter_committed_during_detection_is_refused: an earlier removal landing late stops apply", function()
        local handler, _, calls, assertRestored = setup({ committedDuringDetection = 5 })

        local message = helper.failedOf(function() remove(handler, { photo_ids = { "1" } }) end)

        assert.truthy(message:find("undo", 1, true), message)
        assert.are.equal(0, #calls.applies)
        assertRestored()
    end)

    it("undo_removes_the_people_filter: reads it gone; with no filter it is failed with nothing sent", function()
        local handler, state, calls, assertRestored = setup({ filters = { { FilterID = 1 }, { FilterID = 4 } } })

        local result = remove(handler, { photo_ids = { "1" }, undo = true })

        assert.are.same({ photo_id = "1", people_filter = "removed" }, result)
        assert.are.equal(1, #calls.resets)
        assert.are.same({ { FilterID = 1 } }, state.filters)
        assertRestored()

        helper.failedOf(function() remove(handler, { photo_ids = { "1" }, undo = true }) end)
        assert.are.equal(1, #calls.resets)
        assert.are.equal(1, #calls.opens)
    end)

    it("an_undo_that_leaves_the_filter_is_unknown: names the reset", function()
        local handler, state, calls = setup({ filters = { { FilterID = 4 } }, resetIgnored = true })

        local class, message = helper.outcomeOf(
            function(context) return remove(handler, { photo_ids = { "1" }, undo = true }, context) end
        )

        assert.are.equal("unknown", class)
        assert.truthy(message:find("written before this stopped: resetFilterWithName", 1, true), message)
        assert.is_true(state.clock - calls.resets[1] >= 10)
    end)

    it("answers an unknown photo as not found before opening Develop", function()
        local handler, _, calls = setup()

        assert.are.equal("9", helper.notFoundOf(function() remove(handler, { photo_ids = { "9" } }) end))
        assert.are.equal(0, #calls.opens)
    end)
end)
