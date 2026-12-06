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
            if options.widenSelectionOnce and calls.widened == nil then calls.widened = true end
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
    catalog.getTargetPhotos = function()
        if calls.widened == true then
            calls.widened = false
            return { active, photos[2] }
        end
        return { active }
    end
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
        LrExportSession = function() error("listing, updating or deleting a spot exports nothing", 0) end,
    })
    package.loaded["spots/HandlerSpots"] = nil
    package.loaded["spots/RemoveTool"] = nil
    package.loaded["develop/DevelopSession"] = nil
    package.loaded["catalog/PhotoLookup"] = nil
    local handler = require "spots/HandlerSpots"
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

    it("update_refuses_after_photo_switch: a selection that widens and returns starts no recovery write", function()
        local handler, calls, spots = setup({ widenSelectionOnce = true })
        local before = clone(spots())
        local class, message = helper.outcomeOf(
            function(context)
                return handler.update({ photo_ids = { "1" }, index = 1, params = { Opacity = 0.4 } }, context)
            end
        )
        assert.are.equal(0, calls.writes)
        assert.are.equal("failed", class)
        assert.are.equal("photo 1 was no longer the only one selected before setSelectedSpotParams", message)
        assert.are.same(before, spots())
    end)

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

local Store = require "fake_mask_store"

local CLICKED_SPOTS = {
    {
        Feather = 0.2,
        HealVersion = 2,
        Masks = {
            {
                Alpha = 0,
                CenterValue = 1,
                MaskActive = true,
                MaskBlendMode = 0,
                MaskID = "64CE5619-A423-48C0-B84D-0337C121CDF4",
                MaskInverted = false,
                MaskSyncID = "509883491B904267A63D0D1E952F2E4B",
                MaskValue = 1,
                PerimeterValue = 0,
                SizeX = 0.045931,
                SizeY = 0.045931,
                What = "Mask/Ellipse",
                X = 0.35,
                Y = 0.45,
            },
        },
        Method = "gaussian",
        OffsetY = 0.4505,
        Opacity = 1,
        Seed = 2,
        SourceState = "sourceAutoComputed",
        SourceX = 0.498,
        SpotType = "heal",
        centerX = 0.35,
        centerY = 0.45,
        opacity = 1,
        radius = 0.045931,
        seed = 2,
        sourceState = "sourceAutoComputed",
        sourceX = 0.498,
        sourceY = 0.4505,
        spotType = "heal",
    },
    {
        Masks = {
            {
                Alpha = 0,
                CenterValue = 1,
                MaskActive = true,
                MaskBlendMode = 0,
                MaskID = "2E28E6A9-29BC-44D4-B119-E80CECDFF45F",
                MaskInverted = false,
                MaskSyncID = "542489F146BB41B790DDE5A0CD737F32",
                MaskValue = 1,
                PerimeterValue = 0,
                SizeX = 0.045931,
                SizeY = 0.045931,
                What = "Mask/Ellipse",
                X = 0.62,
                Y = 0.55,
            },
        },
        Method = "poisson",
        Opacity = 1,
        Seed = 2,
        SourceState = "sourceAutoComputed",
        SpotType = "heal_patchmatch",
        centerX = 0.62,
        centerY = 0.55,
        opacity = 1,
        pm_black_level = 2059,
        pm_full_image_bottom = 4024,
        pm_full_image_left = 0,
        pm_full_image_right = 6048,
        pm_full_image_top = 0,
        pm_gamma_type = 1,
        pm_input_digest = "6A381BBCB39ED518F45979B2F1E3AE30",
        pm_local_input_digest = "4EB6A4F7C0D42F751397F53470627670",
        pm_patch = "76A153ABF7E6A1B69AE9F3C8381EBC41",
        pm_remap_info_0 = "0.036499582,0.360997945,0.000000000,1.000000000",
        pm_remap_info_1 = "0.044464789,0.799313366,0.000000000,1.000000000",
        pm_remap_info_2 = "0.038757917,0.481574744,0.000000000,1.000000000",
        pm_search_bottom = 3316,
        pm_search_left = 2628,
        pm_search_right = 4836,
        pm_search_top = 1108,
        pm_source_type = "full",
        pm_target_bottom = 2488,
        pm_target_left = 3456,
        pm_target_right = 4008,
        pm_target_top = 1936,
        pm_version = 327680,
        pm_whole_image_bottom = 4012,
        pm_whole_image_left = 12,
        pm_whole_image_right = 6012,
        pm_whole_image_top = 12,
        radius = 0.045931,
        seed = 2,
        sourceState = "sourceAutoComputed",
        sourceX = 0,
        sourceY = 0,
        spotType = "heal_patchmatch",
    },
}
local CLICKED_INFO = {
    {
        Method = "gaussian",
        centerX = 0.35,
        centerY = 0.45,
        opacity = 1,
        radius = 0.045931,
        sourceState = "sourceAutoComputed",
        sourceX = 0.498,
        sourceY = 0.4505,
        spotType = "heal",
    },
    {
        Method = "poisson",
        centerX = 0.62,
        centerY = 0.55,
        opacity = 1,
        radius = 0.045931,
        sourceState = "sourceAutoComputed",
        sourceX = 0,
        sourceY = 0,
        spotType = "heal_patchmatch",
    },
}
local TURNED_CROP = { CropLeft = 0.1, CropTop = 0, CropRight = 0.6, CropBottom = 1, CropAngle = 0 }

local function near(expected, actual) assert.is_true(math.abs(expected - actual) < 1e-9, tostring(actual)) end

