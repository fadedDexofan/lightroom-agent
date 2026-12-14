local helper = require "spec_helper"
local JSON = require "shared/JSON"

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
    local saved = options.saved or { RemoveAreas = { { What = "object-aware area" } } }
    local photos = {
        helper.fakePhoto({ id = "1", path = "/1.jpg", developSettings = saved }),
        helper.fakePhoto({ id = "2", path = "/2.jpg", developSettings = saved }),
    }
    local catalog = helper.fakeCatalog({ photos = photos })
    local active, module, tool, selected = photos[1], "library", options.tool or "loupe", 2
    local spots = options.spots
        or options.empty and {}
        or {
            { SpotType = "heal", Opacity = 1, opacity = 1, Masks = { { MaskID = "first" } } },
            { SpotType = "heal", Opacity = 0.7, opacity = 0.7, Masks = { { MaskID = "second" } } },
        }
    local calls = { writes = 0, deletes = 0, deletedOn = {}, opens = 0, tools = {} }
    local function shownSpots() return active == photos[2] and options.otherSpots or spots end
    local controller = {
        getAllSpots = function()
            if options.unreadableAtWrites == calls.writes then return nil end
            if calls.writes == 1 then calls.listsAfterWrite = (calls.listsAfterWrite or 0) + 1 end
            if options.opacityOnceListed and calls.listsAfterWrite == 2 then
                spots[selected].Opacity = options.opacityOnceListed
            end
            if options.lastReadRaises and calls.listsAfterWrite == 2 then error(options.lastReadMessage, 0) end
            if options.listedTwiceOnce and calls.listsAfterWrite == 2 then
                local listed = clone(shownSpots())
                listed[#listed + 1] = clone(spots[1])
                return listed
            end
            if calls.writes == 2 then calls.listsAfterRollback = (calls.listsAfterRollback or 0) + 1 end
            if options.opacityAfterRollback and calls.listsAfterRollback == 2 then
                spots[1].Opacity = options.opacityAfterRollback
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
            if options.reselectRefused and index ~= 1 then return false, "not selectable" end
            selected = index
            return true
        end,
        getSelectedSpotIndex = function() return selected end,
        getSelectedSpotParams = function()
            calls.paramReads = (calls.paramReads or 0) + 1
            if
                (options.otherShownFrom and calls.paramReads >= options.otherShownFrom)
                or (options.otherShownAfterWrite and calls.writes > 0)
            then
                return clone(shownSpots()[selected == 1 and 2 or 1])
            end
            if options.widenSelectionOnce and calls.widened == nil then calls.widened = true end
            if options.onRead then options.onRead() end
            return clone(shownSpots()[selected])
        end,
        setSelectedSpotParams = function(params)
            calls.writes = calls.writes + 1
            assert.are.same(spots[selected].Masks, params.Masks)
            if options.throw then error("SDK failure") end
            if options.ignoreAfterFirst and calls.writes > 1 then return end
            if not options.ignore then spots[selected] = clone(params) end
            if options.storedDrift and not options.ignore then
                spots[selected].Opacity = spots[selected].Opacity + options.storedDrift
            end
            if options.keepsOpacity and calls.writes == 1 then spots[selected].Opacity = options.keepsOpacity end
            if options.changeOnFirstWrite and calls.writes == 1 then
                for key, value in pairs(options.changeOnFirstWrite) do
                    spots[selected][key] = value
                end
            end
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
        LrExportSession = function() error("listing, updating or deleting a spot exports nothing", 0) end,
    })
    package.loaded["spots/HandlerSpots"] = nil
    package.loaded["spots/RemoveTool"] = nil
    package.loaded["spots/GuardedSpotWrite"] = nil
    package.loaded["develop/DevelopSession"] = nil
    package.loaded["catalog/PhotoLookup"] = nil
    local handler = require "spots/HandlerSpots"
    return handler,
        calls,
        function() return spots end,
        function() return { active = active.localIdentifier, module = module, tool = tool } end,
        function() return selected end
end

