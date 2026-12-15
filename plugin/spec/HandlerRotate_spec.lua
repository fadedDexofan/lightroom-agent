local helper = require "spec_helper"

local PROBED_TURNS = {
    rotateLeft = { AB = "DA", DA = "CD" },
    rotateRight = { CD = "DA", DA = "AB", AB = "BC" },
}

describe("HandlerRotate", function()
    local Handler, catalog, photos, orientations, view, sent, selections, clock, sentAt, readAt, sentInsideGate
    local crops, events, liveAt, currentContext
    local JSON = require "shared/JSON"

    local function setup(opts)
        opts = opts or {}
        photos, orientations, sent, selections = {}, {}, {}, {}
        crops, events, liveAt = {}, {}, {}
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
            photo.getDevelopSettings = function(self)
                if opts.cropReadRaises and view.tool == "loupe" then error("the crop read raised", 0) end
                events[#events + 1] = "read crop " .. self.localIdentifier
                local copy = {}
                for key, value in pairs(crops[self]) do
                    copy[key] = value
                end
                copy.Exposure2012 = 0
                return copy
            end
            crops[photo] = { CropLeft = 0, CropTop = 0, CropRight = 1, CropBottom = 1, CropAngle = 0 }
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
        catalog.getTargetPhotos = query(function()
            if opts.selectionReadRaises and view.tool == "loupe" then error("the selection read raised", 0) end
            return view.selected
        end)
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
                    events[#events + 1] = "read tool"
                    if opts.toolRaises then error("the tool read raised", 0) end
                    return view.tool
                end,
                selectTool = function(tool)
                    events[#events + 1] = "select " .. tool
                    liveAt["select " .. tool] = currentContext.ledger:live()
                    if opts.toolSticks then return end
                    view.tool = tool
                    local photo = view.active
                    for _, change in ipairs(opts.pendingCrop or {}) do
                        landing[#landing + 1] = {
                            at = clock + change.after,
                            land = function()
                                for key, value in pairs(change.set) do
                                    crops[photo][key] = value
                                end
                            end,
                        }
                    end
                end,
                stopTracking = function()
                    events[#events + 1] = "commit"
                    liveAt.commit = liveAt.commit or currentContext.ledger:live()
                    if opts.onCommit then opts.onCommit() end
                end,
            },
            LrSelection = { selectNone = function() end },
            LrTasks = { pcall = pcall, sleep = sleep },
        })
        package.loaded["develop/DevelopSession"] = nil
        package.loaded["catalog/PhotoBatch"] = nil
        package.loaded["develop/DevelopBatch"] = nil
        package.loaded["develop/CropTool"] = nil
        package.loaded["develop/HandlerRotate"] = nil
        Handler = require "develop/HandlerRotate"
    end

    local function rotate(ids, direction, context)
        currentContext = context or helper.requestContext(nil, { title = "rotate_photos" })
        return Handler.rotate({ photo_ids = ids, direction = direction }, currentContext)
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

    local function count(name)
        local seen = 0
        for _, event in ipairs(events) do
            if event == name then seen = seen + 1 end
        end
        return seen
    end

    for _, case in ipairs({ { on = "the named photo", active = 1 }, { on = "another photo", active = 3 } }) do
        it("closes_the_crop_tool_once: on " .. case.on .. ", an unchanged crop voids the possible write", function()
            setup({ module = "develop", tool = "crop" })
            view.active, view.selected = photos[case.active], { photos[case.active] }
            local open = tostring(case.active)

            local class, reply = helper.outcomeOf(function(context) return rotate({ "2", "1" }, "left", context) end)

            assert.are.equal("answered", class)
            assert.are.same({ { photo_id = open, crop_changed = false } }, reply.data.crop_tool_closed)
            assert.are.same(
                { "DA", "DA", "AB" },
                { orientations[photos[1]], orientations[photos[2]], orientations[photos[3]] }
            )
            assert.are.equal(2, #reply.data.results)
            assert.is_nil(reply.failed)
            assert.is_nil(reply.warnings)
            assert.are.same({ "rotateLeft" }, currentContext.ledger:live())
            assert.are.equal("loupe", view.tool)
            assert.are.equal(1, count("select loupe"))
            assert.are.same(
                { "read tool", "read crop " .. open, "read tool", "commit", "read tool", "select loupe", "read tool" },
                { unpack(events, 1, 7) }
            )
            assert.are.same({ "the crop of photo " .. open }, liveAt.commit)
            assert.are.same({ "the crop of photo " .. open }, liveAt["select loupe"])
            assert.is_true(sentAt >= 5, "turned at " .. sentAt .. " s")
        end)
    end

    it(
        "closes_the_crop_tool_once: a crop that lands after the close is kept and reported beside a failed photo",
        function()
            setup({
                module = "develop",
                tool = "crop",
                unselectable = "1",
                pendingCrop = { { after = 2.5, set = { CropRight = 0.9, CropConstrainAspectRatio = false } } },
            })

            local class, reply = helper.outcomeOf(function(context) return rotate({ "1" }, "left", context) end)

            assert.are.equal("answered", class)
            assert.is_nil(reply.data)
            assert.are.same({ "the crop of photo 3" }, reply.written)
            assert.are.same({ { photo_id = "1", reason = "Could not select photo 1 alone" } }, reply.failed)
            assert.are.same({
                "Closing Develop's crop tool changed the crop of photo 3: before CropAngle 0, CropBottom 1,"
                    .. " CropLeft 0, CropRight 1, CropTop 0; after CropAngle 0, CropBottom 1, CropConstrainAspectRatio false,"
                    .. " CropLeft 0, CropRight 0.9, CropTop 0",
            }, reply.warnings)
            assert.are.same({ "the crop of photo 3" }, currentContext.ledger:live())
            assert.are.same({}, sent)
        end
    )

    it("leaves an indeterminate crop on the ledger", function()
        setup({ module = "develop", tool = "crop" })
        crops[photos[3]].CropRight = -999999
        local _, reply = helper.outcomeOf(function(context) return rotate({ "1" }, "left", context) end)
        assert.are.same({ { photo_id = "3", crop_changed = JSON.null } }, reply.data.crop_tool_closed)
        assert.matches("CropRight", reply.warnings[1])
        assert.are.same({ "the crop of photo 3", "rotateLeft" }, currentContext.ledger:live())
    end)

    for _, case in ipairs({ { after = 4.6, changed = true }, { after = 5.5, changed = false } }) do
        it(
            "closes_the_crop_tool_once: reads the crop from 4 s after the close until it holds 1 s, so a crop landing at "
                .. case.after
                .. " s reads changed "
                .. tostring(case.changed),
            function()
                setup({
                    module = "develop",
                    tool = "crop",
                    pendingCrop = { { after = case.after, set = { CropRight = 0.9 } } },
                })

                local _, reply = helper.outcomeOf(function(context) return rotate({ "1" }, "left", context) end)

                assert.are.same({ { photo_id = "3", crop_changed = case.changed } }, reply.data.crop_tool_closed)
            end
        )
    end

    it("closes_the_crop_tool_once: a crop still moving at 7 s is reported as not settled and kept", function()
        local moving = {}
        for step = 1, 16 do
            moving[step] = { after = step * 0.5, set = { CropRight = 1 - step / 100 } }
        end
        setup({ module = "develop", tool = "crop", pendingCrop = moving })

        local class, reply = helper.outcomeOf(function(context) return rotate({ "1" }, "left", context) end)

        assert.are.equal("answered", class)
        assert.are.same({ { photo_id = "3", crop_changed = JSON.null } }, reply.data.crop_tool_closed)
        assert.are.equal(1, #reply.data.results)
        assert.are.same({ "the crop of photo 3", "rotateLeft" }, currentContext.ledger:live())
        assert.are.equal(1, #reply.warnings)
        assert.matches(
            "The crop of photo 3 did not settle within 7 s after closing Develop's crop tool: before CropAngle 0,",
            reply.warnings[1],
            1,
            true
        )
    end)

    it("closes_the_crop_tool_once: a crop read that fails after the close reports null and keeps the write", function()
        setup({ module = "develop", tool = "crop", cropReadRaises = true })

        local class, reply = helper.outcomeOf(function(context) return rotate({ "1" }, "left", context) end)

        assert.are.equal("answered", class)
        assert.are.same({ { photo_id = "3", crop_changed = JSON.null } }, reply.data.crop_tool_closed)
        assert.are.equal(1, #reply.data.results)
        assert.are.same({
            "The crop of photo 3 could not be read after closing Develop's crop tool: the crop read raised;"
                .. " read its crop before relying on it",
        }, reply.warnings)
        assert.are.same({ "the crop of photo 3" }, liveAt.commit)
        assert.are.same({ "the crop of photo 3", "rotateLeft" }, currentContext.ledger:live())
    end)

    it(
        "closes_the_crop_tool_once: an unchanged crop beside photos that all fail is a failed call with a warning",
        function()
            setup({ module = "develop", tool = "crop", unselectable = "1" })

            local class, reply = helper.outcomeOf(function(context) return rotate({ "1" }, "left", context) end)

            assert.are.equal("answered", class)
            assert.is_nil(reply.data)
            assert.is_nil(reply.written)
            assert.are.same({ { photo_id = "1", reason = "Could not select photo 1 alone" } }, reply.failed)
            assert.are.same({ "Develop's crop tool was closed on photo 3; its crop did not change" }, reply.warnings)
        end
    )

    it("closes_the_crop_tool_once: a batch that raises after the close still names the closed crop", function()
        setup({ module = "develop", tool = "crop", selectionReadRaises = true })

        local class, message = helper.outcomeOf(function(context) return rotate({ "1" }, "left", context) end)

        assert.are.equal("failed", class)
        assert.matches("the selection read raised", message, 1, true)
        assert.matches("Warnings: Develop's crop tool was closed on photo 3; its crop did not change", message, 1, true)
    end)

    it("closes_the_crop_tool_once: a close Lightroom does not confirm reports null and keeps the write", function()
        setup({ module = "develop", tool = "crop", toolSticks = true })

        local class, reply = helper.outcomeOf(function(context) return rotate({ "1" }, "left", context) end)

        assert.are.equal("answered", class)
        assert.is_nil(reply.data)
        assert.are.same({ "the crop of photo 3" }, reply.written)
        assert.are.same({
            {
                photo_id = "1",
                reason = "the crop tool is open in Develop: finish or cancel the crop in Lightroom, then call again",
            },
        }, reply.failed)
        assert.are.same({
            "Lightroom did not confirm that Develop's crop tool closed on photo 3; its crop may have been saved:"
                .. " read its crop before relying on it",
        }, reply.warnings)
        assert.are.same({}, sent)
    end)

    for _, case in ipairs({ { across = "the commit", onCommit = true }, { across = "the baseline read" } }) do
        it(
            "leaves_the_crop_tool_open_after_a_switch: across " .. case.across .. ", both photos stay written",
            function()
                local function switch()
                    if view.active == photos[3] and #selections == 0 then
                        view.active, view.selected = photos[2], { photos[2] }
                    end
                end
                setup({
                    module = "develop",
                    tool = "crop",
                    onCommit = function()
                        if case.onCommit then switch() end
                        crops[view.active].CropRight = 0.8
                    end,
                })
                if not case.onCommit then
                    local getDevelopSettings = photos[3].getDevelopSettings
                    photos[3].getDevelopSettings = function(self)
                        local settings = getDevelopSettings(self)
                        switch()
                        return settings
                    end
                end

                local class, reply = helper.outcomeOf(function(context) return rotate({ "1" }, "left", context) end)

                assert.are.equal("answered", class)
                assert.is_nil(reply.data)
                assert.are.same({ "the crop of photo 3", "the crop of photo 2" }, reply.written)
                assert.are.equal(0.8, crops[photos[2]].CropRight)
                assert.are.equal(0, count("select loupe"))
                assert.are.same({
                    {
                        photo_id = "1",
                        reason = "the crop tool is open in Develop: finish or cancel the crop in Lightroom, then call again",
                    },
                }, reply.failed)
                assert.are.same({
                    "Develop's crop tool was not closed: photo 3 was active with the crop tool when its crop was read,"
                        .. " and photo 2 with the crop tool is now; the crops of photos 3 and 2 may have been saved",
                }, reply.warnings)
            end
        )
    end

    it("leaves_the_crop_tool_open_after_a_switch: a second switch during the commit names all three photos", function()
        setup({
            module = "develop",
            tool = "crop",
            onCommit = function()
                if view.active == photos[2] and #selections == 0 then
                    view.active, view.selected = photos[1], { photos[1] }
                    crops[photos[1]].CropRight = 0.8
                end
            end,
        })
        local getDevelopSettings = photos[3].getDevelopSettings
        photos[3].getDevelopSettings = function(self)
            local settings = getDevelopSettings(self)
            view.active, view.selected = photos[2], { photos[2] }
            return settings
        end

        local class, reply = helper.outcomeOf(function(context) return rotate({ "1" }, "left", context) end)

        assert.are.equal("answered", class)
        assert.are.same({ "the crop of photo 3", "the crop of photo 2", "the crop of photo 1" }, reply.written)
        assert.are.equal(0, count("select loupe"))
        assert.are.same({
            "Develop's crop tool was not closed: photo 3 was active with the crop tool when its crop was read,"
                .. " and photo 1 with the crop tool is now; the crops of photos 3, 2 and 1 may have been saved",
        }, reply.warnings)
    end)

    it("skips_the_close_without_room: a switch during the commit names both photos", function()
        setup({
            module = "develop",
            tool = "crop",
            onCommit = function()
                if view.active == photos[3] and #selections == 0 then
                    view.active, view.selected = photos[2], { photos[2] }
                    crops[photos[2]].CropRight = 0.7
                end
            end,
        })
        local context = helper.requestContext(50, { title = "rotate_photos" })

        local class, reply = helper.outcomeOf(function() return rotate({ "1" }, "left", context) end, context)

        assert.are.equal("answered", class)
        assert.are.equal(0, count("select loupe"))
        assert.are.same({ "the crop of photo 3", "the crop of photo 2" }, reply.written)
        assert.are.same({
            "Develop's crop tool was left open on photo 3: the call was cancelled or too little time was left"
                .. " to close it, and the commit of pending edits may have saved the crops of photos 3 and 2",
        }, reply.warnings)
    end)

    it("leaves_the_crop_tool_open_after_a_switch: another tool before the commit keeps the write", function()
        setup({ module = "develop", tool = "crop" })
        local reads = 0
        local getDevelopSettings = photos[3].getDevelopSettings
        photos[3].getDevelopSettings = function(self)
            reads = reads + 1
            if reads == 1 then view.tool = "masking" end
            return getDevelopSettings(self)
        end

        local class, reply = helper.outcomeOf(function(context) return rotate({ "1" }, "left", context) end)

        assert.are.equal("answered", class)
        assert.are.equal(0, count("select loupe"))
        assert.is_nil(reply.data.crop_tool_closed)
        assert.are.same({ "the crop of photo 3", "rotateLeft" }, currentContext.ledger:live())
        assert.are.same({
            "Develop's crop tool was not closed: photo 3 was active with the crop tool when its crop was read,"
                .. " and photo 3 with the masking tool is now; the crop of photo 3 may have been saved",
        }, reply.warnings)
    end)

    for _, case in ipairs({
        { name = "too little time for the close", budget = 50 },
        { name = "a cancelled call", cancelled = true },
    }) do
        it("skips_the_close_without_room: " .. case.name .. " commits over a live crop entry", function()
            setup({
                module = "develop",
                tool = "crop",
                onCommit = function() crops[photos[3]].CropRight = 0.7 end,
            })
            local context = helper.requestContext(case.budget, { title = "rotate_photos" })
            if case.cancelled then context.isCanceled = function() return true end end

            local class, reply = helper.outcomeOf(function() return rotate({ "1" }, "left", context) end, context)

            assert.are.equal("answered", class)
            assert.are.equal(0, count("select loupe"))
            assert.are.equal(1, count("commit"))
            assert.are.equal(0, count("read crop 3"))
            assert.are.same({ "the crop of photo 3" }, liveAt.commit)
            assert.are.same({ "the crop of photo 3" }, reply.written)
            assert.are.same({
                "Develop's crop tool was left open on photo 3: the call was cancelled or too little time was left"
                    .. " to close it, and the commit of pending edits may have saved the crop of photo 3",
            }, reply.warnings)
            assert.are.same({}, sent)
            assert.is_nil(reply.data)
            if case.cancelled then
                assert.are.same({ "1" }, reply.remaining)
            else
                assert.are.same({
                    {
                        photo_id = "1",
                        reason = "the crop tool is open in Develop: finish or cancel the crop in Lightroom, then call again",
                    },
                }, reply.failed)
            end
        end)
    end

    for _, case in ipairs({
        { name = "outside Develop", opts = {} },
        { name = "with another Develop tool open", opts = { module = "develop", tool = "loupe" } },
    }) do
        it("commits_pending_edits_without_the_crop_tool: " .. case.name, function()
            setup(case.opts)

            local reply = rotate({ "1" }, "left")

            assert.are.equal(1, #reply.data.results)
            assert.is_nil(reply.data.crop_tool_closed)
            assert.are.same({ "rotateLeft" }, currentContext.ledger:live())
            assert.are.equal(0, count("select loupe"))
            assert.are.equal(0, count("read crop 3"))
            if case.opts.module == "develop" then
                assert.are.same({ "read tool", "commit" }, { unpack(events, 1, 2) })
            end
        end)
    end

    it("refuses_while_the_crop_tool_is_open: when it opens while the photo is being selected", function()
        setup({ module = "develop", tool = "loupe", onSelect = function() view.tool = "crop" end })

        local reply = rotate({ "1" }, "left")

        assert.are.same({
            {
                photo_id = "1",
                reason = "the crop tool is open in Develop: finish or cancel the crop in Lightroom, then call again",
            },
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
            reason = "rotate_photos needs photo.rotateLeft, a function this Lightroom does not offer",
            selectsNothing = true,
        },
        {
            name = "Lightroom does not say which tool is open",
            opts = { module = "develop" },
            reason = "Lightroom did not report which Develop tool is open, so the crop tool may be open: finish or cancel any crop in Lightroom, then call again",
            selectsNothing = true,
        },
        {
            name = "reading the open tool raises",
            opts = { module = "develop", toolRaises = true },
            reason = "Lightroom did not report which Develop tool is open, so the crop tool may be open: finish or cancel any crop in Lightroom, then call again",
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
                    if #selections > 0 then
                        view.active, view.selected = photos[3], { photos[3] }
                    end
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
        assert.are.same({
            "rotate_photos could not restore the view: the previous selection was not restored:"
                .. " it asked for photo 3 active with 3, 2 selected,"
                .. " and the last read showed photo 1 active with 1 selected;"
                .. " the requested selection was not confirmed within 10 s",
        }, context.warnings)
    end)
end)
