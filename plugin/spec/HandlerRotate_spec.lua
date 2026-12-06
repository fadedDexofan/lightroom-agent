local helper = require "spec_helper"

local PROBED_TURNS = {
    rotateLeft = { AB = "DA", DA = "CD" },
    rotateRight = { CD = "DA", DA = "AB", AB = "BC" },
}

describe("HandlerRotate", function()
    local Handler, catalog, photos, orientations, view, sent, selections, clock, sentAt, readAt, sentInsideGate

    local function setup(opts)
        opts = opts or {}
        photos, orientations, sent, selections = {}, {}, {}, {}
        local landing = {}
        clock = 0
        sentInsideGate = false

        local function turn(photo, command)
            local after = opts.landsOn or PROBED_TURNS[command][orientations[photo]]
            orientations[photo] = assert(after, "the probe saw no such turn")
        end

        local function targetsOf(receiver)
            if opts.turnsInstead then return { photos[opts.turnsInstead] } end
            if opts.actsOnSelection then return view.selected end
            return { receiver }
        end

        local function send(command)
            return function(receiver)
                sentInsideGate = sentInsideGate or catalog.isInsideReadAccess()
                local selected = {}
                for index, photo in ipairs(view.selected) do
                    selected[index] = photo.localIdentifier
                end
                sent[#sent + 1] = { command = command, photo = receiver.localIdentifier, selected = selected }
                sentAt = clock
                if opts.raises then error("the command raised", 0) end
                if opts.drops == receiver.localIdentifier then return end
                landing[#landing + 1] = {
                    at = clock + (opts.landsAfter or 1),
                    land = function()
                        for _, photo in ipairs(targetsOf(receiver)) do
                            turn(photo, command)
                        end
                    end,
                }
            end
        end

        local function sleep(seconds)
            clock = clock + seconds
            local waiting = {}
            for _, command in ipairs(landing) do
                if command.at <= clock then
                    command.land()
                else
                    waiting[#waiting + 1] = command
                end
            end
            landing = waiting
        end

        for index = 1, 3 do
            local id = tostring(index)
            local photo = helper.fakePhoto({ id = id, path = "/" .. id .. ".arw", fileName = id .. ".arw" })
            local getRawMetadata = photo.getRawMetadata
            photo.getRawMetadata = function(self, key)
                if key ~= "orientation" then return getRawMetadata(self, key) end
                if opts.readRaisesAfterSend and #sent > 0 then error("the read raised", 0) end
                readAt = clock
                return orientations[self]
            end
            if not opts.withoutCommands then
                photo.rotateLeft, photo.rotateRight = send("rotateLeft"), send("rotateRight")
            end
            photos[index], orientations[photo] = photo, "AB"
        end
        if opts.orientation ~= nil then orientations[photos[1]] = opts.orientation or nil end

        view = {
            active = photos[3],
            selected = { photos[3], photos[2] },
            sources = { "collection" },
            module = opts.module or "library",
            tool = opts.tool,
        }
        catalog = helper.fakeCatalog({ photos = photos })
        catalog.kAllPhotos = "all"
        local function query(read)
            return function(...)
                catalog.markQuery()
                return read(...)
            end
        end
        catalog.getTargetPhoto = query(function() return view.active end)
        catalog.getTargetPhotos = query(function() return view.selected end)
        catalog.getActiveSources = query(function() return view.sources end)
        catalog.setActiveSources = query(function(_, sources) view.sources = sources end)
        catalog.setSelectedPhotos = query(function(_, active, selected)
            selections[#selections + 1] = active.localIdentifier
            if opts.unselectable == active.localIdentifier then return end
            view.active, view.selected = active, selected
            if opts.onSelect then opts.onSelect() end
        end)
        helper.installImport({
            LrApplication = { activeCatalog = function() return catalog end },
            LrApplicationView = {
                getCurrentModuleName = function() return view.module end,
                switchToModule = function(name) view.module = name end,
            },
            LrDate = { currentTime = function() return clock end },
            LrDevelopController = {
                getSelectedTool = function()
                    if opts.toolRaises then error("the tool read raised", 0) end
                    return view.tool
                end,
                stopTracking = function()
                    if opts.onCommit then opts.onCommit() end
                end,
            },
            LrLogger = helper.defaultLrLogger(),
            LrSelection = { selectNone = function() end },
            LrTasks = { pcall = pcall, sleep = sleep },
        })
        package.loaded["develop/DevelopSession"] = nil
        package.loaded["catalog/PhotoBatch"] = nil
        package.loaded["develop/DevelopBatch"] = nil
        package.loaded["develop/HandlerRotate"] = nil
        Handler = require "develop/HandlerRotate"
    end

    local function rotate(ids, direction, context)
        return Handler.rotate(
            { photo_ids = ids, direction = direction },
            context or helper.requestContext(nil, { title = "rotate_photos" })
        )
    end

    local function orientationsOf() return { orientations[photos[1]], orientations[photos[2]], orientations[photos[3]] } end

    local function assertRestored()
        assert.are.equal(photos[3], view.active)
        assert.are.same({ photos[3], photos[2] }, view.selected)
        assert.are.same({ "collection" }, view.sources)
    end

    it("rotates_left_then_right_twice: names each photo's orientation before and after", function()
        setup()
        for _, step in ipairs({
            { direction = "left", before = "AB", after = "DA" },
            { direction = "right", before = "DA", after = "AB" },
            { direction = "right", before = "AB", after = "BC" },
        }) do
            sent = {}
            local class, reply = helper.outcomeOf(function(context) return rotate({ "1" }, step.direction, context) end)
            assert.are.equal("answered", class)
            assert.are.same({
                data = { results = { { photo_id = "1", orientation = { before = step.before, after = step.after } } } },
            }, reply)
            assert.are.equal(1, #sent)
        end
    end)

    it("selects_each_photo_alone_and_restores_the_selection: the command acts on the selection", function()
        setup({ actsOnSelection = true })

        local reply = rotate({ "1", "2" }, "left")

        assert.are.equal(2, #reply.data.results)
        assert.are.same({
            { command = "rotateLeft", photo = "1", selected = { "1" } },
            { command = "rotateLeft", photo = "2", selected = { "2" } },
        }, sent)
        assert.are.same({ "DA", "DA", "AB" }, orientationsOf())
        assertRestored()
    end)

    it("unchanged_orientation_is_unknown_and_sent_once: names the command and goes on to the next photo", function()
        setup({ drops = "1" })

        local reply = rotate({ "1", "2" }, "left")

        assert.are.same({
            {
                photo_id = "1",
                reason = "the orientation was AB, should read DA after the turn and reads AB;"
                    .. " written before this stopped: rotateLeft",
            },
        }, reply.unknown)
        assert.is_nil(reply.failed)
        assert.are.same({
            { photo_id = "2", orientation = { before = "AB", after = "DA" } },
        }, reply.data.results)
        local sentTo = {}
        for index, command in ipairs(sent) do
            sentTo[index] = command.photo
        end
        assert.are.same({ "1", "2" }, sentTo)
        assert.are.same({ "AB", "DA", "AB" }, orientationsOf())
        assertRestored()
    end)

    for _, case in ipairs({
        {
            name = "a left turn of a turned and a dropped photo",
            opts = { drops = "1" },
            ids = { "1", "2" },
            direction = "left",
            sends = true,
        },
        { name = "a right turn", ids = { "1" }, direction = "right", sends = true },
        {
            name = "a photo not selected even after the source changed",
            opts = { unselectable = "1" },
            ids = { "1" },
            direction = "left",
            sends = false,
        },
    }) do
        it("gates_hold_no_query_and_no_command: " .. case.name, function()
            setup(case.opts)

            rotate(case.ids, case.direction)

            assert.are.equal(case.sends, #sent > 0)
            assert.is_false(catalog.getQueriedInsideReadAccess())
            assert.are.equal(0, catalog.getWriteAccessCount())
            assert.is_false(sentInsideGate)
        end)
    end

    for _, case in ipairs({ { on = "the named photo", active = 1 }, { on = "another photo", active = 3 } }) do
        it("refuses_while_the_crop_tool_is_open: on " .. case.on .. ", selecting nothing", function()
            setup({ module = "develop", tool = "crop" })
            view.active, view.selected = photos[case.active], { photos[case.active] }

            local reply = rotate({ "2", "1" }, "left")

            local reason = "Develop's crop tool is open: close it, then call again"
            assert.are.same({
                { photo_id = "2", reason = reason },
                { photo_id = "1", reason = reason },
            }, reply.failed)
            assert.is_nil(reply.unknown)
            assert.is_nil(reply.data)
            assert.are.same({}, sent)
            assert.are.same({}, selections)
            assert.are.equal("crop", view.tool)
        end)
    end

    it("refuses_while_the_crop_tool_is_open: when it opens while the photo is being selected", function()
        setup({ module = "develop", tool = "loupe", onSelect = function() view.tool = "crop" end })

        local reply = rotate({ "1" }, "left")

        assert.are.same({
            { photo_id = "1", reason = "Develop's crop tool is open: close it, then call again" },
        }, reply.failed)
        assert.are.same({}, sent)
        assertRestored()
    end)

    for _, case in ipairs({
        {
            name = "another orientation",
            opts = { landsOn = "CD" },
            reading = "was AB, should read DA after the turn and reads CD",
            after = { "CD", "AB", "AB" },
        },
        {
            name = "another photo turned instead",
            opts = { turnsInstead = 3 },
            reading = "was AB, should read DA after the turn and reads AB",
            after = { "AB", "AB", "DA" },
        },
        {
            name = "a dropped command after the user turned the photo during its selection",
            opts = { drops = "1", onSelect = function() orientations[photos[1]] = "DA" end },
            reading = "was DA, should read CD after the turn and reads DA",
            after = { "DA", "AB", "AB" },
        },
    }) do
        it("unexpected_orientation_is_never_done: " .. case.name, function()
            setup(case.opts)

            local reply = rotate({ "1" }, "left")

            assert.is_nil(reply.data)
            assert.is_nil(reply.failed)
            assert.are.same({
                {
                    photo_id = "1",
                    reason = "the orientation " .. case.reading .. "; written before this stopped: rotateLeft",
                },
            }, reply.unknown)
            assert.are.same(case.after, orientationsOf())
            assert.are.equal(1, #sent)
            assertRestored()
        end)
    end

    for _, case in ipairs({
        { landsAfter = 0.1, done = true },
        { landsAfter = 7, done = true },
        { landsAfter = 8, done = false },
    }) do
        it("accepts_a_turn_read_late: a turn that lands after " .. case.landsAfter .. " s", function()
            setup({ landsAfter = case.landsAfter })

            local reply = rotate({ "1" }, "right")

            assert.are.equal(case.done, reply.data ~= nil)
            assert.are.equal(case.done, reply.unknown == nil)
            local waited = readAt - sentAt
            assert.is_true(waited <= math.min(case.landsAfter, 7.5) + 0.15, "read for " .. waited .. " s")
            assertRestored()
        end)
    end

    for _, case in ipairs({
        { opts = { raises = true }, reason = "the command raised" },
        { opts = { readRaisesAfterSend = true }, reason = "the read raised" },
    }) do
        it("failed_dispatch_is_unknown: " .. case.reason, function()
            setup(case.opts)

            local reply = rotate({ "1" }, "left")

            assert.is_nil(reply.failed)
            assert.are.same({
                { photo_id = "1", reason = case.reason .. "; written before this stopped: rotateLeft" },
            }, reply.unknown)
            assert.are.equal(1, #sent)
            assertRestored()
        end)
    end

    for _, case in ipairs({
        {
            name = "Lightroom lacks the command",
            opts = { withoutCommands = true },
            reason = "rotate_photos needs photo.rotateLeft, a function outside the Lightroom SDK that this"
                .. " Lightroom does not offer",
            selectsNothing = true,
        },
        {
            name = "Lightroom does not say which tool is open",
            opts = { module = "develop" },
            reason = "Lightroom did not report which Develop tool is open",
            selectsNothing = true,
        },
        {
            name = "reading the open tool raises",
            opts = { module = "develop", toolRaises = true },
            reason = "the tool read raised",
            selectsNothing = true,
        },
        {
            name = "the photo cannot be selected alone",
            opts = { unselectable = "1" },
            reason = "Could not select photo 1 alone",
        },
        {
            name = "the orientation is unknown",
            opts = { orientation = "XY" },
            reason = "The photo reports the orientation XY, which this tool cannot map to the stored frame",
        },
        {
            name = "the photo has no orientation",
            opts = { orientation = false },
            reason = "The photo reports the orientation nil, which this tool cannot map to the stored frame",
        },
        {
            name = "the selection changed before the command",
            opts = {
                module = "develop",
                tool = "loupe",
                onCommit = function()
                    view.active, view.selected = photos[3], { photos[3] }
                end,
            },
            reason = "photo 1 was no longer the only one selected before rotateLeft",
        },
    }) do
        it("refuses_before_dispatch: " .. case.name, function()
            setup(case.opts)
            local before = orientationsOf()

            local reply = rotate({ "1" }, "left")

            assert.are.same({ { photo_id = "1", reason = case.reason } }, reply.failed)
            assert.is_nil(reply.unknown)
            assert.is_nil(reply.data)
            assert.are.same({}, sent)
            assert.are.same(before, orientationsOf())
            if case.selectsNothing then assert.are.same({}, selections) end
            assertRestored()
        end)
    end

    it("batch_boundaries: finishes the photo in flight when cancelled and leaves the rest", function()
        setup()
        local context = helper.requestContext(nil, { title = "rotate_photos" })
        context.isCanceled = function() return #sent > 0 end

        local reply = rotate({ "1", "2" }, "left", context)

        assert.are.equal("DA", reply.data.results[1].orientation.after)
        assert.are.same({ "2" }, reply.remaining)
        assert.are.same({ "DA", "AB", "AB" }, orientationsOf())
        assertRestored()
    end)

    it("batch_boundaries: starts a photo only while the time left covers its reserve", function()
        for seconds, starts in pairs({ [39] = false, [60] = true }) do
            setup()
            local context = helper.requestContext(seconds, { title = "rotate_photos" })

            local reply = rotate({ "1" }, "left", context)

            assert.are.equal(starts and 1 or 0, #sent)
            assert.are.same(not starts and { "1" } or nil, reply.remaining)
        end
    end)

    it("batch_boundaries: turns a photo listed twice once and lists unknown inputs as not_found", function()
        setup()

        local reply = rotate({ "1", "/1.arw", 1, "999" }, "left")

        assert.are.equal(1, #reply.data.results)
        assert.are.same({ "999" }, reply.not_found)
        assert.are.equal(1, #sent)
        assert.are.equal("DA", orientations[photos[1]])
    end)

    it("batch_boundaries: keeps a turned photo done and warns when the selection is not restored", function()
        setup({ unselectable = "3" })
        local context = helper.requestContext(nil, { title = "rotate_photos" })

        local reply = rotate({ "1" }, "left", context)

        assert.are.equal("DA", reply.data.results[1].orientation.after)
        assert.are.same(
            { "rotate_photos could not restore the view: the previous selection was not restored" },
            context.warnings
        )
    end)
end)
