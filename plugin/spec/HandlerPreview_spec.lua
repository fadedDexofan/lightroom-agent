local helper = require "spec_helper"

-- thumbnail(photo, w, h, callback) stands in for Lightroom's renderer: it may
-- call back at once, keep the callback for later, or never call it.
local function previewPhoto(meta, thumbnail)
    local photo = helper.fakePhoto(meta)
    photo.requestJpegThumbnail = function(self, w, h, callback)
        meta.__requested = { w, h }
        thumbnail(self, w, h, callback)
        return { requestSet = { hasLivePreviewData = function() return false end } }
    end
    return photo
end

local function setup(photos, onSleep, view)
    view = view or {}
    local catalog = helper.fakeCatalog({ photos = photos or {} })
    catalog.getTargetPhoto = function() return view.target end
    -- now is a fake clock: each sleep advances it, and tests can jump it.
    local sleeps = { count = 0, now = 0 }
    helper.installImport({
        LrApplication = { activeCatalog = function() return catalog end },
        LrApplicationView = { getCurrentModuleName = function() return view.module or "library" end },
        LrExportSession = function() error("a thumbnail preview must not export", 0) end,
        LrDate = { currentTime = function() return sleeps.now end },
        LrStringUtils = { encodeBase64 = function(s) return "b64(" .. s .. ")" end },
        LrTasks = {
            pcall = pcall,
            sleep = function(seconds)
                sleeps.count = sleeps.count + 1
                sleeps.now = sleeps.now + seconds
                if onSleep then onSleep(sleeps.count) end
            end,
        },
    })
    package.loaded["develop/DevelopSession"] = nil
    package.loaded["export/HandlerPreview"] = nil
    return catalog, require "export/HandlerPreview", sleeps
end

