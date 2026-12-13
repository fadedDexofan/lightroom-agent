local helper = require "spec_helper"

-- thumbnail(photo, w, h, callback) stands in for Lightroom's renderer: it may
-- call back at once, keep the callback for later, or never call it.
local function previewPhoto(meta, thumbnail)
    local photo = helper.fakePhoto(meta)
    photo.requestJpegThumbnail = function(self, w, h, callback)
        meta.__requested = { w, h }
        thumbnail(self, w, h, callback)
        return { request = true }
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

describe("rendering a photo with its saved settings", function()
    local function render(case, module, locked)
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
                return blob, case == "oversize" and 865 or 864, 531
            end,
        }, raw)
        local request = {
            cancel = function() released[#released + 1] = "request" end,
            requestSet = {
                loadNegativeInfo = function(_, w, h)
                    calls[#calls + 1] = { "load", w, h }
                    if case ~= "miss" then return { negative = negative } end
                end,
            },
        }
        if case == "no cancel" then request.cancel = nil end
        if case == "cannot invalidate" then negative.invalidateReference = nil end
        local meta = { id = "7", path = "/p/a.arw", developSettings = settings, orientation = "BC" }
        if case == "no orientation" then meta.orientation = nil end
        if case == "AI check raises" then
            meta.__aiSettings = { answer = function() error("the query failed", 0) end }
        end
        local photo = helper.fakePhoto(meta)
        photo.requestJpegThumbnail = function(_, w, h)
            calls[#calls + 1] = { "request", w, h }
            if case == "request raises" then error("unavailable") end
            return request
        end
        local catalog = helper.fakeCatalog({ photos = { photo } })
        catalog.getTargetPhoto = function() return photo end
        local files = { ["/tmp"] = "directory" }
        local function exists(path) return files[path] end
        local exports = helper.fakeExports({ exists = exists, write = function(path) files[path] = "file" end })
        helper.installImport({
            LrApplication = { activeCatalog = function() return catalog end },
            LrApplicationView = { getCurrentModuleName = function() return module end },
            LrStringUtils = { encodeBase64 = function(s) return "b64(" .. s .. ")" end },
            LrPathUtils = {
                getStandardFilePath = function() return "/tmp" end,
                child = function(dir, name) return dir .. "/" .. name end,
                parent = function(path) return path:match("^(.+)/[^/]+$") end,
            },
            LrFileUtils = { exists = exists, createAllDirectories = function(path) files[path] = "directory" end },
            LrExportSession = exports.LrExportSession,
        })
        package.loaded["export/HandlerPreview"] = nil
        package.loaded["export/HandlerExport"] = nil
        local handler = require "export/HandlerExport"
        local context = helper.requestContext()
        local function saved()
            return handler.renderSaved({ photo_id = 7, long_edge = 864, tool = "render_photo" }, context)
        end
        local result
        if locked then
            handler.withExportLock("export_photos", function()
                local class, reply = helper.outcomeOf(saved, context)
                result = { class = class, reply = reply }
            end)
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

    it("serves a private hit but refuses the fallback while export_photos holds the lock", function()
        local hit, _, _, hitSessions = render("hit", "library", true)
        assert.are.equal("answered", hit.class)
        assert.are.equal("private", hit.reply.data.route)
        assert.are.equal(0, #hitSessions)
        local miss, calls, _, missSessions = render("miss", "library", true)
        assert.are.equal("failed", miss.class)
        assert.matches("export_photos is already running; wait for it to finish, then call again", miss.reply, 1, true)
        assert.are.same({ { "request", 864, 864 }, { "load", 864, 864 } }, calls)
        assert.are.equal(0, #missSessions)
    end)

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
        it("exports once and releases everything acquired in Develop when " .. case[1], function()
            local data, calls, released, sessions, context = render(case[1], "develop")
            assert.are.equal("export", data.route)
            assert.are.same(case[2], released)
            assert.are.equal(case[1] == "request raises" and 1 or 2, #calls)
            assert.are.equal(1, #sessions)
            assert.are.equal(864, sessions[1].exportSettings.LR_size_maxWidth)
            assert.matches("/a.jpg$", data.path)
            assert.are.same({ "one Export history step", "the exported mark" }, data.left_on_photo)
            assert.are.same(
                { "Lightroom may fill in default settings on this photo shortly after the call." },
                context.warnings
            )
        end)
    end
end)
