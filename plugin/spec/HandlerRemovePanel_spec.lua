local helper = require "spec_helper"

local PEOPLE_PANEL = "distractingPeopleRemoval"

local function reflectionFilter(amount)
    local ratio = string.format("%d/1073741824", math.floor(amount / 100 * 1073741824 + 0.5))
    return { FilterID = 3, Name = "Reflections", Images = { { BlendParams = { ratio, ratio, ratio, ratio } } } }
end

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
        filters = { unpack(opts.filters or {}) },
        enabled = false,
        reflection = { checkboxState = false, amount = 100, quality = "preview", enabled = true, isSupported = true },
    }
    for key, value in pairs(opts.reflection or {}) do
        state.reflection[key] = value
    end
    local calls = { opens = {}, detects = {}, applies = {}, resets = {}, tools = {}, reflections = {} }
    local counts = opts.counts or { { at = 15.2, count = 2 } }
    local landings = {}

    local function hasFilter(id)
        for _, filter in ipairs(state.filters) do
            if filter.FilterID == id then return true end
        end
        return false
    end

    local function hasPeopleFilter() return hasFilter(4) end

    local function saveReflectionFilter(entry)
        for index, filter in ipairs(state.filters) do
            if filter.FilterID == 3 then state.filters[index] = entry end
        end
    end

    local function since(event) return event and state.clock - event end

    local function later(seconds, land) landings[#landings + 1] = { sent = state.clock, seconds = seconds, land = land } end

    local function settle()
        for _, landing in ipairs(landings) do
            if not landing.landed and state.clock - landing.sent >= landing.seconds then
                landing.landed = true
                landing.land()
            end
        end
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
            state.openedAt = state.clock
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
        getReflectionRemovalPanelState = function()
            settle()
            local panel = {}
            for key, value in pairs(state.reflection) do
                panel[key] = value
            end
            if opts.readyAfter and state.clock - state.openedAt < opts.readyAfter then panel.enabled = false end
            if opts.mixed and state.clock - state.openedAt < opts.mixed.seconds then
                for key, value in pairs(opts.mixed.panel) do
                    panel[key] = value
                end
            end
            return panel
        end,
        toggleReflectionRemoval = function(amount, quality)
            calls.reflections[#calls.reflections + 1] = { "toggleReflectionRemoval", amount, quality }
            if hasFilter(3) then
                later(0.05, function()
                    for index, filter in ipairs(state.filters) do
                        if filter.FilterID == 3 then table.remove(state.filters, index) end
                    end
                end)
                later(0.3, function() state.reflection.checkboxState = false end)
            elseif not opts.onLeavesNoFilter then
                later(17.6, function()
                    state.filters[#state.filters + 1] = reflectionFilter(amount)
                    state.reflection.checkboxState = true
                    state.reflection.amount, state.reflection.quality = amount, quality
                end)
            end
        end,
        changeReflectionRemovalAmount = function(amount)
            calls.reflections[#calls.reflections + 1] = { "changeReflectionRemovalAmount", amount }
            local previous = state.reflection.amount
            later(0.01, function()
                state.reflection.amount = amount
                if opts.checkboxOffWithAmount then state.reflection.checkboxState = false end
                if state.cancelOnAmount then state.cancelOnAmount.cancelled = true end
            end)
            if opts.amountUnreadableUntil then
                later(0.5, function() saveReflectionFilter({ FilterID = 3, Name = "Reflections", Images = {} }) end)
            end
            if opts.amountRevertsAfter then
                later(opts.amountRevertsAfter, function() state.reflection.amount = previous end)
            else
                later(opts.amountUnreadableUntil or 1.07, function() saveReflectionFilter(reflectionFilter(amount)) end)
            end
        end,
        changeReflectionRemovalQuality = function(quality)
            calls.reflections[#calls.reflections + 1] = { "changeReflectionRemovalQuality", quality }
            if not opts.qualityNeverLands then later(5.9, function() state.reflection.quality = quality end) end
            if opts.amountDuringQuality then
                later(2, function() state.reflection.amount = opts.amountDuringQuality end)
            end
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

local REFLECTION_ON = {
    filters = { reflectionFilter(80) },
    reflection = { checkboxState = true, amount = 80, quality = "standard" },
}

local function reflect(handler, args, context)
    args.photo_ids = { "1" }
    return handler.setReflectionRemoval(args, context or helper.requestContext(nil, { title = "test" }))
end

describe("HandlerRemovePanel set_reflection_removal", function()
    it(
        "reflection_transitions_are_confirmed: on, an amount change, a quality change and off each wait for the panel and filter 3",
        function()
            local handler, state, calls, assertRestored = setup()
            local function step(args, sent, after, settles)
                local started = state.clock
                local result = reflect(handler, args)
                assert.are.same(sent, calls.reflections[#calls.reflections])
                assert.are.same(after, result.after)
                assert.is_true(state.clock - started >= settles)
                assertRestored()
                return result
            end

            local on = step(
                { on = true, amount = 80, quality = "standard" },
                { "toggleReflectionRemoval", 80, "standard" },
                { on = true, amount = 80, quality = "standard" },
                17.6
            )
            assert.are.equal("1", on.photo_id)
            assert.are.same({ on = false, amount = 100, quality = "preview" }, on.before)
            assert.are.same({ reflectionFilter(80) }, state.filters)
            step(
                { on = true, amount = 40 },
                { "changeReflectionRemovalAmount", 40 },
                { on = true, amount = 40, quality = "standard" },
                1.07
            )
            assert.are.same({ reflectionFilter(40) }, state.filters)
            step(
                { on = true, quality = "preview" },
                { "changeReflectionRemovalQuality", "preview" },
                { on = true, amount = 40, quality = "preview" },
                5.9
            )
            step({ on = false }, { "toggleReflectionRemoval" }, { on = false, amount = 40, quality = "preview" }, 0.3)

            assert.are.same({}, state.filters)
            assert.are.equal(4, #calls.reflections)
            assert.are.same(
                { "reflectionRemoval", "reflectionRemoval", "reflectionRemoval", "reflectionRemoval" },
                calls.opens
            )
        end
    )

    it("reflection_transitions_are_confirmed: an amount and a quality change are sent in turn", function()
        local handler, _, calls, assertRestored = setup(REFLECTION_ON)

        local result = reflect(handler, { on = true, amount = -20, quality = "best" })

        assert.are.same({
            { "changeReflectionRemovalAmount", -20 },
            { "changeReflectionRemovalQuality", "best" },
        }, calls.reflections)
        assert.are.same({ on = true, amount = -20, quality = "best" }, result.after)
        assertRestored()
    end)

    it("a_pending_quality_change_is_unknown: the old filter still present at the end of the wait", function()
        local handler, state, calls, assertRestored = setup({
            filters = REFLECTION_ON.filters,
            reflection = REFLECTION_ON.reflection,
            qualityNeverLands = true,
        })

        local class, message = helper.outcomeOf(
            function(context) return reflect(handler, { on = true, quality = "preview" }, context) end
        )

        assert.are.equal("unknown", class)
        assert.truthy(message:find("written before this stopped: changeReflectionRemovalQuality", 1, true), message)
        assert.truthy(message:find("quality standard", 1, true), message)
        assert.are.same({ { "changeReflectionRemovalQuality", "preview" } }, calls.reflections)
        assert.is_true(state.clock >= 40)
        assertRestored()
    end)

    it(
        "an_amount_the_saved_filter_lacks_is_unknown: the panel shows the new amount, the saved filter keeps the old",
        function()
            local handler, state, calls, assertRestored = setup({
                filters = REFLECTION_ON.filters,
                reflection = REFLECTION_ON.reflection,
                amountRevertsAfter = 5,
            })

            local class, message = helper.outcomeOf(
                function(context) return reflect(handler, { on = true, amount = 40 }, context) end
            )

            assert.are.equal("unknown", class)
            assert.truthy(message:find("written before this stopped: changeReflectionRemovalAmount", 1, true), message)
            assert.truthy(message:find("filter at amount 80", 1, true), message)
            assert.are.same({ { "changeReflectionRemovalAmount", 40 } }, calls.reflections)
            assert.are.same({ reflectionFilter(80) }, state.filters)
            assert.is_true(state.clock >= 40)
            assertRestored()
        end
    )

    it("a_mismatched_amount_is_sent: panel 40 over a saved 80, a request for either amount is sent", function()
        for _, amount in ipairs({ 40, 80 }) do
            local handler, state, calls = setup({
                filters = REFLECTION_ON.filters,
                reflection = { checkboxState = true, amount = 40, quality = "standard" },
            })

            local result = reflect(handler, { on = true, amount = amount })

            assert.are.same({ { "changeReflectionRemovalAmount", amount } }, calls.reflections)
            assert.are.same({ on = true, amount = amount, quality = "standard" }, result.after)
            assert.are.same({ reflectionFilter(amount) }, state.filters)
        end
    end)

    it("an_unreadable_saved_amount_is_polled_again: a filter without BlendParams is no amount yet", function()
        local handler, state, calls = setup({
            filters = REFLECTION_ON.filters,
            reflection = REFLECTION_ON.reflection,
            amountUnreadableUntil = 3,
        })

        local result = reflect(handler, { on = true, amount = 40 })

        assert.are.same({ { "changeReflectionRemovalAmount", 40 } }, calls.reflections)
        assert.are.same({ on = true, amount = 40, quality = "standard" }, result.after)
        assert.are.same({ reflectionFilter(40) }, state.filters)

        local stuck = setup({
            filters = REFLECTION_ON.filters,
            reflection = REFLECTION_ON.reflection,
            amountUnreadableUntil = 100,
        })
        local class, message = helper.outcomeOf(
            function(context) return reflect(stuck, { on = true, amount = 40 }, context) end
        )
        assert.are.equal("unknown", class)
        assert.truthy(message:find("changeReflectionRemovalAmount within 40 s", 1, true), message)
        assert.truthy(message:find("hold the reflection filter with no readable amount", 1, true), message)
    end)

    it("a_pending_quality_change_is_unknown: an amount that moves during the quality wait is not confirmed", function()
        local handler, state, calls = setup({
            filters = REFLECTION_ON.filters,
            reflection = REFLECTION_ON.reflection,
            amountDuringQuality = 40,
        })

        local class, message = helper.outcomeOf(
            function(context) return reflect(handler, { on = true, amount = -20, quality = "best" }, context) end
        )

        assert.are.equal("unknown", class)
        assert.truthy(message:find("changeReflectionRemovalQuality within 40 s", 1, true), message)
        assert.truthy(message:find("amount 40, quality best", 1, true), message)
        assert.are.equal(2, #calls.reflections)
        assert.is_true(state.clock >= 40)
    end)

    it(
        "an_amount_change_needs_the_checkbox_on: no quality change follows an amount shown with the checkbox off",
        function()
            local handler, _, calls = setup({
                filters = REFLECTION_ON.filters,
                reflection = REFLECTION_ON.reflection,
                checkboxOffWithAmount = true,
            })

            local class, message = helper.outcomeOf(
                function(context) return reflect(handler, { on = true, amount = -20, quality = "best" }, context) end
            )

            assert.are.equal("unknown", class)
            assert.truthy(message:find("changeReflectionRemovalAmount within 40 s", 1, true), message)
            assert.are.same({ { "changeReflectionRemovalAmount", -20 } }, calls.reflections)
        end
    )

    it("a_pending_quality_change_is_unknown: on that leaves no filter names a possible missing model", function()
        local handler = setup({ onLeavesNoFilter = true })

        local class, message = helper.outcomeOf(function(context) return reflect(handler, { on = true }, context) end)

        assert.are.equal("unknown", class)
        assert.truthy(message:find("written before this stopped: toggleReflectionRemoval", 1, true), message)
        assert.truthy(message:find("model", 1, true), message)
    end)

    it("an_already_satisfied_request_sends_nothing: done with the panel's state, for on and for off", function()
        local handler, _, calls, assertRestored = setup(REFLECTION_ON)
        local context = helper.requestContext(nil, { title = "test" })

        local result = reflect(handler, { on = true, amount = 80, quality = "standard" }, context)
        local omitted = reflect(handler, { on = true })

        local reads = { on = true, amount = 80, quality = "standard" }
        assert.are.same({ photo_id = "1", before = reads, after = reads }, result)
        assert.are.same(reads, omitted.after)
        assert.are.same({}, context.ledger:live())
        assertRestored()

        local offHandler, _, offCalls = setup()
        local off = reflect(offHandler, { on = false })
        assert.are.same({ on = false, amount = 100, quality = "preview" }, off.after)
        assert.are.same({}, calls.reflections)
        assert.are.same({}, offCalls.reflections)
    end)

    it(
        "a_panel_that_settles_after_the_switch_is_admitted: enabled false for the first 1.5 s, then sent and confirmed",
        function()
            local handler, _, calls, assertRestored = setup({ readyAfter = 1.5 })

            local result = reflect(handler, { on = true, amount = 80, quality = "standard" })

            assert.are.same({ { "toggleReflectionRemoval", 80, "standard" } }, calls.reflections)
            assert.are.same({ on = true, amount = 80, quality = "standard" }, result.after)
            assertRestored()
        end
    )

    it("a_mixed_panel_after_the_switch_decides_nothing: a panel held 3.1 s that is neither photo's", function()
        local handler, _, calls = setup({
            filters = { reflectionFilter(50) },
            reflection = { checkboxState = true, amount = 50, quality = "standard" },
            mixed = { seconds = 3.1, panel = { amount = 80 } },
        })

        local result = reflect(handler, { on = true, amount = 80 })

        assert.are.same({ { "changeReflectionRemovalAmount", 80 } }, calls.reflections)
        assert.are.same({ on = true, amount = 50, quality = "standard" }, result.before)
        assert.are.same({ on = true, amount = 80, quality = "standard" }, result.after)
    end)

    it("a_queued_call_without_room_is_refused_before_admission: failed within its budget, nothing sent", function()
        local handler, state, calls = setup({ readyAfter = 6 })
        local context = helper.requestContext(5, { title = "test" })

        local class, message = helper.outcomeOf(function() return reflect(handler, { on = true }, context) end, context)

        assert.are.equal("failed", class)
        assert.truthy(message:find("too little time", 1, true), message)
        assert.are.same({}, calls.reflections)
        assert.is_true(state.clock < 5, "answered after " .. state.clock .. " s")

        local satisfied = setup(REFLECTION_ON)
        local answer = reflect(satisfied, { on = true, amount = 80 }, helper.requestContext(25, { title = "test" }))
        assert.are.same({ on = true, amount = 80, quality = "standard" }, answer.after)
    end)

    it("a_short_budget_bounds_the_admission_wait: the refusal leaves the restore its time", function()
        local handler, state, calls = setup({ readyAfter = 100 })
        local context = helper.requestContext(23, { title = "test" })

        local class = helper.outcomeOf(function() return reflect(handler, { on = true }, context) end, context)

        assert.are.equal("failed", class)
        assert.are.same({}, calls.reflections)
        assert.is_true(state.clock < 7, "answered after " .. state.clock .. " s")
    end)

    it(
        "a_stop_after_the_amount_change_is_unknown: a cancel before the quality change names the amount write",
        function()
            local handler, state, calls = setup(REFLECTION_ON)
            local context = helper.requestContext(nil, { title = "test" })
            state.cancelOnAmount = context

            local class, message = helper.outcomeOf(
                function() return reflect(handler, { on = true, amount = -20, quality = "best" }, context) end,
                context
            )

            assert.are.equal("unknown", class)
            assert.truthy(message:find("written before this stopped: changeReflectionRemovalAmount", 1, true), message)
            assert.are.same({ { "changeReflectionRemovalAmount", -20 } }, calls.reflections)
        end
    )

    it("a_photo_the_panel_does_not_enable_is_refused: not enabled or not supported sends nothing", function()
        for _, reflection in ipairs({ { enabled = false }, { isSupported = false } }) do
            local handler, _, calls, assertRestored = setup({ reflection = reflection })

            helper.failedOf(function() reflect(handler, { on = true }) end)

            assert.are.same({}, calls.reflections)
            assertRestored()
        end
    end)

    it("a_panel_that_disagrees_with_the_saved_filter_is_refused: nothing is toggled", function()
        for _, disagreeing in ipairs({
            { filters = REFLECTION_ON.filters },
            { reflection = REFLECTION_ON.reflection },
        }) do
            local handler, _, calls = setup(disagreeing)

            local message = helper.failedOf(
                function() reflect(handler, { on = true, amount = 80, quality = "standard" }) end
            )

            assert.truthy(message:find("did not settle", 1, true), message)
            assert.are.same({}, calls.reflections)
        end
    end)

    it("a_short_budget_sends_no_reflection_change: too little time to wait for the change sends nothing", function()
        local handler, _, calls, assertRestored = setup()
        local context = helper.requestContext(45, { title = "test" })

        local class, message = helper.outcomeOf(function() return reflect(handler, { on = true }, context) end, context)

        assert.are.equal("failed", class)
        assert.truthy(message:find("too little time", 1, true), message)
        assert.are.same({}, calls.reflections)
        assertRestored()
    end)
end)