describe("HandlerPreview.renderPreview", function()
    it("reads duplicate capture seconds and the file's capture time raw and opens no write gate", function()
        local meta =
            { id = "1", path = "/a.nef", dateTimeOriginal = 12345, dateTimeOriginalISO8601 = "2016-03-13T15:03:39" }
        local photo = previewPhoto(meta, function(_, _, _, cb) cb("JPEGDATA") end)
        photo.getFormattedMetadata = function() error("formatted capture time must not be read") end
        local catalog, Handler = setup({ photo })
        catalog.withWriteAccessDo = function() error("duplicate grouping must not write") end
        local first = Handler.renderDuplicatePreview({ photo_ids = { "1" } }, helper.requestContext()).data
        photo.getRawMetadata = function(_, key)
            if key == "dateTimeOriginal" then return 12346 end
            if key == "uuid" then return "uuid-1" end
        end
        local second = Handler.renderDuplicatePreview({ photo_ids = { "1" } }, helper.requestContext()).data
        assert.are.equal("2016-03-13T15:03:39", first.capture_time)
        assert.are.equal(1, second.capture_seconds - first.capture_seconds)
        assert.are.same({ 64, 64 }, meta.__requested)
    end)

    it(
        "answers a duplicate-group preview of an unknown photo with not_found and one without capture time as failed",
        function()
            local photo = previewPhoto(
                { localIdentifier = 7, path = "/a.nef" },
                function(_, _, _, cb) cb("JPEGDATA") end
            )
            local _, Handler = setup({ photo })

            assert.are.same(
                { "9" },
                Handler.renderDuplicatePreview({ photo_ids = { "9" } }, helper.requestContext()).not_found
            )
            assert.are.same(
                { { photo_id = "7", reason = "No raw capture time" } },
                Handler.renderDuplicatePreview({ photo_ids = { 7 } }, helper.requestContext()).failed
            )
        end
    )

    it("returns the rendered JPEG base64-encoded with its mime type at the requested edge", function()
        local meta = { id = "1", path = "/a.nef" }
        local photo = previewPhoto(meta, function(_, _, _, cb) cb("JPEGDATA") end)
        local _, Handler, sleeps = setup({ photo })

        local reply = Handler.renderPreview({ photo_ids = { "1" }, size = 700 }, helper.requestContext())

        assert.are.same({ photo_id = "1", image = { mime_type = "image/jpeg", data = "b64(JPEGDATA)" } }, reply.data)
        assert.are.same({ 700, 700 }, meta.__requested)
        assert.are.equal(0, sleeps.count)
    end)

    it("logs_the_thumbnail_wait: one phase line naming the photo, also when the render fails", function()
        local phases = helper.capturePhases(finally)
        local good = previewPhoto({ id = "1", path = "/a.nef" }, function(_, _, _, cb) cb("JPEGDATA") end)
        local bad = previewPhoto({ id = "2", path = "/b.nef" }, function(_, _, _, cb) cb(nil, "broken") end)
        local _, Handler = setup({ good, bad })

        Handler.renderPreview({ photo_ids = { "1" }, size = 700 }, helper.requestContext())
        Handler.renderPreview({ photo_ids = { "2" }, size = 700 }, helper.requestContext())

        assert.are.same({ "thumbnail (photo 1)", "thumbnail (photo 2)" }, phases)
    end)

    it("logs_each_thumbnail_attempt: times Lightroom's answer, the retry wait apart, and no Base64 encoding", function()
        local phases, durations = helper.capturePhases(finally)
        local attempts = 0
        local photo = previewPhoto({ id = "1", path = "/a.nef" }, function(_, _, _, cb)
            attempts = attempts + 1
            if attempts == 1 then return cb(nil, "error loading thumb") end
            cb("JPEGDATA")
        end)
        local _, Handler, sleeps = setup({ photo })
        local encode = import("LrStringUtils").encodeBase64
        import("LrStringUtils").encodeBase64 = function(data)
            sleeps.now = sleeps.now + 0.4
            return encode(data)
        end

        local reply = Handler.renderPreview({ photo_ids = { "1" }, size = 700 }, helper.requestContext())

        assert.are.equal("b64(JPEGDATA)", reply.data.image.data)
        assert.are.same({ "thumbnail (photo 1)", "thumbnail_retry_wait (photo 1)", "thumbnail (photo 1)" }, phases)
        assert.are.same({ 0, 1000, 0 }, durations)
    end)

    it("hands an image of any size to the server from one request", function()
        local big = string.rep("x", 9047577)
        local edges = {}
        local photo = previewPhoto({ id = "1", path = "/a.nef" }, function(_, w, _, cb)
            edges[#edges + 1] = w
            cb(big)
        end)
        local _, Handler = setup({ photo })

        local reply = Handler.renderPreview({ photo_ids = { "1" }, size = 64 }, helper.requestContext())

        assert.are.equal("b64(" .. big .. ")", reply.data.image.data)
        assert.are.same({ 64 }, edges)
    end)

    it("waits for a callback that arrives after the request returns", function()
        local pending
        local photo = previewPhoto({ id = "1", path = "/a.nef" }, function(_, _, _, cb) pending = cb end)
        local _, Handler, sleeps = setup({ photo }, function(n)
            if n == 3 then pending("LATE") end
        end)

        local reply = Handler.renderPreview({ photo_ids = { "1" }, size = 512 }, helper.requestContext())

        assert.are.equal("b64(LATE)", reply.data.image.data)
        assert.are.equal(3, sleeps.count)
    end)

    it("keeps the first image when Lightroom calls back twice", function()
        local photo = previewPhoto({ id = "1", path = "/a.nef" }, function(_, _, _, cb)
            cb("FIRST")
            cb("SECOND")
        end)
        local _, Handler = setup({ photo })

        assert.are.equal(
            "b64(FIRST)",
            Handler.renderPreview({ photo_ids = { "1" }, size = 512 }, helper.requestContext()).data.image.data
        )
    end)

    it("reports any other renderer error as failed at once, instead of an empty image", function()
        local requests = 0
        local photo = previewPhoto({ id = "1", path = "/a.nef" }, function(_, _, _, cb)
            requests = requests + 1
            cb(nil, "file is offline")
        end)
        local _, Handler = setup({ photo })

        assert.are.same(
            { { photo_id = "1", reason = "Preview failed: file is offline" } },
            Handler.renderPreview({ photo_ids = { "1" }, size = 512 }, helper.requestContext(30)).failed
        )
        assert.are.equal(1, requests)
    end)

    it("asks again while Lightroom answers that it has no preview pixels, and returns the first good render", function()
        local requests = 0
        local photo = previewPhoto({ id = "1", path = "/a.arw" }, function(_, _, _, cb)
            requests = requests + 1
            if requests < 3 then
                cb(nil, "error loading thumb")
            else
                cb("JPEGDATA")
            end
        end)
        local _, Handler = setup({ photo })

        local reply = Handler.renderPreview({ photo_ids = { "1" }, size = 512 }, helper.requestContext(30))

        assert.are.equal("b64(JPEGDATA)", reply.data.image.data)
        assert.are.equal(3, requests)
    end)

    for _, case in ipairs({
        {
            "preview",
            function(Handler)
                return Handler.renderPreview({ photo_ids = { "1" }, size = 512 }, helper.requestContext(30))
            end,
        },
        {
            "duplicate preview",
            function(Handler) return Handler.renderDuplicatePreview({ photo_ids = { "1" } }, helper.requestContext(30)) end,
        },
    }) do
        it(
            "asks Lightroom for no " .. case[1] .. " of the photo open in Develop, even one it could hand over",
            function()
                local requests = 0
                local photo = previewPhoto({ id = "1", path = "/a.arw", dateTimeOriginal = 5 }, function(_, _, _, cb)
                    requests = requests + 1
                    cb("CACHED")
                end)
                local _, Handler, sleeps = setup({ photo }, nil, { module = "develop", target = photo })

                local reply = case[2](Handler)

                assert.are.same({
                    {
                        photo_id = "1",
                        reason = "This tool takes no thumbnail of photo 1 while it is the photo open in Develop: Lightroom's thumbnail there"
                            .. " can be stale or an enlarged low-resolution copy",
                        cause = "active_in_develop",
                    },
                }, reply.failed)
                assert.are.equal(0, requests)
                assert.are.equal(0, sleeps.count)
            end
        )
    end

    it("stops asking once the photo becomes the one open in Develop between retries", function()
        local requests = 0
        local photo = previewPhoto({ id = "1", path = "/a.arw" }, function(_, _, _, cb)
            requests = requests + 1
            cb(nil, "error loading thumb")
        end)
        local view = { module = "library", target = photo }
        local _, Handler = setup({ photo }, function() view.module = "develop" end, view)

        local reply = Handler.renderPreview({ photo_ids = { "1" }, size = 512 }, helper.requestContext(30))

        assert.are.equal("active_in_develop", reply.failed[1].cause)
        assert.are.equal(1, requests)
    end)

    it("asks again for a photo that is not the one open in Develop, even while Develop is showing", function()
        local requests = 0
        local other = helper.fakePhoto({ id = "2", path = "/b.arw" })
        local photo = previewPhoto({ id = "1", path = "/a.arw" }, function(_, _, _, cb)
            requests = requests + 1
            if requests < 3 then
                cb(nil, "error loading thumb")
            else
                cb("JPEGDATA")
            end
        end)
        local _, Handler = setup({ photo, other }, nil, { module = "develop", target = other })

        local reply = Handler.renderPreview({ photo_ids = { "1" }, size = 512 }, helper.requestContext(30))

        assert.are.equal("b64(JPEGDATA)", reply.data.image.data)
        assert.are.equal(3, requests)
    end)

    it("asks again for the Develop target while Lightroom shows Library", function()
        local requests = 0
        local photo = previewPhoto({ id = "1", path = "/a.arw" }, function(_, _, _, cb)
            requests = requests + 1
            if requests < 3 then
                cb(nil, "error loading thumb")
            else
                cb("JPEGDATA")
            end
        end)
        local _, Handler = setup({ photo }, nil, { module = "library", target = photo })

        local reply = Handler.renderPreview({ photo_ids = { "1" }, size = 512 }, helper.requestContext(30))

        assert.are.equal("b64(JPEGDATA)", reply.data.image.data)
        assert.are.equal(3, requests)
    end)

    it(
        "answers failed, saying Lightroom still had no preview pixels, when no render succeeds within the time",
        function()
            local requests, context = 0, nil
            local photo = previewPhoto({ id = "1", path = "/a.arw" }, function(_, _, _, cb)
                requests = requests + 1
                if context:timeLeft() < 10 then error("asked again inside the reply reserve", 0) end
                cb(nil, "error loading thumb")
            end)
            local _, Handler = setup({ photo })
            context = helper.requestContext(30)

            local reply = Handler.renderPreview({ photo_ids = { "1" }, size = 512 }, context)

            assert.are.equal(
                'Lightroom still had no preview pixels for photo 1 (it answered "error loading thumb" until'
                    .. " the time ran out); ask again later",
                reply.failed[1].reason
            )
            assert.is_true(requests > 1)
            assert.is_true(context:timeLeft() >= 10)
        end
    )

    it("says Lightroom still had no preview pixels when a retry after that answer never calls back", function()
        local requests = 0
        local photo = previewPhoto({ id = "1", path = "/a.arw" }, function(_, _, _, cb)
            requests = requests + 1
            if requests == 1 then cb(nil, "error loading thumb") end
        end)
        local _, Handler = setup({ photo })

        local reply = Handler.renderPreview({ photo_ids = { "1" }, size = 512 }, helper.requestContext(30))

        assert.matches("Lightroom still had no preview pixels for photo 1", reply.failed[1].reason, 1, true)
        assert.are.equal(2, requests)
    end)

    it("gives up when Lightroom never calls back, leaving the reply reserve", function()
        local photo = previewPhoto({ id = "1", path = "/a.nef" }, function() end)
        local _, Handler, sleeps = setup({ photo })
        local context = helper.requestContext(30)

        local reply = Handler.renderPreview({ photo_ids = { "1" }, size = 512 }, context)

        assert.are.equal("Preview not ready before the request's time ran out", reply.failed[1].reason)
        assert.is_true(sleeps.count >= 400)
        assert.is_true(context:timeLeft() >= 10 - 0.05)
    end)

    it("counts time outside the sleeps against the deadline", function()
        local sleeps
        local photo = previewPhoto({ id = "1", path = "/a.nef" }, function() sleeps.now = sleeps.now + 19.99 end)
        local _, Handler
        _, Handler, sleeps = setup({ photo })

        local reply = Handler.renderPreview({ photo_ids = { "1" }, size = 512 }, helper.requestContext(30))

        assert.are.equal("Preview not ready before the request's time ran out", reply.failed[1].reason)
        assert.is_true(sleeps.count <= 1)
    end)

    it("serves a callback that arrived before the deadline though the wait resumes after it", function()
        local pending, sleeps
        local photo = previewPhoto({ id = "1", path = "/a.nef" }, function(_, _, _, cb) pending = cb end)
        local _, Handler
        _, Handler, sleeps = setup({ photo }, function()
            pending("ON TIME")
            sleeps.now = sleeps.now + 30
        end)

        local reply = Handler.renderPreview({ photo_ids = { "1" }, size = 512 }, helper.requestContext(30))

        assert.are.equal("b64(ON TIME)", reply.data.image.data)
        assert.are.equal(1, sleeps.count)
    end)

    it("answers an unknown photo with not_found", function()
        local _, Handler = setup({})

        local reply = Handler.renderPreview({ photo_ids = { "missing" }, size = 512 }, helper.requestContext())

        assert.is_nil(reply.data)
        assert.are.same({ "missing" }, reply.not_found)
    end)

    it("names the photo by its string id", function()
        local photo = previewPhoto({ localIdentifier = 7, path = "/a.nef" }, function(_, _, _, cb) cb("JPEGDATA") end)
        local _, Handler = setup({ photo })

        assert.are.equal(
            "7",
            Handler.renderPreview({ photo_ids = { "/a.nef" }, size = 512 }, helper.requestContext()).data.photo_id
        )
    end)
end)

local KEPT_DELIVERY = { data = "STALE", sync = true, preview = { isLivePreview = true } }
local FRESH_DELIVERY = { data = "FRESH", preview = { validated = true, quality = "final" } }

local function keptFromDevelop(opts)
    local lr = {
        liveData = opts.liveData ~= false,
        delivery = opts.delivery or KEPT_DELIVERY,
        thumbnails = 0,
        held = {},
        cancels = 0,
        warnings = {},
    }
    lr.set = { image = "image-1" }
    lr.set.hasLivePreviewData = function()
        if opts.raises == "hasLivePreviewData" then error("hasLivePreviewData unavailable", 0) end
        return lr.liveData
    end
    lr.set.makeRequest = function(_, spec)
        if opts.raises == "makeRequest" then error("makeRequest unavailable", 0) end
        local held = { spec = spec, polls = 0 }
        lr.held[#lr.held + 1] = held
        held.getState = function()
            if opts.raises == "getState" then error("getState unavailable", 0) end
            held.polls = held.polls + 1
            if opts.endsAs and held.polls >= 2 then return opts.endsAs end
            if opts.doneAfter and held.polls >= opts.doneAfter then
                if not opts.staysLive then
                    lr.liveData, lr.delivery = false, FRESH_DELIVERY
                end
                return "done"
            end
            return "processing"
        end
        held.cancelRequest = function()
            lr.cancels = lr.cancels + 1
            if opts.raises == "cancelRequest" then error("cancelRequest unavailable", 0) end
        end
        return held
    end
    local photo = helper.fakePhoto({ id = "1", path = "/a.arw", dateTimeOriginal = 5 })
    photo.requestJpegThumbnail = function(_, _, _, callback)
        lr.thumbnails = lr.thumbnails + 1
        local delivery = lr.delivery
        local handle = {}
        if opts.raises ~= "requestSet" then handle.requestSet = lr.set end
        local function deliver()
            handle.preview = delivery.preview
            if opts.raises == "preview" then
                handle.preview = setmetatable({}, {
                    __index = function() error("preview unavailable", 0) end,
                })
            end
            callback(delivery.data)
        end
        if delivery.sync then
            deliver()
        else
            lr.pending, lr.pendingSleeps = deliver, delivery == FRESH_DELIVERY and opts.freshAfterSleeps or 1
        end
        return handle
    end
    package.loaded["shared/Log"] = {
        filePath = function() return "/Users/me/Documents/LrClassicLogs/LightroomAgent.log" end,
        info = function() end,
        warn = function(message) lr.warnings[#lr.warnings + 1] = message end,
        error = function() end,
    }
    local sleeps
    local _, Handler
    _, Handler, sleeps = setup({ photo }, function()
        if opts.resumeLate then sleeps.now = sleeps.now + opts.resumeLate end
        if not lr.pending then return end
        lr.pendingSleeps = lr.pendingSleeps - 1
        if lr.pendingSleeps > 0 then return end
        local pending = lr.pending
        lr.pending = nil
        pending()
    end)
    package.loaded["shared/Log"] = nil
    return lr, Handler, sleeps
end

local KEPT = "Lightroom's thumbnail of photo 1 was the copy it kept from Develop,"
    .. " which can predate the photo's latest edits, and "
local TIME_RAN_OUT = KEPT .. "the call's time ran out before a fresh one arrived"
local UNREADABLE = "Could not tell whether Lightroom's thumbnail of photo 1 is the copy it kept from Develop,"
    .. " which can predate the photo's latest edits"

local function previewOf(Handler, context)
    return Handler.renderPreview({ photo_ids = { "1" }, size = 512 }, context or helper.requestContext(30))
end

local PREVIEW_KINDS = {
    {
        "preview",
        512,
        function(Handler, context) return Handler.renderPreview({ photo_ids = { "1" }, size = 512 }, context) end,
    },
    {
        "duplicate preview",
        64,
        function(Handler, context) return Handler.renderDuplicatePreview({ photo_ids = { "1" } }, context) end,
    },
}

describe("a thumbnail Lightroom kept from Develop", function()
    for _, case in ipairs(PREVIEW_KINDS) do
        it("is refreshed through an ordinary render and the fresh " .. case[1] .. " served", function()
            local lr, Handler = keptFromDevelop({ doneAfter = 3 })

            local reply = case[3](Handler, helper.requestContext(30))

            assert.are.equal("b64(FRESH)", reply.data.image.data)
            assert.are.equal(2, lr.thumbnails)
            assert.are.equal(1, #lr.held)
            assert.are.same(
                { image = "image-1", width = case[2], height = case[2], reason = "slideshow_high" },
                lr.held[1].spec
            )
            assert.are.equal(1, lr.cancels)
        end)
    end

    for _, case in ipairs({
        { "no preview", { data = "STALE" } },
        { "a live preview", KEPT_DELIVERY },
        { "a live preview marked validated", { data = "STALE", preview = { isLivePreview = true, validated = true } } },
        { "an unvalidated preview", { data = "STALE", preview = { validated = false, quality = "standard" } } },
    }) do
        it("refreshes a delivery with " .. case[1] .. " while the request set holds live data", function()
            local lr, Handler = keptFromDevelop({ delivery = case[2], doneAfter = 2 })

            local reply = previewOf(Handler)

            assert.are.equal("b64(FRESH)", reply.data.image.data)
            assert.are.equal(2, lr.thumbnails)
            assert.are.equal(1, #lr.held)
            assert.are.equal(1, lr.cancels)
        end)
    end

    for _, case in ipairs({
        { "a fresh first delivery while the request set holds no live data", false, FRESH_DELIVERY },
        { "a delivery without a preview while the request set holds no live data", false, { data = "FRESH" } },
        { "a validated ordinary preview while the request set still holds live data", true, FRESH_DELIVERY },
    }) do
        it("serves " .. case[1] .. " untouched", function()
            local lr, Handler = keptFromDevelop({ liveData = case[2], delivery = case[3] })

            local reply = previewOf(Handler)

            assert.are.equal("b64(FRESH)", reply.data.image.data)
            assert.are.equal(1, lr.thumbnails)
            assert.are.equal(0, #lr.held)
        end)
    end

    for _, case in ipairs(PREVIEW_KINDS) do
        it("serves the fresh " .. case[1] .. " when the ordinary render takes 3 s, within the call's time", function()
            local lr, Handler, sleeps = keptFromDevelop({ doneAfter = 61 })

            local reply = case[3](Handler, helper.requestContext(30))

            assert.are.same({}, reply.failed or {})
            assert.are.equal("b64(FRESH)", reply.data.image.data)
            assert.near(3.05, sleeps.now, 1e-9)
            assert.are.equal(2, lr.thumbnails)
            assert.are.equal(1, #lr.held)
            assert.are.equal(1, lr.cancels)
        end)

        it("waits for the ordinary render until the call's deadline and declines the " .. case[1], function()
            local lr, Handler = keptFromDevelop({})
            local context = helper.requestContext(30)

            local reply = case[3](Handler, context)

            assert.are.same({ { photo_id = "1", reason = TIME_RAN_OUT, cause = "live_thumbnail" } }, reply.failed)
            assert.near(10, context:timeLeft(), 1e-9)
            assert.are.equal(1, lr.thumbnails)
            assert.are.equal(1, lr.cancels)
        end)
    end

    for _, state in ipairs({ "error", "canceled" }) do
        it("declines at once, naming the state, when Lightroom ends the refresh as " .. state, function()
            local lr, Handler, sleeps = keptFromDevelop({ endsAs = state })

            local reply = previewOf(Handler)

            assert.are.same({
                {
                    photo_id = "1",
                    reason = KEPT .. 'Lightroom ended its refresh as "' .. state .. '"',
                    cause = "live_thumbnail",
                },
            }, reply.failed)
            assert.near(0.05, sleeps.now, 1e-9)
            assert.are.equal(2, lr.held[1].polls)
            assert.are.equal(1, lr.thumbnails)
            assert.are.equal(1, lr.cancels)
        end)
    end

    it("starts no refresh when the call's time is already spent", function()
        local lr, Handler = keptFromDevelop({ doneAfter = 1 })

        local reply = previewOf(Handler, helper.requestContext(10))

        assert.are.same({ { photo_id = "1", reason = TIME_RAN_OUT, cause = "live_thumbnail" } }, reply.failed)
        assert.are.equal(1, lr.thumbnails)
        assert.are.equal(0, #lr.held)
    end)

    it("asks for no new thumbnail when the ordinary render is done only after the call's deadline", function()
        local lr, Handler = keptFromDevelop({ doneAfter = 2, resumeLate = 0.1 })

        local reply = previewOf(Handler, helper.requestContext(10.12))

        assert.are.same({ { photo_id = "1", reason = TIME_RAN_OUT, cause = "live_thumbnail" } }, reply.failed)
        assert.are.equal(1, lr.thumbnails)
        assert.are.equal(1, lr.cancels)
    end)

    it("fails the photo when the new thumbnail after a refresh calls back after the deadline", function()
        local lr, Handler = keptFromDevelop({ doneAfter = 3, resumeLate = 0.008 })

        local reply = previewOf(Handler, helper.requestContext(10.15))

        assert.are.same({ { photo_id = "1", reason = TIME_RAN_OUT, cause = "live_thumbnail" } }, reply.failed)
        assert.are.equal(2, lr.thumbnails)
        assert.are.equal(1, #lr.held)
        assert.are.equal(1, lr.cancels)
    end)

    it("asks for no new thumbnail when logging the refresh takes it past the deadline", function()
        local lr, Handler, sleeps = keptFromDevelop({ doneAfter = 3, resumeLate = 0.008 })
        local context = helper.requestContext(10.117)
        context.phaseSince = function(_, name)
            if name == "thumbnail_refresh" then sleeps.now = sleeps.now + 0.002 end
        end

        local reply = previewOf(Handler, context)

        assert.are.same({ { photo_id = "1", reason = TIME_RAN_OUT, cause = "live_thumbnail" } }, reply.failed)
        assert.are.equal(1, lr.thumbnails)
        assert.are.equal(1, #lr.held)
        assert.are.equal(1, lr.cancels)
    end)

    it("fails the photo when the new thumbnail after a refresh does not arrive before the deadline", function()
        local lr, Handler = keptFromDevelop({ doneAfter = 2, freshAfterSleeps = 100 })

        local reply = previewOf(Handler, helper.requestContext(11))

        assert.are.same({ { photo_id = "1", reason = TIME_RAN_OUT, cause = "live_thumbnail" } }, reply.failed)
        assert.are.equal(2, lr.thumbnails)
        assert.are.equal(1, lr.cancels)
    end)

    it("fails the photo when Lightroom hands over the kept copy again after the refresh", function()
        local lr, Handler = keptFromDevelop({ doneAfter = 2, staysLive = true })

        local reply = previewOf(Handler)

        assert.are.same({
            {
                photo_id = "1",
                reason = KEPT .. "Lightroom handed it over again after a refresh",
                cause = "live_thumbnail",
            },
        }, reply.failed)
        assert.are.equal(2, lr.thumbnails)
        assert.are.equal(1, #lr.held)
    end)

    for _, case in ipairs({
        { "requestSet", "no requestSet on the thumbnail request" },
        { "hasLivePreviewData", "hasLivePreviewData unavailable" },
        { "preview", "preview unavailable" },
    }) do
        it("fails the photo when reading its " .. case[1] .. " raises, naming the read in the log", function()
            local lr, Handler = keptFromDevelop({ raises = case[1], doneAfter = 2 })

            local reply = previewOf(Handler)

            assert.are.same({ { photo_id = "1", reason = UNREADABLE, cause = "live_thumbnail" } }, reply.failed)
            assert.are.equal(1, lr.thumbnails)
            assert.are.equal(0, #lr.held)
            assert.are.same({ "Thumbnail of photo 1: reading " .. case[1] .. " raised: " .. case[2] }, lr.warnings)
        end)
    end

    for _, step in ipairs({ "makeRequest", "getState", "cancelRequest" }) do
        it("fails the photo when the refresh's " .. step .. " raises, naming the step in the log", function()
            local lr, Handler = keptFromDevelop({ raises = step, doneAfter = 2 })

            local reply = previewOf(Handler)

            assert.are.same({
                { photo_id = "1", reason = KEPT .. "refreshing it failed", cause = "live_thumbnail" },
            }, reply.failed)
            assert.are.equal(1, lr.thumbnails)
            assert.are.same(
                { "Thumbnail refresh of photo 1 raised at " .. step .. ": " .. step .. " unavailable" },
                lr.warnings
            )
            if step ~= "makeRequest" then assert.are.equal(1, lr.cancels) end
        end)
    end
end)

describe("rendering a photo with its saved settings", function()
    local view
    local function render(case, module, locked, unit)
        local calls, released, settings = {}, {}, { Exposure2012 = 1.25 }
        local raw = { __index = function(_, key) error("Bad key for raw parameters: " .. key, 0) end }
        local params = setmetatable({}, raw)
        local negative = setmetatable({
            invalidateReference = function()
                released[#released + 1] = "negative"
                if case == "invalidate raises" then error("cannot invalidate") end
            end,
            isFinalQuality = function() return case ~= "non-final" end,
            makeParametersFromSettings = function(_, saved, full)
                calls.settings, calls.full = saved, full
                if case ~= "no parameters" then return params end
            end,
            renderToJPEGBlob = function(_, options)
                calls.options = options
                if case == "render raises" then error("cannot render") end
                local blob = setmetatable({}, {
                    __tostring = function()
                        if case == "over byte limit" then return string.rep("x", 3670017) end
                        return "JPEG"
                    end,
                })
                if unit and unit.rendered then return blob, unit.rendered[1], unit.rendered[2] end
                return blob, case == "oversize" and 865 or 864, 531
            end,
        }, raw)
        local photo
        local request = {
            cancel = function() released[#released + 1] = "request" end,
            requestSet = {
                loadNegativeInfo = function(_, w, h)
                    calls[#calls + 1] = { "load", w, h }
                    if unit and unit.loadSeconds then helper.clock = helper.clock + unit.loadSeconds end
                    if case == "cold" then
                        if view.module ~= "develop" or view.active ~= photo then return nil end
                        calls.warmedIn = { view.module, view.active.localIdentifier }
                    end
                    if case ~= "miss" then return { negative = negative } end
                end,
            },
        }
        if case == "no cancel" then request.cancel = nil end
        if case == "cannot invalidate" then negative.invalidateReference = nil end
        local meta = { id = "7", path = "/p/a.arw", fileName = "a.arw", developSettings = settings, orientation = "BC" }
        if unit then
            meta.id = tostring(unit.photo_id)
            meta.fileFormat, meta.cameraModel = unit.format or "RAW", "Canon EOS R7"
            settings.Temperature, settings.Tint = 5500, unit.photo_id
            if unit.before then meta.developSettings = unit.before end
        end
        if unit then meta.croppedDimensions = unit.cropped end
        if unit and unit.offline then meta.smartPreviewInfo = { smartPreviewPath = "/previews/7.dng" } end
        if case == "unavailable" then settings.IncrementalTint = -999999 end
        if case == "no orientation" then meta.orientation = nil end
        if case == "AI check raises" then
            meta.__aiSettings = { answer = function() error("the query failed", 0) end }
        end
        photo = helper.fakePhoto(meta)
        photo.requestJpegThumbnail = function(_, w, h)
            calls[#calls + 1] = { "request", w, h }
            if case == "request raises" then error("unavailable") end
            return request
        end
        local other = helper.fakePhoto({ id = "8" })
        local catalog = helper.fakeCatalog({ photos = { photo, other } })
        view = { module = module, active = photo, selected = { photo }, sources = { "collection" } }
        if case == "cold" or case == "miss" then
            view.active, view.selected = other, { other }
        end
        catalog.getTargetPhoto = function() return view.active end
        catalog.getTargetPhotos = function() return view.selected end
        catalog.setSelectedPhotos = function(_, active, list)
            view.active, view.selected = active, list
        end
        catalog.getActiveSources = function() return view.sources end
        catalog.setActiveSources = function(_, sources) view.sources = sources end
        local files = { ["/tmp"] = "directory", ["/p/a.arw"] = not (unit and unit.offline) and "file" or nil }
        local function exists(path) return files[path] or false end
        local exports = helper.fakeExports({ exists = exists, write = function(path) files[path] = "file" end })
        local temp = "/tmp"
        if unit and unit.full then
            temp = os.tmpname()
            os.remove(temp)
            assert.are.equal(0, os.execute("mkdir -p '" .. temp .. "'"))
            finally(function() os.execute("rm -rf '" .. temp .. "'") end)
            files[temp], calls.temp = "directory", temp
        end
        helper.installImport({
            LrApplication = {
                activeCatalog = function() return catalog end,
                developPresetFolders = function() return {} end,
                getDevelopPresetsForPlugin = function()
                    local presets = {}
                    for _, values in ipairs(unit.presets or {}) do
                        presets[#presets + 1] = {
                            getName = function() return "Film" end,
                            getSetting = function() return values end,
                        }
                    end
                    return presets
                end,
            },
            LrApplicationView = {
                getCurrentModuleName = function() return view.module end,
                switchToModule = function(name)
                    view.module = name
                    calls.modules = calls.modules or {}
                    table.insert(calls.modules, name)
                end,
            },
            LrDevelopController = {
                stopTracking = function() end,
                getSelectedTool = function() return unit and unit.tool or "loupe" end,
            },
            LrTasks = { pcall = pcall, sleep = function() end },
            LrStringUtils = { lower = string.lower, encodeBase64 = function(s) return "b64(" .. s .. ")" end },
            LrPathUtils = {
                getStandardFilePath = function() return temp end,
                child = function(dir, name) return dir .. "/" .. name end,
                parent = function(path) return path:match("^(.+)/[^/]+$") end,
            },
            LrFileUtils = {
                exists = exists,
                createAllDirectories = function(path)
                    files[path] = "directory"
                    if unit and unit.full and not unit.unwritable then os.execute("mkdir -p '" .. path .. "'") end
                    return true, true
                end,
            },
            LrExportSession = exports.LrExportSession,
        })
        package.loaded["export/HandlerPreview"] = nil
        package.loaded["export/HandlerExport"] = nil
        package.loaded["develop/HandlerDevelop"] = nil
        package.loaded["develop/DevelopSession"] = nil
        package.loaded["catalog/PhotoSources"] = nil
        local handler = require "export/HandlerExport"
        local context = helper.requestContext(unit and unit.seconds)
        local function saved()
            local develop = unit and unit.develop
            if unit and (unit.variants or develop) then
                local selections = {}
                for i, variant in ipairs(unit.variants or { { develop = develop } }) do
                    selections[i] = variant.develop or {}
                end
                local prepared = require("export/HandlerPreview").prepareRenders({
                    photo_ids = { unit.photo_id },
                    developments = selections,
                })
                local row = prepared.rows[1]
                if unit.prepareOnly then return row end
                if row.failed then require("shared/Reply").refuse(row.failed) end
                if unit.after then meta.developSettings = unit.after end
                if develop then
                    develop = {
                        base = row.base,
                        companions = row.companions,
                        settings = develop.settings,
                    }
                end
            end
            return handler.renderSaved({
                photo_id = unit and unit.photo_id or 7,
                long_edge = not (unit and unit.full) and 864 or nil,
                tool = unit and unit.full and "get_photo_detail" or "render_photo",
                develop = develop,
                label = unit and unit.label,
                sheet = unit and unit.sheet,
            }, context)
        end
        if unit then
            local class, reply
            class, reply, calls.created = helper.outcomeOf(saved, context)
            assert.are.same({}, context.ledger:live())
            assert.are.equal(0, #exports.sessions)
            assert.are.same(
                unit.after or unit.before or { Exposure2012 = 1.25, Temperature = 5500, Tint = unit.photo_id },
                meta.developSettings
            )
            return reply, calls, class, context.warnings
        end
        local result
        if locked then
            handler.exportPhotos(
                { photo_ids = { "7" }, destination = "/tmp/out" },
                helper.requestContext(nil, {
                    title = "export_photos",
                    isCanceled = function()
                        if not result then
                            local before = #exports.sessions
                            local class, reply = helper.outcomeOf(saved, context)
                            result = { class = class, reply = reply }
                            if class == "answered" and reply.data and reply.data.needs_copy then
                                local copyContext = helper.requestContext()
                                local copyClass, copyReply = helper.outcomeOf(
                                    function()
                                        return handler.renderCopy({ photo_id = 7, tool = "render_photo" }, copyContext)
                                    end,
                                    copyContext
                                )
                                result.copy =
                                    { class = copyClass, reply = copyReply, written = copyContext.ledger:live() }
                            end
                            result.sessions = #exports.sessions - before
                        end
                        return false
                    end,
                })
            )
        else
            result = saved()
        end
        return result, calls, released, exports.sessions, context, params
    end

    for _, mode in ipairs({ "library", "develop" }) do
        it("uses the final negative in " .. mode .. " without an export, wait or ledger entry", function()
            local data, calls, released, sessions, context, params = render("hit", mode)
            assert.are.equal(0, #sessions)
            assert.are.same({}, context.ledger:live())
            assert.are.same({}, context.warnings)
            assert.are.same({
                photo_id = "7",
                width = 864,
                height = 531,
                route = "private",
                left_on_photo = {},
                image = { mime_type = "image/jpeg", data = "b64(JPEG)" },
            }, data)
            assert.are.same({
                { "request", 864, 864 },
                { "load", 864, 864 },
                settings = { Exposure2012 = 1.25 },
                full = true,
                options = {
                    parameters = params,
                    orientation = "BC",
                    width = 864,
                    height = 864,
                    colorSpace = "sRGB",
                    bitDepth = 8,
                    quality = 0.8,
                    includeMetadata = false,
                    includeColorProfile = true,
                    allowUpsampling = false,
                },
            }, calls)
            assert.are.same({ "negative", "request" }, released)
        end)
    end

    it("routes unavailable saved settings to the temporary copy after a Develop open, with the key named", function()
        local data, calls, _, sessions, context = render("unavailable", "library")
        assert.are.same({ photo_id = "7", needs_copy = true }, data)
        assert.is_nil(calls.settings)
        assert.are.equal(0, #sessions)
        assert.are.same({ "develop", "library" }, calls.modules)
        assert.matches("IncrementalTint", table.concat(context.warnings))
    end)

    it("opens a cold photo in Develop, renders it privately at once and restores the view", function()
        local data, calls, _, sessions, context = render("cold", "library")
        assert.are.equal("private", data.route)
        assert.are.same({}, data.left_on_photo)
        assert.are.same({ "develop", "7" }, calls.warmedIn)
        assert.are.equal(0, #sessions)
        assert.are.same({ "develop", "library" }, calls.modules)
        assert.are.equal("library", view.module)
        assert.are.equal("8", view.active.localIdentifier)
        assert.are.same({}, context.ledger:live())
    end)

    it("sends a photo still cold after its Develop open to the temporary copy without exporting it", function()
        local data, calls, _, sessions, context = render("miss", "library")
        assert.are.same({ photo_id = "7", needs_copy = true }, data)
        assert.are.equal(0, #sessions)
        assert.are.same({ "develop", "library" }, calls.modules)
        assert.are.equal("8", view.active.localIdentifier)
        assert.are.same({}, context.ledger:live())
        assert.are.same(
            { "Lightroom may fill in default settings on this photo shortly after the call." },
            context.warnings
        )
    end)

    it(
        "leaves a cold photo remaining, unopened, when the temporary copy that may follow the open cannot start",
        function()
            local reply, calls = render("miss", "library", false, { photo_id = 7, seconds = 150 })
            assert.are.same({ 7 }, reply.remaining)
            assert.is_nil(calls.modules)
        end
    )

    it("renders a warm photo while Develop shows the crop tool", function()
        local reply, calls, class = render("hit", "develop", false, { photo_id = 7, tool = "crop" })
        assert.are.equal("answered", class)
        assert.are.equal("private", reply.data.route)
        assert.is_nil(calls.modules)
    end)

    it("refuses a cold photo it would have to open while Develop shows the crop tool", function()
        local reply, calls, class = render("cold", "develop", false, { photo_id = 7, tool = "crop" })
        assert.are.equal("failed", class)
        assert.are.equal(
            "the crop tool is open in Develop: finish or cancel the crop in Lightroom, then call again"
                .. " Warnings: Lightroom may fill in default settings on this photo shortly after the call.",
            reply
        )
        assert.is_nil(calls.warmedIn)
        assert.are.equal("8", view.active.localIdentifier)
    end)

    it(
        "leaves a cold photo remaining when the time left after the first attempt cannot cover a Develop open",
        function()
            local reply, calls = render("miss", "library", false, { photo_id = 7, seconds = 50, loadSeconds = 10 })
            assert.are.same({ 7 }, reply.remaining)
            assert.is_nil(calls.modules)
        end
    )

    it("requires a copy for an incomplete development overlay", function()
        local reply, calls, _, warnings = render(
            "hit",
            "library",
            false,
            { photo_id = 7, after = { IncrementalTint = -999999 }, develop = { settings = { Exposure2012 = 1 } } }
        )
        assert.is_true(reply.data.needs_copy)
        assert.is_nil(calls.settings)
        assert.matches("IncrementalTint", table.concat(warnings))
    end)

    it("names the original photo for a private sheet cell", function()
        local reply = render("hit", "library", false, { photo_id = 7, sheet = true })
        assert.are.equal("a.arw", reply.data.file_name)
    end)

    local FULL = { photo_id = 7, full = true, cropped = { width = 6000, height = 4000 }, rendered = { 6000, 4000 } }

    local function full(overrides)
        local unit = {}
        for key, value in pairs(FULL) do
            unit[key] = value
        end
        for key, value in pairs(overrides or {}) do
            unit[key] = value
        end
        return unit
    end

    it("renders get_photo_detail's whole cropped frame privately into a file of its own, exporting nothing", function()
        local reply, calls, class = render("hit", "library", false, full())
        assert.are.equal("answered", class, tostring(reply))
        local folder = calls.temp .. "/lightroom-agent-detail/0-1"
        assert.are.same({
            photo_id = "7",
            path = folder .. "/7.jpg",
            route = "private",
            left_on_photo = {},
            width = 6000,
            height = 4000,
        }, reply.data)
        local file = assert(io.open(folder .. "/7.jpg", "rb"))
        assert.are.equal("JPEG", file:read("*a"))
        file:close()
        assert.are.same({ folder }, calls.created)
        assert.are.same({ 6000, 6000, 1, "sRGB", false }, {
            calls.options.width,
            calls.options.height,
            calls.options.quality,
            calls.options.colorSpace,
            calls.options.allowUpsampling,
        })
    end)

    it("asks the negative for the rounded long edge of a fractional cropped frame and keeps that frame", function()
        local reply, calls = render(
            "hit",
            "library",
            false,
            full({ cropped = { width = 11999.999999999998, height = 8000 }, rendered = { 12000, 8000 } })
        )
        assert.are.same({ "request", 12000, 12000 }, calls[1])
        assert.are.same({ "load", 12000, 12000 }, calls[2])
        assert.are.same({ "private", 12000, 8000 }, { reply.data.route, reply.data.width, reply.data.height })
    end)

    for _, rendered in ipairs({ { 2560, 1707 }, { 6000, 3999 } }) do
        it(
            "sends a full-frame render the negative gives at "
                .. rendered[1]
                .. "x"
                .. rendered[2]
                .. " to the temporary copy, writing no file",
            function()
                local reply, calls = render("hit", "develop", false, full({ rendered = rendered }))
                assert.are.same({ photo_id = "7", needs_copy = true }, reply.data)
                assert.are.same({}, calls.created or {})
            end
        )
    end

    it("sends a photo with no cropped dimensions to the temporary copy for its whole frame", function()
        local reply, calls, _, warnings = render("hit", "library", false, full({ cropped = false }))
        assert.are.same({ photo_id = "7", needs_copy = true }, reply.data)
        assert.is_nil(calls.options)
        assert.are.same(
            { "Private render unavailable: Lightroom reported no cropped dimensions for this photo" },
            warnings
        )
    end)

    it(
        "refuses a full-frame render of a photo whose original is missing before any negative or Develop open",
        function()
            local reply, calls = render("cold", "library", false, full({ offline = true }))
            assert.are.same({
                {
                    photo_id = "7",
                    reason = "Full resolution requires the original file; only a Smart Preview is available",
                },
            }, reply.failed)
            assert.is_nil(calls[1])
            assert.is_nil(calls.modules)
        end
    )

    it("fails a full-frame render whose file cannot be written, handing its folder to the server", function()
        local reply, calls, class = render("hit", "library", false, full({ unwritable = true }))
        assert.are.equal("failed", class)
        assert.matches(
            "Could not write the render " .. calls.temp .. "/lightroom-agent-detail/0-1/7.jpg",
            reply,
            1,
            true
        )
        assert.are.same({ calls.temp .. "/lightroom-agent-detail/0-1" }, calls.created)
    end)

    local film = { preset_name = "Film" }

    it("merges an ordinary resolved preset over each warm photo in order without a write", function()
        local rendered = {}
        for _, id in ipairs({ 7, 4, 9 }) do
            local reply, calls = render("hit", "library", false, {
                photo_id = id,
                develop = { preset = film },
                presets = { { Exposure2012 = -0.5, Vibrance = 15 } },
            })
            rendered[#rendered + 1] = { reply.data.photo_id, reply.data.route, calls.settings }
        end
        assert.are.same({
            { "7", "private", { Exposure2012 = -0.5, Vibrance = 15, Temperature = 5500, Tint = 7 } },
            { "4", "private", { Exposure2012 = -0.5, Vibrance = 15, Temperature = 5500, Tint = 4 } },
            { "9", "private", { Exposure2012 = -0.5, Vibrance = 15, Temperature = 5500, Tint = 9 } },
        }, rendered)
    end)

    it("labels both the saved frame and a cool variant, with explicit keys last", function()
        local base, saved = render("hit", "library", false, { photo_id = 7, label = "base" })
        local cool, changed = render("hit", "library", false, {
            photo_id = 7,
            label = "cool",
            develop = { settings = { Temperature = 4800 } },
        })
        local _, layered = render("hit", "library", false, {
            photo_id = 7,
            develop = { preset = film, settings = { Exposure2012 = 2 } },
            presets = { { Exposure2012 = -1, Vibrance = 5 } },
        })
        assert.are.same({ Exposure2012 = 1.25, Temperature = 5500, Tint = 7 }, saved.settings)
        assert.are.same(
            { Exposure2012 = 1.25, Temperature = 4800, Tint = 7, WhiteBalance = "Custom" },
            changed.settings
        )
        assert.are.same({ Exposure2012 = 2, Temperature = 5500, Tint = 7, Vibrance = 5 }, layered.settings)
        assert.are.same(
            { "base", "private", "cool", "private" },
            { base.data.label, base.data.route, cool.data.label, cool.data.route }
        )
    end)

    it("renders explicit settings privately in the form set_develop_settings writes", function()
        local curve = { 0, 0, 22, 16, 255, 255 }
        local _, calls = render("hit", "library", false, {
            photo_id = 7,
            develop = { settings = { ToneCurvePV2012 = curve, Temperature = 4800 } },
        })
        assert.are.same({
            Exposure2012 = 1.25,
            Temperature = 4800,
            Tint = 7,
            WhiteBalance = "Custom",
            ToneCurvePV2012 = curve,
        }, calls.settings)
    end)

    it(
        "renders an explicit point curve with its Extended companion on a photo that holds the Extended field",
        function()
            local curve, identity = { 0, 0, 22, 16, 255, 255 }, { 0, 0, 255, 255 }
            local _, calls = render("hit", "library", false, {
                photo_id = 7,
                before = { Exposure2012 = 1.25, ToneCurvePV2012 = identity, ExtendedToneCurvePV2012 = identity },
                develop = { settings = { ToneCurvePV2012 = curve } },
            })
            assert.are.same({
                Exposure2012 = 1.25,
                ToneCurvePV2012 = curve,
                ExtendedToneCurvePV2012 = curve,
            }, calls.settings)
        end
    )

    local function camera(model)
        return {
            candidates = {
                {
                    kind = "dcp",
                    name = "Standard",
                    group = "Camera Matching",
                    camera = model,
                    settings = { CameraProfile = "Standard", Look = {} },
                },
            },
            bases = {},
        }
    end

    it("renders Gray Mixer after a B&W profile and preset on a temporary copy", function()
        local photo = helper.fakePhoto({
            id = "7",
            path = "/a.cr3",
            fileFormat = "RAW",
            developSettings = { CameraProfile = "Adobe Standard", ConvertToGrayscale = false },
        })
        local catalog = helper.fakeCatalog({ photos = { photo } })
        helper.installImport({ LrApplication = { activeCatalog = function() return catalog end } })
        package.loaded["export/HandlerPreview"] = nil
        local preview = require "export/HandlerPreview"
        local profile = {
            name = "B&W 01",
            group = "B&W",
            kind = "look",
            uuid = "484F0802EF53449FBAC5858BC9D17B5E",
            raw = true,
            monochrome = true,
            settings = { Look = { Name = "B&W 01" }, ConvertToGrayscale = true },
        }
        local prepared = preview.prepareRenders({
            photo_ids = { "7" },
            developments = { { profile = { candidates = { profile }, bases = {} }, keys = { "ConvertToGrayscale" } } },
        })
        assert.are.same({
            { photo_id = "7", copy = true, companions = { { key = "ConvertToGrayscale", value = true } } },
        }, prepared.rows)
        local trial = helper.temporaryRender({
            profile = { candidates = { profile }, bases = {} },
            companions = prepared.rows[1].companions,
            preset = { preset_name = "Trial" },
            settings = { GrayMixerRed = -40 },
        }, { preset = { GrayMixerRed = -5, Contrast2012 = 5 } })
        assert.are.equal("answered", trial.class, tostring(trial.answer))
        assert.is_true(trial.beforePreset.ConvertToGrayscale)
        assert.are.same({ Name = "B&W 01" }, trial.beforePreset.Look)
        assert.is_nil(trial.beforePreset.GrayMixerRed)
        assert.are.same({
            CameraProfile = "Adobe Standard",
            Exposure2012 = 0,
            Look = { Name = "B&W 01" },
            ConvertToGrayscale = true,
            Contrast2012 = 5,
            GrayMixerRed = -40,
        }, trial.rendered)
        assert.are.equal("9", trial.exported)
        assert.is_string(trial.answer.data.path)
        assert.are.equal("temporary_copy", trial.answer.data.route)
        assert.are.same({ "9" }, trial.removed)
        assert.are.same({ CameraProfile = "Adobe Standard", Exposure2012 = 0 }, trial.source.developSettings)
        assert.is_nil(trial.source.__writes)
        assert.is_false(photo:getDevelopSettings().ConvertToGrayscale)
    end)

    for _, item in ipairs({
        { "Preset not found", { preset = film } },
        { "ambiguous", { preset = film }, { {}, {} } },
        { "Nikon", { profile = camera("Nikon") } },
        { "JPG", { settings = { Temperature = 4800 } }, nil, "JPG" },
        {
            "DNG",
            { preset = film, settings = { Temperature = 4800 } },
            { { Temperature = 5500, Tint = 7 } },
            "DNG",
            { WhiteBalance = "As Shot" },
        },
    }) do
        it("refuses before acquisition: " .. item[1], function()
            local reason, calls, class = render("hit", "library", false, {
                photo_id = 7,
                develop = item[2],
                presets = item[3],
                format = item[4],
                after = item[5],
            })
            assert.are.same({}, calls)
            assert.are.equal("failed", class)
            assert.matches(item[1], reason, 1, true)
            if item[1] == "Preset not found" or item[1] == "ambiguous" then assert.matches("Film", reason, 1, true) end
        end)
    end

    for _, item in ipairs({
        { "Preset not found", { preset = film } },
        { "ambiguous", { preset = film }, { {}, {} } },
    }) do
        it("checks the second variant before touching a cold saved frame: " .. item[1], function()
            local reason, calls, class = render("miss", "library", false, {
                photo_id = 7,
                presets = item[3],
                variants = { {}, { develop = item[2] } },
            })
            assert.are.same({}, calls)
            assert.are.equal("failed", class)
            assert.matches(item[1], reason, 1, true)
        end)
    end

    for _, change in ipairs({
        {
            key = "Glow",
            before = { Glow = 32, Exposure2012 = 0 },
            after = { Glow = 0, Exposure2012 = 1 },
            edits = { GlowStyle = 2 },
        },
        { key = "Glow", before = { Glow = 32 }, after = {}, edits = { GlowStyle = 2 } },
        { key = "CropRight", before = {}, after = { CropRight = 0.3 }, edits = { CropLeft = 0.5 } },
    }) do
        it("refuses before acquisition when the validated " .. change.key .. " changes between turns", function()
            local reason, calls, class = render("hit", "library", false, {
                photo_id = 7,
                before = change.before,
                after = change.after,
                develop = { keys = { change.key }, settings = change.edits },
            })
            assert.are.same({}, calls)
            assert.are.equal("failed", class)
            assert.matches(change.key, reason, 1, true)
        end)
    end

    it("uses the fresh exposure and the preset's Glow even if saved Glow changed", function()
        local _, calls = render("hit", "library", false, {
            photo_id = 7,
            before = { Glow = 32, Exposure2012 = 0 },
            after = { Glow = 0, Exposure2012 = 1 },
            develop = { preset = film, keys = { "Glow" }, settings = { GlowStyle = 2 } },
            presets = { { Glow = 25 } },
        })
        assert.are.same({ Glow = 25, GlowStyle = 2, Exposure2012 = 1 }, calls.settings)
    end)

    it("returns only the effective companions, with preset values ahead of stored values", function()
        local photo = helper.fakePhoto({
            id = "7",
            path = "/a.cr3",
            developSettings = { Glow = 4, ConvertToGrayscale = false, Tint = 20 },
        })
        local catalog = helper.fakeCatalog({ photos = { photo } })
        local lookups = 0
        helper.installImport({
            LrApplication = {
                activeCatalog = function() return catalog end,
                developPresetFolders = function() return {} end,
                getDevelopPresetsForPlugin = function()
                    return {
                        {
                            getName = function() return "Film" end,
                            getSetting = function()
                                lookups = lookups + 1
                                return { Glow = 25, Exposure2012 = 1 }
                            end,
                        },
                    }
                end,
            },
        })
        package.loaded["develop/HandlerDevelop"] = nil
        package.loaded["export/HandlerPreview"] = nil
        local prepared = require("export/HandlerPreview").prepareRenders({
            photo_ids = { "/a.cr3", 7, 999 },
            developments = { { preset = film, keys = { "Glow", "ConvertToGrayscale" } } },
        })
        assert.are.equal(1, lookups)
        assert.are.same({
            {
                photo_id = "7",
                base = { Glow = 25, Exposure2012 = 1 },
                companions = { { key = "Glow", value = 25 }, { key = "ConvertToGrayscale", value = false } },
            },
            {
                photo_id = "7",
                base = { Glow = 25, Exposure2012 = 1 },
                companions = { { key = "Glow", value = 25 }, { key = "ConvertToGrayscale", value = false } },
            },
            { not_found = true },
        }, prepared.rows)
    end)

    for _, case in ipairs({
        { "the treatment a preset's Look converts to", "muted_bw", true },
        { "the photo's own treatment under a preset that converts nothing", "pg02", false },
    }) do
        it("resolves the ConvertToGrayscale companion to " .. case[1], function()
            local photo = helper.fakePhoto({
                id = "7",
                path = "/a.cr3",
                developSettings = { ConvertToGrayscale = false },
            })
            local catalog = helper.fakeCatalog({ photos = { photo } })
            local recorded = helper.recordedPreset(case[2])
            recorded.ConvertToGrayscale = nil
            helper.installImport({
                LrApplication = {
                    activeCatalog = function() return catalog end,
                    developPresetFolders = function() return {} end,
                    getDevelopPresetsForPlugin = function()
                        return {
                            { getName = function() return "Film" end, getSetting = function() return recorded end },
                        }
                    end,
                },
            })
            package.loaded["develop/HandlerDevelop"] = nil
            package.loaded["export/HandlerPreview"] = nil
            local prepared = require("export/HandlerPreview").prepareRenders({
                photo_ids = { 7 },
                developments = { { preset = film, keys = { "ConvertToGrayscale" } } },
            })
            assert.are.same({ { key = "ConvertToGrayscale", value = case[3] } }, prepared.rows[1].companions)
        end)
    end

    it("fails only the photo whose companion is unavailable and prepares the others", function()
        local photos = {}
        for index, glow in ipairs({ 4, -999999, 6 }) do
            photos[index] = helper.fakePhoto({
                id = tostring(6 + index),
                path = "/" .. index .. ".cr3",
                developSettings = { Glow = glow },
            })
        end
        local catalog = helper.fakeCatalog({ photos = photos })
        helper.installImport({ LrApplication = { activeCatalog = function() return catalog end } })
        package.loaded["develop/HandlerDevelop"] = nil
        package.loaded["export/HandlerPreview"] = nil

        local prepared = require("export/HandlerPreview").prepareRenders({
            photo_ids = { 7, 8, 9 },
            developments = { { keys = { "Glow" } } },
        })

        assert.are.same({
            { photo_id = "7", companions = { { key = "Glow", value = 4 } } },
            { photo_id = "8", failed = "Glow is unavailable for photo 8" },
            { photo_id = "9", companions = { { key = "Glow", value = 6 } } },
        }, prepared.rows)
    end)

    it("leaves a unit remaining if queue time consumed its render reserve", function()
        local reply, calls = render("hit", "library", false, { photo_id = 7, seconds = 42 })
        assert.are.same({}, calls)
        assert.are.same({ 7 }, reply.remaining)
    end)

    for _, saved in ipairs({
        { WhiteBalance = "As Shot", Temperature = 5700, Tint = 15 },
        { WhiteBalance = "Auto", Temperature = 7500, Tint = 22, AutoWhiteVersion = 134348800 },
    }) do
        it("renders " .. saved.WhiteBalance .. " on a copy with and without Auto Tone", function()
            local settings = { WhiteBalance = saved.WhiteBalance }
            local reply, calls, class, warnings = render("hit", "library", false, {
                photo_id = 7,
                after = saved,
                develop = { settings = settings },
            })
            assert.are.equal("answered", class, tostring(reply))
            assert.are.same({}, calls)
            assert.are.same({}, warnings)
            assert.are.same({ photo_id = "7", needs_copy = true }, reply.data)
            for _, development in ipairs({ { settings = settings }, { settings = settings, auto_tone = true } }) do
                local trial = helper.temporaryRender(development, { saved = saved })
                assert.are.equal("answered", trial.class, tostring(trial.answer))
                assert.are.equal("temporary_copy", trial.answer.data.route)
                assert.are.same({}, trial.answer.warnings or {})
                assert.are.same({ "apply", "apply" }, trial.copy.__writes)
                assert.are.equal(saved.WhiteBalance, trial.rendered.WhiteBalance)
                assert.are.equal(saved.Temperature, trial.rendered.Temperature)
                assert.are.equal(saved.Tint, trial.rendered.Tint)
                assert.are.equal(development.auto_tone and 2 or nil, trial.rendered.Exposure2012)
                assert.are.same({ "9" }, trial.removed)
            end
        end)
    end

    it("names the original photo when a lens scale has no effect on the temporary copy", function()
        local trial = helper.temporaryRender({ settings = { LensProfileDistortionScale = 75 } })
        assert.are.equal("answered", trial.class, tostring(trial.answer))
        assert.are.equal("temporary_copy", trial.answer.data.route)
        assert.are.equal(75, trial.rendered.LensProfileDistortionScale)
        assert.is_nil(trial.source.developSettings.LensProfileDistortionScale)
        assert.are.same({ "9" }, trial.removed)
        assert.matches("LensProfileDistortionScale on photo 7 has no effect", trial.answer.warnings[1])
    end)

    it("names the original photo and never its temporary copy when a lens profile there does not resolve", function()
        local trial = helper.temporaryRender(
            { settings = { LensProfileEnable = 1 } },
            { copyThumbnail = function(_, _, _, cb) cb(nil, "error loading thumb") end }
        )
        assert.are.equal("answered", trial.class, tostring(trial.answer))
        assert.are.equal("temporary_copy", trial.answer.data.route)
        assert.are.equal(1, trial.rendered.LensProfileEnable)
        assert.are.same({ "9" }, trial.removed)
        assert.are.same({
            "LensProfileEnable on photo 7 corrects nothing until a lens profile resolves:"
                .. " Lightroom resolved no lens profile for it, and its render was not confirmed:"
                .. ' Lightroom still had no preview pixels for the photo (it answered "error loading thumb"'
                .. " until the time ran out); ask again later",
        }, trial.answer.warnings)
    end)

    it("refuses mixed white balance inputs before private acquisition", function()
        local reason, calls, class = render("hit", "library", false, {
            photo_id = 7,
            develop = { settings = { WhiteBalance = "As Shot", Temperature = 5000, Tint = 10 } },
        })
        assert.are.equal("failed", class)
        assert.matches("Custom", reason)
        assert.are.same({}, calls)
    end)

    it("refuses mixed white balance inputs before creating a temporary copy", function()
        local trial = helper.temporaryRender({ settings = { WhiteBalance = "Auto", Tint = 0 }, auto_tone = true })
        assert.are.equal(0, trial.created)
        assert.are.equal("failed", trial.class)
        assert.matches("Custom", trial.answer)
    end)

    it("requests a copy on a private miss without exporting the saved settings", function()
        local reply = render("miss", "library", false, { photo_id = 7, develop = { settings = { Exposure2012 = 1 } } })
        assert.are.same({ photo_id = "7", needs_copy = true }, reply.data)
        assert.are.same(
            { "Lightroom may fill in default settings on this photo shortly after the call." },
            reply.warnings
        )
    end)

    for _, item in ipairs({
        { { profile = camera("Canon EOS R7") } },
        { { preset = film }, { { MaskGroupBasedCorrections = { { CorrectionID = "m" } } } } },
        { { preset = film }, { { Look = { Name = "Artistic" } } } },
        { { preset = film }, { { Table_ABC = "table" } } },
        { { preset = film }, { { FilterList = { Filters = { { Name = "Enhance" } } } } } },
        { { preset = film }, { { LensBlur = { Amount = 20 } } } },
        { { preset = film }, { { AutoTone = true } } },
    }) do
        it("requires a copy at preparation for " .. tostring(item[2] and next(item[2][1]) or "profile"), function()
            local reply, calls = render(
                "hit",
                "library",
                false,
                { photo_id = 7, develop = item[1], presets = item[2], prepareOnly = true }
            )
            assert.are.same({}, calls)
            assert.are.same({ photo_id = "7", copy = true }, reply.data)
        end)
    end

    it("rejects a changed companion before writing explicit keys on a temporary copy", function()
        local trial =
            helper.temporaryRender({ settings = { GlowStyle = 2 }, companions = { { key = "Glow", value = 32 } } })
        assert.are.equal("failed", trial.class)
        assert.matches("Glow changed", trial.answer, 1, true)
        assert.is_nil(trial.copy.__writes)
        assert.are.same({ "9" }, trial.removed)
    end)

    it("refuses an offline photo without a Smart Preview before the Develop session or copy", function()
        local trial = helper.temporaryRender({ auto_tone = true }, { offline = true })
        assert.are.equal("failed", trial.class)
        assert.are.same(
            { reason = "The file could not be found.", created = 0 },
            { reason = trial.answer, created = trial.created, sourcesRead = trial.sourcesRead }
        )
        assert.are.same({}, trial.written)
    end)

    it("renders a temporary copy of an offline photo with a Smart Preview", function()
        local trial = helper.temporaryRender(
            { auto_tone = true },
            { offline = true, smartPreviewInfo = { smartPreviewPath = "/previews/7.dng" } }
        )
        assert.are.equal("answered", trial.class, tostring(trial.answer))
        assert.are.equal("temporary_copy", trial.answer.data.route)
        assert.are.same({ "Photo 7: rendered from a Smart Preview (original missing)" }, trial.answer.warnings)
        assert.are.equal("9", trial.exported)
        assert.are.same({ "9" }, trial.removed)
    end)

    it("returns the original filename for a temporary copy sheet cell", function()
        local trial = helper.temporaryRender({ auto_tone = true }, { sheet = true })
        assert.are.equal("answered", trial.class, tostring(trial.answer))
        assert.are.equal("photo.cr3", trial.answer.data.file_name)
        assert.are.same({ trial.answer.data.path:match("^(.+)/[^/]+$") }, trial.createdFolders)
        assert.are.same({}, trial.written)
        assert.are.equal("9", trial.exported)
        assert.are.same({ "9" }, trial.removed)
    end)

    it("removes a failed copy rendition and reports its folder to the server", function()
        local trial = helper.temporaryRender({ auto_tone = true }, { renderMessage = "render failed" })
        assert.are.equal("failed", trial.class)
        assert.are.equal("Temporary copy 9 was removed. Render failed: render failed", trial.answer)
        assert.are.same({ "9" }, trial.removed)
        assert.are.same({}, trial.written)
        local directory = trial.renderPath:match("^(.+)/photo%.jpg$")
        assert.are.same({ directory }, trial.createdFolders)
        assert.are.equal("directory", trial.files[directory])
        assert.is_nil(trial.files[trial.renderPath])
    end)

    it("applies a profile, preset, explicit settings and Auto to the temporary copy in order", function()
        local trial = helper.temporaryRender({
            profile = {
                candidates = {
                    {
                        kind = "xmp",
                        raw = true,
                        name = "Adobe Color",
                        group = "Adobe",
                        settings = { Look = { Name = "Adobe Color", UUID = "COLOR" } },
                    },
                },
                bases = {},
            },
            preset = { preset_name = "Trial" },
            settings = { Exposure2012 = 1 },
            auto_tone = true,
        }, { preset = { Contrast2012 = 25, Exposure2012 = -1 } })
        assert.are.equal("answered", trial.class, tostring(trial.answer))
        assert.matches("Lightroom Agent", trial.name, 1, true)
        assert.are.same({ "develop", "9", 1 }, trial.auto)
        assert.are.same({
            CameraProfile = "Adobe Standard",
            Look = { Name = "Adobe Color", UUID = "COLOR" },
            Contrast2012 = 25,
            Exposure2012 = 2,
        }, trial.rendered)
        assert.are.equal("9", trial.exported)
        assert.are.same({ "9" }, trial.removed)
        assert.are.equal(2, #trial.photos)
        assert.are.same({ CameraProfile = "Adobe Standard", Exposure2012 = 0 }, trial.source.developSettings)
        assert.is_nil(trial.source.__writes)
        assert.is_nil(trial.source.__appliedPreset)
        assert.are.same({ "map", { "collection" }, "8", "8", "7" }, {
            trial.view.module,
            trial.view.sources,
            trial.view.active.localIdentifier,
            trial.view.selected[1].localIdentifier,
            trial.view.selected[2].localIdentifier,
        })
        local data = trial.answer.data
        assert.are.same({ "7", "temporary_copy", {} }, { data.photo_id, data.route, data.left_on_photo })
        assert.is_string(data.path)
    end)

    for _, case in ipairs({
        { "refuse", "failed", "left in the catalog" },
        { "promoted", "failed", "left in the catalog" },
        { "dangling", "failed", "left in the catalog" },
        { "unreadable", "failed", "left in the catalog" },
        { "promotedDuringSelection", "failed", "left in the catalog" },
        { "expireCleanup", "failed", "left in the catalog" },
        { "slowSource", "failed", "left in the catalog" },
        { "afterSelection", "failed", "left in the catalog" },
        { "changedMaster", "failed", "left in the catalog" },
    }) do
        it("reports temporary copy cleanup: " .. case[1], function()
            local trial = helper.temporaryRender({ settings = { Exposure2012 = 1 } }, { [case[1]] = true })
            assert.are.equal("answered", trial.class, tostring(trial.answer))
            assert.is_string(trial.answer.data.path)
            assert.are.equal(0, #trial.removed)
            assert.is_table(trial.answer[case[2]])
            local issue = trial.answer[case[2]][1]
            assert.are.same({ "7", "9" }, { issue.photo_id, issue.copy_photo_id })
            assert.matches("9", issue.reason, 1, true)
            assert.matches(case[3], issue.reason, 1, true)
        end)
    end

    it("leaves the copy selected for a command that runs after the full confirmation wait", function()
        local trial = helper.temporaryRender({ settings = { Exposure2012 = 1 } }, { unconfirmed = true })
        trial.land()
        assert.are.same({ "9" }, trial.removed)
        assert.are.same({ "all" }, trial.view.sources)
        assert.are.equal("library", trial.view.module)
        assert.is_true(helper.clock - trial.sentAt >= 10)
        assert.is_string(trial.answer.data.path)
        assert.are.same({ "7", "9" }, { trial.answer.unknown[1].photo_id, trial.answer.unknown[1].copy_photo_id })
        assert.matches("not confirmed", trial.answer.unknown[1].reason, 1, true)
        assert.matches("before changing", trial.answer.warnings[1], 1, true)
    end)

    it("checks the master outside the previous selection even when the copy disappeared", function()
        local trial = helper.temporaryRender(
            { settings = { Exposure2012 = 1 } },
            { masterOutside = true, loseMaster = true }
        )
        assert.is_table(trial.answer.unknown)
        assert.matches("missing from the catalog: 7", trial.answer.unknown[1].reason, 1, true)
        assert.matches("copy 9 was removed", trial.answer.unknown[1].reason, 1, true)
        assert.is_nil(trial.answer.unknown[1].reason:find("not confirmed", 1, true))
    end)

    it("confirms a temporary copy through its family despite a stale UUID and an earlier count drop", function()
        local trial = helper.temporaryRender({ settings = { Exposure2012 = 1 } }, { stale = true, familyLag = 0.5 })
        assert.is_nil(trial.answer.unknown)
        assert.is_true(helper.clock - trial.sentAt >= 0.5)
        assert.are.equal("map", trial.view.module)
        assert.are.same({ "9" }, trial.removed)
    end)

    it("warns when making the temporary copy expanded a collapsed stack", function()
        local trial = helper.temporaryRender({ settings = { Exposure2012 = 1 } }, { collapsed = true })
        assert.are.same({ "9" }, trial.removed)
        assert.is_table(trial.answer.warnings)
        assert.matches("expanded", trial.answer.warnings[1], 1, true)
        assert.matches("7", trial.answer.warnings[1], 1, true)
    end)

    for _, case in ipairs({
        { "unchanged Auto", { settings = { Exposure2012 = 2 }, auto_tone = true }, {}, "Auto Tone", "read this photo" },
        { "stale copy", { settings = { Exposure2012 = 1 } }, { staleAI = true }, "AI settings", "update_ai_settings" },
    }) do
        it("attributes the failure to the removed copy: " .. case[1], function()
            local trial = helper.temporaryRender(case[2], case[3])
            assert.are.equal("failed", trial.class)
            assert.matches("copy 9 was removed", trial.answer, 1, true)
            assert.matches(case[4], trial.answer, 1, true)
            assert.is_nil(trial.answer:find(case[5], 1, true))
        end)
    end

    for _, metadata in ipairs({ "intact", "dangling", "unreadable" }) do
        it("accepts a copy already gone without sending removal with " .. metadata .. " metadata", function()
            local trial = helper.temporaryRender(
                { settings = { Exposure2012 = 1 } },
                { gone = true, [metadata] = true }
            )
            assert.is_nil(trial.answer.failed)
            assert.is_nil(trial.answer.unknown)
            assert.is_nil(trial.sentAt)
            assert.is_string(trial.answer.data.path)
            for _, write in ipairs(trial.written) do
                assert.matches("/tmp/", write, 1, true)
            end
        end)
    end

    for _, kind in ipairs({ "notVirtual", "sameId" }) do
        it("never develops or removes an unverified creation: " .. kind, function()
            local trial = helper.temporaryRender({ settings = { Exposure2012 = 1 } }, { [kind] = true })
            assert.is_nil(trial.copy.__writes)
            assert.is_nil(trial.sentAt)
            assert.are.equal("unknown", trial.class)
        end)
    end

    it("reserves removal time before applying a development after a slow creation", function()
        local trial = helper.temporaryRender({ settings = { Exposure2012 = 1 } }, { slowCreate = true })
        assert.is_nil(trial.copy.__writes)
        assert.is_nil(trial.exported)
        assert.are.same({ "9" }, trial.removed)
        assert.matches("cleanup", trial.answer, 1, true)
    end)
    it("protects the cleanup reserve after export planning", function()
        local trial = helper.temporaryRender({ settings = { Exposure2012 = 1 } }, { slowPlan = true, refuse = true })
        assert.is_nil(trial.exported)
        assert.are.equal("9", trial.answer.failed[1].copy_photo_id)
        assert.matches("cleanup", trial.answer.failed[1].reason, 1, true)
    end)

    it("invalidates the copied negative even when the request has no cancel method", function()
        local data, _, released = render("no cancel", "develop")
        assert.are.equal("private", data.route)
        assert.are.same({ "negative" }, released)
    end)

    it("warns about an unreadable AI state without claiming an export on a private hit", function()
        local data, _, _, sessions, context = render("AI check raises", "develop")
        assert.are.equal("private", data.route)
        assert.are.equal(0, #sessions)
        assert.are.same(
            { "Could not check whether the AI settings of photo 7 are out of date: the query failed" },
            context.warnings
        )
    end)

    it(
        "needs no export lock to render privately, also for a cold photo it opens while export_photos holds it",
        function()
            local hit = render("hit", "library", true)
            assert.are.equal("answered", hit.class)
            assert.are.equal("private", hit.reply.data.route)
            assert.are.equal(0, hit.sessions)
            local cold, calls = render("cold", "library", true)
            assert.are.equal("answered", cold.class)
            assert.are.equal("private", cold.reply.data.route)
            assert.are.same({ "develop", "7" }, calls.warmedIn)
            assert.are.same({ "develop", "library" }, calls.modules)
            assert.is_nil(cold.copy)
            assert.are.equal(0, cold.sessions)
        end
    )

    it(
        "sends a photo still missed after its open to the copy route, which refuses while export_photos holds the lock",
        function()
            local miss, calls = render("miss", "library", true)
            assert.are.equal("answered", miss.class)
            assert.are.same({ photo_id = "7", needs_copy = true }, miss.reply.data)
            assert.are.same({
                { "request", 864, 864 },
                { "load", 864, 864 },
                { "request", 864, 864 },
                { "load", 864, 864 },
                modules = { "develop", "library" },
            }, calls)
            assert.are.equal("failed", miss.copy.class)
            assert.are.equal(
                "export_photos is already running; wait for it to finish, then call again",
                miss.copy.reply
            )
            assert.are.same({}, miss.copy.written)
            assert.are.equal(0, miss.sessions)
        end
    )

    for _, case in ipairs({
        { "request raises", {} },
        { "miss", { "request" } },
        { "non-final", { "negative", "request" } },
        { "no parameters", { "negative", "request" } },
        { "render raises", { "negative", "request" } },
        { "invalidate raises", { "negative", "request" } },
        { "cannot invalidate", { "request" } },
        { "no orientation", { "negative", "request" } },
        { "over byte limit", { "negative", "request" } },
        { "oversize", { "negative", "request" } },
    }) do
        it(
            "releases everything both attempts acquired in Develop and sends the photo to the copy route when "
                .. case[1],
            function()
                local data, calls, released, sessions, context = render(case[1], "develop")
                assert.are.same({ photo_id = "7", needs_copy = true }, data)
                local twice = {}
                for _ = 1, 2 do
                    for _, item in ipairs(case[2]) do
                        twice[#twice + 1] = item
                    end
                end
                assert.are.same(twice, released)
                assert.are.equal(case[1] == "request raises" and 2 or 4, #calls)
                assert.are.equal(0, #sessions)
                assert.are.same({}, context.ledger:live())
                assert.are.same(
                    { "Lightroom may fill in default settings on this photo shortly after the call." },
                    context.warnings
                )
            end
        )
    end
end)
