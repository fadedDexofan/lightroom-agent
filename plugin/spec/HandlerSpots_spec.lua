local helper = require "spec_helper"

local function clone(value)
    if type(value) ~= "table" then return value end
    local result = {}
    for key, child in pairs(value) do
        result[key] = clone(child)
    end
    return result
end

local function setup(options)
    options = options or {}
    local photos = { helper.fakePhoto({ id = "1", path = "/1.jpg" }), helper.fakePhoto({ id = "2", path = "/2.jpg" }) }
    local catalog = helper.fakeCatalog({ photos = photos })
    local active, module, tool, selected = photos[1], "library", options.tool or "loupe", 2
    local spots = options.spots
        or options.empty and {}
        or {
            { SpotType = "heal", Opacity = 1, opacity = 1, Masks = { { MaskID = "first" } } },
            { SpotType = "heal", Opacity = 0.7, opacity = 0.7, Masks = { { MaskID = "second" } } },
        }
    local calls = { writes = 0, deletes = 0, deletedOn = {}, opens = 0, tools = {}, readsAfterWrite = 0 }
    local function shownSpots() return active == photos[2] and options.otherSpots or spots end
    local controller = {
        getAllSpots = function()
            if options.unreadableAtWrites == calls.writes then return nil end
            if options.opacityOnceListed and calls.writes == 1 then
                spots[selected].Opacity = options.opacityOnceListed
            end
            return clone(shownSpots())
        end,
        getSelectedTool = function()
            if options.pointColorSubtool and tool == "masking" then return "local_point_color" end
            return tool
        end,
        selectTool = function(value)
            calls.tools[#calls.tools + 1] = value
            if not options.ignoreRestore then tool = value end
        end,
        goToRemove = function()
            calls.opens = calls.opens + 1
            if options.switchWhileRemoveOpens then
                tool = "opening"
            else
                tool = "dust"
            end
        end,
        setSelectedSpotIndex = function(index)
            if options.refuse or not spots[index] then return false, "not selectable" end
            selected = index
            return true
        end,
        getSelectedSpotIndex = function() return selected end,
        getSelectedSpotParams = function()
            if calls.writes == 1 then calls.readsAfterWrite = calls.readsAfterWrite + 1 end
            if options.lastReadRaises and calls.readsAfterWrite == 2 then error(options.lastReadMessage, 0) end
            return clone(shownSpots()[selected])
        end,
        setSelectedSpotParams = function(params)
            calls.writes = calls.writes + 1
            assert.are.same(spots[selected].Masks, params.Masks)
            if options.throw then error("SDK failure") end
            if options.ignoreAfterFirst and calls.writes > 1 then return end
            if not options.ignore then spots[selected] = clone(params) end
            if options.keepsOpacity and calls.writes == 1 then spots[selected].Opacity = options.keepsOpacity end
            if options.changeOther and calls.writes == 1 then spots[2].Opacity = 0.1 end
            if options.addSpot and calls.writes == 1 then spots[#spots + 1] = { SpotType = "clone", Opacity = 1 } end
            if options.throwAfterWrite and calls.writes == 1 then error("SDK failure") end
        end,
        deleteSelectedSpot = function()
            calls.deletes = calls.deletes + 1
            calls.deletedOn[#calls.deletedOn + 1] = active.localIdentifier
            if not options.ignore then table.remove(spots, selected) end
            if options.deletionChangesOther then spots[1].Opacity = 0.1 end
        end,
    }
    local switching = options.switchAfter or options.switchDuring
    if switching then
        local call, matching = controller[switching], 0
        local function switchWhenDue()
            if calls.writes ~= (options.switchAtWrites or 0) then return end
            matching = matching + 1
            if matching == (options.switchAtCall or 1) then active = photos[2] end
        end
        controller[switching] = function(...)
            if options.switchDuring then switchWhenDue() end
            local value = call(...)
            if options.switchAfter then switchWhenDue() end
            return value
        end
    end
    local originalSelect = catalog.setSelectedPhotos
    catalog.setSelectedPhotos = function(self, photo, selection)
        originalSelect(self, photo, selection)
        active = photo
    end
    catalog.getTargetPhoto = function()
        local target = active
        if options.switchBack and calls.writes > 0 and active == photos[2] then active = photos[1] end
        return target
    end
    catalog.getTargetPhotos = function() return { active } end
    catalog.getActiveSources = function() return { "source" } end
    catalog.setActiveSources = function() end
    helper.installImport({
        LrApplication = { activeCatalog = function() return catalog end },
        LrApplicationView = {
            getCurrentModuleName = function() return module end,
            switchToModule = function(value) module = value end,
        },
        LrDevelopController = controller,
        LrTasks = {
            pcall = pcall,
            sleep = function()
                if tool == "opening" then
                    tool, active = "dust", photos[2]
                end
                if options.switchBackOnSleep and calls.writes > 0 then active = photos[1] end
            end,
        },
        LrSelection = { selectNone = function() active = nil end },
        LrLogger = helper.defaultLrLogger(),
    })
    package.loaded.HandlerSpots = nil
    package.loaded.DevelopSession = nil
    package.loaded.PhotoLookup = nil
    local handler = require "HandlerSpots"
    return handler,
        calls,
        function() return spots end,
        function() return { active = active.localIdentifier, module = module, tool = tool } end
end

describe("Remove spots", function()
    it("lists complete SDK fields with reusable one-based indices and restores the view", function()
        local handler, calls, spots, state = setup()
        local result = handler.list({ photo_ids = { "/2.jpg" } })
        assert.are.equal("2", result.photo_id)
        assert.is_nil(result.success)
        assert.are.equal(2, result.count)
        assert.are.same({ index = 1, params = spots()[1] }, result.spots[1])
        assert.are.same({ active = "1", module = "library", tool = "loupe" }, state())
        assert.are.equal(0, calls.opens)
    end)

    it("passes spot parameters of unexpected shape through in the marked form", function()
        local handler = setup({
            spots = { { SpotType = "heal", Opacity = 1, Masks = { { MaskID = "a" }, nil, { MaskID = "c" } } } },
        })

        local result = handler.list({ photo_ids = { "2" } })

        assert.are.equal("table", result.spots[1].params.Masks["$lua"])
        assert.are.same({ 3, { MaskID = "c" } }, result.spots[1].params.Masks.entries[2])
    end)

    it("lists a photo without spots as an empty array", function()
        local handler = setup({ empty = true })
        assert.are.same({}, handler.list({ photo_ids = { "1" } }).spots)
    end)

    it("updates only uppercase Opacity using the full selected table", function()
        local handler, calls, spots, state = setup()
        local second = clone(spots()[2])
        local result = handler.update({ photo_ids = { "/2.jpg" }, index = 1, params = { Opacity = 0.4 } })
        assert.are.equal("2", result.photo_id)
        assert.are.equal(0.4, result.params.Opacity)
        assert.are.equal(1, result.params.opacity)
        assert.are.same(second, spots()[2])
        assert.are.equal(1, calls.writes)
        assert.are.same({ active = "1", module = "library", tool = "loupe" }, state())
    end)

    it("does not write when the opacity already matches", function()
        local handler, calls = setup()
        assert.is_false(handler.update({ photo_ids = { "1" }, index = 1, params = { Opacity = 1 } }).changed)
        assert.are.equal(0, calls.writes)
    end)

    it("deletes only the selected spot and returns shifted indices", function()
        local handler, calls, spots = setup()
        local expected = clone(spots()[2])
        local result = handler.delete({ photo_ids = { "/2.jpg" }, index = 1 })
        assert.are.equal("2", result.photo_id)
        assert.are.same({ expected }, spots())
        assert.are.same({ { index = 1, params = expected } }, result.spots)
        assert.are.equal(1, calls.deletes)
    end)

    it("update_refuses_a_spot_that_is_not_heal: writes nothing to a clone spot", function()
        local handler, calls, spots = setup({
            spots = { { SpotType = "clone", Opacity = 1, Masks = { { MaskID = "first" } } } },
        })
        local before = clone(spots())
        local class, message = helper.outcomeOf(
            function(context)
                return handler.update({ photo_ids = { "1" }, index = 1, params = { Opacity = 0.4 } }, context)
            end
        )
        assert.are.equal("failed", class)
        assert.are.equal("Opacity editing is supported only for Heal spots with readable parameters", message)
        assert.are.equal(0, calls.writes)
        assert.are.same(before, spots())
    end)

    for _, case in ipairs({
        { "Lightroom ignores it", { ignore = true }, "Lightroom did not delete the spot" },
        { "it changes another spot", { deletionChangesOther = true }, "Other spots changed during deletion" },
    }) do
        it("deletion_is_confirmed_by_the_remaining_spots: answers unknown when " .. case[1], function()
            local handler, calls = setup(case[2])
            local class, message = helper.outcomeOf(
                function(context) return handler.delete({ photo_ids = { "1" }, index = 1 }, context) end
            )
            assert.are.equal("unknown", class)
            assert.truthy(message:find(case[3], 1, true), message)
            assert.are.equal(1, calls.deletes)
        end)
    end

    it("delete_refuses_after_photo_switch: deletes no spot once another photo is active", function()
        local handler, calls, spots = setup({ switchAfter = "getSelectedSpotIndex" })
        local before = clone(spots())
        local class, message = helper.outcomeOf(
            function(context) return handler.delete({ photo_ids = { "1" }, index = 1 }, context) end
        )
        assert.are.same({}, calls.deletedOn)
        assert.are.equal("failed", class)
        assert.are.equal("another photo became active before deleteSelectedSpot", message)
        assert.are.same(before, spots())
    end)

    it(
        "update_refuses_after_photo_switch: neither writes nor restores the spot once another photo is active",
        function()
            local handler, calls, spots = setup({ switchAfter = "getSelectedSpotParams" })
            local before = clone(spots())
            local class, message = helper.outcomeOf(
                function(context)
                    return handler.update({ photo_ids = { "1" }, index = 1, params = { Opacity = 0.4 } }, context)
                end
            )
            assert.are.equal(0, calls.writes)
            assert.are.equal("failed", class)
            assert.are.equal("another photo became active before setSelectedSpotParams", message)
            assert.are.same(before, spots())
        end
    )

    local function healSpots(first, second)
        return {
            { SpotType = "heal", Opacity = first, opacity = 1, Masks = { { MaskID = "first" } } },
            { SpotType = "heal", Opacity = second, opacity = 0.7, Masks = { { MaskID = "second" } } },
        }
    end

    it("spots_are_read_from_their_own_photo: a switch while Remove opens writes nothing", function()
        local handler, calls, spots = setup({ switchWhileRemoveOpens = true, otherSpots = healSpots(0.4, 0.7) })
        local before = clone(spots())
        local class, message = helper.outcomeOf(
            function(context)
                return handler.update({ photo_ids = { "1" }, index = 1, params = { Opacity = 0.4 } }, context)
            end
        )
        assert.are.equal("failed", class)
        assert.are.equal("another photo became active before the result was read back", message)
        assert.are.equal(0, calls.writes)
        assert.are.same(before, spots())
    end)

    local function updateOutcome(options)
        local handler, calls = setup(options)
        local context = helper.requestContext()
        local class, answer = helper.outcomeOf(
            function() return handler.update({ photo_ids = { "1" }, index = 1, params = { Opacity = 0.4 } }, context) end,
            context
        )
        return class, answer, calls, context.ledger:live()
    end

    for _, case in ipairs({
        {
            site = "the update's Opacity",
            options = {
                ignore = true,
                switchAfter = "setSelectedSpotParams",
                switchAtWrites = 1,
                otherSpots = healSpots(0.4, 0.7),
            },
            states = "another photo became active",
            never = "landed",
            writes = 1,
        },
        {
            site = "the update's Opacity, with no recovery once its own photo is active again,",
            options = {
                ignore = true,
                switchAfter = "setSelectedSpotParams",
                switchAtWrites = 1,
                switchBack = true,
                otherSpots = healSpots(0.4, 0.7),
            },
            states = "another photo became active",
            never = "landed",
            writes = 1,
        },
        {
            site = "the other spots after an update",
            options = {
                changeOther = true,
                switchDuring = "getAllSpots",
                switchAtWrites = 1,
                otherSpots = healSpots(0.4, 0.7),
            },
            states = "nothing was written back",
            writes = 1,
        },
        {
            site = "the update's last read",
            options = {
                switchDuring = "getSelectedSpotParams",
                switchAtWrites = 1,
                switchAtCall = 2,
                otherSpots = healSpots(0.4, 0.7),
            },
            states = "nothing was written back",
            writes = 1,
        },
        {
            site = "the rollback's parameters",
            options = {
                keepsOpacity = 0.5,
                ignoreAfterFirst = true,
                switchAfter = "setSelectedSpotParams",
                switchAtWrites = 2,
                otherSpots = healSpots(1, 0.7),
            },
            states = "rollback not confirmed",
            writes = 2,
        },
        {
            site = "the rollback's parameters, even once its own photo is active again,",
            options = {
                keepsOpacity = 0.5,
                switchAfter = "setSelectedSpotParams",
                switchAtWrites = 2,
                switchBackOnSleep = true,
                otherSpots = healSpots(0.9, 0.7),
            },
            states = "rollback not confirmed",
            writes = 2,
        },
    }) do
        it("confirms_only_on_its_own_photo: " .. case.site .. " is never read from another photo", function()
            local class, message, calls, written = updateOutcome(case.options)
            assert.are.equal("unknown", class)
            assert.are.equal(case.writes, calls.writes)
            assert.are.same({ "setSelectedSpotParams" }, written)
            assert.truthy(message:find(case.states, 1, true), message)
            assert.is_nil(message:find("restored", 1, true), message)
            if case.never then assert.is_nil(message:find(case.never, 1, true), message) end
        end)
    end

    it("confirms_only_on_its_own_photo: a deletion is never read from another photo", function()
        local handler, calls, spots = setup({
            ignore = true,
            switchAfter = "deleteSelectedSpot",
            otherSpots = { healSpots(1, 0.7)[2] },
        })
        local context = helper.requestContext()
        local class, message = helper.outcomeOf(
            function() return handler.delete({ photo_ids = { "1" }, index = 1 }, context) end,
            context
        )
        assert.are.equal("unknown", class)
        assert.truthy(message:find("another photo became active", 1, true), message)
        assert.are.same({ "deleteSelectedSpot" }, context.ledger:live())
        assert.are.same({ "1" }, calls.deletedOn)
        assert.are.equal(2, #spots())
    end)

    for _, case in ipairs({
        {
            what = "an Opacity that changed again",
            options = { opacityOnceListed = 0.65 },
            states = { "Opacity write was not confirmed" },
        },
        {
            what = "an Opacity that changed again next to another changed spot",
            options = { opacityOnceListed = 0.65, changeOther = true },
            states = { "Opacity write was not confirmed", "changed another spot" },
        },
        {
            what = "a last read that raises without a message",
            options = { lastReadRaises = true },
            states = { "nothing was written back" },
        },
        {
            what = "a last read that raises without a message next to another changed spot",
            options = { lastReadRaises = true, changeOther = true },
            states = { "nothing was written back", "changed another spot" },
        },
    }) do
        it("success_agrees_with_the_last_read: " .. case.what .. " is not a success", function()
            local class, message, calls, written = updateOutcome(case.options)
            assert.are.equal("unknown", class)
            for _, text in ipairs(case.states) do
                assert.truthy(message:find(text, 1, true), message)
            end
            assert.truthy(message:find("list_spots", 1, true), message)
            assert.are.same({ "setSelectedSpotParams" }, written)
            assert.are.equal(1, calls.writes)
        end)
    end

    for _, case in ipairs({
        {
            cause = "another photo is active after the rollback was read",
            options = { keepsOpacity = 0.5, switchAfter = "getSelectedSpotParams", switchAtWrites = 2 },
            original = "did not keep Opacity",
        },
        {
            cause = "another photo becomes active while the other spots are read",
            options = { keepsOpacity = 0.5, switchDuring = "getAllSpots", switchAtWrites = 2 },
            original = "did not keep Opacity",
        },
        {
            cause = "another photo becomes active after a write that raised",
            options = { throwAfterWrite = true, switchDuring = "getAllSpots", switchAtWrites = 2 },
            original = "SDK failure",
        },
        {
            cause = "the other spots cannot be read",
            options = { throwAfterWrite = true, unreadableAtWrites = 2 },
            original = "SDK failure",
        },
    }) do
        it("rollback_keeps_the_original_error: when " .. case.cause, function()
            local class, message, calls, written = updateOutcome(case.options)
            assert.are.equal("unknown", class)
            assert.truthy(message:find(case.original, 1, true), message)
            assert.truthy(message:find("rollback not confirmed", 1, true), message)
            assert.is_nil(message:find("restored", 1, true), message)
            assert.are.same({ "setSelectedSpotParams" }, written)
            assert.are.equal(2, calls.writes)
        end)
    end

    it("refuses an out-of-range index without a write", function()
        local handler, calls = setup()
        assert.truthy(
            helper
                .failedOf(function() handler.update({ photo_ids = { "2" }, index = 3, params = { Opacity = 0.4 } }) end)
                :find("valid range: 1..2", 1, true)
        )
        assert.are.equal(0, calls.writes)
    end)

    it("reports the range when SDK selection returns false and leaves all spots unchanged", function()
        local handler, calls, spots, state = setup({ refuse = true })
        local original = clone(spots())
        assert.truthy(
            helper
                .failedOf(function() handler.delete({ photo_ids = { "2" }, index = 1 }) end)
                :find("valid range: 1..2", 1, true)
        )
        assert.are.same(original, spots())
        assert.are.equal(0, calls.deletes)
        assert.are.same({ active = "1", module = "library", tool = "loupe" }, state())
    end)

    it("restores Remove when it was already open", function()
        local handler, _, _, state = setup({ tool = "dust" })
        handler.update({ photo_ids = { "1" }, index = 1, params = { Opacity = 0.3 } })
        assert.are.equal("dust", state().tool)
    end)

    it("restores Masking, not its local Point Color subtool, without a warning", function()
        local handler, calls, spots, state = setup({ tool = "masking", pointColorSubtool = true })
        local context = helper.requestContext(nil, { title = "update_spot" })
        handler.update({ photo_ids = { "1" }, index = 1, params = { Opacity = 0.3 } }, context)
        assert.are.equal(0.3, spots()[1].Opacity)
        assert.are.same({ "masking" }, calls.tools)
        assert.are.equal("masking", state().tool)
        assert.are.same({}, context.warnings)
    end)

    it("answers an Opacity Lightroom did not keep, with an unconfirmed rollback, as unknown", function()
        local handler = setup({ keepsOpacity = 0.5, ignoreAfterFirst = true })
        local class, message = helper.outcomeOf(
            function(context) handler.update({ photo_ids = { "2" }, index = 1, params = { Opacity = 0.3 } }, context) end
        )
        assert.are.equal("unknown", class)
        assert.truthy(message:find("did not keep Opacity", 1, true))
        assert.is_nil(message:find("restored", 1, true))
        assert.truthy(message:find("list_spots", 1, true))
    end)

    for _, case in ipairs({
        { fake = "changeOther", names = "changed another spot" },
        { fake = "addSpot", names = "changed the spot count" },
    }) do
        it(
            "answers unknown and writes nothing back when Lightroom changed other spots (" .. case.fake .. ")",
            function()
                local handler, calls = setup({ [case.fake] = true })
                local class, message = helper.outcomeOf(
                    function(context)
                        handler.update({ photo_ids = { "2" }, index = 1, params = { Opacity = 0.3 } }, context)
                    end
                )
                assert.are.equal("unknown", class)
                assert.truthy(message:find(case.names, 1, true), message)
                assert.truthy(message:find("list_spots", 1, true), message)
                assert.is_nil(message:find("restored", 1, true), message)
                assert.are.equal(1, calls.writes)
            end
        )
    end

    it(
        "answers unknown naming the controller writes when Lightroom did not keep the Opacity and Develop shows the"
            .. " original again, and restores tool and module",
        function()
            local handler, _, _, state = setup({ ignore = true })
            local class, message = helper.outcomeOf(
                function(context)
                    handler.update({ photo_ids = { "2" }, index = 1, params = { Opacity = 0.3 } }, context)
                end
            )
            assert.are.equal("unknown", class)
            assert.truthy(message:find("did not keep Opacity", 1, true))
            assert.truthy(message:find("original parameters restored", 1, true))
            assert.truthy(message:find("written before this stopped: setSelectedSpotParams", 1, true), message)
            assert.are.same({ active = "1", module = "library", tool = "loupe" }, state())
        end
    )

    it("keeps a finished delete when the tool cannot be restored", function()
        local handler, calls, spots = setup({ ignoreRestore = true })
        local context = helper.requestContext(nil, { title = "delete_spot" })
        local result = handler.delete({ photo_ids = { "1" }, index = 1 }, context)
        assert.is_nil(result.success)
        assert.is_nil(result.warning)
        assert.truthy(context.warnings[1]:find("Could not restore", 1, true))
        assert.are.equal(1, calls.deletes)
        assert.are.equal(1, #spots())
    end)

    it("answers an unknown photo as not found before opening Develop", function()
        local handler, calls = setup()
        assert.are.equal("999", helper.notFoundOf(function() handler.list({ photo_ids = { "999" } }) end))
        assert.are.equal(0, calls.opens)
    end)

    it("answers unknown when writing the spot raises on every call, rollback included", function()
        local handler, calls = setup({ throw = true })
        local class, message = helper.outcomeOf(
            function(context) handler.update({ photo_ids = { "1" }, index = 1, params = { Opacity = 0.4 } }, context) end
        )
        assert.are.equal("unknown", class)
        assert.truthy(message:find("SDK failure; rollback not confirmed", 1, true), message)
        assert.are.equal(2, calls.writes)
    end)

    it(
        "answers unknown naming the controller writes when writing the spot raises and Develop shows the original"
            .. " again",
        function()
            local handler, calls, spots = setup({ throwAfterWrite = true, ignore = true })
            local before = clone(spots())
            local class, message = helper.outcomeOf(
                function(context)
                    handler.update({ photo_ids = { "1" }, index = 1, params = { Opacity = 0.4 } }, context)
                end
            )
            assert.are.equal("unknown", class)
            assert.truthy(message:find("SDK failure; original parameters restored", 1, true), message)
            assert.truthy(message:find("written before this stopped: setSelectedSpotParams", 1, true), message)
            assert.are.same(before, spots())
            assert.are.equal(2, calls.writes)
        end
    )

    it("answers unknown when writing the spot raises after Lightroom changed another spot", function()
        local handler, _, spots = setup({ throwAfterWrite = true, ignore = true, changeOther = true })
        local class, message = helper.outcomeOf(
            function(context) handler.update({ photo_ids = { "1" }, index = 1, params = { Opacity = 0.4 } }, context) end
        )
        assert.are.equal("unknown", class)
        assert.truthy(message:find("SDK failure", 1, true), message)
        assert.truthy(message:find("Lightroom changed another spot", 1, true), message)
        assert.are.equal(0.1, spots()[2].Opacity)
    end)
end)