local function spotSetup(opts)
    opts = opts or {}
    local handler, stores, calls, catalog, photos = Store.guardedHandler("spots/HandlerSpots", {
        "spots/GuardedSpotWrite",
        "develop/GuardedSettingsWrite",
        "masks/AIMaskCompute",
        "develop/ImageFrame",
        "catalog/CatalogWrite",
    }, {
        photos = {
            {
                id = "1",
                fileFormat = opts.fileFormat or "RAW",
                orientation = "DA",
                dimensions = { width = 2000, height = 3000 },
                settings = Store.clone(opts.settings or TURNED_CROP),
                spots = opts.spots,
                retouchInfo = opts.retouchInfo,
                entries = opts.entries,
                aiState = opts.aiState or {},
                spotEchoReads = opts.spotEchoReads,
                transformSpots = opts.transformSpots,
                transformSpotInfo = opts.transformSpotInfo,
                rejectWrite = opts.rejectWrite,
                resolved = opts.resolved,
                render = opts.render,
                processingChanges = opts.processingChanges,
                nativeRaises = opts.nativeRaises,
            },
        },
        maskWrites = opts.maskWrites,
        renderFolderStays = opts.renderFolderStays,
        renderFolderRaises = opts.renderFolderRaises,
        renderDeleteRaises = opts.renderDeleteRaises,
    })
    local store, photo = stores["1"], photos[1]
    calls.updateAI = 0
    photo.updateAISettings = function()
        calls.updateAI = calls.updateAI + 1
        if opts.computeProcesses ~= false then Store.processSpots(store) end
        for key, value in pairs(opts.computeChanges or {}) do
            store.settings[key] = value
        end
        if opts.computeTouches then opts.computeTouches(store) end
        Store.computeSpots(store, not opts.noPatch)
        if opts.computeRaises then error("the compute raised", 0) end
    end
    local function failing(when)
        local read = photo.getDevelopSettings
        photo.getDevelopSettings = function(...)
            if when() then return nil end
            return read(...)
        end
    end
    if opts.landingReadsFail then
        local failed = 0
        failing(function()
            if #store.spotWrites == 1 and store.exports == 1 and failed < opts.landingReadsFail then
                failed = failed + 1
                return true
            end
            return false
        end)
    end
    if opts.settleReadFails then
        local reads = 0
        failing(function()
            if calls.updateAI == 0 then return false end
            reads = reads + 1
            return reads == opts.settleReadFails
        end)
    end
    if opts.restoreReadsFail then
        local read = photo.getDevelopSettings
        photo.getDevelopSettings = function(...)
            if #store.spotWrites == 2 then error("the saved settings could not be read", 0) end
            return read(...)
        end
    end
    if opts.maskComputedAfterReads then
        local read, reads = photo.getDevelopSettings, 0
        photo.getDevelopSettings = function(...)
            if calls.updateAI > 0 then
                reads = reads + 1
                if reads == opts.maskComputedAfterReads then
                    Store.computeAI(store)
                    calls.maskComputed = true
                end
            end
            return read(...)
        end
    end
    if opts.gateHook then
        local write = catalog.withWriteAccessDo
        local gates = 0
        catalog.withWriteAccessDo = function(self, title, fn, options)
            gates = gates + 1
            local hooked = opts.gateHook(gates, store)
            if hooked then return hooked end
            return write(self, title, fn, options)
        end
    end
    return handler, store, calls, photo
end

local REMOVE = { photo_ids = { "1" }, type = "remove", position = { x = 0.25, y = 0.4 }, size = 0.06, opacity = 0.8 }
local HEAL = {
    photo_ids = { "1" },
    type = "heal",
    position = { x = 0.25, y = 0.4 },
    size = 0.06,
    source = { x = 0.75, y = 0.5 },
}

local function run(handler, args)
    return function() return handler.create(args, helper.requestContext()) end
end

local function stoppedOf(handler, args)
    return helper.outcomeOf(function(context) return handler.create(args, context) end)
end

local function assertRestoredBesideExport(class, message)
    assert.are.equal("unknown", class, message)
    assert.is_truthy(message:find("the photo was restored to no spots", 1, true), message)
    local written = message:find("written before this stopped:", 1, true)
    assert.is_truthy(written and message:find("Export photo 1", written, true), message)
end