describe("Remove spots", function()
    it("lists complete SDK fields with each spot's spot_id and restores the view", function()
        local handler, calls, spots, state = setup()
        local result = handler.list({ photo_ids = { "/2.jpg" } })
        assert.are.equal("2", result.photo_id)
        assert.is_nil(result.success)
        assert.are.equal(2, result.count)
        assert.are.same({ spot_id = "first", params = spots()[1] }, result.spots[1])
        assert.are.same({ active = "1", module = "library", tool = "loupe" }, state())
        assert.are.equal(0, calls.opens)
    end)

    it("refuses to open Remove while Develop's crop tool is selected, writing nothing", function()
        local handler, calls, spots = setup({ tool = "crop" })
        local before = clone(spots())

        local class, message = helper.outcomeOf(
            function(context)
                return handler.update({ photo_ids = { "1" }, spot_id = "first", params = { Opacity = 0.4 } }, context)
            end
        )

        assert.are.same({
            "failed",
            "the crop tool is open in Develop: finish or cancel the crop in Lightroom, then call again",
            0,
            0,
        }, { class, message, calls.opens, calls.writes })
        assert.are.same(before, spots())
    end)

    it("create drives Develop only for a generative spot", function()
        local handler = setup()

        assert.are.same({ true, false, false }, {
            handler.drivesDevelop.create({ type = "remove", generative = true }),
            handler.drivesDevelop.create({ type = "remove" }),
            handler.drivesDevelop.create({ type = "heal" }),
        })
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
        local result = handler.update({ photo_ids = { "/2.jpg" }, spot_id = "first", params = { Opacity = 0.4 } })
        assert.are.equal("2", result.photo_id)
        assert.are.equal(0.4, result.params.Opacity)
        assert.are.equal(1, result.params.opacity)
        assert.are.same(second, spots()[2])
        assert.are.equal(1, calls.writes)
        assert.are.same({ active = "1", module = "library", tool = "loupe" }, state())
    end)

    it("does not write when the opacity already matches", function()
        local handler, calls = setup()
        assert.is_false(handler.update({ photo_ids = { "1" }, spot_id = "first", params = { Opacity = 1 } }).changed)
        assert.are.equal(0, calls.writes)
    end)

    it("update_refuses_a_cancelled_call_before_its_write: sends nothing and restores nothing", function()
        local context
        local handler, calls, spots = setup({ onRead = function() context.cancelled = true end })
        local before = clone(spots())
        context = helper.requestContext()

        local class, message = helper.outcomeOf(
            function()
                return handler.update({ photo_ids = { "1" }, spot_id = "first", params = { Opacity = 0.4 } }, context)
            end,
            context
        )

        assert.are.same(
            { "failed", "the call was cancelled before writing setSelectedSpotParams", 0, {} },
            { class, message, calls.writes, context.ledger:live() }
        )
        assert.are.same(before, spots())
    end)

    it("deletes only the addressed spot and returns the others with their spot_ids", function()
        local handler, calls, spots = setup()
        local expected = clone(spots()[2])
        local result = handler.delete({ photo_ids = { "/2.jpg" }, spot_id = "first" })
        assert.are.equal("2", result.photo_id)
        assert.are.same({ expected }, spots())
        assert.are.same({ { spot_id = "second", params = expected } }, result.spots)
        assert.are.equal(1, calls.deletes)
    end)

    it("update_refuses_a_spot_that_is_not_heal: writes nothing to a clone spot", function()
        local handler, calls, spots = setup({
            spots = { { SpotType = "clone", Opacity = 1, Masks = { { MaskID = "first" } } } },
        })
        local before = clone(spots())
        local class, message = helper.outcomeOf(
            function(context)
                return handler.update({ photo_ids = { "1" }, spot_id = "first", params = { Opacity = 0.4 } }, context)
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
                function(context) return handler.delete({ photo_ids = { "1" }, spot_id = "first" }, context) end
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
            function(context) return handler.delete({ photo_ids = { "1" }, spot_id = "first" }, context) end
        )
        assert.are.same({}, calls.deletedOn)
        assert.are.equal("failed", class)
        assert.are.equal("another photo became active before the result was read back", message)
        assert.are.same(before, spots())
    end)

    it("update_refuses_after_photo_switch: a selection that widens and returns starts no recovery write", function()
        local handler, calls, spots = setup({ widenSelectionOnce = true })
        local before = clone(spots())
        local class, message = helper.outcomeOf(
            function(context)
                return handler.update({ photo_ids = { "1" }, spot_id = "first", params = { Opacity = 0.4 } }, context)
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

    local foreign = { { SpotType = "heal", Opacity = 0.4, Masks = { { MaskID = "foreign" } } } }
    for _, case in ipairs({
        {
            site = "listing spots during a switch",
            options = { switchDuring = "getAllSpots", otherSpots = foreign },
            list = true,
        },
        {
            site = "a switch while Remove opens",
            options = { switchWhileRemoveOpens = true, otherSpots = healSpots(0.4, 0.7) },
        },
        {
            site = "a switch after selection before a refusal could name another photo's MaskID",
            options = { switchAfter = "getSelectedSpotIndex", otherSpots = foreign },
        },
        {
            site = "a switch to a matching MaskID and Opacity before an unchanged reply",
            options = { switchDuring = "getSelectedSpotParams", otherSpots = healSpots(0.4, 0.7) },
        },
        {
            site = "a switch after the update snapshot",
            options = { switchAfter = "getSelectedSpotParams" },
        },
    }) do
        it("spots_are_read_from_their_own_photo: " .. case.site .. " writes nothing", function()
            local handler, calls, spots = setup(case.options)
            local before = clone(spots())
            local class, message = helper.outcomeOf(function(context)
                if case.list then return handler.list({ photo_ids = { "1" } }, context) end
                return handler.update({ photo_ids = { "1" }, spot_id = "first", params = { Opacity = 0.4 } }, context)
            end)
            assert.are.equal(0, calls.writes)
            assert.are.equal(0, calls.deletes)
            assert.are.same(before, spots())
            assert.are.equal("failed", class, JSON:encode(message))
            assert.are.equal("another photo became active before the result was read back", message)
        end)
    end

    local function updateOutcome(options)
        local handler, calls = setup(options)
        local context = helper.requestContext()
        local class, answer = helper.outcomeOf(
            function()
                return handler.update({ photo_ids = { "1" }, spot_id = "first", params = { Opacity = 0.4 } }, context)
            end,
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
                switchAtCall = 2,
                otherSpots = healSpots(0.4, 0.7),
            },
            states = "nothing was written back",
            writes = 1,
        },
        {
            site = "the update's confirming read",
            options = {
                switchDuring = "getAllSpots",
                switchAtWrites = 1,
                otherSpots = healSpots(0.4, 0.7),
            },
            states = "another photo became active",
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
            function() return handler.delete({ photo_ids = { "1" }, spot_id = "first" }, context) end,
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
            states = { "Opacity write was not confirmed", "spot_id second reads differently at Opacity" },
        },
        {
            what = "a last read that raises without a message",
            options = { lastReadRaises = true },
            states = { "nothing was written back" },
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
            options = { keepsOpacity = 0.5, switchAfter = "getAllSpots", switchAtWrites = 2 },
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

    it("lists_every_spot_with_its_spot_id: in Lightroom's order, an unprocessed spot with a null spot_id", function()
        local unprocessed = { SpotType = "heal", Opacity = 1, Masks = { { What = "Mask/Ellipse" } } }
        local handler, _, spots = setup({
            spots = {
                { SpotType = "heal_patchmatch", Opacity = 1, Masks = { { MaskID = "remove" } } },
                unprocessed,
                { SpotType = "heal", Opacity = 0.5, Masks = { { MaskID = "heal" } } },
            },
        })

        local result = handler.list({ photo_ids = { "1" } })

        assert.are.equal(3, result.count)
        assert.are.same({
            { spot_id = "remove", params = spots()[1] },
            { spot_id = JSON.null, params = unprocessed },
            { spot_id = "heal", params = spots()[3] },
        }, result.spots)
    end)

    local function stoppedBefore(handler, args, method)
        local context = helper.requestContext()
        local class, message = helper.outcomeOf(function() return handler[method](args, context) end, context)
        return class, message, context.ledger:live()
    end

    for _, case in ipairs({
        {
            what = "a spot_id Lightroom's list does not hold",
            spotId = "absent",
            says = "Lightroom's spot list holds MaskID absent at 0 indices, not exactly one",
        },
        {
            what = "a spot_id Lightroom's list holds twice",
            spotId = "twice",
            spots = {
                { SpotType = "heal", Opacity = 1, Masks = { { MaskID = "twice" } } },
                { SpotType = "heal", Opacity = 1, Masks = { { MaskID = "twice" } } },
            },
            says = "Lightroom's spot list holds MaskID twice at 2 indices, not exactly one",
        },
        { what = "a null spot_id", spotId = nil, says = "open the photo in Develop, which processes it" },
        {
            what = "a spot Lightroom does not select",
            spotId = "first",
            options = { refuse = true },
            says = "Could not select the spot with MaskID first at index 1",
        },
        {
            what = "a selected spot that shows another MaskID before the write",
            spotId = "first",
            options = { otherShownFrom = 2 },
            deleteOptions = { otherShownFrom = 1 },
            says = "Develop's selected spot shows MaskID second, not first",
        },
    }) do
        for _, method in ipairs({ "update", "delete" }) do
            it("the_controller_route_writes_only_to_its_confirmed_spot: " .. method .. ", " .. case.what, function()
                local options = clone(method == "delete" and case.deleteOptions or case.options or {})
                options.spots = case.spots
                local handler, calls, spots = setup(options)
                local before = clone(spots())

                local class, message, live = stoppedBefore(
                    handler,
                    { photo_ids = { "1" }, spot_id = case.spotId, params = { Opacity = 0.4 }, confirm = true },
                    method
                )

                assert.are.same({ "failed", 0, 0, {} }, { class, calls.writes, calls.deletes, live })
                assert.truthy(message:find(case.says, 1, true), message)
                assert.are.same(before, spots())
            end)
        end
    end

    for _, case in ipairs({
        { what = "a write Lightroom ignored", options = { ignore = true }, class = "unknown", opacity = 1 },
        { what = "a write that landed", options = {}, class = "answered", opacity = 0.7 },
    }) do
        it(
            "the_controller_route_confirms_its_own_spot_by_id: another spot selected after "
                .. case.what
                .. " and showing the requested Opacity confirms nothing",
            function()
                local options = clone(case.options)
                options.otherShownAfterWrite = true
                local handler, _, spots = setup(options)

                local class, reply = stoppedBefore(
                    handler,
                    { photo_ids = { "1" }, spot_id = "first", params = { Opacity = 0.7 } },
                    "update"
                )

                assert.are.same({ case.class, case.opacity }, { class, spots()[1].Opacity })
                if class == "answered" then
                    assert.are.same({ "first", 0.7 }, { reply.data.params.Masks[1].MaskID, reply.data.params.Opacity })
                end
            end
        )
    end

    it("the_controller_route_writes_only_to_its_confirmed_spot: a rollback is not sent to another spot", function()
        local handler, calls, spots = setup({ ignore = true, otherShownAfterWrite = true })
        local second = clone(spots()[2])

        local class, message, live =
            stoppedBefore(handler, { photo_ids = { "1" }, spot_id = "first", params = { Opacity = 0.4 } }, "update")

        assert.are.same({ "unknown", 1, { "setSelectedSpotParams" } }, { class, calls.writes, live })
        assert.truthy(
            message:find(
                "rollback not confirmed (Develop's selected spot shows MaskID second, not first, so the rollback"
                    .. " was not sent)",
                1,
                true
            ),
            message
        )
        assert.are.same(second, spots()[2])
    end)

    it("restores Remove when it was already open", function()
        local handler, _, _, state, selection = setup({ tool = "dust" })
        handler.update({ photo_ids = { "1" }, spot_id = "first", params = { Opacity = 0.3 } })
        assert.are.equal("dust", state().tool)
        assert.are.equal(2, selection())
    end)

    it("selects the same spot again by its MaskID after deleting an earlier spot", function()
        local handler, _, spots, _, selection = setup({
            tool = "dust",
            spots = {
                { SpotType = "heal", Opacity = 1, Masks = { { MaskID = "first" } } },
                { SpotType = "heal", Opacity = 1, Masks = { { MaskID = "second" } } },
                { SpotType = "heal", Opacity = 1, Masks = { { MaskID = "third" } } },
            },
        })
        local context = helper.requestContext(nil, { title = "delete_spot" })

        handler.delete({ photo_ids = { "1" }, spot_id = "first", confirm = true }, context)

        assert.are.equal("second", spots()[selection()].Masks[1].MaskID)
        assert.are.same({}, context.warnings)
    end)

    it("warns when an open Remove tool's spot selection is not restored", function()
        local handler, _, _, _, selection = setup({ tool = "dust", reselectRefused = true })
        local context = helper.requestContext(nil, { title = "update_spot" })

        handler.update({ photo_ids = { "1" }, spot_id = "first", params = { Opacity = 0.3 } }, context)

        assert.are.equal(1, selection())
        assert.are.same({
            "Could not restore Remove tool state: spot 2 (MaskID second) was not selected again; Lightroom"
                .. " shows spot 1 (MaskID first) selected",
        }, context.warnings)
    end)

    it("restores Masking, not its local Point Color subtool, without a warning", function()
        local handler, calls, spots, state = setup({ tool = "masking", pointColorSubtool = true })
        local context = helper.requestContext(nil, { title = "update_spot" })
        handler.update({ photo_ids = { "1" }, spot_id = "first", params = { Opacity = 0.3 } }, context)
        assert.are.equal(0.3, spots()[1].Opacity)
        assert.are.same({ "masking" }, calls.tools)
        assert.are.equal("masking", state().tool)
        assert.are.same({}, context.warnings)
    end)

    it("answers an Opacity Lightroom did not keep, with an unconfirmed rollback, as unknown", function()
        local handler = setup({ keepsOpacity = 0.5, ignoreAfterFirst = true })
        local class, message = helper.outcomeOf(
            function(context)
                handler.update({ photo_ids = { "2" }, spot_id = "first", params = { Opacity = 0.3 } }, context)
            end
        )
        assert.are.equal("unknown", class)
        assert.truthy(message:find("did not keep Opacity", 1, true))
        assert.is_nil(message:find("restored", 1, true))
        assert.truthy(message:find("list_spots", 1, true))
    end)

    for _, case in ipairs({
        { fake = "changeOther", names = "spot_id second reads differently at Opacity" },
        { fake = "addSpot", names = "Develop's spot list holds 2 entries, not 1" },
    }) do
        it(
            "answers unknown and writes nothing back when Lightroom changed other spots (" .. case.fake .. ")",
            function()
                local handler, calls = setup({ [case.fake] = true })
                local class, message = helper.outcomeOf(
                    function(context)
                        handler.update({ photo_ids = { "2" }, spot_id = "first", params = { Opacity = 0.3 } }, context)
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
                    handler.update({ photo_ids = { "2" }, spot_id = "first", params = { Opacity = 0.3 } }, context)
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
        local result = handler.delete({ photo_ids = { "1" }, spot_id = "first" }, context)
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
            function(context)
                handler.update({ photo_ids = { "1" }, spot_id = "first", params = { Opacity = 0.4 } }, context)
            end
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
                    handler.update({ photo_ids = { "1" }, spot_id = "first", params = { Opacity = 0.4 } }, context)
                end
            )
            assert.are.equal("unknown", class)
            assert.truthy(message:find("SDK failure; original parameters restored", 1, true), message)
            assert.truthy(message:find("written before this stopped: setSelectedSpotParams", 1, true), message)
            assert.are.same(before, spots())
            assert.are.equal(2, calls.writes)
        end
    )

    it("a_landed_write_is_confirmed_within_the_read_back_tolerance: a stored Opacity off by 1e-9", function()
        local handler, calls = setup({ storedDrift = 1e-9 })
        local class, reply = helper.outcomeOf(
            function(context)
                return handler.update({ photo_ids = { "1" }, spot_id = "first", params = { Opacity = 0.4 } }, context)
            end
        )
        assert.are.same({ "answered", 1, "first" }, { class, calls.writes, reply.data.params.Masks[1].MaskID })
    end)

    it("the_controller_route_confirms_its_own_spot_by_id: a target listed twice after the write is unknown", function()
        local handler, calls = setup({ listedTwiceOnce = true })
        local class, message = helper.outcomeOf(
            function(context)
                handler.update({ photo_ids = { "1" }, spot_id = "first", params = { Opacity = 0.4 } }, context)
            end
        )
        assert.are.same({ "unknown", 1 }, { class, calls.writes })
        assert.truthy(message:find("no longer lists spot_id first exactly once", 1, true), message)
    end)

    for _, case in ipairs({
        {
            what = "an Opacity changed after the rollback",
            options = { throwAfterWrite = true, opacityAfterRollback = 0.6 },
            writes = 2,
        },
        {
            what = "a Feather changed by the write while Lightroom ignored the rollback",
            options = {
                spots = {
                    { SpotType = "heal", Opacity = 1, Feather = 0.2, Masks = { { MaskID = "first" } } },
                    { SpotType = "heal", Opacity = 0.7, Feather = 0.2, Masks = { { MaskID = "second" } } },
                },
                keepsOpacity = 1,
                changeOnFirstWrite = { Feather = 0.8 },
                ignoreAfterFirst = true,
            },
            writes = 2,
        },
    }) do
        it("a_rollback_is_confirmed_on_the_listed_target: " .. case.what .. " is not restored", function()
            local handler, calls = setup(case.options)
            local class, message = helper.outcomeOf(
                function(context)
                    handler.update({ photo_ids = { "1" }, spot_id = "first", params = { Opacity = 0.4 } }, context)
                end
            )
            assert.are.same({ "unknown", case.writes }, { class, calls.writes })
            assert.truthy(message:find("rollback not confirmed", 1, true), message)
            assert.truthy(message:find("list_spots", 1, true), message)
            assert.is_nil(message:find("restored", 1, true), message)
        end)
    end

    it("answers unknown when writing the spot raises after Lightroom changed another spot", function()
        local handler, _, spots = setup({ throwAfterWrite = true, ignore = true, changeOther = true })
        local class, message = helper.outcomeOf(
            function(context)
                handler.update({ photo_ids = { "1" }, spot_id = "first", params = { Opacity = 0.4 } }, context)
            end
        )
        assert.are.equal("unknown", class)
        assert.truthy(message:find("SDK failure", 1, true), message)
        assert.truthy(message:find("spot_id second reads differently at Opacity", 1, true), message)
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
local fixedSpots, fixedInfo = Store.clone(CLICKED_SPOTS), Store.clone(CLICKED_INFO)
fixedSpots[1].SourceState, fixedSpots[1].sourceState = "sourceSetExplicitly", "sourceSetExplicitly"
fixedInfo[1].sourceState = "sourceSetExplicitly"
local removeOnly, removeInfo = { Store.clone(CLICKED_SPOTS[2]) }, { Store.clone(CLICKED_INFO[2]) }

local TURNED_CROP = { CropLeft = 0.1, CropTop = 0, CropRight = 0.6, CropBottom = 1, CropAngle = 0 }

local function near(expected, actual) assert.is_true(math.abs(expected - actual) < 1e-9, tostring(actual)) end

local function spotSetup(opts)
    opts = opts or {}
    local handler, stores, calls, catalog, photos = Store.guardedHandler("spots/HandlerSpots", {
        "spots/GuardedSpotWrite",
        "spots/RemoveTool",
        "develop/GuardedSettingsWrite",
        "masks/AIMaskCompute",
        "develop/ImageFrame",
        "catalog/CatalogWrite",
    }, {
        photos = {
            {
                id = "1",
                fileFormat = opts.fileFormat or "RAW",
                raw = opts.raw,
                formatted = opts.formatted,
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
                processingChanges = opts.processingChanges,
                nativeRaises = opts.nativeRaises,
            },
            opts.secondPhoto and { id = "2", fileFormat = "RAW", spots = opts.secondPhoto } or nil,
        },
        maskWrites = opts.maskWrites,
    })
    local store, photo = stores["1"], photos[1]
    calls.updateAI = 0
    local develop =
        { tool = opts.tool or "loupe", selected = opts.selected, selections = {}, conversions = {}, opens = 0 }
    calls.develop = develop
    local controller = import "LrDevelopController"
    local function areas() return store.settings.RetouchAreas or {} end
    controller.getSelectedTool = function() return develop.tool end
    controller.selectTool = function(tool) develop.tool = tool end
    controller.goToRemove = function()
        develop.opens = develop.opens + 1
        if not opts.removeDoesNotOpen then develop.tool = "dust" end
    end
    if opts.listedSpots then controller.getAllSpots = function() return opts.listedSpots(Store.clone(areas())) end end
    controller.setSelectedSpotIndex = function(index, panel)
        develop.selections[#develop.selections + 1] = { index = index, panel = panel }
        if areas()[index] == nil or (opts.refuseReselect and panel == nil) then return false, "not selectable" end
        develop.selected = index
        return true
    end
    controller.getSelectedSpotIndex = function() return develop.selected end
    controller.getSelectedSpotParams = function() return Store.clone(areas()[opts.shownSelection or develop.selected]) end
    controller.setSelectedSpotType = function(spotType, generative)
        develop.conversions[#develop.conversions + 1] = { spotType = spotType, generative = generative }
        local entry = areas()[develop.selected]
        develop.confirmedId = entry.Masks[1].MaskID
        local result = opts.conversionResult or { fill_method = "firefly", pm_patch = "FIREFLY" }
        entry.fill_method = result.fill_method
        if result.pm_patch then entry.pm_patch = result.pm_patch .. entry.Masks[1].MaskID end
        if opts.conversionChanges then opts.conversionChanges(store) end
        if opts.switchAfterConversion then catalog:setSelectedPhotos(photos[2], { photos[2] }) end
        if opts.conversionRaises then error("the switch failed", 0) end
    end
    if opts.noConversionFunction then controller.setSelectedSpotType = nil end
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
            if #store.spotWrites == 1 and failed < opts.landingReadsFail then
                failed = failed + 1
                return true
            end
            return false
        end)
    end
    if opts.landingReadsFailAfter then
        local reads = 0
        failing(function()
            if #store.spotWrites ~= 1 then return false end
            reads = reads + 1
            return reads > opts.landingReadsFailAfter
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
local STROKE = {
    photo_ids = { "1" },
    type = "remove",
    stroke = {
        size = 0.06,
        points = { { x = 0.25, y = 0.4 }, { x = 0.29, y = 0.4 }, { x = 0.29, y = 0.48 }, { x = 0.314, y = 0.544 } },
    },
}

local GENERATIVE = {
    photo_ids = { "1" },
    type = "remove",
    position = { x = 0.25, y = 0.4 },
    size = 0.06,
    generative = true,
}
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

local function assertRestoredToNoSpots(class, message)
    assert.are.equal("failed", class, message)
    assert.is_truthy(message:find("the photo was restored to no spots", 1, true), message)
end

local function changeNew(field, value)
    return function(stored, write)
        if write == 1 and stored then stored[#stored][field] = value end
        return stored
    end
end

describe("list_spots", function()
    local function paint(dabs)
        return {
            SpotType = "heal_patchmatch",
            Method = "poisson",
            SourceState = "sourceAutoComputed",
            Opacity = 1,
            pm_patch = "F3329AAF2697DE7646A78D8304388C4D",
            pm_source_type = "full",
            pm_version = 327680,
            Masks = {
                {
                    MaskID = "0AAD74FD-3211-4361-8782-B124A8331EAF",
                    What = "Mask/Paint",
                    Radius = 0.012,
                    Flow = 1,
                    CenterWeight = 1,
                    Dabs = dabs,
                },
            },
        }
    end

    it("lists two circles and a processed Remove stroke in order in the turned crop", function()
        local stroke = paint({
            "d 0.403483 0.640408",
            "d 0.405023 0.642143",
            "d 0.406563 0.643878",
            "d 0.408103 0.645612",
            "d 0.409644 0.647347",
            "d 0.411184 0.649082",
            "d 0.412724 0.650816",
            "d 0.414264 0.652551",
            "d 0.415805 0.654286",
            "d 0.417345 0.656020",
            "d 0.418757 0.657755",
            "d 0.420169 0.659490",
            "d 0.421580 0.661224",
            "d 0.422992 0.662959",
            "d 0.424404 0.664694",
            "d 0.425816 0.666429",
            "d 0.427228 0.668163",
            "d 0.428640 0.669898",
            "d 0.430052 0.671633",
            "d 0.431537 0.673615",
            "d 0.433022 0.675598",
            "d 0.434507 0.677580",
            "d 0.435993 0.679563",
            "d 0.437478 0.681545",
            "d 0.438963 0.683528",
            "d 0.440448 0.685510",
            "d 0.441603 0.687534",
            "d 0.442759 0.689558",
            "d 0.443914 0.691582",
            "d 0.445069 0.693605",
            "d 0.446224 0.695629",
            "d 0.447379 0.697653",
            "d 0.448246 0.699821",
            "d 0.449112 0.701990",
            "d 0.449978 0.704158",
            "d 0.450845 0.706327",
        })
        local handler =
            spotSetup({ spots = { CLICKED_SPOTS[1], CLICKED_SPOTS[2], stroke }, retouchInfo = CLICKED_INFO })

        local result = handler.list({ photo_ids = { "1" } }, helper.requestContext())

        assert.are.equal(3, result.count)
        for index, circle in ipairs(CLICKED_SPOTS) do
            assert.are.same({ spot_id = circle.Masks[1].MaskID, params = circle }, result.spots[index])
        end
        local listed = result.spots[3]
        assert.are.equal("0AAD74FD-3211-4361-8782-B124A8331EAF", listed.spot_id)
        assert.are.same(stroke, listed.params)
        assert.are.equal("table", type(listed.points), "missing preview points for the painted Remove")
        assert.are.equal(36, #listed.points)
        near(0.018, listed.size)
        local expected = {
            { 0.640408, 0.393034 },
            { 0.642143, 0.389954 },
            { 0.643878, 0.386874 },
            { 0.645612, 0.383794 },
            { 0.647347, 0.380712 },
            { 0.649082, 0.377632 },
            { 0.650816, 0.374552 },
            { 0.652551, 0.371472 },
            { 0.654286, 0.368390 },
            { 0.656020, 0.365310 },
            { 0.657755, 0.362486 },
            { 0.659490, 0.359662 },
            { 0.661224, 0.356840 },
            { 0.662959, 0.354016 },
            { 0.664694, 0.351192 },
            { 0.666429, 0.348368 },
            { 0.668163, 0.345544 },
            { 0.669898, 0.342720 },
            { 0.671633, 0.339896 },
            { 0.673615, 0.336926 },
            { 0.675598, 0.333956 },
            { 0.677580, 0.330986 },
            { 0.679563, 0.328014 },
            { 0.681545, 0.325044 },
            { 0.683528, 0.322074 },
            { 0.685510, 0.319104 },
            { 0.687534, 0.316794 },
            { 0.689558, 0.314482 },
            { 0.691582, 0.312172 },
            { 0.693605, 0.309862 },
            { 0.695629, 0.307552 },
            { 0.697653, 0.305242 },
            { 0.699821, 0.303508 },
            { 0.701990, 0.301776 },
            { 0.704158, 0.300044 },
            { 0.706327, 0.298310 },
        }
        for index, point in ipairs(expected) do
            near(point[1], listed.points[index].x)
            near(point[2], listed.points[index].y)
        end
    end)

    it("lists M and d positions without counting brush state as points", function()
        local stroke = paint({ "f 0.7", "M 0.350000 0.250000", "m", "h 0.5", "d 0.400000 0.750000" })
        local handler = spotSetup({ spots = { stroke } })

        local listed = handler.list({ photo_ids = { "1" } }, helper.requestContext()).spots[1]

        assert.are.same({ { x = 0.25, y = 0.5 }, { x = 0.75, y = 0.4 } }, listed.points)
    end)

    it("keeps the stroke id and params and warns when the preview frame is unavailable", function()
        local stroke = paint({ "d 0.35 0.25", "d 0.4 0.75" })
        local handler = spotSetup({ spots = { stroke }, raw = { dimensions = {} } })
        local context = helper.requestContext()

        local listed = handler.list({ photo_ids = { "1" } }, context).spots[1]

        assert.are.same({ spot_id = "0AAD74FD-3211-4361-8782-B124A8331EAF", params = stroke }, listed)
        assert.matches("no pixel size", table.concat(context.warnings))
    end)
end)

describe("create_spot", function()
    it("appends a native Remove stroke at half-radius intervals in a BC crop and returns preview dabs", function()
        local handler, store, calls = spotSetup({
            raw = { orientation = "BC" },
            spots = fixedSpots,
            retouchInfo = fixedInfo,
        })
        local class, reply = stoppedOf(handler, STROKE)
        assert.are.equal("answered", class, tostring(reply))
        local result = reply.data
        local written = store.spotWrites[1].RetouchAreas
        assert.are.equal(3, #written)
        assert.are.same(store.spotWrites, store.nativeWrites)
        assert.are.same({
            SpotType = "heal_patchmatch",
            SourceState = "sourceAutoComputed",
            Opacity = 1,
            Seed = 0,
            Masks = {
                {
                    What = "Mask/Paint",
                    MaskActive = true,
                    MaskInverted = false,
                    MaskValue = 1,
                    Radius = 0.04,
                    Flow = 1,
                    CenterWeight = 1,
                    Dabs = {
                        "d 0.300000 0.750000",
                        "d 0.300000 0.730000",
                        "d 0.300000 0.710000",
                        "d 0.320000 0.710000",
                        "d 0.340000 0.710000",
                        "d 0.356000 0.698000",
                        "d 0.372000 0.686000",
                    },
                },
            },
        }, written[3])
        local areas = store.settings.RetouchAreas
        assert.are.same(fixedSpots, { areas[1], areas[2] })
        assert.are.same(fixedInfo, store.settings.RetouchInfo)
        assert.are.equal(1, calls.updateAI)
        assert.is_true(result.ai_settings_updated)
        assert.are.same(areas[3], result.params)
        assert.are.equal("SPOT-1", result.spot_id)
        assert.are.equal("PATCHSPOT-1", result.params.pm_patch)
        assert.is_nil(result.position)
        near(0.06, result.size)
        assert.are.equal(7, #result.points)
        near(0.302, result.points[6].x)
        near(0.512, result.points[6].y)
    end)

    for _, case in ipairs({
        { what = "a missing patch", problem = "no patch", noPatch = true },
        {
            what = "a changed dab",
            problem = "Dabs",
            change = function(settings) settings.RetouchAreas[1].Masks[1].Dabs[2] = "d 0.1 0.2" end,
        },
        {
            what = "an extra dab",
            problem = "Dabs",
            change = function(settings) table.insert(settings.RetouchAreas[1].Masks[1].Dabs, "d 0.1 0.2") end,
        },
        {
            what = "a derived row",
            problem = "not processed",
            change = function(settings) settings.RetouchInfo = { { spotType = "heal_patchmatch" } } end,
        },
        {
            what = "a missing id",
            problem = "not processed",
            change = function(settings) settings.RetouchAreas[1].Masks[1].MaskID = nil end,
        },
        {
            what = "a missing patch beside earlier spots",
            noPatch = true,
            earlier = true,
            unknown = "spot_id",
        },
        {
            what = "a missing patch with collateral changes",
            noPatch = true,
            change = function(settings) settings.Exposure2012 = 0.25 end,
            unknown = "Exposure2012",
        },
        {
            what = "an unreadable restore",
            noPatch = true,
            unreadable = true,
            unknown = "could not be confirmed",
        },
    }) do
        it("restores a Remove stroke after " .. case.what, function()
            local handler, store, calls = spotSetup({
                noPatch = case.noPatch,
                aiState = { currentWithoutPatch = true },
                computeTouches = case.change and function(current) case.change(current.settings) end,
                spots = case.earlier and fixedSpots,
                retouchInfo = case.earlier and fixedInfo,
                restoreReadsFail = case.unreadable,
            })
            local class, message = stoppedOf(handler, STROKE)
            assert.are.equal(case.unknown and "unknown" or "failed", class, tostring(message))
            assert.are.equal(1, calls.updateAI)
            assert.are.equal(2, #store.spotWrites)
            assert.are.same({
                RetouchAreas = case.earlier and fixedSpots or {},
                RetouchInfo = case.earlier and fixedInfo or {},
            }, store.spotWrites[2])
            assert.is_truthy(message:find(case.problem or "no patch", 1, true), message)
            if case.unknown then
                assert.is_truthy(message:find(case.unknown, 1, true), message)
                assert.is_truthy(message:find("written before this stopped: Create Remove Spot", 1, true), message)
            else
                assertRestoredToNoSpots(class, message)
            end
        end)
    end

    it("refuses a native stroke beside an automatic source before writing", function()
        local handler, store = spotSetup({ spots = CLICKED_SPOTS, retouchInfo = CLICKED_INFO })
        local message = helper.failedOf(run(handler, STROKE))
        assert.is_truthy(message:find("automatic source", 1, true), message)
        assert.are.equal(0, #store.spotWrites)
    end)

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
            assert.are.equal("SPOT-1", result.spot_id)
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

    local unnamed = Store.clone(CLICKED_SPOTS)
    unnamed[1].Masks[1].MaskID = nil
    for _, case in ipairs({
        { what = "derived entries without spots", settings = { RetouchInfo = CLICKED_INFO }, reason = "rebuild" },
        {
            what = "fixed-source spots whose AI settings are out of date",
            spots = fixedSpots,
            info = fixedInfo,
            aiState = { answer = function() return true end },
            reason = "run update_ai_settings on the photo",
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

            assert.is_truthy(message:find(case.reason, 1, true), message)
            assert.are.equal(0, #store.spotWrites)
        end)
    end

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

        assertRestoredToNoSpots(class, message)
        assert.is_truthy(message:find("Opacity", 1, true))
        assert.are.equal(2, #store.spotWrites)
        assert.is_nil(store.settings.RetouchAreas)
        assert.is_nil(store.settings.RetouchInfo)
    end)

    it(
        "restores_spots_after_a_mismatched_read_back: still restores once the call is cancelled after its write",
        function()
            local context
            local cancelAfterWrite = changeNew("Opacity", 0.5)
            local handler, store = spotSetup({
                transformSpots = function(stored, write)
                    context.cancelled = true
                    return cancelAfterWrite(stored, write)
                end,
            })
            context = helper.requestContext()

            local class, message = helper.outcomeOf(function() return handler.create(HEAL, context) end, context)

            assertRestoredToNoSpots(class, message)
            assert.are.equal(2, #store.spotWrites)
            assert.is_nil(store.settings.RetouchAreas)
            assert.is_nil(store.settings.RetouchInfo)
        end
    )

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

        local message = helper.failedOf(run(handler, REMOVE))

        assert.is_truthy(message:find("Lightroom rejected the write", 1, true))
        assert.are.equal(1, store.attempts)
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
        { what = "a TIFF", format = "TIFF", args = HEAL, reason = "format TIFF was not tested" },
        { what = "a Remove on a JPEG", format = "JPG", args = REMOVE, reason = "remove spot on a photo of format JPG" },
        {
            what = "a generative Remove on a JPEG",
            format = "JPG",
            args = GENERATIVE,
            reason = "A generative remove spot on a photo of format JPG was not tested",
        },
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
        assert.are.equal(2, #store.spotWrites)
        assert.is_nil(store.settings.RetouchAreas)
    end)

    it("restores_spots_after_a_mismatched_read_back: the new spot's id changes during the compute", function()
        local handler, store = spotSetup({
            aiState = { aiContent = true },
            computeTouches = function(current) current.settings.RetouchAreas[1].Masks[1].MaskID = "RENAMED" end,
        })

        local class, message = stoppedOf(handler, HEAL)

        assertRestoredToNoSpots(class, message)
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

        assertRestoredToNoSpots(class, message)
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

        assertRestoredToNoSpots(class, message)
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
            local handler, store, calls = spotSetup({ aiState = { answer = answersInTurn(2) } })

            local message = helper.unknownOf(run(handler, HEAL))

            assert.is_truthy(message:find("SDK unable to read the AI state", 1, true), message)
            assert.is_truthy(message:find("Update AI Settings was not run", 1, true), message)
            assert.are.equal(0, calls.updateAI)
            assert.are.equal(1, #store.spotWrites)
        end
    )

    it("restores_spots_after_a_mismatched_read_back: a proven restore is unknown when another key changed", function()
        local handler = spotSetup({
            transformSpots = changeNew("Opacity", 0.5),
            processingChanges = { Exposure2012 = 0.25 },
        })

        local message = helper.unknownOf(run(handler, HEAL))

        assert.is_truthy(message:find("the photo was restored to no spots, but", 1, true), message)
        assert.is_truthy(message:find("Exposure2012", 1, true), message)
        assert.is_nil(message:find("Update AI Settings", 1, true), message)
    end)

    it(
        "restores_spots_after_a_mismatched_read_back: a restore no read can sample is unknown, naming the cause",
        function()
            local handler = spotSetup({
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

    it("refuses_a_photo_the_route_cannot_serve: too little time is left", function()
        local handler, store = spotSetup()

        local message = helper.failedOf(function() return handler.create(HEAL, helper.requestContext(60)) end)

        assert.is_truthy(message:find("too little time is left", 1, true), message)
        assert.are.equal(0, #store.spotWrites)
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
        "restores_spots_after_a_mismatched_read_back: a photo unreadable to the end gets nothing written back, naming its cause",
        function()
            local handler, store = spotSetup({ landingReadsFail = 1000 })

            local message = helper.unknownOf(run(handler, HEAL))

            assert.is_truthy(message:find("could not be read back", 1, true), message)
            assert.is_truthy(
                message:find("Lightroom returned no develop settings", 1, true) or message:find("photo 1", 1, true),
                message
            )
            assert.is_truthy(message:find("its spots were not written back", 1, true), message)
            assert.are.equal(1, #store.spotWrites)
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
            assert.are.equal(new.Masks[1].MaskID, reply.data.spot_id)
            assert.is_false(photo:needsUpdateAISettings())
            assert.are.same(masks, store.entries)
            assert.are.equal(1, calls.updateAI)
            assert.are.same({}, store.nativeWrites)
            assert.is_nil(reply.data.left_on_photo)
        end)
    end

    local function generativeSetup(opts)
        opts = opts or {}
        opts.spots, opts.retouchInfo = opts.spots or CLICKED_SPOTS, opts.retouchInfo or CLICKED_INFO
        return spotSetup(opts)
    end

    local function assertDevelopRestored(calls, reply)
        assert.are.same({ "develop", "library" }, calls.modules)
        assert.are.equal("loupe", calls.develop.tool)
        for _, warning in ipairs(reply.warnings or {}) do
            assert.is_nil(warning:find("restore", 1, true), warning)
        end
    end

    local function assertNotConverted(store, calls, class, reply, names)
        assert.are.equal("answered", class, tostring(reply))
        assert.are.same({}, calls.develop.conversions)
        local new = store.settings.RetouchAreas[3]
        assert.is_nil(new.fill_method)
        assert.are.equal("PATCH" .. new.Masks[1].MaskID, new.pm_patch)
        assert.are.same(new, reply.data.params)
        assert.is_false(reply.data.generative.converted)
        assert.is_truthy(reply.data.generative.reason:find(names, 1, true), reply.data.generative.reason)
    end

    it(
        "generative_remove_converts_the_confirmed_spot: the spot by its MaskID reads firefly, others unchanged",
        function()
            local handler, store, calls = generativeSetup()

            local class, reply = helper.outcomeOf(function(context) return handler.create(GENERATIVE, context) end)

            assert.are.equal("answered", class, tostring(reply))
            local areas = store.settings.RetouchAreas
            assert.are.equal(3, #areas)
            assert.are.same(CLICKED_SPOTS[1], areas[1])
            assert.are.same(CLICKED_SPOTS[2], areas[2])
            local maskId = areas[3].Masks[1].MaskID
            assert.are.equal("firefly", areas[3].fill_method)
            assert.are.equal("FIREFLY" .. maskId, areas[3].pm_patch)
            assert.are.same({ { index = 3, panel = "manualRemove" } }, calls.develop.selections)
            assert.are.same({ { spotType = "heal_patchmatch", generative = true } }, calls.develop.conversions)
            assert.are.same({ converted = true }, reply.data.generative)
            assert.are.same(areas[3], reply.data.params)
            assert.are.equal(maskId, reply.data.spot_id)
            assertDevelopRestored(calls, reply)
        end
    )

    for _, case in ipairs({
        {
            what = "a list without the confirmed MaskID",
            listedSpots = function(listed)
                listed[3].Masks[1].MaskID = "OTHER"
                return listed
            end,
            names = "at 0 indices",
        },
        {
            what = "a list holding the confirmed MaskID twice",
            listedSpots = function(listed)
                listed[2].Masks[1].MaskID = listed[3].Masks[1].MaskID
                return listed
            end,
            names = "at 2 indices",
        },
    }) do
        it("generative_refuses_without_a_unique_mask_id: " .. case.what, function()
            local handler, store, calls = generativeSetup({ listedSpots = case.listedSpots })

            local class, reply = helper.outcomeOf(function(context) return handler.create(GENERATIVE, context) end)

            assertNotConverted(store, calls, class, reply, case.names)
            assert.are.same({}, calls.develop.selections)
            assertDevelopRestored(calls, reply)
        end)
    end

    it("generative_checks_the_selected_mask_id_before_converting: an unrestored selection is a warning", function()
        local handler, store, calls = generativeSetup({ shownSelection = 2, tool = "dust" })

        local class, reply = helper.outcomeOf(function(context) return handler.create(GENERATIVE, context) end)

        assert.are.equal("answered", class, tostring(reply))
        assert.are.same({
            converted = false,
            reason = "Develop's selected spot shows MaskID "
                .. CLICKED_SPOTS[2].Masks[1].MaskID
                .. ", not "
                .. store.settings.RetouchAreas[3].Masks[1].MaskID,
        }, reply.data.generative)
        assert.are.same({}, calls.develop.conversions)
        assert.are.equal(3, calls.develop.selected)
        local warnings = table.concat(reply.warnings or {}, "\n")
        assert.is_truthy(
            warnings:find(
                "Could not restore Remove tool state: no spot was selected before the call, but Lightroom keeps spot 3",
                1,
                true
            ),
            warnings
        )
    end)

    it("generative_checks_the_selected_mask_id_before_converting: two Removes, another selected", function()
        local handler, store, calls = generativeSetup({ shownSelection = 2 })

        local class, reply = helper.outcomeOf(function(context) return handler.create(GENERATIVE, context) end)

        assert.are.equal("heal_patchmatch", CLICKED_SPOTS[2].SpotType)
        assertNotConverted(store, calls, class, reply, CLICKED_SPOTS[2].Masks[1].MaskID)
        assert.are.same({ { index = 3, panel = "manualRemove" } }, calls.develop.selections)
        assertDevelopRestored(calls, reply)
    end)

    for _, case in ipairs({
        { what = "a selection Develop shows at once", shown = {} },
        { what = "a selection Develop shows after another spot", shown = { 2, 2, 2 } },
        { what = "a selection that leaves the spot once", shown = { 3, 3, 2 } },
    }) do
        it("generative_waits_for_a_steady_selection_before_converting: " .. case.what, function()
            local handler, store, calls = generativeSetup()
            local controller = import "LrDevelopController"
            local reads, sentAt = {}, nil
            controller.getSelectedSpotParams = function()
                local shown = case.shown[#reads + 1] or calls.develop.selected
                local spot = Store.clone(store.settings.RetouchAreas[shown])
                if sentAt == nil then reads[#reads + 1] = { at = helper.clock, maskId = spot.Masks[1].MaskID } end
                return spot
            end
            local convert = controller.setSelectedSpotType
            controller.setSelectedSpotType = function(...)
                sentAt = helper.clock
                return convert(...)
            end

            local class, reply = helper.outcomeOf(function(context) return handler.create(GENERATIVE, context) end)

            assert.are.equal("answered", class, tostring(reply))
            assert.are.same({ converted = true }, reply.data.generative)
            local maskId = store.settings.RetouchAreas[3].Masks[1].MaskID
            local since
            for _, read in ipairs(reads) do
                since = read.maskId == maskId and (since or read.at) or nil
            end
            assert.is_not_nil(since)
            assert.is_true(sentAt - since >= 1, string.format("held %.2f s before the send", sentAt - since))
        end)
    end

    it(
        "generative_waits_for_a_steady_selection_before_converting: a selection that never holds sends nothing",
        function()
            local handler, store, calls = generativeSetup()
            local controller = import "LrDevelopController"
            local reads = 0
            controller.getSelectedSpotParams = function()
                reads = reads + 1
                return Store.clone(store.settings.RetouchAreas[reads % 2 == 1 and 3 or 2])
            end

            local class, reply = helper.outcomeOf(function(context) return handler.create(GENERATIVE, context) end)

            assertNotConverted(
                store,
                calls,
                class,
                reply,
                "Develop did not keep the spot with MaskID " .. store.settings.RetouchAreas[3].Masks[1].MaskID
            )
        end
    )

    it("generative_polls_the_conversion_at_the_probe_cadence: one saved read every 0.25 s", function()
        local handler, store, calls, photo = generativeSetup()
        local controller = import "LrDevelopController"
        local convert, sentAt, landed = controller.setSelectedSpotType, nil, false
        local reads = {}
        controller.setSelectedSpotType = function(spotType, generative)
            sentAt = helper.clock
            calls.land = function() return convert(spotType, generative) end
        end
        local read = photo.getDevelopSettings
        photo.getDevelopSettings = function(...)
            if sentAt and not landed then
                reads[#reads + 1] = helper.clock
                if helper.clock - sentAt >= 1 then
                    landed = true
                    calls.land()
                end
            end
            return read(...)
        end

        local class, reply = helper.outcomeOf(function(context) return handler.create(GENERATIVE, context) end)

        assert.are.equal("answered", class, tostring(reply))
        assert.are.same({ converted = true }, reply.data.generative)
        assert.are.equal("firefly", store.settings.RetouchAreas[3].fill_method)
        assert.is_true(#reads > 2, tostring(#reads))
        for index = 2, #reads do
            near(0.25, reads[index] - reads[index - 1])
        end
    end)

    it("generative_stops_before_the_conversion_are_done_for_the_remove: Remove does not open", function()
        local handler, store, calls = generativeSetup({ removeDoesNotOpen = true })

        local class, reply = helper.outcomeOf(function(context) return handler.create(GENERATIVE, context) end)

        assertNotConverted(store, calls, class, reply, "Lightroom did not open Remove")
    end)

    it("generative_stops_before_the_conversion_are_done_for_the_remove: a call cancelled while Remove opens", function()
        local handler, store, calls = generativeSetup()
        local context = helper.requestContext()
        local controller = import "LrDevelopController"
        local open = controller.goToRemove
        controller.goToRemove = function(...)
            context.cancelled = true
            return open(...)
        end

        local class, reply = helper.outcomeOf(function(given) return handler.create(GENERATIVE, given) end, context)

        assertNotConverted(store, calls, class, reply, "cancelled before the generative conversion was sent")
    end)

    it("generative_stops_before_the_conversion_are_done_for_the_remove: a Lightroom without the switch", function()
        local handler, store, calls = generativeSetup({ noConversionFunction = true })

        local class, reply = helper.outcomeOf(function(context) return handler.create(GENERATIVE, context) end)

        assertNotConverted(store, calls, class, reply, "LrDevelopController.setSelectedSpotType")
    end)

    it(
        "generative_remove_converts_the_confirmed_spot: a switch that raises after converting is decided by the saved read",
        function()
            local handler, store, calls = generativeSetup({ conversionRaises = true })

            local class, reply = helper.outcomeOf(function(context) return handler.create(GENERATIVE, context) end)

            assert.are.equal("answered", class, tostring(reply))
            assert.are.same({ converted = true }, reply.data.generative)
            assert.are.equal("firefly", store.settings.RetouchAreas[3].fill_method)
            assert.are.equal(1, #calls.develop.conversions)
        end
    )

    local DNG_KINDS = {
        {
            what = "a Nikon LS-5000 colour scan",
            raw = { bitDepth = 16 },
            formatted = { cameraMake = "Nikon", cameraModel = "LS-5000" },
        },
        {
            what = "a Plustek OpticFilm 8200i SilverFast scan",
            raw = { bitDepth = 16 },
            formatted = {
                cameraMake = "Plustek",
                cameraModel = "OpticFilm 8200i",
                software = "SilverFast 8.8.0 r24 (Oct 29 2020)  30c8121 29.10.",
            },
        },
        {
            what = "a Plustek OpticFilm 8100 SilverFast scan",
            raw = { bitDepth = 16 },
            formatted = {
                cameraMake = "Plustek",
                cameraModel = "OpticFilm 8100",
                software = "SilverFast 8.8.0 r15 (Feb 28 2019)  1fa95fd 28.02.",
            },
        },
        {
            what = "a Canon EOS R7 raw Lightroom exported as DNG",
            raw = { bitDepth = 15 },
            formatted = {
                cameraMake = "Canon",
                cameraModel = "Canon EOS R7",
                isoSpeedRating = "ISO 2000",
                exposure = "¹⁄₆₄₀ sec at ƒ / 8,0",
                lens = "RF100-400mm F5.6-8 IS USM",
                software = "Adobe Photoshop Lightroom Classic 16.0.1 (Macintosh)",
            },
            dropsDerivedRows = true,
        },
        {
            what = "a Nikon D80 mosaic DNG",
            raw = { bitDepth = 10 },
            formatted = {
                cameraMake = "Nikon",
                cameraModel = "NIKON D80",
                isoSpeedRating = "ISO 400",
                exposure = "¹⁄₂₅₀ sec at ƒ / 8,0",
                lens = "18.0-55.0 mm f/3.5-5.6",
                software = "Adobe Photoshop Lightroom 3.4",
            },
        },
        {
            what = "a lossy Canon EOS 5D Mark III DNG Converter file",
            raw = { bitDepth = 8 },
            formatted = {
                cameraMake = "Canon",
                cameraModel = "Canon EOS 5D Mark III",
                isoSpeedRating = "ISO 200",
                exposure = "¹⁄₁₂₅ sec at ƒ / 2,8",
                lens = "EF70-200mm f/2.8L IS II USM",
                software = "Adobe DNG Converter 9.8 (Windows)",
            },
        },
        {
            what = "a DNG Lightroom made from a Nikon D3300 JPEG",
            raw = { bitDepth = 8 },
            formatted = {
                cameraMake = "Nikon",
                cameraModel = "NIKON D3300",
                isoSpeedRating = "ISO 800",
                exposure = "¹⁄₁₆₀ sec at ƒ / 6,3",
                lens = "70.0-300.0 mm f/4.5-6.3",
                software = "Adobe Photoshop Lightroom Classic 16.0.1 (Macintosh)",
            },
        },
        { what = "a DNG without kind metadata", raw = {}, formatted = {} },
    }

    for _, kind in ipairs(DNG_KINDS) do
        for _, operation in ipairs({ { name = "heal", args = HEAL }, { name = "remove", args = REMOVE } }) do
            it("serves_spots_on_a_dng_as_on_raw: a " .. operation.name .. " on " .. kind.what, function()
                local handler, store = spotSetup({ fileFormat = "DNG", raw = kind.raw, formatted = kind.formatted })

                local class, reply = helper.outcomeOf(
                    function(context) return handler.create(operation.args, context) end
                )

                assert.are.equal("answered", class, tostring(reply))
                assert.are.equal(1, #store.spotWrites)
                assert.are.equal(1, #store.settings.RetouchAreas)
                assert.are.equal("SPOT-1", reply.data.params.Masks[1].MaskID)
                assert.are.equal("SPOT-1", reply.data.spot_id)
            end)
        end

        it("serves_spots_on_a_dng_as_on_raw: a generative remove on " .. kind.what, function()
            local handler, store, calls = generativeSetup({
                fileFormat = "DNG",
                raw = kind.raw,
                formatted = kind.formatted,
                conversionChanges = kind.dropsDerivedRows
                        and function(converted) converted.settings.RetouchInfo = nil end
                    or nil,
            })

            local class, reply = helper.outcomeOf(function(context) return handler.create(GENERATIVE, context) end)

            assert.are.equal("answered", class, tostring(reply))
            assert.are.same({ converted = true }, reply.data.generative)
            assert.are.equal("firefly", store.settings.RetouchAreas[3].fill_method)
            assert.are.equal(1, #calls.develop.conversions)
        end)
    end

    it("generative_remove_converts_the_confirmed_spot: derived rows Lightroom drops on the conversion", function()
        local handler, store, calls = generativeSetup({
            conversionChanges = function(converted) converted.settings.RetouchInfo = nil end,
        })

        local class, reply = helper.outcomeOf(function(context) return handler.create(GENERATIVE, context) end)

        assert.are.equal("answered", class, tostring(reply))
        assert.are.same({ converted = true }, reply.data.generative)
        assert.are.same(CLICKED_SPOTS[1], store.settings.RetouchAreas[1])
        assert.are.same(CLICKED_SPOTS[2], store.settings.RetouchAreas[2])
        assert.is_nil(store.settings.RetouchInfo)
        assert.are.equal(1, #calls.develop.conversions)
    end)

    it(
        "generative_remove_converts_the_confirmed_spot: earlier derived rows Lightroom rewrites with the same geometry",
        function()
            local handler, store, calls = generativeSetup({
                conversionChanges = function(converted)
                    local rows = converted.settings.RetouchInfo
                    rows[1].Method, rows[1].sourceX, rows[1].sourceY = "poisson", 0, 0
                    rows[2].sourceState = "sourceSetExplicitly"
                end,
            })

            local class, reply = helper.outcomeOf(function(context) return handler.create(GENERATIVE, context) end)

            assert.are.equal("answered", class, tostring(reply))
            assert.are.same({ converted = true }, reply.data.generative)
            assert.are.same(CLICKED_SPOTS[1], store.settings.RetouchAreas[1])
            assert.are.same(CLICKED_SPOTS[2], store.settings.RetouchAreas[2])
            assert.are.equal(1, #calls.develop.conversions)
        end
    )

    for _, case in ipairs({
        { what = "spot 2 selected gets spot 2 back", selected = 2, restored = 2 },
        {
            what = "a refused reselection of spot 2 is a restore warning",
            selected = 2,
            refuseReselect = true,
            restored = 3,
            warns = "spot 2 (MaskID "
                .. CLICKED_SPOTS[2].Masks[1].MaskID
                .. ") was not selected again; Lightroom"
                .. " shows spot 3 (MaskID SPOT-1) selected",
        },
        {
            what = "no spot selected keeps the converted spot selected, with a restore warning",
            restored = 3,
            warns = "no spot was selected before the call, but Lightroom keeps spot 3 (MaskID SPOT-1) selected",
        },
    }) do
        it("generative_remove_converts_the_confirmed_spot: in an open Remove tool, " .. case.what, function()
            local handler, _, calls = generativeSetup({
                tool = "dust",
                selected = case.selected,
                refuseReselect = case.refuseReselect,
            })

            local class, reply = helper.outcomeOf(function(context) return handler.create(GENERATIVE, context) end)

            assert.are.equal("answered", class, tostring(reply))
            assert.are.same({ converted = true }, reply.data.generative)
            assert.are.equal("dust", calls.develop.tool)
            assert.are.equal(case.restored, calls.develop.selected)
            local warnings = table.concat(reply.warnings or {}, "\n")
            if case.warns then
                assert.is_truthy(
                    warnings:find("Could not restore Remove tool state: " .. case.warns, 1, true),
                    warnings
                )
            else
                assert.is_nil(warnings:find("restore", 1, true), warnings)
            end
        end)
    end

    it(
        "generative_remove_converts_the_confirmed_spot: a photo switch before the selection restore sends nothing to the other photo",
        function()
            local handler, store, calls = generativeSetup({
                tool = "dust",
                selected = 2,
                switchAfterConversion = true,
                secondPhoto = Store.clone(CLICKED_SPOTS),
            })

            local class, reply = helper.outcomeOf(function(context) return handler.create(GENERATIVE, context) end)

            assert.are.equal("answered", class, tostring(reply))
            assert.are.same({ converted = true }, reply.data.generative)
            assert.are.equal("firefly", store.settings.RetouchAreas[3].fill_method)
            assert.are.same({ { index = 3, panel = "manualRemove" } }, calls.develop.selections)
            local warnings = table.concat(reply.warnings or {}, "\n")
            assert.is_truthy(
                warnings:find("Could not restore Remove tool state: another photo became active", 1, true),
                warnings
            )
        end
    )

    local function blipsEarlierSpotOnce(photo, calls)
        local read, blipped = photo.getDevelopSettings, false
        photo.getDevelopSettings = function(...)
            local settings = read(...)
            if #calls.develop.conversions == 1 and not blipped then
                blipped = true
                settings.RetouchAreas[1].Opacity = 0.5
            end
            return settings
        end
    end

    for _, case in ipairs({
        {
            what = "a conversion Lightroom never shows",
            opts = { conversionResult = {} },
            names = "fill_method reads nil",
            shows = "at index 3 with fill_method nil",
        },
        {
            what = "a new patch without firefly",
            opts = { conversionResult = { pm_patch = "OTHER" } },
            names = "fill_method reads nil",
            shows = "at index 3 with fill_method nil",
        },
        {
            what = "firefly with the confirmed patch",
            opts = { conversionResult = { fill_method = "firefly" } },
            names = "patch has not changed",
            shows = "at index 3 with fill_method firefly",
        },
        {
            what = "a conversion that changes another spot",
            opts = {
                conversionChanges = function(store) store.settings.RetouchAreas[1].Opacity = 0.5 end,
            },
            names = "RetouchAreas[1]",
            shows = "at index 3 with fill_method firefly",
        },
        {
            what = "a conversion that moves an earlier derived row",
            opts = {
                conversionChanges = function(store) store.settings.RetouchInfo[2].radius = 0.05 end,
            },
            names = "Lightroom changed the earlier RetouchInfo[2]: radius (was 0.045931, now 0.05)",
            shows = "at index 3 with fill_method firefly",
        },
        {
            what = "a conversion that gives an earlier derived row another type",
            opts = {
                conversionChanges = function(store)
                    store.settings.RetouchInfo[1].spotType = "clone"
                    store.settings.RetouchInfo[1].sourceX = 0.6
                end,
            },
            names = "Lightroom changed the earlier RetouchInfo[1]: sourceX (was 0.498, now 0.6), spotType (was heal,"
                .. " now clone)",
            shows = "at index 3 with fill_method firefly",
        },
        {
            what = "another spot changed at one read and back",
            blip = true,
            names = "RetouchAreas[1]",
            shows = "at index 3 with fill_method firefly",
        },
        {
            what = "a conversion that gives the spot another MaskID",
            opts = {
                conversionChanges = function(store) store.settings.RetouchAreas[3].Masks[1].MaskID = "RENAMED" end,
            },
            names = "does not show the spot",
            shows = "shows no spot with MaskID",
        },
        {
            what = "a switch that raises and converts nothing",
            opts = { conversionResult = {}, conversionRaises = true },
            names = "setSelectedSpotType raised: the switch failed",
            shows = "at index 3 with fill_method nil",
        },
    }) do
        it("an_unsettled_conversion_is_unknown: " .. case.what, function()
            local handler, store, calls, photo = generativeSetup(case.opts)
            if case.blip then blipsEarlierSpotOnce(photo, calls) end

            local class, reply = helper.outcomeOf(function(context) return handler.create(GENERATIVE, context) end)

            assert.are.equal("unknown", class, tostring(reply))
            assert.is_truthy(reply:find(calls.develop.confirmedId, 1, true), reply)
            assert.is_truthy(reply:find(case.names, 1, true), reply)
            assert.is_truthy(reply:find("the last saved read shows", 1, true), reply)
            assert.is_truthy(reply:find(case.shows, 1, true), reply)
            assert.is_truthy(reply:find("no restore was attempted", 1, true), reply)
            assert.are.equal(1, #calls.develop.conversions)
            assert.are.equal(1, #store.spotWrites)
            assert.are.same({ "develop", "library" }, calls.modules)
            assert.are.equal("loupe", calls.develop.tool)
        end)
    end

    local function withFirstMask(mask)
        local spots = Store.clone(CLICKED_SPOTS)
        mask.MaskID = CLICKED_SPOTS[1].Masks[1].MaskID
        spots[1].Masks = { mask }
        return spots
    end
    local rowlessInfo = { Store.clone(CLICKED_INFO[2]) }

    for _, earlier in ipairs({
        {
            what = "a brushed earlier spot",
            spots = withFirstMask({
                What = "Mask/Paint",
                MaskValue = 1,
                Radius = 0.05,
                Flow = 1,
                CenterWeight = 0,
                Dabs = { "d 0.350000 0.450000", "d 0.360000 0.450000" },
            }),
        },
        {
            what = "an oval earlier spot",
            spots = withFirstMask({ What = "Mask/Ellipse", X = 0.35, Y = 0.45, SizeX = 0.04, SizeY = 0.06 }),
        },
    }) do
        for _, case in ipairs({
            { what = "an untouched row" },
            {
                what = "a row Lightroom rewrites at the same geometry",
                changes = function(row)
                    row.sourceState, row.seed = "sourceSetExplicitly", 1
                end,
            },
        }) do
            it(
                "generative_remove_converts_the_confirmed_spot: "
                    .. earlier.what
                    .. " before a clicked one, "
                    .. case.what,
                function()
                    local handler, store, calls = generativeSetup({
                        spots = earlier.spots,
                        retouchInfo = rowlessInfo,
                        conversionChanges = case.changes
                            and function(converted) case.changes(converted.settings.RetouchInfo[1]) end,
                    })

                    local class, reply = helper.outcomeOf(
                        function(context) return handler.create(GENERATIVE, context) end
                    )

                    assert.are.equal("answered", class, tostring(reply))
                    assert.are.same({ converted = true }, reply.data.generative)
                    assert.are.same(earlier.spots[1], store.settings.RetouchAreas[1])
                    assert.are.same(earlier.spots[2], store.settings.RetouchAreas[2])
                    assert.are.equal(2, #store.settings.RetouchInfo)
                    assert.are.equal(1, #calls.develop.conversions)
                end
            )
        end

        it("an_unsettled_conversion_is_unknown: " .. earlier.what .. " before a clicked one whose row moves", function()
            local handler, _, calls = generativeSetup({
                spots = earlier.spots,
                retouchInfo = rowlessInfo,
                conversionChanges = function(converted) converted.settings.RetouchInfo[1].radius = 0.05 end,
            })

            local class, reply = helper.outcomeOf(function(context) return handler.create(GENERATIVE, context) end)

            assert.are.equal("unknown", class, tostring(reply))
            assert.is_truthy(reply:find(calls.develop.confirmedId, 1, true), reply)
            assert.is_truthy(
                reply:find("Lightroom changed the earlier RetouchInfo[1]: radius (was 0.045931, now 0.05)", 1, true),
                reply
            )
            assert.is_truthy(reply:find("at index 3 with fill_method firefly", 1, true), reply)
            assert.are.equal(1, #calls.develop.conversions)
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

    it("cannot prove an empty restore with unavailable collateral", function()
        local handler, store = spotSetup({ computeProcesses = false })
        store.settings.IncrementalTint = -999999
        local class, message = stoppedOf(handler, REMOVE)
        assert.are.equal("unknown", class, message)
        assert.matches("IncrementalTint", message)
        assert.are.equal(1, #store.nativeWrites)
    end)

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

    it("heal_judges_the_read_after_its_freshness_answer: an earlier spot moved during the query is not done", function()
        local seen = { asked = 0 }
        local handler, store = spotSetup({
            spots = fixedSpots,
            retouchInfo = fixedInfo,
            aiState = {
                answer = function()
                    seen.asked = seen.asked + 1
                    if seen.asked == 2 then
                        seen.store.settings.RetouchAreas[1].SourceX = 0.470117
                        seen.store.settings.RetouchInfo[1].sourceX = 0.470117
                    end
                    return false
                end,
            },
        })
        seen.store = store

        local class, message = stoppedOf(handler, HEAL)

        assert.are.equal("unknown", class, message)
        assert.is_truthy(message:find("changed the earlier RetouchAreas[1]", 1, true), message)
        assert.is_truthy(message:find("changed the earlier RetouchInfo[1]", 1, true), message)
        assert.are.same({ RetouchAreas = fixedSpots, RetouchInfo = fixedInfo }, store.spotWrites[2])
    end)

    for _, case in ipairs({
        {
            what = "a Heal whose write lost an earlier derived row",
            args = HEAL,
            opts = {
                transformSpotInfo = function(info, write)
                    if write == 1 then table.remove(info, 1) end
                    return info
                end,
            },
            names = "changed the earlier RetouchInfo[1]",
        },
        {
            what = "a Remove whose write moved an earlier spot and shows no new one",
            args = REMOVE,
            opts = {
                resolved = true,
                transformSpots = function(stored, write)
                    if write == 1 then
                        table.remove(stored)
                        stored[1].Opacity = 0.5
                    end
                    return stored
                end,
            },
            names = "changed the earlier RetouchAreas[1]",
        },
    }) do
        it("earlier_spot_changes_are_named_whatever_the_new_spot_shows: " .. case.what, function()
            local opts = Store.clone(case.opts)
            opts.spots, opts.retouchInfo = fixedSpots, fixedInfo
            local handler = spotSetup(opts)

            local message = helper.unknownOf(run(handler, case.args))

            assert.is_truthy(message:find(case.names, 1, true), message)
        end)
    end

    local function movedEarlierSpot(current)
        current.settings.RetouchAreas[1].SourceX = 0.470117
        current.settings.RetouchInfo[1].sourceX = 0.470117
    end

    it("heal_is_unknown_while_a_mask_computes: a current photo with a mask pending through the wait", function()
        local seen = { asked = 0 }
        local handler, store = spotSetup({
            entries = computedSubject(),
            aiState = {
                answer = function()
                    seen.asked = seen.asked + 1
                    if seen.asked == 2 then seen.store.entries[1].CorrectionMasks[1].MaskDigest = nil end
                    return false
                end,
            },
        })
        seen.store = store

        local message = helper.unknownOf(run(handler, HEAL))

        assert.is_truthy(message:find("an AI mask was still computing", 1, true), message)
        assert.is_truthy(message:find("Do not write to this photo", 1, true), message)
        assert.are.equal(1, #store.spotWrites)
    end)

    for _, case in ipairs({
        { what = "an AI mask that never finishes keeps the photo as it is", settlesAt = nil },
        { what = "an AI mask that finishes lets the restore run", settlesAt = 5 },
    }) do
        it("heal_writes_nothing_while_a_mask_computes: " .. case.what, function()
            local seen = { asked = 0 }
            local handler, store = spotSetup({
                spots = fixedSpots,
                retouchInfo = fixedInfo,
                entries = computedSubject(),
                aiState = {
                    answer = function()
                        seen.asked = seen.asked + 1
                        local subject = seen.store.entries[1].CorrectionMasks[1]
                        if seen.asked == 2 then
                            movedEarlierSpot(seen.store)
                            subject.MaskDigest = nil
                        elseif seen.asked == case.settlesAt then
                            subject.MaskDigest = Store.DIGEST
                        end
                        return false
                    end,
                },
            })
            seen.store = store

            local message = helper.unknownOf(run(handler, HEAL))

            assert.is_truthy(message:find("changed the earlier RetouchAreas[1]", 1, true), message)
            if case.settlesAt then
                assert.are.equal(2, #store.spotWrites)
            else
                assert.are.equal(1, #store.spotWrites)
                assert.is_truthy(message:find("Do not write to this photo", 1, true), message)
            end
        end)
    end

    for _, case in ipairs({
        {
            what = "landing reads that fail after an earlier derived row was lost",
            opts = {
                spotEchoReads = 0,
                landingReadsFailAfter = 1,
                transformSpotInfo = function(info, write)
                    if write == 1 then table.remove(info, 1) end
                    return info
                end,
            },
            names = { "changed the earlier RetouchInfo[1]", "could not be read back" },
            writes = 1,
        },
        {
            what = "an Update that never settles after a sample showed a moved earlier spot",
            outdatedFrom = 2,
            names = { "changed the earlier RetouchAreas[1]", "Do not write to this photo" },
            writes = 1,
        },
    }) do
        it("earlier_spot_changes_survive_later_reads: " .. case.what, function()
            local opts = Store.clone(case.opts or {})
            opts.spots, opts.retouchInfo = fixedSpots, fixedInfo
            local seen = { asked = 0 }
            if case.outdatedFrom then
                opts.aiState = {
                    answer = function()
                        seen.asked = seen.asked + 1
                        if seen.asked == case.outdatedFrom then movedEarlierSpot(seen.store) end
                        return seen.asked >= case.outdatedFrom
                    end,
                }
            end
            local handler, store = spotSetup(opts)
            seen.store = store

            local message = helper.unknownOf(run(handler, HEAL))

            for _, name in ipairs(case.names) do
                assert.is_truthy(message:find(name, 1, true), message)
            end
            assert.are.equal(case.writes, #store.spotWrites)
        end)
    end

    local function pendingAndMoved(seen, asked, moved)
        local subject = seen.store.entries[1].CorrectionMasks[1]
        if asked == 2 then
            for index = 1, moved do
                seen.store.settings.RetouchAreas[index].SourceX = 0.470117
            end
            seen.store.settings.RetouchInfo[1].sourceX = 0.470117
            subject.MaskDigest = nil
        end
        return subject
    end

    local sevenSpots = {}
    for index = 1, 7 do
        sevenSpots[index] = Store.clone(fixedSpots[1])
        sevenSpots[index].Masks[1].MaskID = "SEVEN-" .. index
    end

    for _, case in ipairs({
        {
            what = "an Update gate refused after a pending sample writes nothing back",
            answer = function(seen, asked)
                pendingAndMoved(seen, asked, 1)
                return asked >= 3
            end,
            computeGateAborts = true,
            names = { "changed the earlier RetouchAreas[1]", "Do not write to this photo" },
            writes = 1,
        },
        {
            what = "a change that reverts before the settled sample is still unknown",
            answer = function(seen, asked)
                local subject = pendingAndMoved(seen, asked, 1)
                if asked == 3 then
                    seen.store.settings.RetouchAreas[1].SourceX = fixedSpots[1].SourceX
                    seen.store.settings.RetouchInfo[1].sourceX = fixedInfo[1].sourceX
                    subject.MaskDigest = Store.DIGEST
                end
                return false
            end,
            names = { "changed the earlier RetouchAreas[1]", "changed the earlier RetouchInfo[1]" },
            writes = 2,
        },
        {
            what = "a Heal sample whose saved read fails keeps the changes beside the cause",
            answer = function(seen, asked)
                pendingAndMoved(seen, asked, 1)
                return false
            end,
            landingReadsFailAfter = 3,
            names = { "changed the earlier RetouchAreas[1]", "Lightroom returned no saved settings" },
            writes = 1,
        },
        {
            what = "seven changed spots are all named",
            spots = sevenSpots,
            answer = function(seen, asked)
                pendingAndMoved(seen, asked, 7)
                return false
            end,
            names = { "changed the earlier RetouchAreas[1]", "changed the earlier RetouchAreas[7]", "RetouchInfo[1]" },
            writes = 1,
        },
    }) do
        it("observed_spot_changes_decide_and_nothing_is_restored_while_a_mask_computes: " .. case.what, function()
            local seen = { asked = 0 }
            local spots = case.spots or fixedSpots
            local handler, store = spotSetup({
                spots = spots,
                retouchInfo = not case.spots and fixedInfo or nil,
                entries = computedSubject(),
                landingReadsFailAfter = case.landingReadsFailAfter,
                gateHook = case.computeGateAborts and function(gate) return gate == 2 and "aborted" or nil end,
                aiState = {
                    answer = function()
                        seen.asked = seen.asked + 1
                        return case.answer(seen, seen.asked)
                    end,
                },
            })
            seen.store = store

            local message = helper.unknownOf(run(handler, HEAL))

            for _, name in ipairs(case.names) do
                assert.is_truthy(message:find(name, 1, true), message)
            end
            assert.is_nil(message:find("more;", 1, true), message)
            assert.are.equal(case.writes, #store.spotWrites)
        end)
    end

    for _, case in ipairs({
        {
            what = "a Remove's 107 s path, with the restore's wait for a computing mask, refuses 106 s",
            args = REMOVE,
            budget = 106,
            refused = true,
        },
        { what = "a Remove's 107 s path takes 108 s", args = REMOVE, budget = 108 },
        {
            what = "a Heal's 137 s path, with its own wait for a pending mask, refuses 136 s",
            args = HEAL,
            budget = 136,
            refused = true,
        },
        { what = "a Heal's 137 s path takes 138 s", args = HEAL, budget = 138 },
        {
            what = "a generative Remove's 159 s path, with the selection's and the conversion's waits and restores,"
                .. " refuses 158 s",
            args = GENERATIVE,
            budget = 158,
            refused = true,
        },
        { what = "a generative Remove's 159 s path takes 160 s", args = GENERATIVE, budget = 160 },
    }) do
        it("reserve_covers_the_longest_path_of_each_route: " .. case.what, function()
            local handler, store = spotSetup()

            local class, reply = helper.outcomeOf(
                function(context) return handler.create(case.args, context) end,
                helper.requestContext(case.budget)
            )

            if case.refused then
                assert.are.equal("failed", class, tostring(reply))
                assert.is_truthy(tostring(reply):find("too little time is left", 1, true), tostring(reply))
                assert.are.equal(0, #store.spotWrites)
            else
                assert.are.equal("answered", class, tostring(reply))
                assert.are.equal(1, #store.spotWrites)
            end
        end)
    end

    for _, case in ipairs({
        { what = "on a photo without spots", earlier = {}, info = {} },
        { what = "beside a fixed-source Heal and a clicked Remove", earlier = fixedSpots, info = fixedInfo },
        { what = "beside a clicked Remove, whose source Lightroom computes", earlier = removeOnly, info = removeInfo },
    }) do
        it("heal_lands_through_the_native_write: " .. case.what, function()
            local spots = #case.earlier > 0 and case.earlier or nil
            local handler, store, calls, photo = spotSetup({ spots = spots, retouchInfo = spots and case.info })
            local context = helper.requestContext()

            local class, reply = helper.outcomeOf(function() return handler.create(HEAL, context) end, context)

            assert.are.equal("answered", class, tostring(reply))
            local count = #case.earlier + 1
            assert.are.same({ store.spotWrites[1] }, store.nativeWrites)
            assert.are.same({ "Create Heal Spot" }, context.ledger:live())
            assert.are.equal(0, calls.updateAI)
            assert.is_false(photo:needsUpdateAISettings())
            local areas, info = store.settings.RetouchAreas, store.settings.RetouchInfo
            assert.are.equal(count, #areas)
            assert.are.equal(count, #info)
            for index = 1, #case.earlier do
                assert.are.same(case.earlier[index], areas[index])
                assert.are.same(case.info[index], info[index])
            end
            assert.is_string(areas[count].Masks[1].MaskID)
            assert.are.equal("heal", info[count].spotType)
            near(areas[count].Masks[1].X, info[count].centerX)
            assert.are.same(areas[count], reply.data.params)
            assert.are.equal(areas[count].Masks[1].MaskID, reply.data.spot_id)
            assert.is_nil(reply.data.left_on_photo)
        end)
    end

    local cloneSpot = Store.clone(fixedSpots[1])
    cloneSpot.SpotType, cloneSpot.spotType = "clone", "clone"
    cloneSpot.SourceState, cloneSpot.sourceState = "sourceAutoComputed", "sourceAutoComputed"
    for _, case in ipairs({
        {
            what = "Lightroom's clicked spots",
            spots = CLICKED_SPOTS,
            info = CLICKED_INFO,
            names = "(spot_id 64CE5619-A423-48C0-B84D-0337C121CDF4)",
        },
        {
            what = "clicked spots Lightroom has not derived yet",
            spots = CLICKED_SPOTS,
            info = false,
            names = "(spot_id 64CE5619",
        },
        {
            what = "a spot without an id",
            spots = unnamed,
            info = CLICKED_INFO,
            names = "(the spot without a spot_id at position 1)",
        },
        { what = "an automatic-source Clone", spots = { removeOnly[1], cloneSpot }, names = "(spot_id 64CE5619" },
        {
            what = "automatic-source spots made while the call waited for the catalog",
            gateSpots = true,
            names = "(spot_id 64CE5619",
        },
    }) do
        it("heal_refuses_a_photo_with_an_auto_source_spot: " .. case.what, function()
            local handler, store = spotSetup({
                spots = case.spots,
                retouchInfo = case.info,
                gateHook = case.gateSpots and function(gate, current)
                    if gate == 1 then
                        current.settings.RetouchAreas = Store.clone(CLICKED_SPOTS)
                        current.settings.RetouchInfo = Store.clone(CLICKED_INFO)
                    end
                end,
            })

            local message = helper.failedOf(run(handler, HEAL))

            assert.is_truthy(message:find("automatic source", 1, true), message)
            assert.is_truthy(message:find(case.names, 1, true), message)
            assert.are.equal(0, #store.spotWrites)
        end)
    end

    for _, case in ipairs({
        {
            what = "a native write that moves an earlier spot's source",
            opts = {
                transformSpots = function(stored, write)
                    if write == 1 then stored[1].SourceX = 0.470117 end
                    return stored
                end,
            },
            names = "changed the earlier RetouchAreas[1]",
            restored = true,
        },
        {
            what = "a native write that raises after submission",
            opts = { nativeRaises = true },
            names = "the native write raised",
        },
    }) do
        it("heal_is_unknown_when_an_earlier_spot_changed: " .. case.what, function()
            local opts = Store.clone(case.opts)
            opts.spots, opts.retouchInfo = fixedSpots, fixedInfo
            local handler, store = spotSetup(opts)

            local class, message = stoppedOf(handler, HEAL)

            assert.are.equal("unknown", class, message)
            assert.is_truthy(message:find(case.names, 1, true), message)
            assert.is_nil(message:find("rejected", 1, true), message)
            local written = message:find("written before this stopped:", 1, true)
            assert.is_truthy(written and message:find("Create Heal Spot", written, true), message)
            assert.are.equal(1, #store.nativeWrites)
            if case.restored then
                assert.are.same({ RetouchAreas = fixedSpots, RetouchInfo = fixedInfo }, store.spotWrites[2])
                assert.are.same(fixedSpots, store.settings.RetouchAreas)
            else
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

describe("spots by id in the saved settings", function()
    local autoClone = Store.clone(CLICKED_SPOTS[1])
    autoClone.SpotType, autoClone.spotType = "clone", "clone"
    autoClone.Masks[1].MaskID, autoClone.Masks[1].X, autoClone.centerX = "AUTO-CLONE", 0.8, 0.8
    local explicitHeal = Store.clone(fixedSpots[1])
    explicitHeal.Masks[1].MaskID, explicitHeal.Masks[1].X, explicitHeal.centerX = "EXPLICIT-HEAL", 0.4, 0.4
    local FIXTURE = { CLICKED_SPOTS[1], CLICKED_SPOTS[2], autoClone, explicitHeal }
    local REMOVE_ID = CLICKED_SPOTS[2].Masks[1].MaskID

    local function editSetup(opts)
        opts = opts or {}
        opts.spots = opts.spots or Store.clone(FIXTURE)
        return spotSetup(opts)
    end

    local function edited(handler, method, args)
        local context = helper.requestContext()
        local class, reply = helper.outcomeOf(function() return handler[method](args, context) end, context)
        return class, reply, context.ledger:live()
    end

    local function assertWithoutDevelop(calls)
        assert.are.same({ 0, 0, {} }, { calls.updateAI, calls.develop.opens, calls.modules })
    end

    it("update_writes_only_the_addressed_spot: the others and every derived row stay exact", function()
        local handler, store, calls = editSetup()
        local info = Store.clone(store.settings.RetouchInfo)

        local class, reply, live =
            edited(handler, "update", { photo_ids = { "1" }, spot_id = "EXPLICIT-HEAL", params = { Opacity = 0.5 } })

        local expected = Store.clone(FIXTURE)
        expected[4].Opacity = 0.5
        assert.are.same({ "answered", { "Spot Opacity" } }, { class, live })
        assert.are.same({ { RetouchAreas = expected } }, store.spotWrites)
        assert.are.same({}, store.nativeWrites)
        assert.are.same(expected, store.settings.RetouchAreas)
        assert.are.same(info, store.settings.RetouchInfo)
        assert.are.same({ photo_id = "1", spot_id = "EXPLICIT-HEAL", changed = true, params = expected[4] }, reply.data)
        assertWithoutDevelop(calls)
    end)

    it("update_writes_only_the_addressed_spot: an Opacity already stored writes nothing", function()
        local handler, store = editSetup()

        local class, reply, live =
            edited(handler, "update", { photo_ids = { "1" }, spot_id = "EXPLICIT-HEAL", params = { Opacity = 1 } })

        assert.are.same({ "answered", {}, {}, false }, { class, live, store.spotWrites, reply.data.changed })
    end)

    it("delete_removes_the_spot_and_its_derived_row: the others stay exact", function()
        local handler, store, calls = editSetup()
        local info = Store.clone(store.settings.RetouchInfo)

        local class, reply, live =
            edited(handler, "delete", { photo_ids = { "1" }, spot_id = REMOVE_ID, confirm = true })

        local areas = { FIXTURE[1], FIXTURE[3], FIXTURE[4] }
        local rows = { info[1], info[3], info[4] }
        assert.are.same({ "answered", { "Delete Spot" } }, { class, live })
        assert.are.same({ { RetouchAreas = areas, RetouchInfo = rows } }, store.spotWrites)
        assert.are.same({ areas, rows }, { store.settings.RetouchAreas, store.settings.RetouchInfo })
        assert.are.same({
            photo_id = "1",
            deleted_spot_id = REMOVE_ID,
            count = 3,
            spots = {
                { spot_id = FIXTURE[1].Masks[1].MaskID, params = areas[1] },
                { spot_id = "AUTO-CLONE", params = areas[2] },
                { spot_id = "EXPLICIT-HEAL", params = areas[3] },
            },
        }, reply.data)
        assertWithoutDevelop(calls)
    end)

    it("delete_removes_the_spot_and_its_derived_row: the last spot without derived rows empties both lists", function()
        local handler, store = editSetup({ spots = Store.clone(removeOnly), retouchInfo = false })

        local class = edited(handler, "delete", { photo_ids = { "1" }, spot_id = REMOVE_ID, confirm = true })

        assert.are.same({ "answered", { { RetouchAreas = {}, RetouchInfo = {} } } }, { class, store.spotWrites })
    end)

    it("delete_removes_the_spot_and_its_derived_row: the last spot empties both lists, which stay empty", function()
        local handler, store = editSetup({ spots = Store.clone(removeOnly) })

        local class, reply = edited(handler, "delete", { photo_ids = { "1" }, spot_id = REMOVE_ID, confirm = true })

        assert.are.same({ "answered", 0, {} }, { class, reply.data.count, reply.data.spots })
        assert.are.same({ { RetouchAreas = {}, RetouchInfo = {} } }, store.spotWrites)
        assert.are.same({ {}, {} }, { store.settings.RetouchAreas, store.settings.RetouchInfo })
    end)

    local twice = Store.clone(FIXTURE)
    twice[3].Masks[1].MaskID = "EXPLICIT-HEAL"
    local onlyInfo = Store.clone(TURNED_CROP)
    onlyInfo.RetouchInfo = Store.clone(CLICKED_INFO)
    for _, case in ipairs({
        { what = "a spot_id the photo does not hold", spotId = "absent", says = "has no spot with spot_id absent" },
        { what = "a spot_id held twice", spotId = "EXPLICIT-HEAL", opts = { spots = twice }, says = "2 times" },
        { what = "a null spot_id", says = "open the photo in Develop, which processes it, then call list_spots" },
        {
            what = "derived rows without spots",
            spotId = "EXPLICIT-HEAL",
            opts = { spots = {}, settings = onlyInfo },
            says = "rebuild spots from RetouchInfo",
        },
        {
            what = "an Opacity for a Remove",
            method = "update",
            spotId = REMOVE_ID,
            says = "only for Heal spots",
        },
        {
            what = "derived rows that do not match the spots",
            method = "delete",
            spotId = REMOVE_ID,
            opts = { retouchInfo = { CLICKED_INFO[1] } },
            says = "cannot be told apart",
        },
        {
            what = "the last spot beside a derived row that is not its own",
            method = "delete",
            spotId = CLICKED_SPOTS[1].Masks[1].MaskID,
            opts = { spots = { CLICKED_SPOTS[1] }, retouchInfo = CLICKED_INFO },
            says = "cannot be told apart",
        },
    }) do
        for _, method in ipairs(case.method and { case.method } or { "update", "delete" }) do
            it("the_saved_route_refuses_before_writing: " .. method .. ", " .. case.what, function()
                local opts = Store.clone(case.opts or {})
                if opts.spots and next(opts.spots) == nil then opts.spots = nil end
                local handler, store = editSetup(opts)
                if case.opts and case.opts.settings then store.settings.RetouchAreas = nil end

                local class, message, live = edited(handler, method, {
                    photo_ids = { "1" },
                    spot_id = case.spotId,
                    params = { Opacity = 0.5 },
                    confirm = true,
                })

                assert.are.same({ "failed", {}, {} }, { class, live, store.spotWrites })
                assert.is_truthy(message:find(case.says, 1, true), message)
            end)
        end
    end

    it("the_saved_route_refuses_before_writing: a write Lightroom rejects is failed", function()
        local handler, store = editSetup({ rejectWrite = function() return true end })

        local class, message, live =
            edited(handler, "delete", { photo_ids = { "1" }, spot_id = REMOVE_ID, confirm = true })

        assert.are.same({ "failed", {} }, { class, live })
        assert.is_truthy(message:find("Lightroom rejected the write", 1, true), message)
        assert.are.same(FIXTURE, store.settings.RetouchAreas)
    end)

    it("an_unconfirmed_saved_write_is_unknown: another spot read back changed, nothing is written back", function()
        local handler, store = editSetup({
            resolved = true,
            spotEchoReads = 0,
            transformSpots = function(stored)
                stored[1].SourceX = 0.357324
                return stored
            end,
        })

        local class, message, live =
            edited(handler, "update", { photo_ids = { "1" }, spot_id = "EXPLICIT-HEAL", params = { Opacity = 0.5 } })

        assert.are.same({ "unknown", { "Spot Opacity" }, 1 }, { class, live, #store.spotWrites })
        assert.is_truthy(
            message:find("spot_id " .. FIXTURE[1].Masks[1].MaskID .. " reads differently at SourceX", 1, true),
            message
        )
        assert.is_truthy(message:find("nothing was written back", 1, true), message)
        assert.is_truthy(message:find("read list_spots", 1, true), message)
    end)
end)