local function changeNew(field, value)
    return function(stored, write)
        if write == 1 and stored then stored[#stored][field] = value end
        return stored
    end
end

describe("create_spot", function()
    it(
        "creates_a_remove_spot_in_the_stored_frame: one new entry in the stored frame, returned with its index",
        function()
            local handler, store, calls = spotSetup()

            local result = handler.create(REMOVE, helper.requestContext())

            local stored = store.settings.RetouchAreas
            assert.are.equal(1, #stored)
            assert.are.equal("poisson", store.spotWrites[1].RetouchAreas[1].Method)
            assert.are.equal("heal_patchmatch", stored[1].SpotType)
            near(0.4, stored[1].Masks[1].X)
            near(0.25, stored[1].Masks[1].Y)
            near(0.04, stored[1].Masks[1].SizeX)
            near(0.04, stored[1].Masks[1].SizeY)
            assert.are.equal(0.8, stored[1].Opacity)
            assert.is_string(stored[1].pm_patch)
            assert.are.equal(1, calls.updateAI)
            assert.are.equal(1, result.index)
            near(0.25, result.position.x)
            near(0.4, result.position.y)
            near(0.06, result.size)
            assert.are.equal("SPOT-1", result.params.Masks[1].MaskID)
            assert.is_true(result.ai_settings_updated)
        end
    )

    it("creates_a_remove_spot_in_the_stored_frame: answers done", function()
        local handler = spotSetup()

        assert.are.equal("answered", (helper.outcomeOf(function(context) return handler.create(REMOVE, context) end)))
    end)

    it("creates_a_remove_spot_in_the_stored_frame: a Heal beside an AI mask runs the compute", function()
        local handler, store, calls = spotSetup({ aiState = { aiContent = true } })

        local result = handler.create(HEAL, helper.requestContext())

        assert.are.equal(1, calls.updateAI)
        assert.is_true(result.ai_settings_updated)
        assert.is_false(store.spotStale)
    end)

    it("creates_a_remove_spot_in_the_stored_frame: waits until a Lens Blur photo reads current", function()
        local handler, store = spotSetup({ aiState = { aiContent = true, staleReadsAfterCompute = 3 } })

        local result = handler.create(HEAL, helper.requestContext())

        assert.is_true(result.ai_settings_updated)
        assert.are.equal(0, store.staleCountdown)
    end)

    it("judges a Remove on the settings read after the photo reads current", function()
        local race = {}
        local handler, store, calls = spotSetup({
            noPatch = true,
            aiState = {
                answer = function()
                    if race.calls and race.calls.updateAI > 0 and not race.patched then
                        race.patched = true
                        Store.computeSpots(race.store, true)
                    end
                    return false
                end,
            },
        })
        race.store, race.calls = store, calls

        local result = handler.create(REMOVE, helper.requestContext())

        assert.is_true(race.patched)
        assert.are.equal("PATCHSPOT-1", result.params.pm_patch)
        assert.are.equal(1, #store.spotWrites)
    end)

    it("creates_a_remove_spot_in_the_stored_frame: a Heal on a current photo needs no compute", function()
        local handler, _, calls = spotSetup()

        local result = handler.create(HEAL, helper.requestContext())

        assert.are.equal(0, calls.updateAI)
        assert.is_false(result.ai_settings_updated)
    end)

    local function withSecondMask(spots, mask)
        local changed = Store.clone(spots)
        changed[2].Masks[1] = mask
        return changed
    end
    local unnamed = Store.clone(CLICKED_SPOTS)
    unnamed[1].Masks[1].MaskID = nil
    local unequal = Store.clone(CLICKED_SPOTS)
    unequal[1].Masks[1].SizeY = 0.06
    local otherType = Store.clone(CLICKED_INFO)
    otherType[2].spotType = "heal"
    for _, case in ipairs({
        { what = "Lightroom's settled clicked spots", spots = CLICKED_SPOTS, info = CLICKED_INFO },
        { what = "clicked spots Lightroom has not derived yet", spots = CLICKED_SPOTS, info = false },
        { what = "a derived entry of another spot type", spots = CLICKED_SPOTS, info = otherType },
        { what = "a derived list shorter than the spots", spots = CLICKED_SPOTS, info = { CLICKED_INFO[1] } },
        { what = "a spot without an id", spots = unnamed, info = CLICKED_INFO },
        { what = "a non-circular spot", spots = unequal, info = CLICKED_INFO },
        {
            what = "a brushed spot",
            spots = withSecondMask(CLICKED_SPOTS, { What = "Mask/Paint", MaskID = "BRUSH", Radius = 0.05 }),
            info = { CLICKED_INFO[1] },
        },
        {
            what = "an object-aware spot",
            spots = withSecondMask(CLICKED_SPOTS, { What = "Mask/Image", MaskID = "OBJECT" }),
            info = { CLICKED_INFO[1] },
        },
        { what = "derived entries without spots", settings = { RetouchInfo = CLICKED_INFO } },
        {
            what = "spots whose AI settings are out of date",
            spots = CLICKED_SPOTS,
            info = CLICKED_INFO,
            aiState = { answer = function() return true end },
        },
    }) do
        it("keeps_existing_spots_when_adding_a_heal: refuses a photo holding " .. case.what, function()
            local settings = Store.clone(TURNED_CROP)
            for key, value in pairs(case.settings or {}) do
                settings[key] = Store.clone(value)
            end
            local handler, store = spotSetup({
                settings = settings,
                spots = case.spots,
                retouchInfo = case.info,
                aiState = case.aiState,
            })

            local message = helper.failedOf(run(handler, HEAL))

            assert.is_truthy(message:find("Remove tool", 1, true), message)
            assert.is_nil(message:find("call again", 1, true), message)
            assert.are.equal(0, #store.spotWrites)
            assert.are.equal(0, store.exports)
        end)
    end

    it("keeps_existing_spots_when_adding_a_heal: refuses spots made while the call waited for the catalog", function()
        local handler, store = spotSetup({
            gateHook = function(gate, current)
                if gate == 1 then
                    current.settings.RetouchAreas = Store.clone(CLICKED_SPOTS)
                    current.settings.RetouchInfo = Store.clone(CLICKED_INFO)
                end
            end,
        })

        local message = helper.failedOf(run(handler, HEAL))

        assert.is_truthy(message:find("Remove tool", 1, true), message)
        assert.are.equal(0, #store.spotWrites)
        assert.are.equal(0, store.exports)
    end)

    for _, case in ipairs({
        { what = "", aiState = nil },
        { what = " while its AI settings are out of date", aiState = { answer = function() return true end } },
    }) do
        it(
            "keeps_existing_spots_when_adding_a_heal: refuses a photo that holds object-aware Remove areas"
                .. case.what
                .. ", writing nothing",
            function()
                local settings = Store.clone(TURNED_CROP)
                settings.RemoveAreas =
                    { { SpotType = "heal_patchmatch", Masks = { { What = "Mask/Image", MaskID = "OA1" } } } }
                local handler, store = spotSetup({ settings = settings, aiState = case.aiState })

                local message = helper.failedOf(run(handler, HEAL))

                assert.is_truthy(message:find("object-aware Remove areas", 1, true), message)
                assert.are.equal(0, #store.spotWrites)
            end
        )
    end

    it("restores_spots_after_a_mismatched_read_back: a photo without spots has none again", function()
        local handler, store = spotSetup({ transformSpots = changeNew("Opacity", 0.5) })

        local class, message = stoppedOf(handler, HEAL)

        assertRestoredBesideExport(class, message)
        assert.is_truthy(message:find("Opacity", 1, true))
        assert.are.equal(2, #store.spotWrites)
        assert.is_nil(store.settings.RetouchAreas)
        assert.is_nil(store.settings.RetouchInfo)
    end)

    it("restores_spots_after_a_mismatched_read_back: a Remove read back unlike its write gets no compute", function()
        local handler, store, calls =
            spotSetup({ resolved = true, spotEchoReads = 0, transformSpots = changeNew("Opacity", 0.5) })

        local message = helper.failedOf(run(handler, REMOVE))

        assert.is_truthy(message:find("Opacity", 1, true), message)
        assert.is_truthy(message:find("the photo was restored to no spots", 1, true), message)
        assert.are.equal(0, calls.updateAI)
        assert.is_nil(store.settings.RetouchAreas)
    end)

    it("restores_spots_after_a_mismatched_read_back: the echo of the restore does not count", function()
        local handler, store = spotSetup({
            spotEchoReads = 2,
            transformSpots = function(stored, write)
                if write == 1 then stored[1].Opacity = 0.5 end
                if write == 2 then return { { SpotType = "heal", Masks = { { MaskID = "LEFT" } } } } end
                return stored
            end,
        })

        local message = helper.unknownOf(run(handler, HEAL))

        assert.is_truthy(message:find("still shows a spot list", 1, true))
        assert.are.equal(2, #store.spotWrites)
    end)

    it("restores_spots_after_a_mismatched_read_back: a restore Lightroom does not keep is unknown", function()
        local handler = spotSetup({
            transformSpots = function(stored, write)
                if write == 1 and stored then stored[1].Opacity = 0.5 end
                if write == 2 then return { { SpotType = "heal", Masks = { { MaskID = "LEFT" } } } } end
                return stored
            end,
        })

        local message = helper.unknownOf(run(handler, HEAL))

        assert.is_truthy(message:find("could not be confirmed restored", 1, true))
    end)

    it("restores_spots_after_a_mismatched_read_back: a rejected write is failed with no restore", function()
        local handler, store = spotSetup({ rejectWrite = function(attempt) return attempt == 1 end })

        local message = helper.failedOf(run(handler, HEAL))

        assert.is_truthy(message:find("Lightroom rejected the write", 1, true))
        assert.are.equal(1, store.attempts)
        assert.are.equal(0, store.exports)
    end)

    it("restores_spots_after_a_mismatched_read_back: a current photo with a patchless Remove", function()
        local handler, store, calls = spotSetup({ noPatch = true, aiState = { currentWithoutPatch = true } })

        local message = helper.failedOf(run(handler, REMOVE))

        assert.is_truthy(message:find("the photo was restored to no spots", 1, true), message)
        assert.is_truthy(message:find("no patch", 1, true))
        assert.are.equal(1, calls.updateAI)
        assert.are.equal(2, #store.spotWrites)
        assert.is_nil(store.settings.RetouchAreas)
    end)

    it("restores_spots_after_a_mismatched_read_back: a compute that changed another key is unknown", function()
        local handler = spotSetup({
            noPatch = true,
            aiState = { currentWithoutPatch = true },
            computeChanges = { LensBlur = { Active = true } },
        })

        local message = helper.unknownOf(run(handler, REMOVE))

        assert.is_truthy(message:find("LensBlur", 1, true))
    end)

    it("restores_spots_after_a_mismatched_read_back: a photo that stays stale writes nothing more", function()
        local handler, store = spotSetup({ resolved = true, aiState = { alwaysStaleAfterWrite = true } })

        local message = helper.unknownOf(run(handler, REMOVE))

        assert.is_truthy(message:find("did not read current", 1, true))
        assert.are.equal(1, #store.spotWrites)
    end)

    it("restores_spots_after_a_mismatched_read_back: a restore that leaves the photo stale is unknown", function()
        local handler, store = spotSetup({
            resolved = true,
            aiState = { alwaysStaleAfterWrite = true },
            transformSpots = changeNew("Opacity", 0.5),
        })

        local message = helper.unknownOf(run(handler, HEAL))

        assert.is_truthy(message:find("AI settings do not read current", 1, true))
        assert.is_nil(store.settings.RetouchAreas)
    end)

    for _, case in ipairs({
        { what = "a video", format = "VIDEO", args = HEAL, reason = "format VIDEO was not tested" },
        { what = "a DNG", format = "DNG", args = HEAL, reason = "format DNG was not tested" },
        { what = "a TIFF", format = "TIFF", args = HEAL, reason = "format TIFF was not tested" },
        { what = "a Remove on a JPEG", format = "JPG", args = REMOVE, reason = "remove spot on a photo of format JPG" },
        {
            what = "a Remove on a mask-only certification",
            maskWrites = { refuse = "no spot steps", family = "spots" },
            reason = "no spot steps",
        },
        {
            what = "a photo without the query",
            aiState = { query = "missing" },
            reason = "offers no needsUpdateAISettings",
        },
        { what = "a query that raises", aiState = { query = "raises" }, reason = "query failed" },
        { what = "a query answering a string", aiState = { answer = function() return "yes" end }, reason = "yes" },
    }) do
        it("refuses_a_photo_the_route_cannot_serve: " .. case.what, function()
            local handler, store =
                spotSetup({ fileFormat = case.format, maskWrites = case.maskWrites, aiState = case.aiState })

            local message = helper.failedOf(run(handler, case.args or REMOVE))

            assert.is_truthy(message:find(case.reason, 1, true), message)
            assert.are.equal(0, #store.spotWrites)
        end)
    end

    it("refuses a spot when the crop changed while the call waited for the catalog", function()
        local handler, store = spotSetup({
            gateHook = function(gate, current)
                if gate == 1 then current.settings.CropLeft = 0.2 end
            end,
        })

        local message = helper.failedOf(run(handler, HEAL))

        assert.is_truthy(message:find("crop or orientation changed", 1, true))
        assert.are.equal(0, #store.spotWrites)
    end)

    local function raisingAfterFirst()
        local asked = 0
        return function()
            asked = asked + 1
            if asked == 1 then return false end
            error("SDK unable to read metadata", 0)
        end
    end

    it("keeps the cause when the AI query raises through the whole compute", function()
        local handler, store = spotSetup({ aiState = { answer = raisingAfterFirst() } })

        local message = helper.unknownOf(run(handler, REMOVE))

        assert.is_truthy(message:find("SDK unable to read metadata", 1, true), message)
        assert.are.equal(1, #store.spotWrites)
    end)

    it("keeps the cause when the AI query raises while a restore is read", function()
        local handler =
            spotSetup({ aiState = { answer = raisingAfterFirst() }, transformSpots = changeNew("Opacity", 0.5) })

        local message = helper.unknownOf(run(handler, HEAL))

        assert.is_truthy(message:find("do not read current (SDK unable to read metadata)", 1, true), message)
    end)

    local function pendingSubject()
        return { Store.correction("Subject", { { What = "Mask/Image", MaskActive = true, MaskID = "S1" } }) }
    end

    it("creates_a_remove_spot_in_the_stored_frame: waits while an AI mask is still computing", function()
        local handler, _, calls = spotSetup({
            entries = pendingSubject(),
            aiState = { answer = function() return false end },
            maskComputedAfterReads = 4,
        })

        local result = handler.create(REMOVE, helper.requestContext())

        assert.is_true(calls.maskComputed)
        assert.is_true(result.ai_settings_updated)
    end)

    it("restores_spots_after_a_mismatched_read_back: an AI mask that never finishes writes nothing more", function()
        local handler, store =
            spotSetup({ entries = pendingSubject(), aiState = { answer = function() return false end } })

        local message = helper.unknownOf(run(handler, REMOVE))

        assert.is_truthy(message:find("an AI mask was still computing", 1, true), message)
        assert.are.equal(1, #store.spotWrites)
    end)

    it("restores_spots_after_a_mismatched_read_back: the compute gate never entered", function()
        local handler, store = spotSetup({ gateHook = function(gate) return gate == 2 and "aborted" or nil end })

        local message = helper.failedOf(run(handler, REMOVE))

        assert.is_truthy(message:find("could not compute the new spot", 1, true), message)
        assert.is_truthy(message:find("the photo was restored to no spots", 1, true), message)
        assert.is_nil(message:find("Export photo", 1, true), message)
        assert.is_nil(message:find("left one Export history step", 1, true), message)
        assert.are.equal(2, #store.spotWrites)
        assert.is_nil(store.settings.RetouchAreas)
    end)

    it("restores_spots_after_a_mismatched_read_back: the new spot's id changes during the compute", function()
        local handler, store = spotSetup({
            aiState = { aiContent = true },
            computeTouches = function(current) current.settings.RetouchAreas[1].Masks[1].MaskID = "RENAMED" end,
        })

        local class, message = stoppedOf(handler, HEAL)

        assertRestoredBesideExport(class, message)
        assert.is_truthy(message:find("id changed", 1, true), message)
        assert.is_nil(store.settings.RetouchAreas)
    end)

    it("restores_spots_after_a_mismatched_read_back: a derived list shorter than the spots is not landed", function()
        local handler = spotSetup({
            transformSpotInfo = function(info, write)
                if write == 1 then table.remove(info) end
                return info
            end,
        })

        local class, message = stoppedOf(handler, HEAL)

        assertRestoredBesideExport(class, message)
        assert.is_truthy(message:find("has not processed the new spot", 1, true), message)
    end)

    it("restores_spots_after_a_mismatched_read_back: a derived entry of another type is not landed", function()
        local handler = spotSetup({
            transformSpotInfo = function(info, write)
                if write == 1 then info[1].spotType = "clone" end
                return info
            end,
        })

        local class, message = stoppedOf(handler, HEAL)

        assertRestoredBesideExport(class, message)
        assert.is_truthy(message:find("has not processed the new spot", 1, true), message)
    end)

    it("creates_a_remove_spot_in_the_stored_frame: names what the compute changed beside the spot", function()
        local handler = spotSetup({
            aiState = { aiContent = true },
            computeChanges = { LensBlur = { Active = true, Amount = 50 } },
        })
        local context = helper.requestContext()

        handler.create(HEAL, context)

        assert.is_truthy(table.concat(context.warnings, "\n"):find("changed LensBlur", 1, true))
    end)

    it("creates_a_remove_spot_in_the_stored_frame: warns when the compute raised and the photo read current", function()
        local handler = spotSetup({ computeRaises = true })
        local context = helper.requestContext()

        local result = handler.create(REMOVE, context)

        assert.is_string(result.params.pm_patch)
        assert.is_truthy(
            table.concat(context.warnings, "\n"):find("Update AI Settings raised (the compute raised)", 1, true)
        )
    end)

    it("creates_a_remove_spot_in_the_stored_frame: a Heal without a feather gets 0.2", function()
        local handler, store = spotSetup()

        local result = handler.create(HEAL, helper.requestContext())

        assert.are.equal(0.2, result.feather)
        assert.are.equal(0.2, store.settings.RetouchAreas[1].Feather)
    end)

    it(
        "restores_spots_after_a_mismatched_read_back: answers unknown, without a compute, when Lightroom cannot say whether a Heal left the photo stale",
        function()
            local asked = 0
            local handler, store, calls = spotSetup({
                aiState = {
                    answer = function()
                        asked = asked + 1
                        if asked == 1 then return false end
                        return nil
                    end,
                },
            })

            local message = helper.unknownOf(run(handler, HEAL))

            assert.is_truthy(message:find("Update AI Settings was not run", 1, true))
            assert.are.equal(0, calls.updateAI)
            assert.are.equal(1, #store.spotWrites)
        end
    )

    local function answersInTurn(raisingAt)
        local asked = 0
        return function()
            asked = asked + 1
            if asked == raisingAt then error("SDK unable to read the AI state", 0) end
            return false
        end
    end

    local function computedSubject()
        return {
            Store.correction("Subject", {
                {
                    What = "Mask/Image",
                    MaskActive = true,
                    MaskID = "S1",
                    MaskDigest = Store.DIGEST,
                    InputDigest = Store.DIGEST,
                    LocalInputDigest = Store.DIGEST,
                },
            }),
        }
    end

    local function recomputeSubject(current) current.entries[1].CorrectionMasks[1].MaskDigest = "RECOMPUTED" end

    it("creates_a_remove_spot_in_the_stored_frame: the spot lands only after the render", function()
        local handler, store, calls = spotSetup()

        local result = handler.create(HEAL, helper.requestContext())

        local order = {}
        for _, event in ipairs(store.events) do
            if order[#order] ~= event then order[#order + 1] = event end
        end
        assert.are.same({ "read", "write", "export", "read" }, order)
        assert.are.equal(1, #store.spotWrites)
        assert.are.equal(1, store.exports)
        assert.are.equal("SPOT-1", result.params.Masks[1].MaskID)
        assert.are.same(require("export/HandlerExport").LEFT_BY_EXPORT, result.left_on_photo)
        for folder in pairs(calls.disk.folders) do
            assert.is_nil(folder:find("/tmp/lightroom-agent-detail/", 1, true), folder)
        end
        assert.are.same({}, calls.disk.files)
    end)

    it("creates_a_remove_spot_in_the_stored_frame: a render folder that stays is named in a warning", function()
        local handler = spotSetup({ renderFolderStays = true })
        local context = helper.requestContext()

        handler.create(HEAL, context)

        assert.is_truthy(table.concat(context.warnings, "\n"):find("Could not remove the render folder", 1, true))
    end)

    it(
        "creates_a_remove_spot_in_the_stored_frame: a render refused because the photo reads out of date still lands",
        function()
            local handler, store, calls = spotSetup({ resolved = true, aiState = { aiContent = true } })
            local context = helper.requestContext()

            local result = handler.create(HEAL, context)

            local warnings = table.concat(context.warnings, "\n")
            assert.is_truthy(
                warnings:find("the render was refused because the photo read out of date", 1, true),
                warnings
            )
            assert.is_truthy(warnings:find("the spot is in place", 1, true), warnings)
            assert.is_nil(warnings:find("call again", 1, true), warnings)
            assert.are.equal(0, store.exports)
            assert.are.equal(1, calls.updateAI)
            assert.is_true(result.ai_settings_updated)
            assert.is_nil(result.left_on_photo)
        end
    )

    it("creates_a_remove_spot_in_the_stored_frame: a landed spot is done when the export raised", function()
        local handler, store = spotSetup({ resolved = true, render = { exportRaises = true } })

        local class, reply = helper.outcomeOf(function(context) return handler.create(HEAL, context) end)

        assert.are.equal("answered", class)
        assert.are.equal(1, store.exports)
        assert.is_nil(reply.data.left_on_photo)
        local warnings = table.concat(reply.warnings, "\n")
        assert.is_truthy(
            warnings:find("an export was started to make Lightroom process the spot (the export failed)", 1, true),
            warnings
        )
        assert.is_truthy(warnings:find("it may have left one Export history step and the exported mark", 1, true))
        assert.is_truthy(warnings:find("the spot is in place", 1, true), warnings)
    end)

    for _, case in ipairs({
        { what = "the export session could not be made", opts = { render = { constructorRaises = true } } },
        { what = "the render folder could not be made", opts = { renderFolderRaises = true } },
    }) do
        it("creates_a_remove_spot_in_the_stored_frame: a landed spot is done when " .. case.what, function()
            local opts = Store.clone(case.opts)
            opts.resolved = true
            local handler, store = spotSetup(opts)

            local class, reply = helper.outcomeOf(function(context) return handler.create(HEAL, context) end)

            assert.are.equal("answered", class)
            assert.are.equal(0, store.exports)
            assert.is_nil(reply.data.left_on_photo)
            local warnings = table.concat(reply.warnings, "\n")
            assert.is_truthy(warnings:find("did not run (" .. case.what .. ")", 1, true), warnings)
            assert.is_truthy(warnings:find("the spot is in place", 1, true), warnings)
        end)
    end

    it(
        "creates_a_remove_spot_in_the_stored_frame: names what Lightroom changed beside a Heal without a compute",
        function()
            local handler, _, calls = spotSetup({ processingChanges = { Exposure2012 = 0.25 } })
            local context = helper.requestContext()

            handler.create(HEAL, context)

            local warnings = table.concat(context.warnings, "\n")
            assert.are.equal(0, calls.updateAI)
            assert.is_truthy(warnings:find("Lightroom also changed Exposure2012", 1, true), warnings)
            assert.is_nil(warnings:find("Update AI Settings", 1, true), warnings)
        end
    )

    it(
        "creates_a_remove_spot_in_the_stored_frame: a transient freshness raise during the compute still confirms the Remove",
        function()
            local handler, store = spotSetup({ aiState = { answer = answersInTurn(2) } })

            local result = handler.create(REMOVE, helper.requestContext())

            assert.is_string(result.params.pm_patch)
            assert.is_true(store.asked >= 3)
        end
    )

    it(
        "restores_spots_after_a_mismatched_read_back: a freshness raise right after a Heal lands is unknown without a compute",
        function()
            local handler, store, calls = spotSetup({ aiState = { answer = answersInTurn(3) } })

            local message = helper.unknownOf(run(handler, HEAL))

            assert.is_truthy(message:find("SDK unable to read the AI state", 1, true), message)
            assert.is_truthy(message:find("Update AI Settings was not run", 1, true), message)
            assert.are.equal(0, calls.updateAI)
            assert.are.equal(1, #store.spotWrites)
        end
    )

    it(
        "restores_spots_after_a_mismatched_read_back: a Heal the render does not process is restored by the native write",
        function()
            local handler, store = spotSetup({ render = { processes = false } })

            local class, message = stoppedOf(handler, HEAL)

            assertRestoredBesideExport(class, message)
            assert.is_truthy(message:find("has not processed the new spot", 1, true), message)
            assert.are.same({ { RetouchAreas = {}, RetouchInfo = {} } }, store.nativeWrites)
            assert.is_nil(store.settings.RetouchAreas)
            assert.is_nil(store.settings.RetouchInfo)
        end
    )

    it("restores_spots_after_a_mismatched_read_back: a render folder that could not be made comes first", function()
        local handler = spotSetup({ renderFolderRaises = true })

        local message = helper.unknownOf(run(handler, HEAL))

        local folder = message:find("the render folder could not be made", 1, true)
        local landed = message:find("has not processed the new spot", 1, true)
        assert.is_truthy(folder and landed and folder < landed, message)
    end)

    it("restores_spots_after_a_mismatched_read_back: the restore after a landed spot needs no second render", function()
        local handler, store = spotSetup({ transformSpots = changeNew("Opacity", 0.5) })

        helper.unknownOf(run(handler, HEAL))

        assert.are.equal(1, store.exports)
        assert.is_nil(store.settings.RetouchAreas)
        assert.is_nil(store.settings.RetouchInfo)
    end)

    it("restores_spots_after_a_mismatched_read_back: a proven restore keeps a render folder left behind", function()
        local handler = spotSetup({ renderFolderStays = true, transformSpots = changeNew("Opacity", 0.5) })

        local class, message = stoppedOf(handler, HEAL)

        assertRestoredBesideExport(class, message)
        assert.is_truthy(message:find("/tmp/lightroom-agent-detail/", 1, true), message)
    end)

    it("restores_spots_after_a_mismatched_read_back: a proven restore with no export submitted is failed", function()
        local handler, store = spotSetup({
            resolved = true,
            render = { constructorRaises = true },
            transformSpots = changeNew("Opacity", 0.5),
        })

        local message = helper.failedOf(run(handler, HEAL))

        assert.is_truthy(message:find("the photo was restored to no spots", 1, true), message)
        assert.is_nil(message:find("Export photo", 1, true), message)
        assert.is_nil(message:find("left one Export history step", 1, true), message)
        assert.is_nil(store.settings.RetouchAreas)
    end)

    it(
        "restores_spots_after_a_mismatched_read_back: a proven restore with no export submitted is unknown when another key changed",
        function()
            local handler = spotSetup({
                resolved = true,
                render = { constructorRaises = true },
                transformSpots = changeNew("Opacity", 0.5),
                processingChanges = { Exposure2012 = 0.25 },
            })

            local message = helper.unknownOf(run(handler, HEAL))

            assert.is_truthy(message:find("the photo was restored to no spots, but", 1, true), message)
            assert.is_truthy(message:find("Exposure2012", 1, true), message)
            assert.is_nil(message:find("Update AI Settings", 1, true), message)
        end
    )

    it(
        "restores_spots_after_a_mismatched_read_back: a restore no read can sample is unknown, naming the cause",
        function()
            local handler = spotSetup({
                resolved = true,
                render = { constructorRaises = true },
                transformSpots = changeNew("Opacity", 0.5),
                restoreReadsFail = true,
            })

            local message = helper.unknownOf(run(handler, HEAL))

            assert.is_truthy(message:find("could not be confirmed restored to no spots", 1, true), message)
            assert.is_truthy(message:find("the saved settings could not be read", 1, true), message)
        end
    )

    it(
        "restores_spots_after_a_mismatched_read_back_names_a_recomputed_mask: a successful compute names the recomputed mask",
        function()
            local handler = spotSetup({ entries = computedSubject(), computeTouches = recomputeSubject })
            local context = helper.requestContext()

            handler.create(REMOVE, context)

            local warnings = table.concat(context.warnings, "\n")
            assert.is_truthy(
                warnings:find("Update AI Settings also changed MaskGroupBasedCorrections", 1, true),
                warnings
            )
        end
    )

    it(
        "restores_spots_after_a_mismatched_read_back_names_a_recomputed_mask: a proven restore after the compute names it",
        function()
            local handler = spotSetup({
                entries = computedSubject(),
                computeTouches = recomputeSubject,
                noPatch = true,
                aiState = { currentWithoutPatch = true },
            })

            local message = helper.unknownOf(run(handler, REMOVE))

            assert.is_truthy(
                message:find(
                    "the photo was restored to no spots, but Update AI Settings also changed MaskGroupBasedCorrections",
                    1,
                    true
                ),
                message
            )
            assert.is_truthy(message:find("read list_spots before writing to this photo", 1, true), message)
        end
    )

    it(
        "restores_spots_after_a_mismatched_read_back_names_a_recomputed_mask: an unproven restore still names it",
        function()
            local handler = spotSetup({
                entries = computedSubject(),
                computeTouches = recomputeSubject,
                noPatch = true,
                aiState = { currentWithoutPatch = true },
                transformSpots = function(stored, write)
                    if write == 2 then return { { SpotType = "heal", Masks = { { MaskID = "LEFT" } } } } end
                    return stored
                end,
            })

            local message = helper.unknownOf(run(handler, REMOVE))

            local restore = message:find("could not be confirmed restored", 1, true)
            local mask = message:find("Update AI Settings also changed MaskGroupBasedCorrections", 1, true)
            local readFirst = message:find("read list_spots before writing to this photo", 1, true)
            assert.is_truthy(restore and mask and readFirst and restore < mask and mask < readFirst, message)
        end
    )

    it("refuses_a_photo_the_route_cannot_serve: another export is running", function()
        local handler, store = spotSetup()

        local message = helper.failedOf(function()
            return require("export/HandlerExport").withExportLock(
                "render_photo",
                function() return handler.create(HEAL, helper.requestContext()) end
            )
        end)

        assert.is_truthy(message:find("render_photo is already running", 1, true), message)
        assert.are.equal(0, #store.spotWrites)
        assert.are.equal(0, store.exports)
    end)

    it("refuses_a_photo_the_route_cannot_serve: too little time is left", function()
        local handler, store = spotSetup()

        local message = helper.failedOf(function() return handler.create(HEAL, helper.requestContext(60)) end)

        assert.is_truthy(message:find("too little time is left", 1, true), message)
        assert.are.equal(0, #store.spotWrites)
        assert.are.equal(0, store.exports)
    end)
    it(
        "creates_a_remove_spot_in_the_stored_frame: a failed export's folder that stays is named on a done call",
        function()
            local handler = spotSetup({ resolved = true, render = { exportRaises = true }, renderFolderStays = true })

            local class, reply = helper.outcomeOf(function(context) return handler.create(HEAL, context) end)

            assert.are.equal("answered", class)
            local warnings = table.concat(reply.warnings, "\n")
            assert.is_truthy(
                warnings:find("Could not remove the render folder /tmp/lightroom-agent-detail", 1, true),
                warnings
            )
        end
    )

    it("creates_a_remove_spot_in_the_stored_frame: a finished export counts even when its cleanup raises", function()
        local handler = spotSetup({ renderDeleteRaises = true })

        local class, reply = helper.outcomeOf(function(context) return handler.create(HEAL, context) end)

        assert.are.equal("answered", class)
        assert.are.same(require("export/HandlerExport").LEFT_BY_EXPORT, reply.data.left_on_photo)
        local warnings = table.concat(reply.warnings, "\n")
        assert.is_truthy(
            warnings:find("Could not remove the render folder /tmp/lightroom-agent-detail", 1, true),
            warnings
        )
        assert.is_truthy(warnings:find("the render folder could not be deleted", 1, true), warnings)
    end)

    it("creates_a_remove_spot_in_the_stored_frame: an unreadable landing read is read again", function()
        local handler, store = spotSetup({ landingReadsFail = 2 })

        local result = handler.create(HEAL, helper.requestContext())

        assert.are.equal("SPOT-1", result.params.Masks[1].MaskID)
        assert.are.equal(1, #store.spotWrites)
    end)

    it(
        "creates_a_remove_spot_in_the_stored_frame: a saved-settings read that fails during the compute is read again",
        function()
            local handler = spotSetup({ settleReadFails = 1 })

            local result = handler.create(REMOVE, helper.requestContext())

            assert.is_string(result.params.pm_patch)
        end
    )

    it(
        "restores_spots_after_a_mismatched_read_back: a landing read unreadable to the end restores, naming its cause",
        function()
            local handler, store = spotSetup({ landingReadsFail = 1000 })

            local message = helper.unknownOf(run(handler, HEAL))

            assert.is_truthy(message:find("could not be read back", 1, true), message)
            assert.is_truthy(
                message:find("Lightroom returned no develop settings", 1, true) or message:find("photo 1", 1, true),
                message
            )
            assert.are.equal(2, #store.spotWrites)
        end
    )

    it(
        "restores_spots_after_a_mismatched_read_back: a compute that never settles keeps the last unreadable cause",
        function()
            local asked = 0
            local handler, store = spotSetup({
                aiState = {
                    answer = function()
                        asked = asked + 1
                        if asked == 2 then error("SDK unable to read the AI state", 0) end
                        return asked > 2
                    end,
                },
            })

            local message = helper.unknownOf(run(handler, REMOVE))

            assert.is_truthy(message:find("SDK unable to read the AI state", 1, true), message)
            assert.is_truthy(message:find("Do not write to this photo", 1, true), message)
            assert.are.equal(1, #store.spotWrites)
        end
    )

    it(
        "restores_spots_after_a_mismatched_read_back_names_a_recomputed_mask: a restore no read can sample still names it",
        function()
            local handler = spotSetup({
                entries = computedSubject(),
                computeTouches = recomputeSubject,
                noPatch = true,
                aiState = { currentWithoutPatch = true },
                restoreReadsFail = true,
            })

            local message = helper.unknownOf(run(handler, REMOVE))

            local mask = message:find("Update AI Settings also changed MaskGroupBasedCorrections", 1, true)
            local unread = message:find("the saved settings could not be read", 1, true)
            local readFirst = message:find("read list_spots before writing to this photo", 1, true)
            assert.is_truthy(mask and unread and readFirst, message)
        end
    )

    for _, case in ipairs({
        { what = "on a photo without spots", earlier = 0 },
        { what = "beside clicked spots", earlier = 2, spots = CLICKED_SPOTS, info = CLICKED_INFO },
    }) do
        it("remove_lands_through_write_and_update: " .. case.what, function()
            local handler, store, calls, photo =
                spotSetup({ spots = case.spots, retouchInfo = case.info, entries = computedSubject() })
            local masks = Store.clone(store.entries)

            local class, reply = helper.outcomeOf(function(context) return handler.create(REMOVE, context) end)

            assert.are.equal("answered", class)
            local areas, info = store.settings.RetouchAreas, store.settings.RetouchInfo
            assert.are.equal(case.earlier + 1, #areas)
            assert.are.equal(case.earlier + 1, #info)
            for index = 1, case.earlier do
                assert.are.same(CLICKED_SPOTS[index], areas[index])
                assert.are.same(CLICKED_INFO[index], info[index])
            end
            local new, derived = areas[case.earlier + 1], info[case.earlier + 1]
            assert.is_string(new.Masks[1].MaskID)
            assert.are.equal("heal_patchmatch", derived.spotType)
            near(new.Masks[1].X, derived.centerX)
            near(new.Masks[1].Y, derived.centerY)
            near(new.Masks[1].SizeX, derived.radius)
            assert.is_string(new.pm_patch)
            assert.are.same(new, reply.data.params)
            assert.are.equal(case.earlier + 1, reply.data.index)
            assert.is_false(photo:needsUpdateAISettings())
            assert.are.same(masks, store.entries)
            assert.are.equal(1, calls.updateAI)
            assert.are.equal(0, store.exports)
            assert.are.same({}, store.nativeWrites)
            assert.is_nil(reply.data.left_on_photo)
        end)
    end

    local leftSpot = { { SpotType = "heal_patchmatch", Masks = { { MaskID = "LEFT" } } } }
    for _, case in ipairs({
        { what = "failed when nothing else changed", class = "failed", names = "the photo was restored to no spots" },
        {
            what = "unknown naming another changed key",
            opts = { computeChanges = { LensBlur = { Active = true } } },
            names = "LensBlur",
        },
        {
            what = "unknown naming changed masks",
            opts = { entries = computedSubject(), computeTouches = recomputeSubject },
            names = "MaskGroupBasedCorrections",
        },
        {
            what = "unknown when a spot list stays",
            opts = {
                transformSpots = function(stored, write)
                    if write == 2 then return Store.clone(leftSpot) end
                    return stored
                end,
            },
            names = "still shows a spot list",
        },
        { what = "unknown when the photo does not read current", staleAfterRestore = true, names = "read current" },
    }) do
        it("failed_remove_on_a_spotless_photo_is_proven: " .. case.what, function()
            local opts = Store.clone(case.opts or {})
            opts.computeProcesses = false
            local restored = {}
            if case.staleAfterRestore then
                opts.aiState =
                    { answer = function() return restored.store ~= nil and #restored.store.nativeWrites > 0 end }
            end
            local handler, store = spotSetup(opts)
            restored.store = store

            local class, message = stoppedOf(handler, REMOVE)

            assert.are.equal(case.class or "unknown", class, message)
            assert.is_truthy(message:find(case.names, 1, true), message)
            assert.are.same({ { RetouchAreas = {}, RetouchInfo = {} } }, store.nativeWrites)
            assert.are.equal(0, store.exports)
        end)
    end

    for _, case in ipairs({
        { what = "a Remove Lightroom does not process", opts = { computeProcesses = false }, reason = "not processed" },
        {
            what = "a compute that moves an earlier spot's automatic source",
            opts = { computeTouches = function(current) current.settings.RetouchAreas[1].SourceX = 0.470117 end },
            reason = "changed the earlier RetouchAreas[1]",
        },
    }) do
        it("failed_remove_with_spots_restores_by_the_ordinary_write: " .. case.what, function()
            local opts = Store.clone(case.opts)
            opts.spots, opts.retouchInfo = CLICKED_SPOTS, CLICKED_INFO
            local handler, store = spotSetup(opts)

            local message = helper.unknownOf(run(handler, REMOVE))

            assert.is_truthy(message:find(case.reason, 1, true), message)
            assert.are.same({}, store.nativeWrites)
            assert.are.equal(2, #store.spotWrites)
            assert.are.same({ RetouchAreas = CLICKED_SPOTS, RetouchInfo = CLICKED_INFO }, store.spotWrites[2])
            assert.are.same(CLICKED_SPOTS, store.settings.RetouchAreas)
            for _, spot in ipairs(CLICKED_SPOTS) do
                assert.is_truthy(message:find(spot.Masks[1].MaskID, 1, true), message)
            end
            assert.is_truthy(message:find("read list_spots before writing to this photo", 1, true), message)
        end)
    end

    for _, case in ipairs({
        { what = "without spots" },
        { what = "with clicked spots", spots = CLICKED_SPOTS, info = CLICKED_INFO },
    }) do
        it("remove_refuses_an_out_of_date_photo: " .. case.what, function()
            local handler, store = spotSetup({
                spots = case.spots,
                retouchInfo = case.info,
                aiState = { answer = function() return true end },
            })

            local message = helper.failedOf(run(handler, REMOVE))

            assert.is_truthy(message:find("run update_ai_settings on the photo", 1, true), message)
            assert.are.equal(0, #store.spotWrites)
        end)
    end

    it("a_native_restore_error_after_submission_is_unknown: names the restore as written", function()
        local handler, store = spotSetup({ computeProcesses = false, nativeRaises = true })

        local class, message = stoppedOf(handler, REMOVE)

        assert.are.equal("unknown", class, message)
        assert.are.equal(1, #store.nativeWrites)
        assert.is_truthy(message:find("the native write raised", 1, true), message)
        local written = message:find("written before this stopped:", 1, true)
        assert.is_truthy(written and message:find("Restore Spots", written, true), message)
    end)
    for _, case in ipairs({
        {
            what = "a spot Lightroom shows during the freshness query keeps the call unknown",
            appears = true,
            names = { "still shows a spot list" },
        },
        {
            what = "an unproven restore names every key its last sample shows changed",
            opts = {
                processingChanges = { LensBlur = { Active = true } },
                transformSpots = function(stored, write)
                    if write == 2 then return Store.clone(leftSpot) end
                    return stored
                end,
            },
            names = { "still shows a spot list", "LensBlur" },
        },
        {
            what = "an AI mask computing after the restore keeps the call unknown",
            pendingAfterRestore = true,
            opts = { entries = computedSubject() },
            names = { "an AI mask is still computing" },
        },
    }) do
        it("empty_restore_judges_one_sample_after_freshness: " .. case.what, function()
            local opts = Store.clone(case.opts or {})
            opts.computeProcesses, opts.spotEchoReads = false, 0
            local seen = {}
            if case.appears then
                opts.aiState = {
                    answer = function()
                        local store = seen.store
                        if store and #store.nativeWrites > 0 and not seen.shown then
                            seen.shown = true
                            store.settings.RetouchAreas = Store.clone(leftSpot)
                            store.settings.RetouchInfo = { { spotType = "heal_patchmatch" } }
                        end
                        return false
                    end,
                }
            end
            if case.pendingAfterRestore then
                opts.aiState = {
                    answer = function()
                        local store = seen.store
                        if store and #store.nativeWrites > 0 then
                            store.entries[1].CorrectionMasks[1].MaskDigest = nil
                        end
                        return false
                    end,
                }
            end
            local handler, store = spotSetup(opts)
            seen.store = store

            local class, message = stoppedOf(handler, REMOVE)

            assert.are.equal("unknown", class, message)
            for _, name in ipairs(case.names) do
                assert.is_truthy(message:find(name, 1, true), message)
            end
            assert.is_nil(message:find("the photo was restored to no spots", 1, true), message)
            assert.are.equal(1, #store.nativeWrites)
        end)
    end

    for _, case in ipairs({
        { what = "a Remove fits in 100 s", args = REMOVE },
        { what = "a Heal, which renders, does not", args = HEAL, refused = true },
    }) do
        it("reserve_counts_the_render_only_for_a_heal: " .. case.what, function()
            local handler, store = spotSetup()

            local class, reply = helper.outcomeOf(
                function(context) return handler.create(case.args, context) end,
                helper.requestContext(100)
            )

            if case.refused then
                assert.are.equal("failed", class)
                assert.is_truthy(tostring(reply):find("too little time is left", 1, true), tostring(reply))
                assert.are.equal(0, #store.spotWrites)
            else
                assert.are.equal("answered", class, tostring(reply))
                assert.are.equal(1, #store.spotWrites)
            end
        end)
    end

    it("remove_refuses_derived_rows_without_spots: writes nothing to a photo with only RetouchInfo", function()
        local settings = Store.clone(TURNED_CROP)
        settings.RetouchInfo = Store.clone(CLICKED_INFO)
        local handler, store = spotSetup({ settings = settings })

        local message = helper.failedOf(run(handler, REMOVE))

        assert.is_truthy(message:find("RetouchInfo", 1, true), message)
        assert.is_truthy(message:find("rebuild", 1, true), message)
        assert.are.equal(0, #store.spotWrites)
    end)
end)
