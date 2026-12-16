local helper = require "spec_helper"
local FakeExportPresets = require "fake_export_presets"

local function setup(opts)
    opts = opts or {}
    local catalog = helper.fakeCatalog({ photos = opts.photos or {}, folders = opts.folders })
    -- path -> false | "file" | "directory", as LrFileUtils.exists answers; unlisted paths are directories
    local paths = opts.paths or {}
    local createdDirs = {}
    local function exists(path)
        if paths[path] == nil then return "directory" end
        return paths[path]
    end
    local exports = helper.fakeExports({
        exists = exists,
        write = function(path, photo)
            paths[path] = "file"
            if opts.contents then opts.contents[path] = tostring(photo.localIdentifier) end
        end,
    }, opts)
    helper.installImport({
        LrApplication = { activeCatalog = function() return catalog end },
        LrDate = opts.clock and { currentTime = opts.clock } or nil,
        LrFileUtils = {
            exists = exists,
            createAllDirectories = function(path)
                table.insert(createdDirs, path)
                local folder = path
                while folder and not exists(folder) do
                    if not opts.createFails or folder ~= path then paths[folder] = "directory" end
                    folder = folder:match("^(.+)/[^/]+$")
                end
                if opts.createFails == "raise" then error("Permission denied", 0) end
            end,
        },
        LrPathUtils = {
            child = function(dir, name) return dir .. "/" .. name end,
            parent = function(path) return (path:match("^(.*)/[^/]*$")) end,
            standardizePath = function(path) return (opts.links or {})[path] or path end,
            getStandardFilePath = function() return "/home/u" end,
        },
        LrExportSession = function(args)
            local session = exports.LrExportSession(args)
            if opts.wrapSession then opts.wrapSession(session, args) end
            return session
        end,
    })
    package.loaded["export/ExportPresets"] = nil
    package.loaded["export/HandlerExport"] = nil
    return catalog, require "export/HandlerExport", exports.exported, createdDirs, exports.sessions
end

local function requestFor(photos, args)
    local request = { photo_ids = {}, destination = "/out" }
    for index, photo in ipairs(photos) do
        request.photo_ids[index] = photo.localIdentifier
    end
    for key, value in pairs(args or {}) do
        request[key] = value
    end
    if request.on_existing == "overwrite" then
        request.overwrite_checks = {}
        for _, id in ipairs(request.photo_ids) do
            request.overwrite_checks[tostring(id)] = { destination = request.destination }
        end
        request.checked_catalog_folders = {}
    end
    return request
end

local function photoOf(id, copyName, path, ai)
    return helper.fakePhoto({
        id = id,
        copyName = copyName,
        path = path or "/p/IMG_1.CR2",
        __aiSettings = ai,
        smartPreviewInfo = {},
    })
end

local function plainSessions(sessions)
    local plain = {}
    for index, session in ipairs(sessions) do
        local ids = {}
        for position, photo in ipairs(session.photosToExport) do
            ids[position] = photo.localIdentifier
        end
        plain[index] = { photos = ids, settings = session.exportSettings }
    end
    return plain
end

local function sessionPhotos(sessions)
    local groups = {}
    for index, session in ipairs(plainSessions(sessions)) do
        groups[index] = session.photos
    end
    return groups
end

local function numbered(count)
    local photos = {}
    for i = 1, count do
        photos[i] = photoOf(tostring(i), nil, "/p/" .. i .. ".CR2")
    end
    return photos
end

local function assertNamesAiRemedy(reason)
    for _, part in ipairs({ "AI settings are out of date", "update_ai_settings" }) do
        assert.truthy(reason:find(part, 1, true), reason)
    end
    assert.is_nil(reason:find("written before this stopped", 1, true))
end

local function assertAiRefusals(ids, reply)
    assert.are.same({}, reply.unknown or {})
    local refused = {}
    for index, item in ipairs(reply.failed or {}) do
        refused[index] = item.photo_id
        assertNamesAiRemedy(item.reason)
    end
    assert.are.same(ids, refused)
end

describe("HandlerExport.exportPhotos", function()
    it("exports ten at a time and maps reversed renditions back to input order", function()
        local photos = numbered(23)
        local _, Handler, calls = setup({
            photos = photos,
            wrapSession = function(session)
                local iterate = session.renditions
                session.renditions = function()
                    local reversed = {}
                    for _, rendition in iterate() do
                        table.insert(reversed, 1, rendition)
                    end
                    return ipairs(reversed)
                end
            end,
        })
        local reply = Handler.exportPhotos(requestFor(photos))
        assert.are.same({
            { "1", "2", "3", "4", "5", "6", "7", "8", "9", "10" },
            { "11", "12", "13", "14", "15", "16", "17", "18", "19", "20" },
            { "21", "22", "23" },
        }, sessionPhotos(calls))
        local mapped = {}
        for i, file in ipairs(reply.data.files) do
            mapped[i] = file.photo_id .. "=" .. file.path
        end
        assert.are.same({
            "1=/out/1.jpg",
            "2=/out/2.jpg",
            "3=/out/3.jpg",
            "4=/out/4.jpg",
            "5=/out/5.jpg",
            "6=/out/6.jpg",
            "7=/out/7.jpg",
            "8=/out/8.jpg",
            "9=/out/9.jpg",
            "10=/out/10.jpg",
            "11=/out/11.jpg",
            "12=/out/12.jpg",
            "13=/out/13.jpg",
            "14=/out/14.jpg",
            "15=/out/15.jpg",
            "16=/out/16.jpg",
            "17=/out/17.jpg",
            "18=/out/18.jpg",
            "19=/out/19.jpg",
            "20=/out/20.jpg",
            "21=/out/21.jpg",
            "22=/out/22.jpg",
            "23=/out/23.jpg",
        }, mapped)
    end)

    it("exports a numbered preset in one session starting at the preset's number", function()
        local photos = numbered(5)
        local _, Handler, calls = FakeExportPresets.setup({
            photos = photos,
            files = {
                [FakeExportPresets.ROOT .. "/F/Seq.lrtemplate"] = 's = { title = "Seq", type = "Export", value = { '
                    .. 'renamingTokensOn = true, tokens = "{{naming_sequenceNumber_3Digits}}", initialSequenceNumber = 7 } }',
            },
        })
        local reply = Handler.exportPhotos(requestFor(photos, { export_preset = "Seq" }))
        assert.are.same({ { "1", "2", "3", "4", "5" } }, sessionPhotos(calls))
        assert.are.equal(7, calls[1].exportSettings.LR_initialSequenceNumber)
        assert.are.same({
            { photo_id = "1", path = "/out/007.jpg" },
            { photo_id = "2", path = "/out/008.jpg" },
            { photo_id = "3", path = "/out/009.jpg" },
            { photo_id = "4", path = "/out/010.jpg" },
            { photo_id = "5", path = "/out/011.jpg" },
        }, reply.data.files)
    end)

    local sequence = { renamingTokensOn = true, tokens = "{{naming_sequenceNumber_3Digits}}" }

    for _, case in ipairs({
        {
            handling = "skip",
            groups = { { "1" }, { "2" }, { "3" } },
            skipped = { "2" },
            files = { { photo_id = "1", path = "/out/001.jpg" }, { photo_id = "3", path = "/out/003.jpg" } },
        },
        {
            handling = "rename",
            groups = { { "1" }, { "2" }, { "3" } },
            files = {
                { photo_id = "1", path = "/out/001.jpg" },
                { photo_id = "2", path = "/out/002-2.jpg" },
                { photo_id = "3", path = "/out/003.jpg" },
            },
        },
        {
            handling = "overwrite",
            groups = { { "1", "2", "3" } },
            files = {
                { photo_id = "1", path = "/out/001.jpg" },
                { photo_id = "2", path = "/out/002.jpg" },
                { photo_id = "3", path = "/out/003.jpg" },
            },
        },
    }) do
        it("groups numbered photos around an existing path under " .. case.handling, function()
            local photos = numbered(3)
            local _, Handler, calls, _, sessions = setup({
                photos = photos,
                paths = { ["/out/001.jpg"] = false, ["/out/002.jpg"] = "file", ["/out/003.jpg"] = false },
            })
            local reply = Handler.exportPhotos(requestFor(photos, { on_existing = case.handling, settings = sequence }))
            local groups = calls
            if case.handling ~= "overwrite" then
                groups = {}
                for _, session in ipairs(sessions) do
                    if session.exportSettings.LR_collisionHandling == case.handling then
                        groups[#groups + 1] = session
                    end
                end
            end
            assert.are.same(case.groups, sessionPhotos(groups))
            if groups[2] then assert.are.equal(2, groups[2].exportSettings.LR_initialSequenceNumber) end
            assert.are.same(case.files, reply.data.files)
            assert.are.same(case.skipped, reply.data.skipped)
            assert.is_nil(reply.unknown)
            assert.is_nil(reply.failed)
        end)
    end

    it("continues numbering across groups of consecutive equal long edges", function()
        local photos = numbered(5)
        for i, width in ipairs({ 6000, 6000, 4000, 6000, 6000 }) do
            photos[i]:setRawMetadata("croppedDimensions", { width = width, height = 3000 })
        end
        local _, Handler, calls = FakeExportPresets.setup({
            photos = photos,
            files = {
                [FakeExportPresets.ROOT .. "/F/Half.lrtemplate"] = 's = { title = "Half", type = "Export", value = { '
                    .. 'size_doConstrain = true, size_resizeType = "percentage", size_percentage = 50, '
                    .. 'renamingTokensOn = true, tokens = "x{{naming_sequenceNumber_2Digits}}", initialSequenceNumber = 7 } }',
            },
        })
        local reply = Handler.exportPhotos(requestFor(photos, { export_preset = "Half" }))
        assert.are.same({ { "1", "2" }, { "3" }, { "4", "5" } }, sessionPhotos(calls))
        assert.are.equal(3000, calls[1].exportSettings.LR_size_maxHeight)
        assert.are.equal(2000, calls[2].exportSettings.LR_size_maxHeight)
        assert.are.same({
            { photo_id = "1", path = "/out/x07.jpg" },
            { photo_id = "2", path = "/out/x08.jpg" },
            { photo_id = "3", path = "/out/x09.jpg" },
            { photo_id = "4", path = "/out/x10.jpg" },
            { photo_id = "5", path = "/out/x11.jpg" },
        }, reply.data.files)
    end)

    it("leaves a whole group remaining on cancellation during session construction", function()
        local photos = numbered(3)
        local context
        local _, Handler, calls = setup({
            photos = photos,
            onSession = function(session)
                if session.exportSettings.LR_collisionHandling == "rename" then context.cancelled = true end
            end,
        })
        context = helper.requestContext()
        local reply = Handler.exportPhotos(requestFor(photos), context)
        assert.are.same({ "1", "2", "3" }, reply.remaining)
        assert.are.equal("cancelled", reply.stop_cause)
        assert.is_nil(reply.failed)
        assert.are.same({}, calls)
        assert.are.same({}, context.ledger:live())
    end)

    it("shrinks again when making the session spends the next photo's reserve", function()
        local photos, now = numbered(3), 0
        local _, Handler, calls = setup({
            photos = photos,
            clock = function() return now end,
            onSession = function(session)
                if #session.photosToExport == 3 then now = 5 end
            end,
            onExport = function() now = 11 end,
        })
        local reply = Handler.exportPhotos(requestFor(photos), helper.requestContext(70))
        assert.are.same({ { "1", "2" } }, sessionPhotos(calls))
        assert.are.same({ "3" }, reply.remaining)
        assert.are.equal("out_of_time", reply.stop_cause)
        assert.are.same(
            { { photo_id = "1", path = "/out/1.jpg" }, { photo_id = "2", path = "/out/2.jpg" } },
            reply.data.files
        )
    end)

    it("keeps confirmation before an iterator error and reports only the unconfirmed photo", function()
        local photos = numbered(2)
        local _, Handler = setup({
            photos = photos,
            wrapSession = function(session, args)
                if args.exportSettings.LR_collisionHandling ~= "rename" then return end
                local iterate = session.renditions
                session.renditions = function()
                    local nextRendition = iterate()
                    return function()
                        local i, rendition = nextRendition()
                        if rendition and rendition.photo == photos[2] then error("iterator interrupted", 0) end
                        return i, rendition
                    end
                end
            end,
        })
        local reply = Handler.exportPhotos(requestFor(photos))
        assert.are.same({ { photo_id = "1", path = "/out/1.jpg" } }, reply.data.files)
        assert.are.same({
            {
                photo_id = "2",
                reason = "iterator interrupted; written before this stopped: Export photo 2 (one Export history step and the exported mark)",
            },
        }, reply.unknown)
    end)

    it("attributes a lost session reply to each dispatched photo and its own write", function()
        local photos = numbered(3)
        local _, Handler, calls = setup({
            photos = photos,
            onExport = function() error("session lost", 0) end,
        })
        local reply = Handler.exportPhotos(requestFor(photos))
        assert.are.same({ { "1", "2", "3" } }, sessionPhotos(calls))
        assert.are.same({
            {
                photo_id = "1",
                reason = "session lost; written before this stopped: Export photo 1 (one Export history step and the exported mark)",
            },
            {
                photo_id = "2",
                reason = "session lost; written before this stopped: Export photo 2 (one Export history step and the exported mark)",
            },
            {
                photo_id = "3",
                reason = "session lost; written before this stopped: Export photo 3 (one Export history step and the exported mark)",
            },
        }, reply.unknown)
    end)

    for _, handling in ipairs({ "skip", "version" }) do
        it(handling .. " fails an empty allocation without an existing file", function()
            local photos = numbered(1)
            local _, Handler, calls = setup({
                photos = photos,
                paths = { ["/out/1.jpg"] = false },
                destinationPaths = function(_, settings, path)
                    if settings.LR_collisionHandling == "overwrite" then return { path } end
                    return {}
                end,
            })
            local reply = Handler.exportPhotos(requestFor(photos, { on_existing = handling }))
            assert.are.same({ { photo_id = "1", reason = "Lightroom allocated no rendition" } }, reply.failed)
            assert.is_nil(reply.unknown)
            assert.is_nil(reply.data)
            assert.are.same({}, calls)
        end)
    end

    local function loseResult(photo, interrupt)
        return function(session)
            local export, iterate = session.doExportOnCurrentTask, session.renditions
            session.doExportOnCurrentTask = function()
                export()
                session.renditions = function()
                    local nextRendition = iterate()
                    return function()
                        local i, rendition = nextRendition()
                        if rendition and rendition.photo == photo then
                            if interrupt then error("iterator interrupted", 0) end
                            return nextRendition()
                        end
                        return i, rendition
                    end
                end
            end
        end
    end

    it("version separates a late collision from an interrupted collection and confirmed files", function()
        local photos = numbered(3)
        local paths = { ["/out/1.jpg"] = false, ["/out/2.jpg"] = false, ["/out/3.jpg"] = false }
        local _, Handler, calls = setup({
            photos = photos,
            paths = paths,
            onSession = function(session)
                if #session.photosToExport == 3 then paths["/out/2.jpg"] = "file" end
            end,
            wrapSession = loseResult(photos[3], true),
        })
        local context = helper.requestContext()
        local reply = Handler.exportPhotos(requestFor(photos, { on_existing = "version" }), context)
        assert.are.same({ { photo_id = "2", reason = "File already exists: /out/2.jpg" } }, reply.failed)
        assert.are.same({ { photo_id = "1", path = "/out/1.jpg" } }, reply.data.files)
        assert.is_nil(reply.data.skipped)
        assert.are.same({
            {
                photo_id = "3",
                reason = "iterator interrupted; written before this stopped: Export photo 3 (one Export history step and the exported mark)",
            },
        }, reply.unknown)
        assert.are.equal(2, #context.ledger:live())
        assert.are.same({ { "1", "2", "3" } }, sessionPhotos(calls))
    end)

    for _, case in ipairs({
        {
            when = "after cancellation",
            paths = { ["/out/1.jpg"] = "file" },
            cancel = true,
        },
        {
            when = "after a late numbered collision",
            paths = { ["/out/001.jpg"] = false, ["/out/002.jpg"] = false },
            settings = sequence,
            late = "/out/001.jpg",
        },
    }) do
        it("keeps a proven skip when dispatch of the other photo raises " .. case.when, function()
            local photos = numbered(2)
            local context
            local _, Handler, calls = setup({
                photos = photos,
                paths = case.paths,
                onSession = function(session)
                    if case.late and #session.photosToExport == 2 then case.paths[case.late] = "file" end
                end,
                onExport = function()
                    if case.cancel then context.cancelled = true end
                    error("session lost", 0)
                end,
            })
            context = helper.requestContext()
            local request = requestFor(photos, { on_existing = "skip", settings = case.settings })
            local reply = Handler.exportPhotos(request, context)
            assert.are.same({ { "1", "2" } }, sessionPhotos(calls))
            assert.are.same({
                {
                    photo_id = "2",
                    reason = "session lost; written before this stopped: Export photo 2 (one Export history step and the exported mark)",
                },
            }, reply.unknown)
            assert.are.same({ "1" }, reply.data.skipped)
            assert.is_nil(reply.remaining)
            assert.are.same({ "Export photo 2 (one Export history step and the exported mark)" }, context.ledger:live())
        end)
    end

    it("distinguishes skipped photos from missing results after dispatch", function()
        local photos = numbered(4)
        local _, Handler = setup({
            photos = photos,
            paths = { ["/out/2.jpg"] = "file" },
            wrapSession = loseResult(photos[3], false),
        })
        local reply = Handler.exportPhotos(requestFor(photos, { on_existing = "skip" }))
        assert.are.same({ "2" }, reply.data.skipped)
        assert.are.same(
            { { photo_id = "1", path = "/out/1.jpg" }, { photo_id = "4", path = "/out/4.jpg" } },
            reply.data.files
        )
        assert.are.equal("3", reply.unknown[1].photo_id)
    end)

    it("refuses a second export while one runs, and frees the lock afterwards", function()
        local p = helper.fakePhoto({ id = "1", path = "/a.jpg" })
        local _, Handler = setup({ photos = { p } })
        local secondError
        local context = helper.requestContext(nil, {
            title = "export_photos",
            isCanceled = function()
                secondError = helper.failedOf(
                    function() Handler.exportPhotos({ photo_ids = { "1" }, destination = "/out" }) end
                )
                return false
            end,
        })
        Handler.exportPhotos({ photo_ids = { "1" }, destination = "/out" }, context)
        assert.are.equal("export_photos is already running; wait for it to finish, then call again", secondError)

        assert.are.equal(1, #Handler.exportPhotos({ photo_ids = { "1" }, destination = "/out" }).data.files)
    end)

    for _, case in ipairs({ { size = 1, allowance = 300 }, { size = 10, allowance = 840 } }) do
        it("admits a render at the lock allowance for " .. case.size .. " photos", function()
            local photos, now = numbered(case.size), 1000
            local _, Handler, before, at
            local function render() return Handler.renderSource({ tool = "get_photo_detail", photo_id = "404" }) end
            _, Handler = setup({
                photos = photos,
                clock = function() return now end,
                onExport = function()
                    now = now + case.allowance - 1
                    before = helper.failedOf(render)
                    now = now + 1
                    at = render().not_found
                end,
            })
            local reply = Handler.exportPhotos(
                requestFor(photos),
                helper.requestContext(nil, {
                    report = function() now = now + 11 end,
                })
            )
            assert.are.equal("export_photos is already running; wait for it to finish, then call again", before)
            assert.are.same({ "404" }, at)
            assert.are.equal(case.size, #reply.data.files)
            assert.are.same({ "404" }, render().not_found)
        end)
    end

    it("lists inputs that match no photo as not_found, as given", function()
        local p = helper.fakePhoto({ id = "1", path = "/a.jpg" })
        local _, Handler = setup({ photos = { p } })
        local r = Handler.exportPhotos({ photo_ids = { "1", 999 }, destination = "/out" })
        assert.are.equal(1, #r.data.files)
        assert.are.same({ 999 }, r.not_found)
    end)

    it("stops at the request's budget and lists the photos it did not reach as remaining", function()
        local now = 0
        local photos = {
            helper.fakePhoto({ id = "1", path = "/a.jpg" }),
            helper.fakePhoto({ id = "2", path = "/b.jpg" }),
            helper.fakePhoto({ id = "3", path = "/c.jpg" }),
        }
        local _, Handler, calls = setup({
            photos = photos,
            clock = function() return now end,
            onExport = function() now = now + 6 end,
        })
        local context = helper.requestContext(65)

        local r = Handler.exportPhotos({ photo_ids = { "1", "2", "/c.jpg" }, destination = "/out" }, context)

        assert.are.equal(2, #r.data.files)
        assert.are.same({ "/c.jpg" }, r.remaining)
        assert.are.same({ { "1", "2" } }, sessionPhotos(calls))
    end)

    describe("rendition results", function()
        local function exportWith(renditions, args, writtenFiles, child)
            local p = helper.fakePhoto({ localIdentifier = 1, path = "/a.jpg" })
            local catalog = helper.fakeCatalog({ photos = { p } })
            local written = { ["/a.jpg"] = "file" }
            for _, path in ipairs(writtenFiles or {}) do
                written[path] = "file"
            end
            helper.installImport({
                LrApplication = { activeCatalog = function() return catalog end },
                LrFileUtils = {
                    exists = function(path)
                        if path == "/out" or path == (args or {}).destination then return "directory" end
                        return written[path] or false
                    end,
                },
                LrPathUtils = { child = child or function(dir, name) return dir .. "/" .. name end },
                LrExportSession = function()
                    return {
                        doExportOnCurrentTask = function() end,
                        renditions = function()
                            local index = 0
                            return function()
                                index = index + 1
                                if renditions[index] then
                                    renditions[index].photo = p
                                    return index, renditions[index]
                                end
                            end
                        end,
                    }
                end,
            })
            package.loaded["export/HandlerExport"] = nil
            local request = { photo_ids = { "1" }, destination = "/out" }
            for key, value in pairs(args or {}) do
                request[key] = value
            end
            return require("export/HandlerExport").exportPhotos(request)
        end

        it("lists the file Lightroom wrote, after renaming it to avoid a collision", function()
            local r = exportWith({
                {
                    destinationPath = "/out/a.jpg",
                    waitForRender = function() return true, "/out/a-2.jpg" end,
                },
            }, nil, { "/out/a-2.jpg" })
            assert.is_nil(r.failed)
            assert.are.same({ { photo_id = "1", path = "/out/a-2.jpg" } }, r.data.files)
        end)

        for _, case in ipairs({
            {
                name = "a later rendition raises",
                reason = "render engine failed",
                renditions = {
                    { waitForRender = function() return true, "/out/a.jpg" end },
                    { waitForRender = function() error("render engine failed", 0) end },
                },
            },
            {
                name = "naming the file raises after Lightroom confirmed it",
                reason = "path join failed",
                renditions = { { waitForRender = function() return true, "/out/a.jpg" end } },
                child = function() error("path join failed", 0) end,
            },
        }) do
            it("logs_render_when_raised: the render phase is logged when " .. case.name, function()
                local phases = helper.capturePhases(finally)
                exportWith(case.renditions, nil, { "/out/a.jpg" }, case.child)
                assert.are.same({ "render (photo 1)" }, phases)
            end)

            it("export_keeps_confirmed_file: lists a file Lightroom confirmed when " .. case.name, function()
                local r = exportWith(case.renditions, nil, { "/out/a.jpg" }, case.child)
                assert.are.same({ { photo_id = "1", path = "/out/a.jpg" } }, r.data.files)
                assert.is_nil(r.failed)
                assert.are.equal("1", r.unknown[1].photo_id)
                assert.truthy(r.unknown[1].reason:find(case.reason, 1, true))
                assert.truthy(r.unknown[1].reason:find("written before this stopped: Export photo 1", 1, true))
            end)
        end

        it("names a written file under the destination as the caller spelled it", function()
            local r = exportWith({
                {
                    destinationPath = "/tmp/out/a.jpg",
                    waitForRender = function() return true, "/tmp/out/a.jpg" end,
                },
            }, { destination = "/private/tmp/out" }, { "/tmp/out/a.jpg" })
            assert.are.same({ { photo_id = "1", path = "/private/tmp/out/a.jpg" } }, r.data.files)
        end)

        it("lists a skipped existing file's photo as skipped, not exported", function()
            local photos = numbered(1)
            local _, Handler = setup({ photos = photos, paths = { ["/out/1.jpg"] = "file" } })
            local r = Handler.exportPhotos(requestFor(photos, { on_existing = "skip" }))
            assert.is_nil(r.failed)
            assert.are.same({ "1" }, r.data.skipped)
            assert.are.same({}, r.data.files)
        end)

        for _, case in ipairs({
            {
                name = "a render Lightroom refused",
                reason = "could not be written",
                renditions = { { waitForRender = function() return false, "could not be written" end } },
            },
            {
                name = "a render that left no file",
                reason = "Lightroom wrote no file",
                renditions = { { waitForRender = function() return true, "/out/a.jpg" end } },
            },
            {
                name = "a render returning a directory",
                reason = "Lightroom wrote no file",
                renditions = { { waitForRender = function() return true, "/out" end } },
            },
            { name = "no rendition when not skipping", reason = "Lightroom rendered no file", renditions = {} },
        }) do
            it("reports " .. case.name .. " as unknown, naming the export and what it leaves on the photo", function()
                local r = exportWith(case.renditions)
                assert.is_nil(r.data)
                assert.is_nil(r.failed)
                assert.are.same({
                    {
                        photo_id = "1",
                        reason = case.reason
                            .. "; written before this stopped: Export photo 1"
                            .. " (one Export history step and the exported mark)",
                    },
                }, r.unknown)
            end)
        end

        it(
            "export_one_entry_per_photo: lists a photo whose renditions failed twice once, joining its reasons",
            function()
                local r = exportWith({
                    { waitForRender = function() return false, "could not be written" end },
                    { waitForRender = function() return true, "/out/a.jpg" end },
                })
                assert.is_nil(r.data)
                assert.is_nil(r.failed)
                assert.are.same({
                    {
                        photo_id = "1",
                        reason = "could not be written; Lightroom wrote no file"
                            .. "; written before this stopped: Export photo 1"
                            .. " (one Export history step and the exported mark)",
                    },
                }, r.unknown)
            end
        )

        for _, case in ipairs({ { raises = "export", outcome = "unknown" }, { raises = "session", outcome = "failed" } }) do
            it(
                "records an error on one photo ("
                    .. case.raises
                    .. ") as "
                    .. case.outcome
                    .. " and keeps the files already"
                    .. " written",
                function()
                    local photos = {
                        photoOf("1", nil, "/a.jpg"),
                        photoOf("2", "warm", "/a.jpg"),
                        photoOf("3", nil, "/c.jpg"),
                    }
                    local function failOnSecond(photo)
                        if photo.localIdentifier == "2" then error("render engine failed", 0) end
                    end
                    local _, Handler = setup({
                        photos = photos,
                        onSession = function(session)
                            local real = session.exportSettings.LR_collisionHandling == "rename"
                            if case.raises == "session" and real then failOnSecond(session.photosToExport[1]) end
                        end,
                        onExport = function(photo)
                            if case.raises == "export" then failOnSecond(photo) end
                        end,
                    })

                    local r = Handler.exportPhotos(requestFor(photos))

                    assert.are.same(
                        { { photo_id = "1", path = "/out/a.jpg" }, { photo_id = "3", path = "/out/c.jpg" } },
                        r.data.files
                    )
                    local other = case.outcome == "failed" and "unknown" or "failed"
                    assert.is_nil(r[other])
                    assert.are.equal(1, #r[case.outcome])
                    assert.are.equal("2", r[case.outcome][1].photo_id)
                    assert.truthy(r[case.outcome][1].reason:find("render engine failed", 1, true))
                    assert.are.equal(
                        case.outcome == "unknown",
                        r[case.outcome][1].reason:find("Export history step", 1, true) ~= nil
                    )
                end
            )
        end
    end)

    it("reports rising progress with the first photo of the group", function()
        local photos = {
            helper.fakePhoto({ id = "1", path = "/a.jpg", fileName = "a.jpg" }),
            helper.fakePhoto({ id = "2", path = "/b.jpg", fileName = "b.jpg" }),
        }
        local _, Handler, calls = setup({ photos = photos })
        local progress = {}
        local context = helper.requestContext(nil, {
            report = function(_, completed, total, message, title)
                progress[#progress + 1] = { completed, total, message, title, exported = #calls }
            end,
        })

        Handler.exportPhotos({ photo_ids = { "1", "2" }, destination = "/out" }, context)

        assert.are.same({
            { 0, 2, "a.jpg", "Exporting photos", exported = 0 },
            { 2, 2, "Done", "Exporting photos", exported = 1 },
        }, progress)
    end)

    it("cancel keeps finished exports and leaves later photos untouched", function()
        local photos = {
            helper.fakePhoto({ id = "1", path = "/a.jpg" }),
            helper.fakePhoto({ id = "2", path = "/b.jpg" }),
            helper.fakePhoto({ id = "3", path = "/c.jpg" }),
            helper.fakePhoto({ id = "4", path = "/d.jpg" }),
            helper.fakePhoto({ id = "5", path = "/e.jpg" }),
        }
        local _, Handler, calls = setup({ photos = photos })
        local context = helper.requestContext(65, { isCanceled = function() return #calls >= 1 end })

        local r = Handler.exportPhotos({ photo_ids = { "1", "2", "3", "4", "5" }, destination = "/out" }, context)

        assert.are.same({ "3", "4", "5" }, r.remaining)
        assert.are.same(
            { { photo_id = "1", path = "/out/a.jpg" }, { photo_id = "2", path = "/out/b.jpg" } },
            r.data.files
        )
        assert.are.same({ { "1", "2" } }, sessionPhotos(calls))
    end)

    it("exports a photo named twice, by path and by id, once, and lists a repeated unknown id once", function()
        local p = helper.fakePhoto({ id = "1", path = "/a.jpg" })
        local _, Handler, calls = setup({ photos = { p } })

        local r = Handler.exportPhotos({ photo_ids = { "1", "/a.jpg", "1", "404", "404" }, destination = "/out" })

        assert.are.same({ { photo_id = "1", path = "/out/a.jpg" } }, r.data.files)
        assert.are.equal("/out", r.data.destination)
        assert.is_nil(r.failed)
        assert.are.same({ "404" }, r.not_found)
        assert.are.equal(1, #calls)
    end)

    for _, case in ipairs({
        { destination = "desktop", written = { "/Users/someone/Desktop/Delivery" } },
        { destination = "sourceFolder" },
    }) do
        it(
            "reports only the folder left by " .. case.destination .. " planning when both originals are missing",
            function()
                local files = {
                    [FakeExportPresets.ROOT .. "/F/Delivery.lrtemplate"] = 's = { title = "Delivery", type = "Export", value = { '
                        .. 'format = "JPEG", export_destinationType = "'
                        .. case.destination
                        .. '", '
                        .. 'export_destinationPathPrefix = "/Users/someone/Desktop", '
                        .. 'export_useSubfolder = true, export_destinationPathSuffix = "Delivery" } }',
                }
                local _, Handler, calls = FakeExportPresets.setup({
                    photos = numbered(2),
                    files = files,
                    destinationPaths = function(_, settings, path)
                        if settings.LR_export_destinationType == "desktop" then
                            (import "LrFileUtils").createAllDirectories("/Users/someone/Desktop/Delivery")
                        end
                        return { path }
                    end,
                    onExport = function() error("The file could not be found.", 0) end,
                })
                files["/p/1.CR2"], files["/p/2.CR2"] = nil, nil
                local class, reply = helper.outcomeOf(
                    function(context)
                        return Handler.exportPhotos({ photo_ids = { "1", "2" }, export_preset = "Delivery" }, context)
                    end
                )
                assert.are.equal("answered", class)
                assert.are.same({
                    failed = {
                        { photo_id = "1", reason = "The file could not be found." },
                        { photo_id = "2", reason = "The file could not be found." },
                    },
                    written = case.written,
                }, reply)
                assert.are.same({}, calls)
            end
        )
    end

    it("reports a new preset folder alongside files only on the call that made it", function()
        local files = {
            [FakeExportPresets.ROOT .. "/F/Beside.lrtemplate"] = 's = { title = "Beside", type = "Export", value = { '
                .. 'format = "JPEG", export_destinationType = "sourceFolder", '
                .. 'export_useSubfolder = true, export_destinationPathSuffix = "Delivery" } }',
        }
        local _, Handler = FakeExportPresets.setup({
            photos = numbered(2),
            files = files,
            onExport = function() (import "LrFileUtils").createAllDirectories("/p/Delivery") end,
        })
        local function export(context)
            return Handler.exportPhotos({ photo_ids = { "1", "2" }, export_preset = "Beside" }, context)
        end
        local _, first = helper.outcomeOf(export)
        assert.are.same({ "New export folder: /p/Delivery" }, first.warnings)
        assert.are.equal(2, #first.data.files)
        assert.is_nil(first.written)
        local _, second = helper.outcomeOf(export)
        assert.is_nil(second.warnings)
        assert.is_nil(second.written)
    end)

    it("keeps skips and Smart Previews when another original is missing", function()
        local photos = numbered(3)
        photos[3] = helper.fakePhoto({
            id = "3",
            path = "/p/3.CR2",
            smartPreviewInfo = { smartPreviewPath = "/previews/3.dng" },
        })
        local _, Handler, calls = setup({
            photos = photos,
            paths = { ["/p/1.CR2"] = false, ["/p/2.CR2"] = false, ["/p/3.CR2"] = false, ["/out/1.jpg"] = "file" },
        })
        local _, reply = helper.outcomeOf(
            function(context) return Handler.exportPhotos(requestFor(photos, { on_existing = "skip" }), context) end
        )
        assert.are.same(
            { "Photo 3: exported from a Smart Preview (original missing, up to 2560 pixels on the long edge)" },
            reply.warnings
        )
        assert.are.same({ { photo_id = "2", reason = "The file could not be found." } }, reply.failed)
        assert.are.same({ "1" }, reply.data.skipped)
        assert.are.same({ { photo_id = "3", path = "/out/3.jpg" } }, reply.data.files)
        assert.are.same({ { "3" } }, sessionPhotos(calls))
    end)

    it("refuses an offline ORIGINAL even with a Smart Preview", function()
        local photos = {
            helper.fakePhoto({
                id = "1",
                path = "/p/1.CR2",
                smartPreviewInfo = { smartPreviewPath = "/previews/1.dng" },
            }),
        }
        local _, Handler, calls = setup({ photos = photos, paths = { ["/p/1.CR2"] = false } })
        local reply = Handler.exportPhotos(requestFor(photos, { format = "original" }))
        assert.are.same({ failed = { { photo_id = "1", reason = "The file could not be found." } } }, reply)
        assert.are.same({}, calls)
    end)

    it("checks sources at allocation and prepares the next numbered run again after a gap", function()
        local photos = numbered(4)
        local paths =
            { ["/out/001.jpg"] = false, ["/out/002.jpg"] = false, ["/out/003.jpg"] = false, ["/out/004.jpg"] = false }
        local _, Handler, calls = setup({
            photos = photos,
            paths = paths,
            onSession = function(session)
                if #session.photosToExport == 4 then paths["/p/2.CR2"] = false end
            end,
            onExport = function(photo)
                if photo == photos[1] then paths["/p/3.CR2"] = false end
            end,
        })
        local reply = Handler.exportPhotos(requestFor(photos, { settings = sequence }))
        assert.are.same({ { "1" }, { "4" } }, sessionPhotos(calls))
        assert.are.same(
            { { photo_id = "1", path = "/out/001.jpg" }, { photo_id = "4", path = "/out/004.jpg" } },
            reply.data.files
        )
        assert.are.same({
            { photo_id = "2", reason = "The file could not be found." },
            { photo_id = "3", reason = "The file could not be found." },
        }, reply.failed)
        assert.is_nil(reply.unknown)
    end)

    for _, case in ipairs({
        { failure = "return", problem = "could not create destination folder: /out/set/day" },
        { failure = "raise", problem = "could not create folder /out/set/day: Permission denied" },
    }) do
        it("reports only the created parent on a directory creation " .. case.failure, function()
            local _, Handler, calls = setup({
                photos = numbered(1),
                paths = { ["/out/set"] = false, ["/out/set/day"] = false },
                createFails = case.failure,
            })
            local class, problem = helper.outcomeOf(
                function(context)
                    return Handler.exportPhotos({ photo_ids = { "1" }, destination = "/out/set/day" }, context)
                end
            )
            assert.are.equal("unknown", class)
            assert.are.equal(case.problem .. "; written before this stopped: /out/set", problem)
            assert.are.same({}, calls)
        end)
    end

    it("names the new destination once alongside an unknown export", function()
        local _, Handler = setup({
            photos = numbered(1),
            paths = { ["/out/new"] = false },
            onExport = function() error("session lost", 0) end,
        })
        local _, reply = helper.outcomeOf(
            function(context) return Handler.exportPhotos({ photo_ids = { "1" }, destination = "/out/new" }, context) end
        )
        assert.are.same({ "/out/new" }, reply.written)
        assert.are.same({
            {
                photo_id = "1",
                reason = "session lost; written before this stopped: Export photo 1 (one Export history step and the exported mark)",
            },
        }, reply.unknown)
    end)

    it("creates a missing destination folder before exporting", function()
        local p = helper.fakePhoto({ id = "1", path = "/a.jpg" })
        local _, Handler, calls, createdDirs = setup({ photos = { p }, paths = { ["/out/new"] = false } })

        local r = Handler.exportPhotos({ photo_ids = { "1" }, destination = "/out/new" })

        assert.is_nil(r.failed)
        assert.are.same({ "/out/new" }, createdDirs)
        assert.are.equal("/out/new", calls[1].exportSettings.LR_export_destinationPathPrefix)
    end)

    for _, case in ipairs({
        { parent = "directory", written = { "/out/set/day" }, warnings = { "New export folder: /out/set/day" } },
        {
            parent = false,
            written = { "/out/set", "/out/set/day" },
            warnings = { "New export folder: /out/set", "New export folder: /out/set/day" },
        },
    }) do
        for _, canceled in ipairs({ false, true }) do
            it(
                "reports new folders with parent "
                    .. tostring(case.parent)
                    .. " and cancellation "
                    .. tostring(canceled),
                function()
                    local _, Handler, calls, createdDirs = setup({
                        photos = numbered(1),
                        paths = { ["/out/set"] = case.parent, ["/out/set/day"] = false },
                    })
                    local context = helper.requestContext(nil, {
                        isCanceled = function() return canceled and #createdDirs > 0 end,
                    })
                    local class, result = helper.outcomeOf(
                        function(ctx)
                            return Handler.exportPhotos({ photo_ids = { "1" }, destination = "/out/set/day" }, ctx)
                        end,
                        context
                    )
                    assert.are.equal("answered", class)
                    assert.are.same({ "/out/set/day" }, createdDirs)
                    assert.are.equal(canceled and 0 or 1, #calls)
                    assert.are.same(canceled and case.written or nil, result.written)
                    assert.are.same(not canceled and case.warnings or nil, result.warnings)
                    assert.are.same(canceled and { "1" } or nil, result.remaining)
                end
            )
        end
    end

    it("leaves an existing destination folder alone", function()
        local p = helper.fakePhoto({ id = "1", path = "/a.jpg" })
        local _, Handler, _, createdDirs = setup({ photos = { p } })

        Handler.exportPhotos({ photo_ids = { "1" }, destination = "/out" })

        assert.are.same({}, createdDirs)
    end)

    it("rejects a destination that is a file, without exporting", function()
        local p = helper.fakePhoto({ id = "1", path = "/a.jpg" })
        local _, Handler, calls = setup({ photos = { p }, paths = { ["/out.jpg"] = "file" } })

        assert.are.equal(
            "destination is not a directory: /out.jpg",
            helper.failedOf(function() Handler.exportPhotos({ photo_ids = { "1" }, destination = "/out.jpg" }) end)
        )
        assert.are.equal(0, #calls)
    end)

    it("says the folder could not be created when creating it fails", function()
        local p = helper.fakePhoto({ id = "1", path = "/a.jpg" })
        local _, Handler, calls = setup({ photos = { p }, paths = { ["/ro/sub"] = false }, createFails = true })

        assert.are.equal(
            "could not create destination folder: /ro/sub",
            helper.failedOf(function() Handler.exportPhotos({ photo_ids = { "1" }, destination = "/ro/sub" }) end)
        )
        assert.are.equal(0, #calls)
    end)

    it("rejects a relative destination before creating anything", function()
        local p = helper.fakePhoto({ id = "1", path = "/a.jpg" })
        for destination, err in pairs({
            ["relative/x"] = "destination must be an absolute path",
            ["~x"] = "destination must be an absolute path",
        }) do
            local _, Handler, calls, createdDirs = setup({ photos = { p }, paths = { [destination] = false } })

            assert.are.equal(
                err,
                helper.failedOf(function() Handler.exportPhotos({ photo_ids = { "1" }, destination = destination }) end)
            )
            assert.are.same({}, createdDirs)
            assert.are.equal(0, #calls)
        end
    end)

    it("rejects a destination not written canonically, before creating anything", function()
        local p = helper.fakePhoto({ id = "1", path = "/a.jpg" })
        for _, destination in ipairs({ "/out/.", "/out//x", "/out/x/../y", "/out/./x", "/out/..", "/out\\x" }) do
            local _, Handler, calls, createdDirs = setup({ photos = { p }, paths = { [destination] = false } })

            local refusal = helper.failedOf(
                function() Handler.exportPhotos({ photo_ids = { "1" }, destination = destination }) end
            )

            assert.truthy(refusal:find("written canonically", 1, true))
            assert.are.same({}, createdDirs)
            assert.are.equal(0, #calls)
        end
    end)

    it("accepts one trailing separator on a destination", function()
        local p = helper.fakePhoto({ id = "1", path = "/a.jpg" })
        local _, Handler, calls = setup({ photos = { p } })

        Handler.exportPhotos({ photo_ids = { "1" }, destination = "/out/" })

        assert.are.equal("/out", calls[1].exportSettings.LR_export_destinationPathPrefix)
    end)

    it("expands a leading ~/ to the home folder", function()
        local p = helper.fakePhoto({ id = "1", path = "/a.jpg" })
        local _, Handler, calls, createdDirs = setup({ photos = { p }, paths = { ["/home/u/out"] = false } })

        local r = Handler.exportPhotos({ photo_ids = { "1" }, destination = "~/out" })

        assert.are.same({ "/home/u/out" }, createdDirs)
        assert.are.equal("/home/u/out", calls[1].exportSettings.LR_export_destinationPathPrefix)
        assert.are.equal("/home/u/out", r.data.destination)
    end)

    it("accepts only canonical Windows absolute paths on Windows", function()
        local p = helper.fakePhoto({ id = "1", path = "/a.jpg" })
        local _, Handler = setup({ photos = { p } })
        _G.WIN_ENV = true
        finally(function() _G.WIN_ENV = nil end)
        local export = function(path)
            return function() return Handler.exportPhotos({ photo_ids = { "1" }, destination = path }) end
        end

        for _, path in ipairs({ "C:\\out", "\\\\srv\\s" }) do
            assert.are.equal(path, export(path)().data.destination)
        end
        for path, refusal in pairs({
            ["C:/out"] = "destination must be written canonically: \\ between names, no empty, '.' or '..' names",
            ["C:out"] = "destination must be an absolute path",
            ["/out"] = "destination must be an absolute path",
        }) do
            assert.are.equal(refusal, helper.failedOf(export(path)))
        end
    end)

    it("never lets Lightroom prompt about existing files", function()
        local p = helper.fakePhoto({ id = "1", path = "/a.jpg" })
        local _, Handler, calls = setup({ photos = { p } })

        Handler.exportPhotos({ photo_ids = { "1" }, destination = "/out" })
        assert.are.equal("rename", calls[1].exportSettings.LR_collisionHandling)

        Handler.exportPhotos({
            photo_ids = { "1" },
            destination = "/out",
            on_existing = "overwrite",
            overwrite_checks = { ["1"] = { destination = "/out" } },
            checked_catalog_folders = {},
        })
        assert.are.equal("overwrite", calls[2].exportSettings.LR_collisionHandling)

        Handler.exportPhotos({ photo_ids = { "1" }, destination = "/elsewhere", on_existing = "skip" })
        assert.are.equal("skip", calls[3].exportSettings.LR_collisionHandling)
    end)

    describe("overwriting into a catalog folder", function()
        local checked = { "/archive/2025", "/archive/2026", "/fo\204\136to" }

        local function catalogSetup(extra)
            local opts = {
                photos = { helper.fakePhoto({ id = "2", path = "/archive/2025/IMG_1234.CR2" }) },
                folders = {
                    helper.fakeFolder("/archive/2025"),
                    helper.fakeFolder("/archive/2026"),
                    helper.fakeFolder("/f" .. "o\204\136" .. "to"),
                },
                links = { ["/link"] = "/archive/2026" },
            }
            for key, value in pairs(extra or {}) do
                opts[key] = value
            end
            return setup(opts)
        end

        it("refuses any catalog folder before rendering or creating anything, naming it and the ways out", function()
            for _, destination in ipairs({ "/archive/2026", "/archive/2025", "/ARCHIVE/2026", "/f\195\182to", "/link" }) do
                local _, Handler, calls, createdDirs = catalogSetup({ paths = { [destination] = false } })
                local reply = Handler.exportPhotos({
                    photo_ids = { "2" },
                    destination = destination,
                    on_existing = "overwrite",
                    overwrite_checks = { ["2"] = { destination = destination } },
                    checked_catalog_folders = checked,
                })
                assert.are.equal("2", reply.failed[1].photo_id)
                local err = reply.failed[1].reason
                assert.truthy(err:find("a folder of this catalog", 1, true), err)
                assert.truthy(err:find(destination, 1, true), err)
                assert.truthy(err:find("outside the catalog or on_existing rename or skip", 1, true))
                assert.are.equal(0, #calls)
                assert.are.same({}, createdDirs)
            end
        end)

        it("creates a new child of a catalog folder through either spelling", function()
            for _, destination in ipairs({ "/archive/2026/new", "/link/new" }) do
                local _, handler, exported, created = catalogSetup({
                    paths = { [destination] = false },
                    links = { ["/link/new"] = "/archive/2026/new" },
                })
                local reply = handler.exportPhotos({
                    photo_ids = { "2" },
                    destination = destination,
                    on_existing = "overwrite",
                    overwrite_checks = { ["2"] = { destination = destination } },
                    checked_catalog_folders = checked,
                })
                assert.are.same({ destination }, created)
                assert.are.equal(1, #exported)
                assert.are.equal("2", reply.data.files[1].photo_id)
            end
        end)

        local function prints(destinationType, folders)
            local files = FakeExportPresets.defaultFiles()
            local preset = FakeExportPresets.ROOT .. "/User Presets/To Prints.lrtemplate"
            files[preset] = files[preset]:gsub("specificFolder", destinationType)
            local _, handler, _, sessions = FakeExportPresets.setup({
                files = files,
                photos = { photoOf("1", nil, "/a/a.jpg"), photoOf("2", nil, "/b/b.jpg") },
                folders = folders or { helper.fakeFolder("/catalog/Batch") },
            })
            local request = { photo_ids = { "1", "2" }, export_preset = "To Prints", on_existing = "overwrite" }
            return handler, request, sessions, function() files[preset] = files[preset]:gsub("/prints", "/alias") end
        end

        for _, case in ipairs({
            { "specificFolder", { "/prints/Batch" } },
            { "desktop", { "/Users/someone/Desktop/Batch" } },
            { "sourceFolder", { "/a/Batch", "/b/Batch" } },
            { "sourceFolder", { "/override" }, "/override" },
        }) do
            it("reads overwrite folders for " .. (case[3] or case[1]) .. " without a session", function()
                local handler, request, sessions = prints(case[1])
                request.destination = case[3]
                local folders = handler.readExportFolders(request)
                assert.are.same({ ["1"] = case[2][1], ["2"] = case[2][2] or case[2][1] }, folders.destinations)
                assert.are.same({ "/catalog/Batch" }, folders.catalog_folders)
                assert.are.same({}, sessions)
                assert.is_false((import "LrFileUtils").exists(case[2][1]))
            end)
        end

        for _, hdr in ipairs({ false, true }) do
            for _, changed in ipairs({ false, true }) do
                it(
                    (changed and "refuses a changed" or "accepts an unchanged")
                        .. " overwrite preset"
                        .. (hdr and " after the HDR read" or " on the first write"),
                    function()
                        local handler, request, sessions, change = prints("specificFolder")
                        request.checked_catalog_folders = { "/catalog/Batch" }
                        request.overwrite_checks =
                            { ["1"] = { destination = "/prints/Batch" }, ["2"] = { destination = "/prints/Batch" } }
                        if hdr then
                            request.settings = { enableHDRDisplay = true }
                            assert.are.same({ needs_hdr_modes = true }, handler.exportPhotos(request))
                            request.hdr_modes = {
                                { photo_id = "1", settings = { HDREditMode = 1 } },
                                { photo_id = "2", settings = { HDREditMode = 1 } },
                            }
                        end
                        if changed then
                            change()
                            local err = helper.failedOf(function() handler.exportPhotos(request) end)
                            assert.truthy(err:find("destination", 1, true), err)
                            assert.are.same({}, sessions)
                            assert.is_false((import "LrFileUtils").exists("/alias/Batch"))
                        else
                            assert.are.equal(2, #handler.exportPhotos(request).data.files)
                        end
                    end
                )
            end
        end

        it("refuses an unchanged alias after its target joins the catalog during the HDR read", function()
            local folders = { helper.fakeFolder("/source") }
            local _, handler, exported, created, sessions = setup({
                photos = { photoOf("1", nil, "/source/a.jpg") },
                folders = folders,
            })
            local request = {
                photo_ids = { "1" },
                on_existing = "overwrite",
                destination = "/alias",
                settings = { enableHDRDisplay = true },
            }
            local read = handler.readExportFolders(request)
            request.checked_catalog_folders = read.catalog_folders
            request.overwrite_checks = { ["1"] = { destination = "/alias" } }
            assert.are.same({ needs_hdr_modes = true }, handler.exportPhotos(request))
            folders[2] = helper.fakeFolder("/delivery")
            request.hdr_modes = { { photo_id = "1", settings = { HDREditMode = 1 } } }
            local err = helper.failedOf(function() handler.exportPhotos(request) end)
            assert.are.equal("the catalog changed since the folder check; retry export_photos", err)
            assert.are.same({}, exported)
            assert.are.same({}, created)
            assert.are.same({}, sessions)
        end)

        for _, hdr in ipairs({ false, true }) do
            it("fails only the conflicting source folder" .. (hdr and " after HDR" or " without HDR"), function()
                local handler, request = prints("sourceFolder")
                request.checked_catalog_folders = { "/catalog/Batch" }
                local reason = "on_existing overwrite would export into /b/Batch, a folder of this catalog"
                request.overwrite_checks = { ["1"] = { destination = "/a/Batch" }, ["2"] = { reason = reason } }
                if hdr then
                    request.settings = { enableHDRDisplay = true }
                    request.hdr_modes = {
                        { photo_id = "1", settings = { HDREditMode = 1 } },
                        { photo_id = "2", settings = { HDREditMode = 1 } },
                    }
                end
                local reply = handler.exportPhotos(request)
                assert.are.equal(1, #reply.data.files)
                assert.are.equal("1", reply.data.files[1].photo_id)
                assert.are.same({ { photo_id = "2", reason = reason } }, reply.failed)
            end)
        end

        local function groupedOverwrite(ids, onFirstExport)
            local files = FakeExportPresets.defaultFiles()
            local preset = FakeExportPresets.ROOT .. "/User Presets/To Prints.lrtemplate"
            files[preset] = files[preset]:gsub("specificFolder", "sourceFolder")
            files["/c/Batch/c.jpg"] = "original"
            local photos = {
                photoOf("1", nil, "/a/a.jpg"),
                photoOf("2", nil, "/b/b.jpg"),
                photoOf("3", nil, "/c/c.jpg"),
                photoOf("4", nil, "/d/d.jpg"),
                photoOf("5", nil, "/b/Batch/c.jpg"),
            }
            local folders = {
                helper.fakeFolder("/a", { photos[1] }),
                helper.fakeFolder("/b", { photos[2] }),
                helper.fakeFolder("/c", { photos[3] }),
                helper.fakeFolder("/d", { photos[4] }),
                helper.fakeFolder("/b/Batch", { photos[5] }),
            }
            local _, handler, exported, sessions = FakeExportPresets.setup({
                files = files,
                folders = folders,
                photos = photos,
                onExport = function(photo)
                    if photo == photos[1] then onFirstExport(folders, photos, files) end
                end,
            })
            local request = {
                photo_ids = ids,
                export_preset = "To Prints",
                on_existing = "overwrite",
            }
            request.checked_catalog_folders = handler.readExportFolders(request).catalog_folders
            request.overwrite_checks = {
                ["1"] = { destination = "/a/Batch" },
                ["2"] = { reason = "conflict" },
                ["3"] = { destination = "/c/Batch" },
                ["4"] = { destination = "/d/Batch" },
            }
            return handler.exportPhotos(request), files, exported, sessions
        end

        it("stops before planning another overwrite group after an import into its destination", function()
            local reply, files, exported, sessions = groupedOverwrite({ "1", "2", "3", "4" }, function(folders)
                local imported = (import "LrApplication").activeCatalog():addPhoto("/c/Batch/c.jpg")
                folders[#folders + 1] = helper.fakeFolder("/c/Batch", { imported })
            end)
            assert.are.equal("original", files["/c/Batch/c.jpg"])
            assert.are.same({ { "1" } }, sessionPhotos(exported))
            assert.are.same({ { "1" }, { "1" } }, sessionPhotos(sessions))
            assert.are.same({ { photo_id = "1", path = "/a/Batch/a.jpg" } }, reply.data.files)
            local retry = "the catalog changed since the folder check; retry export_photos"
            assert.are.same({
                { photo_id = "2", reason = "conflict" },
                { photo_id = "3", reason = retry },
                { photo_id = "4", reason = retry },
            }, reply.failed)
        end)

        for _, ids in ipairs({ { "1", "2", "3", "4" }, { "1", "2", "4", "3" } }) do
            it("refuses a moved photo before planning its overwrite in order " .. table.concat(ids), function()
                local reply, files, exported, sessions = groupedOverwrite(ids, function(folders, photos, disk)
                    photos[3]:setRawMetadata("path", "/b/c.jpg")
                    disk["/b/c.jpg"], disk["/c/c.jpg"] = disk["/c/c.jpg"], nil
                    folders[2] = helper.fakeFolder("/b", { photos[2], photos[3] })
                    folders[3] = helper.fakeFolder("/c")
                end)
                assert.are.equal("original", files["/b/Batch/c.jpg"])
                assert.are.same({ { "1" }, { "4" } }, sessionPhotos(exported))
                assert.are.same({ { "1" }, { "1" }, { "4" }, { "4" } }, sessionPhotos(sessions))
                assert.are.same({
                    { photo_id = "1", path = "/a/Batch/a.jpg" },
                    { photo_id = "4", path = "/d/Batch/d.jpg" },
                }, reply.data.files)
                assert.are.same({
                    { photo_id = "2", reason = "conflict" },
                    {
                        photo_id = "3",
                        reason = "its export folder changed since the folder check; retry export_photos",
                    },
                }, reply.failed)
            end)
        end

        it("keeps HDR failures and remaining inputs ahead of destination conflicts", function()
            local handler, request = prints("sourceFolder")
            request.settings = { enableHDRDisplay = true }
            request.hdr_modes = { { photo_id = "1", settings = { HDREditMode = 0 } }, { remaining = true } }
            request.overwrite_checks = { ["1"] = { reason = "conflict" }, ["2"] = { reason = "conflict" } }
            local reply = handler.exportPhotos(request)
            assert.are.same({ "2" }, reply.remaining)
            assert.are.equal("1", reply.failed[1].photo_id)
            assert.matches("HDR output needs an HDR edit", reply.failed[1].reason)
        end)

        it("applies the offline spelling check only to the affected photo", function()
            local handler, request = prints("sourceFolder", { helper.fakeFolder("/B/Batch") })
            request.checked_catalog_folders = { "/B/Batch" }
            request.overwrite_checks = { ["1"] = { destination = "/a/Batch" }, ["2"] = { destination = "/b/Batch" } }
            local reply = handler.exportPhotos(request)
            assert.are.equal(1, #reply.data.files)
            assert.are.equal("1", reply.data.files[1].photo_id)
            assert.are.equal("2", reply.failed[1].photo_id)
            assert.matches("/b/Batch, a folder of this catalog", reply.failed[1].reason)
        end)

        it("refuses an unapproved second source folder before creating a session", function()
            local handler, request, sessions = prints("sourceFolder")
            request.checked_catalog_folders = { "/catalog/Batch" }
            request.overwrite_checks = { ["1"] = { destination = "/a/Batch" } }
            local err = helper.failedOf(function() handler.exportPhotos(request) end)
            assert.truthy(err:find("destination", 1, true), err)
            assert.are.same({}, sessions)
        end)

        it("exports the eligible source folder alongside a held HDR photo in a different folder", function()
            local handler, request = prints("sourceFolder")
            request.checked_catalog_folders = { "/catalog/Batch" }
            request.overwrite_checks = { ["1"] = { destination = "/a/Batch" }, ["2"] = { reason = "conflict" } }
            request.settings = { enableHDRDisplay = true }
            request.hdr_modes = {
                { photo_id = "1", settings = { HDREditMode = 1 } },
                { photo_id = "2", settings = { HDREditMode = 0 } },
            }
            local reply = handler.exportPhotos(request)
            assert.is_nil(reply.problem)
            assert.are.equal("1", reply.data.files[1].photo_id)
            assert.are.equal("2", reply.failed[1].photo_id)
            assert.matches("HDR output needs an HDR edit", reply.failed[1].reason)
        end)

        it("refuses an overwrite without server approval", function()
            local handler, request, sessions = prints("specificFolder")
            local err = helper.failedOf(function() handler.exportPhotos(request) end)
            assert.truthy(err:find("destination", 1, true), err)
            assert.are.same({}, sessions)
        end)

        it("still overwrites outside the catalog, and renames into a catalog folder", function()
            local _, Handler, calls = catalogSetup()
            Handler.exportPhotos({
                photo_ids = { "2" },
                destination = "/elsewhere",
                on_existing = "overwrite",
                checked_catalog_folders = checked,
                overwrite_checks = { ["2"] = { destination = "/elsewhere" } },
            })
            Handler.exportPhotos({ photo_ids = { "2" }, destination = "/archive/2026", on_existing = "rename" })
            assert.are.equal(2, #calls)
        end)
    end)

    it("answers only not_found and creates nothing when no photo matches", function()
        local _, Handler, calls, createdDirs = setup({ photos = {}, paths = { ["/out/new"] = false } })
        local r = Handler.exportPhotos({ photo_ids = { "missing" }, destination = "/out/new" })
        assert.is_nil(r.data)
        assert.are.same({ "missing" }, r.not_found)
        assert.are.equal(0, #calls)
        assert.are.same({}, createdDirs)
    end)

    it("resolves photos OUTSIDE the read-access gate", function()
        local p = helper.fakePhoto({ id = "1", path = "/a.jpg" })
        local catalog, Handler = setup({ photos = { p } })

        local r = Handler.exportPhotos({ photo_ids = { "/a.jpg" }, destination = "/out" })

        assert.are.equal(1, #r.data.files)
        assert.is_false(catalog.getQueriedInsideReadAccess())
    end)

    it("runs the export after releasing catalog read access", function()
        -- Holding read access for the whole export wedged the bridge on
        -- macOS. The lock must be released before
        -- doExportOnCurrentTask runs.
        local p = helper.fakePhoto({ id = "1", path = "/a.jpg" })
        local insideReadAccess = false
        local exportRanInsideReadAccess = nil
        local catalog = helper.fakeCatalog({ photos = { p } })
        local realWithRead = catalog.withReadAccessDo
        catalog.withReadAccessDo = function(self, fn)
            insideReadAccess = true
            realWithRead(self, fn)
            insideReadAccess = false
        end
        local paths = { ["/out"] = "directory", ["/a.jpg"] = "file" }
        local function exists(path) return paths[path] or false end
        local exports = helper.fakeExports({ exists = exists, write = function(path) paths[path] = "file" end }, {
            onExport = function() exportRanInsideReadAccess = insideReadAccess end,
        })
        helper.installImport({
            LrApplication = { activeCatalog = function() return catalog end },
            LrFileUtils = { exists = exists },
            LrPathUtils = { child = function(dir, name) return dir .. "/" .. name end },
            LrExportSession = exports.LrExportSession,
        })
        package.loaded["export/ExportPresets"] = nil
        package.loaded["export/HandlerExport"] = nil
        local Handler = require "export/HandlerExport"

        local r = Handler.exportPhotos({ photo_ids = { "1" }, destination = "/out" })

        assert.are.equal(1, #r.data.files)
        assert.is_false(exportRanInsideReadAccess)
    end)
end)

describe("HandlerExport.exportPhotos session settings", function()
    local function sessionSettingsOf(args)
        local photos = {
            helper.fakePhoto({ id = "1", path = "/a.jpg" }),
            helper.fakePhoto({ id = "2", path = "/b.jpg" }),
        }
        local _, Handler, calls = FakeExportPresets.setup({ photos = photos })
        local request = { photo_ids = { "1", "2" }, destination = "/out" }
        for key, value in pairs(args) do
            request[key] = value
        end
        Handler.exportPhotos(request)
        return calls[1].exportSettings, calls[2] and calls[2].exportSettings
    end

    local function with(base, changes)
        local settings = {}
        for _, layer in ipairs({ base, changes }) do
            for key, value in pairs(layer) do
                settings[key] = value
            end
        end
        return settings
    end

    local DEFAULT_JPEG = {
        LR_format = "JPEG",
        LR_jpeg_quality = 0.9,
        LR_export_colorSpace = "sRGB",
        LR_collisionHandling = "rename",
        LR_export_destinationType = "specificFolder",
        LR_export_destinationPathPrefix = "/out",
        LR_export_useSubfolder = false,
        LR_export_postProcessing = "doNothing",
        LR_reimportExportedPhoto = false,
    }

    local BLUESKY = {
        LR_collisionHandling = "rename",
        LR_exportServiceProvider = "com.adobe.ag.export.file",
        LR_exportServiceProviderTitle = "Hard Drive",
        LR_export_colorSpace = "sRGB",
        LR_export_destinationPathPrefix = "/out",
        LR_export_destinationType = "specificFolder",
        LR_export_postProcessing = "doNothing",
        LR_export_useSubfolder = false,
        LR_format = "JPEG",
        LR_initialSequenceNumber = 1,
        LR_jpeg_quality = 0.80121527777778,
        LR_markedPresets = {},
        LR_outputSharpeningOn = true,
        LR_reimportExportedPhoto = false,
        LR_removeLocationMetadata = true,
        LR_renamingTokensOn = true,
        LR_size_doConstrain = true,
        LR_size_megapixels = 1,
        LR_size_resizeType = "megapixels",
        LR_tokens = "Bsky - {{com.adobe.title}} {{image_originalName}}",
        LR_useWatermark = false,
    }

    it("no_settings_object_unchanged: builds the defaults or the preset's settings under the arguments", function()
        local first, second = sessionSettingsOf({})
        assert.are.same(DEFAULT_JPEG, first)
        assert.is_nil(second)

        assert.are.same(
            with(DEFAULT_JPEG, {
                LR_jpeg_quality = 0.5,
                LR_size_doConstrain = true,
                LR_size_doNotEnlarge = true,
                LR_size_maxHeight = 65000,
                LR_size_maxWidth = 2000,
                LR_size_resizeType = "wh",
                LR_size_units = "pixels",
            }),
            (sessionSettingsOf({ quality = 50, width = 2000 }))
        )

        local tiff = with(DEFAULT_JPEG, {
            LR_format = "TIFF",
            LR_tiff_compressionMethod = "compressionMethod_LZW",
        })
        tiff.LR_export_colorSpace = nil
        tiff.LR_jpeg_quality = nil
        assert.are.same(tiff, (sessionSettingsOf({ format = "tiff" })))

        first, second = sessionSettingsOf({ export_preset = "BlueSky" })
        assert.are.same(BLUESKY, first)
        assert.is_nil(second)

        local png = with(BLUESKY, { LR_format = "PNG" })
        png.LR_jpeg_quality = nil
        assert.are.same(png, (sessionSettingsOf({ export_preset = "BlueSky", format = "png" })))
    end)

    it("settings_layer_over_preset: replaces only the given keys of the preset's settings", function()
        assert.are.same(
            with(BLUESKY, { LR_outputSharpeningLevel = 3 }),
            (sessionSettingsOf({ export_preset = "BlueSky", settings = { outputSharpeningLevel = 3 } }))
        )
        assert.are.same(
            with(BLUESKY, { LR_outputSharpeningOn = false }),
            (sessionSettingsOf({ export_preset = "BlueSky", settings = { outputSharpeningOn = false } }))
        )
    end)

    it(
        "settings_layer_over_defaults: replaces the given keys of the tool's defaults",
        function()
            assert.are.same(
                with(DEFAULT_JPEG, {
                    LR_export_colorSpace = "DisplayP3",
                    LR_outputSharpeningOn = true,
                    LR_outputSharpeningMedia = "screen",
                    LR_outputSharpeningLevel = 2,
                    LR_removeLocationMetadata = true,
                }),
                (
                    sessionSettingsOf({
                        format = "jpeg",
                        settings = {
                            export_colorSpace = "DisplayP3",
                            outputSharpeningOn = true,
                            outputSharpeningMedia = "screen",
                            outputSharpeningLevel = 2,
                            removeLocationMetadata = true,
                        },
                    })
                )
            )
        end
    )

    local function masterAndCopies(...)
        local photos = { helper.fakePhoto({ id = "46891", path = "/p/IMG_1.CR2" }) }
        for index, copyName in ipairs({ ... }) do
            photos[index + 1] =
                helper.fakePhoto({ id = tostring(47831 + index), path = "/p/IMG_1.CR2", copyName = copyName })
        end
        return photos
    end

    local function exportAll(photos, args, files)
        local _, Handler, exported, sessions = FakeExportPresets.setup({ photos = photos, files = files })
        Handler.exportPhotos(requestFor(photos, args))
        return exported, sessions
    end

    it("single_photo_reads_no_candidate: makes only the session it exports, with the same settings", function()
        local exported, sessions = exportAll(masterAndCopies())
        assert.are.equal(1, #sessions)
        assert.are.same(DEFAULT_JPEG, exported[1].exportSettings)
    end)

    it("suffix_stays_with_its_photo: leaves the settings of the photos around it unchanged", function()
        local photos = masterAndCopies("warm")
        photos[3] = helper.fakePhoto({ id = "50000", path = "/p/IMG_2.CR2" })
        local exported = exportAll(photos)
        assert.are.equal(3, #exported)
        assert.are.same(DEFAULT_JPEG, exported[1].exportSettings)
        assert.are.same(
            with(DEFAULT_JPEG, { LR_renamingTokensOn = true, LR_tokens = "{{image_name}}_{{copy_name}}" }),
            exported[2].exportSettings
        )
        assert.are.same(DEFAULT_JPEG, exported[3].exportSettings)
    end)

    it("reads numbered candidates under overwrite and exports the group with the requested handling", function()
        local naming = with(DEFAULT_JPEG, {
            LR_renamingTokensOn = true,
            LR_tokens = "web_{{naming_sequenceNumber_3Digits}}_of_02",
            LR_initialSequenceNumber = 1,
        })
        for _, handling in ipairs({ "rename", "skip", "overwrite" }) do
            local exported, sessions = exportAll(masterAndCopies("warm"), {
                on_existing = handling,
                settings = {
                    renamingTokensOn = true,
                    tokens = "web_{{naming_sequenceNumber_3Digits}}_of_{{naming_sequenceTotal_2Digits}}",
                },
            })
            assert.are.same({ { "46891", "47832" } }, sessionPhotos(exported))
            local candidate = with(naming, { LR_collisionHandling = "overwrite" })
            assert.are.same({
                { photos = { "46891" }, settings = candidate },
                { photos = { "47832" }, settings = with(candidate, { LR_initialSequenceNumber = 2 }) },
                { photos = { "46891", "47832" }, settings = with(naming, { LR_collisionHandling = handling }) },
            }, plainSessions(sessions))
        end
    end)

    local SIZE = { width = 6000, height = 4000 }

    local function exportAtHalfSize(photos)
        local files = FakeExportPresets.defaultFiles()
        files[FakeExportPresets.ROOT .. "/F/Half.lrtemplate"] = 's = { title = "Half", type = "Export", value = { '
            .. 'size_doConstrain = true, size_resizeType = "percentage", size_percentage = 50, renamingTokensOn = true,'
            .. ' tokens = "{{image_name}}_{{naming_sequenceNumber_2Digits}}_of_{{naming_sequenceTotal_2Digits}}" } }'
        local _, Handler, exported, sessions = FakeExportPresets.setup({ photos = photos, files = files })
        return Handler.exportPhotos(requestFor(photos, { export_preset = "Half" })), exported, sessions
    end

    it("stale_unsized_photo_names_the_ai_remedy: gives the AI reason when its dimensions are missing too", function()
        local reply, _, sessions = exportAtHalfSize({ photoOf("1", nil, "/a.jpg", { stale = true }) })

        assertAiRefusals({ "1" }, reply)
        assert.are.equal(0, #sessions)
    end)

    it("unsized_photo_keeps_the_numbering: fails it without a session and numbers the others as before", function()
        local photos = {
            helper.fakePhoto({ id = "1", path = "/a.jpg", croppedDimensions = SIZE }),
            helper.fakePhoto({ id = "2", path = "/a.jpg" }),
            helper.fakePhoto({ id = "3", path = "/c.jpg", croppedDimensions = SIZE }),
        }
        local reply, exported, sessions = exportAtHalfSize(photos)

        assert.are.same(
            { { photo_id = "2", reason = "Lightroom reported no dimensions for this photo" } },
            reply.failed
        )
        assert.is_nil(reply.unknown)
        assert.are.same(
            { { photo_id = "1", path = "/out/a_01_of_03.jpg" }, { photo_id = "3", path = "/out/c_03_of_03.jpg" } },
            reply.data.files
        )
        assert.are.same({ photos[1], photos[1], photos[3], photos[3] }, {
            sessions[1].photosToExport[1],
            sessions[2].photosToExport[1],
            sessions[3].photosToExport[1],
            sessions[4].photosToExport[1],
        })
        assert.are.equal(4, #sessions)
        assert.are.equal(2, #exported)
        assert.are.equal(3000, exported[1].exportSettings.LR_size_maxWidth)
    end)

    for _, case in ipairs({
        {
            what = "a preset's template",
            preset = 'renamingTokensOn = true, tokens = "web_{{image_name}}"',
            tokens = "web_{{image_name}}_{{copy_name}}",
        },
        {
            what = "a preset's template with the total filled in",
            preset = 'renamingTokensOn = true, tokens = "{{image_name}}_of_{{naming_sequenceTotal_2Digits}}"',
            tokens = "{{image_name}}_of_02_{{copy_name}}",
        },
        {
            what = "the file name when the preset's renaming is off",
            preset = 'renamingTokensOn = false, tokens = "unused_{{image_name}}"',
            tokens = "{{image_name}}_{{copy_name}}",
        },
        {
            what = "the file name when the preset's renaming has no template",
            preset = "renamingTokensOn = true",
            tokens = "{{image_name}}_{{copy_name}}",
        },
        {
            what = "the caller's template",
            settings = {
                renamingTokensOn = true,
                tokens = "web_{{image_name}}",
                tokenCustomString = "{{copy_name}} text",
            },
            tokens = "web_{{image_name}}_{{copy_name}}",
        },
    }) do
        it("suffix_extends_the_template_in_force: adds the copy name to " .. case.what, function()
            local files = FakeExportPresets.defaultFiles()
            if case.preset then
                files[FakeExportPresets.ROOT .. "/F/Named.lrtemplate"] = 's = { title = "Named", type = "Export", value = { '
                    .. case.preset
                    .. " } }"
            end
            local exported = exportAll(
                masterAndCopies("warm"),
                { export_preset = case.preset and "Named", settings = case.settings },
                files
            )
            local first, second = exported[1].exportSettings, exported[2].exportSettings
            assert.are.equal(case.tokens, second.LR_tokens)
            assert.is_true(second.LR_renamingTokensOn)
            assert.are.equal(first.LR_tokenCustomString, second.LR_tokenCustomString)
            assert.are_not.equal(case.tokens, first.LR_tokens)
        end)
    end
end)

describe("HandlerExport.exportPhotos file names in one call", function()
    local function setTitle(id, title)
        package.loaded["catalog/HandlerMetadata"] = nil
        require("catalog/HandlerMetadata").setMetadata({ photo_ids = { id }, title = title })
    end

    local function master() return photoOf("46891") end

    local function export(photos, args, opts)
        local setupOpts = { photos = photos, paths = {}, contents = {} }
        for key, value in pairs(opts or {}) do
            setupOpts[key] = value
        end
        local _, Handler, exported, _, sessions = setup(setupOpts)
        return Handler.exportPhotos(requestFor(photos, args)), setupOpts.contents, exported, sessions
    end

    local function pathsOf(reply)
        local paths = {}
        for index, file in ipairs(reply.data.files) do
            paths[index] = file.path
        end
        return paths
    end

    for _, case in ipairs({
        { boundary = "a settings split", second = "A", during = "2", secondPath = "/out/A_2.jpg" },
        { boundary = "a reserve reduction", second = "B", during = "1", secondPath = "/out/B.jpg", budget = 70 },
    }) do
        it("replans titles and releases tentative names across " .. case.boundary, function()
            local photos = numbered(4)
            for i, title in ipairs({ "A", case.second, "C", "C" }) do
                photos[i]:setRawMetadata("title", title)
            end
            local contents, now = {}, 0
            local _, Handler = setup({
                photos = photos,
                contents = contents,
                clock = function() return now end,
                onSession = function(session)
                    if case.budget and #session.photosToExport == 3 then now = 5 end
                end,
                onExport = function(photo)
                    if photo.localIdentifier == case.during then setTitle("3", "A") end
                end,
            })
            local reply = Handler.exportPhotos(
                requestFor(photos, {
                    settings = { renamingTokensOn = true, tokens = "{{com.adobe.title}}" },
                    on_existing = "overwrite",
                }),
                helper.requestContext(case.budget)
            )
            assert.are.same({ "/out/A.jpg", case.secondPath, "/out/A_3.jpg", "/out/C.jpg" }, pathsOf(reply))
            assert.are.same({
                ["/out/A.jpg"] = "1",
                [case.secondPath] = "2",
                ["/out/A_3.jpg"] = "3",
                ["/out/C.jpg"] = "4",
            }, contents)
        end)
    end

    it("version writes A-v3 through native skip without touching either earlier version", function()
        local reply, contents, exported = export({ photoOf("1", nil, "/p/A.CR2") }, { on_existing = "version" }, {
            paths = { ["/out/A.jpg"] = "file", ["/out/A-v2.jpg"] = "file", ["/out/A-v3.jpg"] = false },
            contents = { ["/out/A.jpg"] = "first", ["/out/A-v2.jpg"] = "second" },
        })
        assert.are.same({ { photo_id = "1", path = "/out/A-v3.jpg" } }, reply.data.files)
        assert.are.same({ ["/out/A.jpg"] = "first", ["/out/A-v2.jpg"] = "second", ["/out/A-v3.jpg"] = "1" }, contents)
        assert.are.equal("skip", exported[1].exportSettings.LR_collisionHandling)
    end)

    it("version claims the logical and chosen names and extends the copy or id template", function()
        local reply, contents = export({
            master(),
            photoOf("2", "warm"),
            photoOf("3", "warm"),
            photoOf("4", nil, "/p/IMG_1-v2.CR2"),
        }, { on_existing = "version", settings = { renamingTokensOn = true, tokens = "web_{{image_name}}" } }, {
            paths = {
                ["/out/web_IMG_1.jpg"] = "file",
                ["/out/web_IMG_1-v2.jpg"] = false,
                ["/out/web_IMG_1_warm.jpg"] = "file",
                ["/out/web_IMG_1_warm-v2.jpg"] = false,
                ["/out/web_IMG_1_3.jpg"] = "file",
                ["/out/web_IMG_1_3-v2.jpg"] = false,
                ["/out/web_IMG_1-v2_4.jpg"] = false,
            },
        })
        assert.are.same({
            ["/out/web_IMG_1-v2.jpg"] = "46891",
            ["/out/web_IMG_1_warm-v2.jpg"] = "2",
            ["/out/web_IMG_1_3-v2.jpg"] = "3",
            ["/out/web_IMG_1-v2_4.jpg"] = "4",
        }, contents)
        assert.is_nil(reply.failed)
    end)

    it("version passes an earlier claim even when no file appeared there", function()
        local reply, contents = export(
            { photoOf("1", nil, "/p/IMG_1-v2.CR2"), master() },
            { on_existing = "version" },
            {
                paths = { ["/out/IMG_1.jpg"] = "file", ["/out/IMG_1-v2.jpg"] = false, ["/out/IMG_1-v3.jpg"] = false },
                onExport = function(photo)
                    if photo.localIdentifier == "1" then error("session lost", 0) end
                end,
            }
        )
        assert.are.same({ ["/out/IMG_1-v3.jpg"] = "46891" }, contents)
        assert.are.equal("1", reply.unknown[1].photo_id)
    end)

    it("version stops if Lightroom ignores the suffix", function()
        local reply, contents = export({ master() }, { on_existing = "version" }, {
            paths = { ["/out/IMG_1.jpg"] = "file" },
            destinationPaths = function(_, settings)
                if settings.LR_tokens == "{{image_name}}-v3" then error("repeated probe", 0) end
                return { "/out/IMG_1.jpg" }
            end,
        })
        assert.are.same({ { photo_id = "46891", reason = "Lightroom repeated a versioned file name" } }, reply.failed)
        assert.are.same({}, contents)
    end)

    it("version leaves a photo remaining when probing uses its reserve", function()
        local photos, now = numbered(1), 0
        local _, Handler, calls, _, sessions = setup({
            photos = photos,
            paths = { ["/out/1.jpg"] = "file", ["/out/1-v2.jpg"] = "file", ["/out/1-v3.jpg"] = false },
            clock = function() return now end,
            onSession = function(session)
                if session.exportSettings.LR_tokens then now = 1 end
            end,
        })
        local reply = Handler.exportPhotos(requestFor(photos, { on_existing = "version" }), helper.requestContext(60))
        assert.are.same({ "1" }, reply.remaining)
        assert.is_nil(reply.failed)
        assert.are.same({}, calls)
        assert.are.equal(2, #sessions)
    end)

    local numberedTitle = "{{com.adobe.title}}_{{naming_sequenceNumber_3Digits}}"

    local function changedTitleExport(tokens, opts)
        opts = opts or {}
        local photos, contents = numbered(2), {}
        local ai = { stale = false }
        photos[3] = photoOf("3", nil, "/p/3.CR2", ai)
        for i, title in ipairs({ "A", "B", "C" }) do
            photos[i]:setRawMetadata("title", title)
        end
        local context
        local now = 0
        local _, Handler, calls = setup({
            photos = photos,
            contents = contents,
            clock = function() return now end,
            paths = {
                ["/out/A.jpg"] = false,
                ["/out/B.jpg"] = false,
                ["/out/C.jpg"] = false,
                ["/out/A_001.jpg"] = false,
                ["/out/B_002.jpg"] = false,
                ["/out/C_003.jpg"] = false,
                ["/out/D_003.jpg"] = false,
                ["/out/A_002.jpg"] = false,
            },
            onSession = function(session)
                if #session.photosToExport == 3 then
                    setTitle("2", "A")
                    now = opts.allocationSeconds or 0
                end
            end,
            onExport = function(photo)
                if photo ~= photos[1] then return end
                if opts.stop == "cancelled" then context.cancelled = true end
                if opts.stop == "out_of_time" then now = 11 end
                if opts.duringExport then opts.duringExport(ai) end
            end,
        })
        context = helper.requestContext(70)
        local reply = Handler.exportPhotos(
            requestFor(photos, {
                on_existing = "version",
                settings = { renamingTokensOn = true, tokens = tokens },
            }),
            context
        )
        return reply, contents, sessionPhotos(calls), context.ledger:live()
    end

    for _, case in ipairs({
        {
            tokens = "{{com.adobe.title}}",
            paths = { "/out/A.jpg", "/out/C.jpg" },
            groups = { { "1", "3" } },
            reason = "Lightroom returned /out/A-2.jpg instead of /out/B.jpg",
        },
        {
            tokens = numberedTitle,
            paths = { "/out/A_001.jpg", "/out/C_003.jpg" },
            groups = { { "1" }, { "3" } },
            reason = "Lightroom returned /out/A_002.jpg instead of /out/B_002.jpg",
        },
    }) do
        it("version rebuilds without the changed photo for " .. case.tokens, function()
            local reply, contents, groups, written = changedTitleExport(case.tokens)
            assert.are.same({ { photo_id = "2", reason = case.reason } }, reply.failed)
            assert.are.same({ [case.paths[1]] = "1", [case.paths[2]] = "3" }, contents)
            assert.are.same(case.groups, groups)
            assert.are.same(case.paths, pathsOf(reply))
            assert.is_nil(reply.unknown)
            assert.are.same({
                "Export photo 1 (one Export history step and the exported mark)",
                "Export photo 3 (one Export history step and the exported mark)",
            }, written)
        end)
    end

    it("replans a numbered title changed during the previous export", function()
        local reply, contents, groups = changedTitleExport(numberedTitle, {
            duringExport = function() setTitle("3", "D") end,
        })
        assert.are.same({ ["/out/A_001.jpg"] = "1", ["/out/D_003.jpg"] = "3" }, contents)
        assert.are.same({ "/out/A_001.jpg", "/out/D_003.jpg" }, pathsOf(reply))
        assert.are.same({ { "1" }, { "3" } }, groups)
        assert.are.equal(1, #reply.failed)
        assert.are.equal("2", reply.failed[1].photo_id)
    end)

    it("refuses a numbered photo whose AI settings became stale during the previous export", function()
        local reply, _, groups, written = changedTitleExport(numberedTitle, {
            duringExport = function(ai) ai.stale = true end,
        })
        assert.are.same({ { "1" } }, groups)
        assert.are.same({ "Export photo 1 (one Export history step and the exported mark)" }, written)
        assert.are.equal(2, #reply.failed)
        assert.are.equal("2", reply.failed[1].photo_id)
        assert.are.equal("3", reply.failed[2].photo_id)
        assertNamesAiRemedy(reply.failed[2].reason)
        assert.is_nil(reply.unknown)
    end)

    it("discards the numbered mismatch if allocation spends the original group's reserve", function()
        local reply, contents, groups = changedTitleExport(numberedTitle, {
            allocationSeconds = 0.02,
            stop = "out_of_time",
        })
        assert.are.same({ { "1", "2" } }, groups)
        assert.are.same({ ["/out/A_001.jpg"] = "1", ["/out/A_002.jpg"] = "2" }, contents)
        assert.is_nil(reply.failed)
        assert.is_nil(reply.unknown)
        assert.are.same({ "3" }, reply.remaining)
        assert.are.equal("out_of_time", reply.stop_cause)
    end)

    for _, cause in ipairs({ "cancelled", "out_of_time" }) do
        it("leaves the next numbered run remaining when " .. cause, function()
            local reply, contents, groups, written = changedTitleExport(numberedTitle, { stop = cause })
            assert.are.same({ "3" }, reply.remaining)
            assert.are.equal(cause, reply.stop_cause)
            assert.are.same({ ["/out/A_001.jpg"] = "1" }, contents)
            assert.are.same({ { "1" } }, groups)
            assert.are.same({ "Export photo 1 (one Export history step and the exported mark)" }, written)
            assert.are.equal(1, #reply.failed)
            assert.are.equal("2", reply.failed[1].photo_id)
            assert.is_nil(reply.unknown)
        end)
    end

    for _, case in ipairs({
        { left = 65, groups = { { "1" }, { "3", "4" } } },
        { left = 62, groups = { { "1" }, { "3" }, { "4" } } },
    }) do
        it("fits the next numbered group to " .. case.left .. " seconds left", function()
            local photos, now = numbered(4), 0
            local _, Handler, calls = setup({
                photos = photos,
                paths = {
                    ["/out/001.jpg"] = false,
                    ["/out/002.jpg"] = false,
                    ["/out/003.jpg"] = false,
                    ["/out/004.jpg"] = false,
                },
                clock = function() return now end,
                destinationPaths = function(photo, settings, path)
                    if photo == photos[2] and settings.LR_collisionHandling == "skip" then
                        return { "/out/other.jpg" }
                    end
                    return { path }
                end,
                onExport = function() now = 75 - case.left end,
            })
            local context = helper.requestContext(75)
            local reply = Handler.exportPhotos(
                requestFor(photos, {
                    on_existing = "version",
                    settings = { renamingTokensOn = true, tokens = "{{naming_sequenceNumber_3Digits}}" },
                }),
                context
            )
            assert.is_nil(reply.remaining)
            assert.is_nil(reply.stop_cause)
            assert.are.same(case.groups, sessionPhotos(calls))
            assert.are.same({ "/out/001.jpg", "/out/003.jpg", "/out/004.jpg" }, pathsOf(reply))
            assert.are.same({
                { photo_id = "2", reason = "Lightroom returned /out/other.jpg instead of /out/002.jpg" },
            }, reply.failed)
            assert.is_nil(reply.unknown)
        end)
    end

    it("version rechecks the rebuilt session before writing any file", function()
        local photos = numbered(2)
        photos[1]:setRawMetadata("title", "A")
        photos[2]:setRawMetadata("title", "B")
        local reply, contents, calls = export(photos, {
            on_existing = "version",
            settings = { renamingTokensOn = true, tokens = "{{com.adobe.title}}" },
        }, {
            paths = { ["/out/A.jpg"] = false, ["/out/B.jpg"] = false },
            onSession = function(session)
                if session.exportSettings.LR_collisionHandling ~= "skip" then return end
                setTitle(session.photosToExport[1].localIdentifier, "New")
            end,
        })
        assert.are.same({}, contents)
        assert.are.same({}, calls)
        assert.are.same({
            { photo_id = "1", reason = "Lightroom returned /out/New.jpg instead of /out/A.jpg" },
            { photo_id = "2", reason = "Lightroom returned /out/New.jpg instead of /out/B.jpg" },
        }, reply.failed)
        assert.is_nil(reply.unknown)
    end)

    it("version reports a path that changes only after dispatch as unknown", function()
        local dispatched = false
        local reply, contents = export({ master() }, { on_existing = "version" }, {
            paths = { ["/out/IMG_1.jpg"] = false },
            destinationPaths = function(_, settings, path)
                if settings.LR_collisionHandling == "overwrite" then return { path } end
                return { "/out/unexpected.jpg" }
            end,
            onExport = function() dispatched = true end,
            wrapSession = function(session)
                local iterate = session.renditions
                session.renditions = function()
                    local nextRendition = iterate()
                    return function()
                        local i, rendition = nextRendition()
                        if rendition and not dispatched then rendition.destinationPath = "/out/IMG_1.jpg" end
                        return i, rendition
                    end
                end
            end,
        })
        assert.are.same({ ["/out/unexpected.jpg"] = "46891" }, contents)
        assert.are.same({
            {
                photo_id = "46891",
                reason = "Lightroom returned /out/unexpected.jpg instead of /out/IMG_1.jpg; written before this stopped: Export photo 46891 (one Export history step and the exported mark)",
            },
        }, reply.unknown)
        assert.is_nil(reply.data)
    end)

    it("naming_template_uses_copy_name: names each copy's file by its copy name", function()
        local template = "{{image_name}}_{{copy_name}}"
        local reply, contents, exported = export({ photoOf("47832", "warm"), photoOf("47861", "mono") }, {
            settings = { renamingTokensOn = true, tokens = template },
        })
        assert.are.same({
            { photo_id = "47832", path = "/out/IMG_1_warm.jpg" },
            { photo_id = "47861", path = "/out/IMG_1_mono.jpg" },
        }, reply.data.files)
        assert.are.same({ ["/out/IMG_1_warm.jpg"] = "47832", ["/out/IMG_1_mono.jpg"] = "47861" }, contents)
        for _, session in ipairs(exported) do
            assert.are.equal(template, session.exportSettings.LR_tokens)
        end
    end)

    it("photos_of_one_call_never_share_a_file: writes the master's name, the copy name and the photo id", function()
        local reply, contents = export({ master(), photoOf("47832", "warm"), photoOf("47887") }, {
            on_existing = "overwrite",
        })
        assert.are.same({
            ["/out/IMG_1.jpg"] = "46891",
            ["/out/IMG_1_warm.jpg"] = "47832",
            ["/out/IMG_1_47887.jpg"] = "47887",
        }, contents)
        assert.are.same({
            { photo_id = "46891", path = "/out/IMG_1.jpg" },
            { photo_id = "47832", path = "/out/IMG_1_warm.jpg" },
            { photo_id = "47887", path = "/out/IMG_1_47887.jpg" },
        }, reply.data.files)
        assert.is_nil(reply.warnings)
    end)

    for _, case in ipairs({
        {
            handling = "skip",
            what = "exports the copy beside the file its master wrote",
            existing = {},
            contents = { ["/out/IMG_1.jpg"] = "46891", ["/out/IMG_1_warm.jpg"] = "47832" },
        },
        {
            handling = "skip",
            what = "skips the master for a file already there, not its copy",
            existing = { "/out/IMG_1.jpg" },
            contents = { ["/out/IMG_1_warm.jpg"] = "47832" },
            skipped = { "46891" },
        },
        {
            handling = "skip",
            what = "skips the copy for a file already there under its suffixed name",
            existing = { "/out/IMG_1_warm.jpg" },
            contents = { ["/out/IMG_1.jpg"] = "46891" },
            skipped = { "47832" },
        },
        {
            handling = "rename",
            what = "numbers each photo only for files already there",
            existing = { "/out/IMG_1.jpg", "/out/IMG_1_warm.jpg" },
            contents = { ["/out/IMG_1-2.jpg"] = "46891", ["/out/IMG_1_warm-2.jpg"] = "47832" },
        },
        {
            handling = "overwrite",
            what = "replaces the files already there, each with its own photo",
            existing = { "/out/IMG_1.jpg", "/out/IMG_1_warm.jpg" },
            contents = { ["/out/IMG_1.jpg"] = "46891", ["/out/IMG_1_warm.jpg"] = "47832" },
        },
    }) do
        it("existing_files_meet_the_call_names: " .. case.handling .. " " .. case.what, function()
            local paths = {}
            for _, path in ipairs(case.existing) do
                paths[path] = "file"
            end
            local reply, contents, _, sessions = export(
                { master(), photoOf("47832", "warm") },
                { on_existing = case.handling },
                { paths = paths }
            )
            assert.are.same(case.contents, contents)
            assert.is_true(sessions[#sessions].exportSettings.LR_renamingTokensOn)
            assert.are.equal("{{image_name}}_{{copy_name}}", sessions[#sessions].exportSettings.LR_tokens)
            assert.are.same(case.skipped, reply.data.skipped)
            assert.is_nil(reply.failed)
        end)
    end

    for _, case in ipairs({
        {
            what = "two copies with one name",
            photos = { master(), photoOf("47832", "warm"), photoOf("47861", "warm") },
            paths = { "/out/IMG_1.jpg", "/out/IMG_1_warm.jpg", "/out/IMG_1_47861.jpg" },
        },
        {
            what = "copy names that become equal once Lightroom replaces their characters",
            photos = { master(), photoOf("47832", "a/b"), photoOf("47861", "a:b") },
            paths = { "/out/IMG_1.jpg", "/out/IMG_1_a-b.jpg", "/out/IMG_1_47861.jpg" },
        },
        {
            what = "an empty copy name",
            photos = { master(), photoOf("47887", "") },
            paths = { "/out/IMG_1.jpg", "/out/IMG_1_47887.jpg" },
        },
        {
            what = "a suffixed name an earlier photo has as its own",
            photos = { photoOf("40000", nil, "/q/IMG_1_warm.CR2"), master(), photoOf("47832", "warm") },
            paths = { "/out/IMG_1_warm.jpg", "/out/IMG_1.jpg", "/out/IMG_1_47832.jpg" },
        },
        {
            what = "a suffixed name a later photo has as its own",
            photos = { master(), photoOf("47832", "warm"), photoOf("50000", nil, "/q/IMG_1_warm.CR2") },
            paths = { "/out/IMG_1.jpg", "/out/IMG_1_warm.jpg", "/out/IMG_1_warm_50000.jpg" },
        },
        {
            what = "masters with one file name from two folders",
            photos = { master(), photoOf("50000", nil, "/q/IMG_1.CR2") },
            paths = { "/out/IMG_1.jpg", "/out/IMG_1_50000.jpg" },
        },
        {
            what = "file names that differ only in case",
            photos = { master(), photoOf("50000", nil, "/q/img_1.CR2") },
            paths = { "/out/IMG_1.jpg", "/out/img_1_50000.jpg" },
        },
        {
            what = "file names that differ only in their Unicode form",
            photos = { photoOf("1", nil, "/p/\195\169.CR2"), photoOf("2", nil, "/q/e\204\129.CR2") },
            paths = { "/out/\195\169.jpg", "/out/e\204\129_2.jpg" },
        },
    }) do
        it("call_names_are_unique: settles " .. case.what, function()
            for _, handling in ipairs({ "rename", "overwrite", "skip" }) do
                local reply = export(case.photos, { on_existing = handling })
                assert.are.same(case.paths, pathsOf(reply))
                assert.is_nil(reply.failed)
            end
        end)
    end

    it("different_files_keep_their_names: adds no suffix to another extension or a photo listed twice", function()
        local originals = export({ master(), photoOf("50000", nil, "/p/IMG_1.JPG") }, { format = "original" })
        assert.are.same({ "/out/IMG_1.CR2", "/out/IMG_1.JPG" }, pathsOf(originals))

        local photo = master()
        assert.are.same({ "/out/IMG_1.jpg" }, pathsOf(export({ photo, photo })))
    end)

    local function besidePreset()
        return {
            [FakeExportPresets.ROOT .. "/F/Beside.lrtemplate"] = 's = { title = "Beside", type = "Export", value = { '
                .. 'format = "JPEG", export_destinationType = "sourceFolder", export_useSubfolder = true, export_destinationPathSuffix = "Delivery" } }',
        }
    end

    for _, case in ipairs({
        { name = "only the second folder", missing = true, warnings = { "New export folder: /Photos/Raw/Delivery" } },
        {
            name = "both folders",
            warnings = { "New export folder: /Photos/RAW/Delivery", "New export folder: /Photos/Raw/Delivery" },
        },
        {
            name = "only the second folder on a lost reply",
            missing = true,
            lost = true,
            written = { "/Photos/Raw/Delivery" },
        },
    }) do
        it("keeps case-sensitive source paths for " .. case.name, function()
            local files = besidePreset()
            local _, Handler = FakeExportPresets.setup({
                photos = { photoOf("1", nil, "/Photos/RAW/1.CR2"), photoOf("2", nil, "/Photos/Raw/2.CR2") },
                files = files,
                onExport = function()
                    local disk = import "LrFileUtils"
                    if not case.missing then disk.createAllDirectories("/Photos/RAW/Delivery") end
                    disk.createAllDirectories("/Photos/Raw/Delivery")
                    if case.lost then error("lost", 0) end
                end,
            })
            if case.missing then files["/Photos/RAW/1.CR2"] = nil end
            local class, reply = helper.outcomeOf(
                function(context)
                    return Handler.exportPhotos({ photo_ids = { "1", "2" }, export_preset = "Beside" }, context)
                end
            )
            assert.are.equal("answered", class)
            assert.are.same(case.warnings, reply.warnings)
            assert.are.same(case.written, reply.written)
            if case.missing then assert.are.equal("1", reply.failed[1].photo_id) end
            if case.lost then assert.are.equal("2", reply.unknown[1].photo_id) end
        end)
    end

    it("source_folders_are_compared: adds a suffix only within one source folder, however it is spelled", function()
        local files = besidePreset()
        local photos = {
            photoOf("1", nil, "/private/tmp/a/X.CR2"),
            photoOf("2", nil, "/b/X.CR2"),
            photoOf("3", "warm", "/tmp/a/X.CR2"),
        }
        local _, Handler = FakeExportPresets.setup({
            photos = photos,
            files = files,
            onExport = function() (import "LrFileUtils").createAllDirectories("/tmp/a/Delivery") end,
        })
        local disk = import "LrFileUtils"
        local paths = import "LrPathUtils"
        local exists = disk.exists
        paths.standardizePath = function(path) return (path:gsub("^/private/tmp/", "/tmp/")) end
        disk.exists = function(path)
            return exists(path == "/private/tmp/a/Delivery" and paths.standardizePath(path) or path)
        end
        local _, reply = helper.outcomeOf(
            function(context)
                return Handler.exportPhotos({ photo_ids = { "1", "2", "3" }, export_preset = "Beside" }, context)
            end
        )
        assert.are.same(
            { "/private/tmp/a/Delivery/X.jpg", "/b/Delivery/X.jpg", "/tmp/a/Delivery/X_warm.jpg" },
            pathsOf(reply)
        )
        assert.are.same({ "New export folder: /private/tmp/a/Delivery" }, reply.warnings)
    end)

    it("taken_photo_id_fails_that_photo: writes nothing for it and exports the photos after it", function()
        for _, handling in ipairs({ "overwrite", "rename", "skip" }) do
            local reply, contents, exported = export({
                photoOf("40000", nil, "/q/IMG_1_47887.CR2"),
                master(),
                photoOf("47887"),
                photoOf("50000", nil, "/p/IMG_2.CR2"),
            }, { on_existing = handling })
            assert.are.same({
                ["/out/IMG_1_47887.jpg"] = "40000",
                ["/out/IMG_1.jpg"] = "46891",
                ["/out/IMG_2.jpg"] = "50000",
            }, contents)
            assert.are.same({ { "40000", "46891" }, { "50000" } }, sessionPhotos(exported))
            assert.are.equal(1, #reply.failed)
            assert.are.equal("47887", reply.failed[1].photo_id)
            assert.is_nil(reply.unknown)
        end
    end)

    it("settles a name that became available after the previous session against its claims", function()
        local exportedMaster = false
        local reply, contents = export({ master(), photoOf("47832") }, { on_existing = "overwrite" }, {
            onExport = function(photo)
                if photo.localIdentifier == "46891" then exportedMaster = true end
            end,
            destinationPaths = function(photo, _, path)
                if photo.localIdentifier == "47832" and not exportedMaster then return { "" } end
                return { path }
            end,
        })
        assert.are.same({ ["/out/IMG_1.jpg"] = "46891", ["/out/IMG_1_47832.jpg"] = "47832" }, contents)
        assert.is_nil(reply.failed)
        assert.is_nil(reply.unknown)
    end)

    for _, case in ipairs({
        {
            what = "raises",
            second = "/q/IMG_2.CR2",
            destinationPaths = function() error("The destination folder for this operation is missing.", 0) end,
            reason = "The destination folder for this operation is missing.",
        },
        {
            what = "gives no file",
            second = "/q/IMG_2.CR2",
            destinationPaths = function() return {} end,
            reason = "file path",
        },
        {
            what = "gives two files",
            second = "/q/IMG_2.CR2",
            destinationPaths = function(_, path) return { path, "/out/second.jpg" } end,
            reason = "file path",
        },
        {
            what = "gives an empty path, though its own session would write the first photo's file",
            second = "/q/IMG_1.CR2",
            destinationPaths = function(_, path, exporting) return { exporting and path or "" } end,
            reason = "file path",
        },
        {
            what = "puts the suffixed file in another folder",
            second = "/q/IMG_1.CR2",
            destinationPaths = function(settings, path)
                return { settings.LR_tokens and "/out/elsewhere/IMG_1.jpg" or path }
            end,
            reason = "another folder",
        },
    }) do
        it("unsettled_name_fails_that_photo: exports the others when reading its name " .. case.what, function()
            local exportingSecond = false
            local reply, contents, exported = export({
                master(),
                photoOf("47832", nil, case.second),
                photoOf("50000", nil, "/p/IMG_2.CR2"),
            }, { on_existing = "overwrite" }, {
                onExport = function(photo) exportingSecond = photo.localIdentifier == "47832" end,
                destinationPaths = function(photo, settings, path)
                    if photo.localIdentifier ~= "47832" then return { path } end
                    return case.destinationPaths(settings, path, exportingSecond)
                end,
            })
            assert.are.same({ ["/out/IMG_1.jpg"] = "46891", ["/out/IMG_2.jpg"] = "50000" }, contents)
            assert.are.equal(2, #exported)
            assert.are.equal(1, #reply.failed)
            assert.are.equal("47832", reply.failed[1].photo_id)
            assert.truthy(reply.failed[1].reason:find(case.reason, 1, true))
            assert.is_nil(reply.unknown)
        end)
    end

    local function failOnMaster(photo)
        if photo.localIdentifier == "46891" then error("render engine failed", 0) end
    end

    for _, case in ipairs({
        {
            what = "real session could not be made",
            class = "failed",
            handling = "rename",
            hooks = {
                onSession = function(session)
                    local real = session.exportSettings.LR_collisionHandling == "rename"
                    if real then failOnMaster(session.photosToExport[1]) end
                end,
            },
        },
        {
            what = "export is unknown",
            class = "unknown",
            handling = "overwrite",
            hooks = { onExport = failOnMaster },
        },
    }) do
        it("claim_outlives_a_stopped_export: keeps the name of a photo whose " .. case.what, function()
            local reply, contents = export(
                { master(), photoOf("47832", "warm") },
                { on_existing = case.handling },
                case.hooks
            )
            assert.are.equal("46891", reply[case.class][1].photo_id)
            assert.is_nil(reply[case.class == "failed" and "unknown" or "failed"])
            assert.are.same({ ["/out/IMG_1_warm.jpg"] = "47832" }, contents)
        end)
    end

    it("names_end_with_the_call: lets the next call use the same names", function()
        local photos = { master(), photoOf("50000", nil, "/p/IMG_2.CR2") }
        local _, Handler = setup({ photos = photos })
        local request = requestFor(photos, { on_existing = "overwrite" })
        local first = pathsOf(Handler.exportPhotos(request))
        assert.are.same({ "/out/IMG_1.jpg", "/out/IMG_2.jpg" }, first)
        assert.are.same(first, pathsOf(Handler.exportPhotos(request)))
    end)
end)

describe("HandlerExport.exportPhotos and AI settings", function()
    local function exportAll(photos, args, opts)
        local setupOpts = { photos = photos }
        for key, value in pairs(opts or {}) do
            setupOpts[key] = value
        end
        local _, Handler, exported, _, sessions = setup(setupOpts)
        local context = helper.requestContext()
        local class, reply = helper.outcomeOf(
            function() return Handler.exportPhotos(requestFor(photos, args), context) end,
            context
        )
        assert.are.equal("answered", class)
        return {
            reply = reply,
            exported = exported,
            sessions = sessions,
            written = context.ledger:live(),
            warnings = context.warnings,
            Handler = Handler,
        }
    end

    local function exportEntry(id) return "Export photo " .. id .. " (one Export history step and the exported mark)" end

    local function three(staleAt)
        local photos = {}
        for index, name in ipairs({ "a", "b", "c" }) do
            photos[index] = photoOf(tostring(index), nil, "/" .. name .. ".jpg", { stale = staleAt[index] == true })
        end
        return photos
    end

    it("export_fails_fast_per_photo_needing_ai_update: exports the others and nothing for the stale one", function()
        local photos = three({ [2] = true })
        local run = exportAll(photos)

        assertAiRefusals({ "2" }, run.reply)
        assert.are.same(
            { { photo_id = "1", path = "/out/a.jpg" }, { photo_id = "3", path = "/out/c.jpg" } },
            run.reply.data.files
        )
        assert.are.same({ exportEntry("1"), exportEntry("3") }, run.written)
        assert.are.same({ { "1" }, { "3" } }, sessionPhotos(run.exported))
        assert.are.equal(4, #run.sessions)
        for _, session in ipairs(run.sessions) do
            assert.are_not.equal(photos[2], session.photosToExport[1])
        end
        assert.are.same({}, run.warnings)
        for index, expected in ipairs({ 1, 2, 1 }) do
            assert.are.equal(expected, photos[index]:getRawMetadata("__aiSettings").asked)
        end
    end)

    it("exports a photo that became current during the preceding session", function()
        local photos = three({ [3] = true })
        local ai = photos[3]:getRawMetadata("__aiSettings")
        local run = exportAll(photos, nil, {
            onExport = function(photo)
                if photo == photos[1] then ai.stale = false end
            end,
        })
        assert.are.same({ { "1", "2" }, { "3" } }, sessionPhotos(run.exported))
        assert.is_nil(run.reply.failed)
        assert.is_nil(run.reply.unknown)
        assert.are.same({
            { photo_id = "1", path = "/out/a.jpg" },
            { photo_id = "2", path = "/out/b.jpg" },
            { photo_id = "3", path = "/out/c.jpg" },
        }, run.reply.data.files)
        assert.are.same({ exportEntry("1"), exportEntry("2"), exportEntry("3") }, run.written)
    end)

    for _, case in ipairs({
        { what = "the first photo", stale = { true }, refused = { "1" }, files = { "/out/b.jpg", "/out/c.jpg" } },
        {
            what = "the last photo",
            stale = { false, false, true },
            refused = { "3" },
            files = { "/out/a.jpg", "/out/b.jpg" },
        },
        { what = "every photo", stale = { true, true, true }, refused = { "1", "2", "3" }, files = {} },
    }) do
        it("stale_photos_fail_wherever_they_are: refuses " .. case.what .. " and exports the rest", function()
            local run = exportAll(three(case.stale))

            assertAiRefusals(case.refused, run.reply)
            local files = {}
            for index, file in ipairs(run.reply.data and run.reply.data.files or {}) do
                files[index] = file.path
            end
            assert.are.same(case.files, files)
            assert.are.equal(#case.files > 0 and 1 or 0, #run.exported)
            assert.are.equal(#case.files, #run.written)
            assert.is_nil(run.reply.written)
        end)
    end

    it("created_folder_stays_written: names the folder made for a call whose only photo is refused", function()
        local run = exportAll(
            { photoOf("1", nil, "/a.jpg", { stale = true }) },
            { destination = "/out/new" },
            { paths = { ["/out/new"] = false } }
        )

        assertAiRefusals({ "1" }, run.reply)
        assert.are.same({ "/out/new" }, run.reply.written)
    end)

    it("stale_photo_listed_twice_fails_once: asks once for a photo named by id and by path", function()
        local ai = { stale = true }
        local photo = photoOf("1", nil, "/a.jpg", ai)
        local _, Handler, _, _, sessions = setup({ photos = { photo } })

        local reply = Handler.exportPhotos({ photo_ids = { "1", "/a.jpg" }, destination = "/out" })

        assertAiRefusals({ "1" }, reply)
        assert.are.equal(1, ai.asked)
        assert.are.equal(0, #sessions)
    end)

    it("refuses a copy that became stale during its master's export", function()
        local ai = { stale = false }
        local run = exportAll({ photoOf("1"), photoOf("2", "warm", nil, ai) }, nil, {
            onExport = function(photo)
                if photo.localIdentifier == "1" then ai.stale = true end
            end,
        })
        assert.are.same({ { "1" } }, sessionPhotos(run.exported))
        assertAiRefusals({ "2" }, run.reply)
        assert.are.same({ exportEntry("1") }, run.written)
        assert.are.same({ { photo_id = "1", path = "/out/IMG_1.jpg" } }, run.reply.data.files)
    end)

    it("stale_copy_is_asked_for_itself: refuses the copy and exports its master", function()
        local run = exportAll({
            photoOf("1", nil, "/p/IMG_1.CR2", { stale = false }),
            photoOf("2", "warm", "/p/IMG_1.CR2", { stale = true }),
        })

        assertAiRefusals({ "2" }, run.reply)
        assert.are.same({ { photo_id = "1", path = "/out/IMG_1.jpg" } }, run.reply.data.files)
    end)

    it("stale_photo_claims_no_name: gives the next photo the name it has without the stale one", function()
        local master = photoOf("1", nil, "/p/IMG_1.CR2", { stale = true })
        local copy = photoOf("2", "warm", "/p/IMG_1.CR2", { stale = false })

        local run = exportAll({ master, copy }, { on_existing = "overwrite" })

        assertAiRefusals({ "1" }, run.reply)
        assert.are.same({ { photo_id = "2", path = "/out/IMG_1.jpg" } }, run.reply.data.files)
        assert.are.equal(2, #run.sessions)
        assert.are.equal(copy, run.sessions[1].photosToExport[1])
        assert.are.equal(copy, run.sessions[2].photosToExport[1])
    end)

    it("stale_photo_keeps_the_numbering: numbers the photos after it and the total as before", function()
        local run = exportAll(three({ [2] = true }), {
            settings = {
                renamingTokensOn = true,
                tokens = "{{image_name}}_{{naming_sequenceNumber_2Digits}}_of_{{naming_sequenceTotal_2Digits}}",
            },
        })

        assertAiRefusals({ "2" }, run.reply)
        assert.are.same(
            { { photo_id = "1", path = "/out/a_01_of_03.jpg" }, { photo_id = "3", path = "/out/c_03_of_03.jpg" } },
            run.reply.data.files
        )
    end)

    it("stale_photo_fails_under_skip: refuses it before Lightroom can skip its existing file", function()
        local run = exportAll(
            { photoOf("1", nil, "/a.jpg", { stale = true }) },
            { on_existing = "skip" },
            { paths = { ["/out/a.jpg"] = "file" } }
        )

        assertAiRefusals({ "1" }, run.reply)
        assert.is_nil(run.reply.data)
        assert.are.equal(0, #run.sessions)
    end)

    it("stale_original_is_refused: asks whatever the format", function()
        local run = exportAll({ photoOf("1", nil, "/a.jpg", { stale = true }) }, { format = "original" })

        assertAiRefusals({ "1" }, run.reply)
        assert.are.equal(0, #run.sessions)
    end)

    it("settings_outdated_after_the_check_stay_unknown: names the export when its dialog is cancelled", function()
        local ai = { stale = false }
        local run = exportAll({ photoOf("1", nil, "/a.jpg", ai) }, nil, {
            onExport = function() ai.stale = true end,
        })

        assert.is_nil(run.reply.failed)
        assert.are.same({
            {
                photo_id = "1",
                reason = "<AgErrorID>canceled</AgErrorID>; written before this stopped: " .. exportEntry("1"),
            },
        }, run.reply.unknown)
        assert.are.equal(1, #run.exported)
    end)

    local function plain(run)
        return {
            reply = run.reply,
            sessions = plainSessions(run.sessions),
            exported = plainSessions(run.exported),
            written = run.written,
        }
    end

    local function exportWithAnswer(ai)
        return exportAll({
            photoOf("1", nil, "/p/IMG_1.CR2", ai),
            photoOf("2", "warm", "/p/IMG_1.CR2", ai),
            photoOf("3", nil, "/p/IMG_3.CR2", ai),
        }, { on_existing = "overwrite" })
    end

    local EXPECTED_FILES = {
        { photo_id = "1", path = "/out/IMG_1.jpg" },
        { photo_id = "2", path = "/out/IMG_1_warm.jpg" },
        { photo_id = "3", path = "/out/IMG_3.jpg" },
    }

    for _, case in ipairs({
        { what = "reads false", ai = { stale = false } },
        { what = "cannot be read in this Lightroom", ai = { methodMissing = true } },
        { what = "reads nil", ai = { answer = function() return nil end } },
        { what = "reads 1", ai = { answer = function() return 1 end } },
        { what = "reads 'true'", ai = { answer = function() return "true" end } },
        {
            what = "reads false with an outdated entry",
            ai = { answer = function() return false, { { nameForAnalytics = "masking", ok = false } } end },
        },
    }) do
        it("current_ai_settings_render_unchanged: exports the same when the state " .. case.what, function()
            local run = exportWithAnswer(case.ai)

            assert.are.same(EXPECTED_FILES, run.reply.data.files)
            assert.are.same({ exportEntry("1"), exportEntry("2"), exportEntry("3") }, run.written)
            assert.are.same(plain(exportWithAnswer(nil)), plain(run))
            assert.are.same({}, run.warnings)
        end)
    end

    it("unreadable_ai_state_warns: exports as before and names each photo and the cause", function()
        local run = exportWithAnswer({ answer = function() error("the query failed", 0) end })
        local warnings = run.reply.warnings

        assert.are.equal(3, #(warnings or {}))
        for index, warning in ipairs(warnings) do
            assert.truthy(warning:find("photo " .. index, 1, true), warning)
            assert.truthy(warning:find("the query failed", 1, true), warning)
        end
        run.reply.warnings = nil
        assert.are.same(plain(exportWithAnswer(nil)), plain(run))
    end)

    it("ai_state_is_asked_outside_gates: asks after the catalog reads are done", function()
        local catalog
        local ai = { stale = true, onAsk = function() catalog.markQuery() end }
        local photo = photoOf("1", nil, "/a.jpg", ai)
        local Handler
        catalog, Handler = setup({ photos = { photo } })

        Handler.exportPhotos({ photo_ids = { "1" }, destination = "/out" })

        assert.are.equal(1, ai.asked)
        assert.is_false(catalog.getQueriedInsideReadAccess())
        assert.is_false(catalog.getQueriedInsideWriteAccess())
    end)

    it("the_out_of_date_refusal_names_update_ai_settings: and a raising check still exports with a warning", function()
        local run = exportAll({
            photoOf("1", nil, "/a.jpg", { stale = true }),
            photoOf("2", nil, "/b.jpg", { answer = function() error("the query failed", 0) end }),
        })

        assert.are.equal(1, #(run.reply.failed or {}))
        assert.are.equal("1", run.reply.failed[1].photo_id)
        assert.truthy(run.reply.failed[1].reason:find("update_ai_settings", 1, true), run.reply.failed[1].reason)
        assert.are.same({ { photo_id = "2", path = "/out/b.jpg" } }, run.reply.data.files)
        assert.are.equal(1, #(run.reply.warnings or {}))
        assert.truthy(run.reply.warnings[1]:find("the query failed", 1, true), run.reply.warnings[1])
    end)

    it("stale_photo_frees_the_lock: lets the next call export", function()
        local ai = { stale = true }
        local photo = photoOf("1", nil, "/a.jpg", ai)
        local run = exportAll({ photo })
        assertAiRefusals({ "1" }, run.reply)

        ai.stale = false
        local reply = run.Handler.exportPhotos(requestFor({ photo }))

        assert.are.same({ { photo_id = "1", path = "/out/a.jpg" } }, reply.data.files)
    end)
end)

describe("HandlerExport.renderCopy and AI settings", function()
    it("refuses a temporary preset on a source whose AI settings are out of date before any copy or preset", function()
        local trial = helper.temporaryRender({ preset = { preset_name = "Trial" } }, {
            preset = {
                MaskGroupBasedCorrections = {
                    {
                        What = "Correction",
                        CorrectionName = "Subject",
                        CorrectionSyncID = "199981E456734B3CAC2055657E8DD25B",
                        CorrectionReferenceX = 0.154297,
                        CorrectionReferenceY = 0.328638,
                        CorrectionActive = true,
                        CorrectionAmount = 1,
                        LocalCurveRefineSaturation = 100,
                        LocalExposure2012 = -0.25,
                        CorrectionMasks = {
                            {
                                What = "Mask/Image",
                                MaskSyncID = "0F9F74C0959B4245A14685BE0828F9E5",
                                MaskName = "Subject 1",
                                MaskSubType = 1,
                                MaskVersion = 1,
                                MaskActive = true,
                                MaskBlendMode = 0,
                                MaskInverted = false,
                                MaskValue = 1,
                            },
                        },
                    },
                },
            },
            sourceStaleAI = true,
        })

        assert.are.equal("failed", trial.class)
        assert.matches("this photo's AI settings are out of date", trial.answer, 1, true)
        assert.are.equal(0, trial.created)
        assert.is_nil(trial.beforePreset)
        assert.are.same({}, trial.written)
    end)
end)

describe("HandlerExport.exportPhotoMetadata", function()
    local JSON = require "shared/JSON"
    local createdDirs

    local function setupMetadata(opts)
        opts = opts or {}
        createdDirs = {}
        local catalog = helper.fakeCatalog({ photos = opts.photos or {}, targetPhotos = opts.targetPhotos })
        helper.installImport({
            LrApplication = { activeCatalog = function() return catalog end },
            LrFileUtils = {
                exists = function(path)
                    if opts.existingDir == path then return "directory" end
                    if opts.missingDir == path then return false end
                    local f = io.open(path, "r")
                    if f then
                        f:close()
                        return "file"
                    end
                    return false
                end,
                createAllDirectories = function(path) table.insert(createdDirs, path) end,
                delete = function(path)
                    if not opts.deleteFails then os.remove(path) end
                end,
            },
            LrPathUtils = {
                parent = function(path) return (path:match("^(.*)[/\\][^/\\]*$")) end,
                child = function(dir, name) return dir .. "/" .. name end,
                getStandardFilePath = function() return opts.home or "/home/u" end,
            },
            LrExportSession = function()
                return { doExportOnCurrentTask = function() end }
            end,
        })
        package.loaded["export/ExportPresets"] = nil
        package.loaded["export/HandlerExport"] = nil
        return catalog, require "export/HandlerExport"
    end

    local function tempJson()
        local base = os.tmpname()
        os.remove(base)
        return base .. ".json"
    end

    local function readJson(path)
        local file = assert(io.open(path, "r"))
        local text = file:read("*a")
        file:close()
        os.remove(path)
        return JSON:decode(text)
    end

    local function photoOne()
        local places = helper.fakeKeyword("Places")
        local paris = helper.fakeKeyword("Paris", { parent = places })
        return helper.fakePhoto({
            id = 11,
            uuid = "UUID-11",
            path = "/p/a.dng",
            fileName = "a.dng",
            fileFormat = "DNG",
            isVirtualCopy = false,
            dateTimeOriginalISO8601 = "2016-03-13T15:03:39",
            dimensions = { width = 3648, height = 5472 },
            croppedDimensions = { width = 3000, height = 4500 },
            rating = 4,
            title = "A title",
            caption = "",
            gps = { latitude = 51.5, longitude = -0.12 },
            gpsAltitude = 14,
            city = "London",
            keywords = { paris, helper.fakeKeyword("summer") },
        })
    end

    it("writes the given photos' metadata, with keyword paths, to the file", function()
        local p1 = photoOne()
        local p2 = helper.fakePhoto({
            id = 12,
            path = "/p/b.jpg",
            fileName = "b.jpg",
            keywords = {},
            pickStatus = -1,
            colorNameForLabel = "gray",
        })
        local _, Handler = setupMetadata({ photos = { p1, p2 } })
        local out = tempJson()

        local r = Handler.exportPhotoMetadata({ photo_ids = { 11, 12 }, destination = out })

        assert.are.equal(2, r.data.exported)
        assert.is_nil(r.not_found)

        local data = readJson(out)
        assert.are.equal(2, data.count)
        local a = data.photos[1]
        assert.are.equal("11", a.photo_id)
        assert.are.equal("UUID-11", a.uuid)
        assert.are.equal("/p/a.dng", a.path)
        assert.are.equal("a.dng", a.filename)
        assert.are.equal("2016-03-13T15:03:39", a.capture_time)
        assert.are.equal("DNG", a.file_format)
        assert.is_false(a.is_virtual_copy)
        assert.are.same({ width = 3648, height = 5472 }, a.dimensions)
        assert.are.same({ width = 3000, height = 4500 }, a.cropped_dimensions)
        assert.are.equal(4, a.rating)
        assert.are.same({ "none", "none" }, { a.flag, a.color_label })
        assert.are.equal("A title", a.title)
        assert.are.same({ latitude = 51.5, longitude = -0.12, altitude = 14 }, a.gps)
        assert.are.equal("London", a.location.city)
        assert.are.same({ "Paris", "summer" }, a.keywords)
        assert.are.same({ "Places|Paris", "summer" }, a.keyword_paths)
        assert.is_nil(a.developSettings)

        local b = data.photos[2]
        assert.are.equal("12", b.photo_id)
        assert.are.same({ 0, "reject", "none" }, { b.rating, b.flag, b.color_label })
        assert.is_nil(b.gps)
        assert.is_nil(b.location)
        assert.are.same({}, b.keyword_paths)
    end)

    it("the_metadata_file_is_version_3: as its version field", function()
        local _, Handler = setupMetadata({ photos = { photoOne() } })
        local out = tempJson()

        Handler.exportPhotoMetadata({ photo_ids = { 11 }, destination = out })

        assert.are.equal(3, readJson(out).version)
    end)

    it("exports the current selection when photo_ids is omitted", function()
        local p1 = photoOne()
        local p2 = helper.fakePhoto({ id = 12, path = "/p/b.jpg", fileName = "b.jpg", keywords = {} })
        local catalog, Handler = setupMetadata({ photos = { p1, p2 }, targetPhotos = { p2 } })
        local out = tempJson()

        local r = Handler.exportPhotoMetadata({ destination = out })

        assert.are.equal(1, r.data.exported)
        assert.are.equal("12", readJson(out).photos[1].photo_id)
        assert.is_false(catalog.getQueriedInsideReadAccess())
    end)

    it("reports unknown ids and still writes the photos it found", function()
        local _, Handler = setupMetadata({ photos = { photoOne() } })
        local out = tempJson()

        local r = Handler.exportPhotoMetadata({ photo_ids = { 11, "nope" }, destination = out })

        assert.are.equal(1, r.data.exported)
        assert.are.same({ "nope" }, r.not_found)
        assert.are.equal(1, readJson(out).count)
    end)

    it("creates the destination folder when it does not exist", function()
        local out = tempJson()
        local dir = out:match("^(.*)[/\\][^/\\]*$")
        local _, Handler = setupMetadata({ photos = { photoOne() }, missingDir = dir })

        Handler.exportPhotoMetadata({ photo_ids = { 11 }, destination = out })
        os.remove(out)

        assert.are.same({ dir }, createdDirs)
    end)

    it("refuses an empty export and a relative destination", function()
        local _, Handler = setupMetadata({ photos = { photoOne() }, targetPhotos = {} })
        local out = tempJson()

        assert.are.equal(
            "No photos found to export metadata for",
            helper.failedOf(function() Handler.exportPhotoMetadata({ destination = out }) end)
        )
        local none = Handler.exportPhotoMetadata({ destination = out, photo_ids = { "nope" } })
        assert.is_nil(none.data)
        assert.are.same({ "nope" }, none.not_found)
        assert.is_nil(io.open(out, "r"))
        assert.are.equal(
            "destination must be an absolute path",
            helper.failedOf(
                function() Handler.exportPhotoMetadata({ destination = "out.json", photo_ids = { 11 } }) end
            )
        )
    end)

    it("refuses to replace an existing file unless overwrite is true", function()
        local _, Handler = setupMetadata({ photos = { photoOne() } })
        local out = tempJson()
        local f = assert(io.open(out, "w"))
        f:write("previous")
        f:close()

        assert.are.equal(
            "destination already exists: " .. out .. " (pass overwrite: true to replace it)",
            helper.failedOf(function() Handler.exportPhotoMetadata({ photo_ids = { 11 }, destination = out }) end)
        )
        local kept = assert(io.open(out, "r"))
        assert.are.equal("previous", kept:read("*a"))
        kept:close()

        Handler.exportPhotoMetadata({ photo_ids = { 11 }, destination = out, overwrite = true })

        assert.are.equal(1, readJson(out).count)
    end)

    it("refuses a file that appears at the destination while photos are read, creating no folder", function()
        local out = tempJson()
        local catalog, Handler =
            setupMetadata({ photos = { photoOne() }, missingDir = out:match("^(.*)[/\\][^/\\]*$") })
        local read = catalog.withReadAccessDo
        catalog.withReadAccessDo = function(self, fn)
            read(self, fn)
            local f = assert(io.open(out, "w"))
            f:write("raced")
            f:close()
        end

        assert.are.equal(
            "destination already exists: " .. out .. " (pass overwrite: true to replace it)",
            helper.failedOf(function() Handler.exportPhotoMetadata({ photo_ids = { 11 }, destination = out }) end)
        )
        local kept = assert(io.open(out, "r"))
        assert.are.equal("raced", kept:read("*a"))
        kept:close()
        os.remove(out)
        assert.are.same({}, createdDirs)
    end)

    it("accepts only canonical Windows absolute paths on Windows", function()
        local _, Handler = setupMetadata({ photos = { photoOne() }, targetPhotos = {} })
        _G.WIN_ENV = true
        finally(function() _G.WIN_ENV = nil end)

        for path, refusal in pairs({
            ["C:\\x.json"] = "No photos found to export metadata for",
            ["\\\\srv\\s\\x.json"] = "No photos found to export metadata for",
            ["C:/x.json"] = "destination must be written canonically: \\ between names, no empty, '.' or '..' names",
            ["C:x.json"] = "destination must be an absolute path",
            ["/x.json"] = "destination must be an absolute path",
        }) do
            assert.are.equal(
                refusal,
                helper.failedOf(function() Handler.exportPhotoMetadata({ destination = path }) end)
            )
        end
    end)

    for _, case in ipairs({
        {
            what = "fails a write that failed and whose partial new file it removed",
            fault = "write",
            class = "failed",
            left = nil,
        },
        {
            what = "answers unknown for a failed write whose partial new file stays",
            fault = "write",
            deleteFails = true,
            class = "unknown",
            left = "partial",
        },
        {
            what = "answers unknown for a failed write over a file it was told to overwrite",
            fault = "write",
            existed = true,
            class = "unknown",
            left = "partial",
        },
        { what = "fails an open that failed for a new file", fault = "open", class = "failed", left = nil },
        {
            what = "answers unknown for an open that failed over a file it was told to overwrite",
            fault = "open",
            existed = true,
            class = "unknown",
            left = "old",
        },
    }) do
        it(case.what, function()
            local _, Handler = setupMetadata({ photos = { photoOne() }, deleteFails = case.deleteFails })
            local out = tempJson()
            local realOpen = io.open
            if case.existed then
                local f = assert(realOpen(out, "w"))
                f:write("old")
                f:close()
            end
            io.open = function(path, mode)
                if path == out and mode == "w" and case.fault == "open" then return nil, "Permission denied" end
                local f = realOpen(path, mode)
                if path ~= out or mode ~= "w" or not f then return f end
                return setmetatable({
                    write = function(_, text)
                        f:write(text:sub(1, 5))
                        return nil, "No space left on device"
                    end,
                    close = function() return f:close() end,
                }, {})
            end

            local ok, class, err = pcall(
                helper.outcomeOf,
                function(context)
                    Handler.exportPhotoMetadata(
                        { photo_ids = { 11 }, destination = out, overwrite = case.existed },
                        context
                    )
                end
            )
            io.open = realOpen
            local left = realOpen(out, "r")
            local text = left and left:read("*a")
            if left then left:close() end
            os.remove(out)

            assert.is_true(ok, tostring(class))
            assert.are.equal(case.class, class, err)
            assert.truthy(err:find(case.fault == "open" and "Permission denied" or "No space left on device", 1, true))
            if case.class == "unknown" then
                assert.truthy(err:find("written before this stopped: " .. out, 1, true), err)
            end
            if case.left == "partial" then
                assert.are.equal(5, text and #text)
            else
                assert.are.equal(case.left, text)
            end
        end)
    end

    it("refuses a directory as destination", function()
        local _, Handler = setupMetadata({ photos = { photoOne() }, existingDir = "/data/dir.json" })

        assert.are.equal(
            "destination is a directory: /data/dir.json",
            helper.failedOf(
                function()
                    Handler.exportPhotoMetadata({ photo_ids = { 11 }, destination = "/data/dir.json", overwrite = true })
                end
            )
        )
    end)

    it("expands ~/ to the home folder", function()
        local out = tempJson()
        local home, name = out:match("^(.*)/([^/]*)$")
        local _, Handler = setupMetadata({ photos = { photoOne() }, home = home })

        local r = Handler.exportPhotoMetadata({ photo_ids = { 11 }, destination = "~/" .. name })

        assert.are.equal(out, r.data.destination)
        assert.are.equal(1, readJson(out).count)
    end)

    it("writes a photo named twice, by id and by path, once", function()
        local _, Handler = setupMetadata({ photos = { photoOne() } })
        local out = tempJson()

        local r = Handler.exportPhotoMetadata({ photo_ids = { 11, 11, "/p/a.dng" }, destination = out })

        assert.are.equal(1, r.data.exported)
        assert.are.equal(1, readJson(out).count)
    end)

    it("refuses a selection larger than the contract's cap before reading it", function()
        local contract = require "Contract"
        finally(function() package.loaded.Contract = contract end)
        package.loaded.Contract = setmetatable({ MAX_BULK_PHOTO_IDS = 2 }, { __index = contract })
        local selected = {}
        for i = 1, 3 do
            selected[i] = helper.fakePhoto({ id = i, path = "/p/" .. i .. ".jpg" })
        end
        local catalog, Handler = setupMetadata({ photos = {}, targetPhotos = selected })

        assert.are.equal(
            "3 photos are selected (or in the filmstrip); export at most 2 at a time "
                .. "by selecting fewer or passing photo_ids",
            helper.failedOf(function() Handler.exportPhotoMetadata({ destination = tempJson() }) end)
        )
        assert.are.equal(0, catalog.getReadAccessCount())
    end)
end)

describe("HandlerExport.renderSource", function()
    local DETAIL = { photo_id = 7, tool = "get_photo_detail" }
    local function detailSetup(opts)
        opts = opts or {}
        local files, deleted, sessions = {}, {}, {}
        local folders = { ["/tmp/lightroom-agent-detail"] = not opts.noBase or nil }
        for _, name in ipairs(opts.leftovers or {}) do
            files["/tmp/lightroom-agent-detail/" .. name] = true
        end
        local photo = helper.fakePhoto({
            localIdentifier = 7,
            path = "/p/a.arw",
            fileName = "a.arw",
            __aiSettings = opts.ai,
            smartPreviewInfo = opts.smartPreviewInfo,
        })
        local catalog = helper.fakeCatalog({ photos = { photo } })
        helper.installImport({
            LrApplication = { activeCatalog = function() return catalog end },
            LrDate = { currentTime = function() return opts.now or 0 end },
            LrFileUtils = {
                exists = function(path)
                    if path == "/p/a.arw" and not opts.offline then return "file" end
                    if path == "/tmp" or folders[path] then return "directory" end
                    for name in pairs(files) do
                        if name:sub(1, #path + 1) == path .. "/" then return "directory" end
                    end
                    return files[path] and "file" or false
                end,
                files = function(directory)
                    local list = {}
                    for path in pairs(files) do
                        if
                            path:sub(1, #directory + 1) == directory .. "/" and not path:find("/", #directory + 2, true)
                        then
                            list[#list + 1] = path
                        end
                    end
                    table.sort(list)
                    local i = 0
                    return function()
                        i = i + 1
                        return list[i]
                    end
                end,
                delete = function(path)
                    if opts.deleteFails then return end
                    for name in pairs(files) do
                        if name == path or name:sub(1, #path + 1) == path .. "/" then files[name] = nil end
                    end
                    folders[path] = nil
                    deleted[#deleted + 1] = path
                end,
                createAllDirectories = function(path)
                    if opts.noBase then folders["/tmp/lightroom-agent-detail"] = true end
                    folders[path] = true
                    if opts.collision then
                        files[path .. "/user.jpg"] = true
                        return true, false
                    end
                    return true, true
                end,
            },
            LrPathUtils = {
                parent = function(path) return path:match("^(.+)/[^/]+$") end,
                child = function(dir, name) return dir .. "/" .. name end,
                leafName = function(path) return path:match("[^/]+$") end,
                replaceExtension = function(path, ext) return helper.removeExtension(path) .. "." .. ext end,
                getStandardFilePath = function(name)
                    assert(name == "temp")
                    return "/tmp"
                end,
            },
            LrExportSession = function(args)
                if opts.sessionError then error(opts.sessionError, 0) end
                sessions[#sessions + 1] = args
                return {
                    doExportOnCurrentTask = function()
                        if opts.renderError then error(opts.renderError, 0) end
                    end,
                    renditions = function()
                        local index = 0
                        return function()
                            index = index + 1
                            local rendered = args.photosToExport[index]
                            if not rendered then return nil end
                            local name = helper.removeExtension(helper.leafName(rendered:getRawMetadata("path")))
                            local extension = args.exportSettings.LR_format == "ORIGINAL" and ".arw" or ".jpg"
                            local path = args.exportSettings.LR_export_destinationPathPrefix .. "/" .. name .. extension
                            if opts.unconfirmedFile then files[path] = true end
                            return index,
                                {
                                    photo = rendered,
                                    destinationPath = path,
                                    waitForRender = function()
                                        if opts.duringRender then opts.duringRender() end
                                        local problem = opts.renderMessage or helper.aiUpdatesCancelled(rendered)
                                        if problem then return false, problem end
                                        files[path] = true
                                        return true, path
                                    end,
                                }
                        end
                    end,
                }
            end,
        })
        package.loaded["export/ExportPresets"] = nil
        package.loaded["export/HandlerExport"] = nil
        return require "export/HandlerExport", sessions, files, deleted, folders, photo
    end

    it("leaves an offline render prepared without an Export write", function()
        local Handler, _, files, _, folders, photo = detailSetup({ offline = true, noBase = true })
        local context = helper.requestContext()
        local render, problem, _, stage = Handler.render(context, photo, {}, {})
        assert.are.equal("prepared", stage)
        assert.is_nil(render)
        assert.are.equal("The file could not be found.", problem)
        assert.are.same({}, context.ledger:live())
        assert.are.same({}, files)
        assert.are.same({ ["/tmp/lightroom-agent-detail"] = true, ["/tmp/lightroom-agent-detail/0-1"] = true }, folders)
    end)

    local RENDER = { photo_id = 7, long_edge = 1728, tool = "render_photo" }

    local function renderWith(args, opts)
        local Handler, sessions, files, _, folders = detailSetup(opts)
        local context = helper.requestContext()
        local render = args == RENDER and Handler.renderSaved or Handler.renderSource
        local class, reply, created = helper.outcomeOf(function() return render(args, context) end, context)
        assert.are.equal("answered", class)
        return {
            reply = reply,
            sessions = sessions,
            files = files,
            folders = folders,
            created = created,
            written = context.ledger:live(),
        }
    end

    local preview = { offline = true, smartPreviewInfo = { smartPreviewPath = "/previews/7.dng" } }

    it("refuses full-resolution detail from a Smart Preview before exporting", function()
        local run = renderWith(DETAIL, preview)
        assert.is_nil(run.reply.data)
        assert.matches("Smart Preview", run.reply.failed[1].reason, 1, true)
        assert.are.same({}, run.written)
        assert.are.same({}, run.files)
    end)

    local function assertRefusedRender(args)
        for _, opts in ipairs({ {}, { deleteFails = true }, { noBase = true, deleteFails = true } }) do
            opts.ai = { stale = true }
            local run = renderWith(args, opts)
            assertAiRefusals({ "7" }, run.reply)
            assert.is_nil(run.reply.data)
            assert.is_nil(run.reply.written)
            assert.are.equal(0, #run.sessions)
            assert.are.same({}, run.written)
            assert.are.same({}, run.files)
            assert.are.same({ ["/tmp/lightroom-agent-detail"] = not opts.noBase or nil }, run.folders)
            assert.are.equal(1, opts.ai.asked)
        end
    end

    it(
        "render_refuses_photo_needing_ai_update: fails get_photo_detail's render with no session, folder or write",
        function() assertRefusedRender(DETAIL) end
    )

    it(
        "render_photo_refuses_photo_needing_ai_update: fails render_photo's render with no session, folder or write",
        function() assertRefusedRender(RENDER) end
    )

    for _, args in ipairs({ DETAIL }) do
        for _, case in ipairs({
            { what = "reads false", ai = { stale = false } },
            { what = "cannot be read in this Lightroom", ai = { methodMissing = true } },
        }) do
            it(
                "current_ai_settings_render_unchanged: "
                    .. args.tool
                    .. " renders the same when the state "
                    .. case.what,
                function()
                    local before, run = renderWith(args, {}), renderWith(args, { ai = case.ai })
                    assert.are.equal("7", run.reply.data.photo_id)
                    assert.are.equal(1, #run.sessions)
                    assert.are.equal(1, #run.written)
                    assert.are.same({ "/tmp/lightroom-agent-detail/0-1" }, run.created)
                    assert.are.same(before.reply, run.reply)
                    assert.are.same(plainSessions(before.sessions), plainSessions(run.sessions))
                    assert.are.same(before.written, run.written)
                end
            )
        end

        it("unreadable_ai_state_warns: " .. args.tool .. " renders and names the photo and the cause", function()
            local run = renderWith(args, { ai = { answer = function() error("the query failed", 0) end } })
            assert.are.equal("7", run.reply.data.photo_id)
            assert.are.equal(args == RENDER and 2 or 1, #(run.reply.warnings or {}))
            assert.truthy(run.reply.warnings[1]:find("photo 7", 1, true))
            assert.truthy(run.reply.warnings[1]:find("the query failed", 1, true))
        end)
    end

    it(
        "renders the photo at full size with the contract's detail settings, unimported, into its own temporary folder",
        function()
            local contract = require "Contract"
            finally(function() package.loaded.Contract = contract end)
            package.loaded.Contract = setmetatable({
                DETAIL_RENDER = { jpeg_quality = 90, color_space = "AdobeRGB", output_sharpening = "off" },
            }, { __index = contract })
            local Handler, sessions, _, _, _, photo = detailSetup()

            local r = Handler.renderSource({ photo_id = "/p/a.arw", tool = "get_photo_detail" })

            assert.are.equal(1, #sessions[1].photosToExport)
            assert.are.equal(photo, sessions[1].photosToExport[1])
            local folder = sessions[1].exportSettings.LR_export_destinationPathPrefix
            assert.matches("^/tmp/lightroom%-agent%-detail/[^/]+$", folder)
            assert.are.same({
                photo_id = "7",
                path = folder .. "/a.jpg",
                route = "export",
                left_on_photo = { "one Export history step", "the exported mark" },
            }, r)
            local s = sessions[1].exportSettings
            assert.are.same({ "JPEG", 0.9, "AdobeRGB", false, false, false, "specificFolder", folder, false }, {
                s.LR_format,
                s.LR_jpeg_quality,
                s.LR_export_colorSpace,
                s.LR_size_doConstrain,
                s.LR_outputSharpeningOn,
                s.LR_reimportExportedPhoto,
                s.LR_export_destinationType,
                s.LR_export_destinationPathPrefix,
                s.LR_export_useSubfolder,
            })
            assert.is_falsy(s.LR_jpeg_useLimitSize)
            assert.is_nil(s.LR_jpeg_limitSize)
        end
    )

    it("logs_the_export_render: one phase line naming the photo", function()
        local phases = helper.capturePhases(finally)
        local Handler = detailSetup()

        Handler.renderSource(DETAIL)

        assert.are.same({ "render (photo 7)" }, phases)
    end)

    it("renders each call into a folder of its own and leaves other calls' files alone", function()
        local Handler, sessions, files, deleted = detailSetup({ leftovers = { "other/b.jpg" } })
        local first = Handler.renderSource(DETAIL)
        local second = Handler.renderSource(DETAIL)
        assert.are_not.equal(
            sessions[1].exportSettings.LR_export_destinationPathPrefix,
            sessions[2].exportSettings.LR_export_destinationPathPrefix
        )
        assert.are_not.equal(first.path, second.path)
        assert.is_true(files[first.path])
        assert.is_true(files["/tmp/lightroom-agent-detail/other/b.jpg"])
        assert.are.same({}, deleted)
    end)

    for _, case in ipairs({
        { name = "already exists", leftovers = { "0-1/user.jpg" }, sessionError = "refused" },
        { name = "appears during creation", collision = true },
    }) do
        it("refuses an unowned render folder that " .. case.name, function()
            local Handler, sessions, files, deleted = detailSetup(case)
            local class, reply = helper.outcomeOf(function(context) return Handler.renderSource(DETAIL, context) end)
            assert.are.equal("answered", class)
            assert.is_true(files["/tmp/lightroom-agent-detail/0-1/user.jpg"])
            assert.are.same({}, deleted)
            assert.are.same({}, sessions)
            assert.are.equal("7", reply.failed[1].photo_id)
            assert.is_nil(reply.written)
        end)
    end

    for _, name in ipairs({ ".DS_Store", "user.jpg" }) do
        it("removes only the confirmed rendition beside " .. name, function()
            local Handler, _, files, deleted, folders, photo = detailSetup()
            local context = helper.requestContext()
            local render = Handler.render(context, photo, {}, {})
            local other = render.directory .. "/" .. name
            files[other] = true
            (import "LrFileUtils").isEmptyDirectory = function() return true end
            Handler.discardRender(render)
            assert.is_true(files[other])
            assert.is_nil(files[render.path])
            assert.are.same({ render.path }, deleted)
            assert.is_true(folders[render.directory])
        end)
    end

    it("removes the planned file but keeps the Export write when Lightroom did not confirm the render", function()
        local run = renderWith(DETAIL, { renderMessage = "render failed", unconfirmedFile = true })
        assert.is_nil(run.files["/tmp/lightroom-agent-detail/0-1/a.jpg"])
        assert.are.same({ "/tmp/lightroom-agent-detail/0-1" }, run.created)
        assert.are.same({
            unknown = {
                {
                    photo_id = "7",
                    reason = "render failed; written before this stopped: Export photo 7 (one Export history step and the exported mark)",
                },
            },
        }, run.reply)
    end)

    it("removes only the failed Original and its own sidecars", function()
        local opts = { renderMessage = "render failed", unconfirmedFile = true }
        local Handler, _, files, deleted, _, photo = detailSetup(opts)
        local folder = "/tmp/lightroom-agent-detail/0-1/"
        opts.duringRender = function()
            for _, name in ipairs({ "a.acr", "a.xmp", "other.xmp", "a.jpg" }) do
                files[folder .. name] = true
            end
        end
        local render, problem = Handler.render(helper.requestContext(), photo, {}, { format = "ORIGINAL" })
        assert.is_nil(render)
        assert.are.equal("render failed", problem)
        assert.are.same({ folder .. "a.acr", folder .. "a.arw", folder .. "a.xmp" }, deleted)
        assert.are.same({ [folder .. "other.xmp"] = true, [folder .. "a.jpg"] = true }, files)
    end)

    it("hands only the child to the server when the shared base is new", function()
        local run = renderWith(DETAIL, { noBase = true })
        assert.are.equal("/tmp/lightroom-agent-detail/0-1/a.jpg", run.reply.data.path)
        assert.are.same({ "/tmp/lightroom-agent-detail/0-1" }, run.created)
        assert.is_true(run.folders["/tmp/lightroom-agent-detail"])
    end)

    it("leaves pre-existing render folders untouched regardless of age", function()
        local base = "/tmp/lightroom-agent-detail/"
        local Handler, sessions, files = detailSetup({
            now = 1000,
            leftovers = {
                "700000-1/abandoned.jpg",
                "700001-2/recent.jpg",
                "other/b.jpg",
            },
        })

        Handler.renderSource(DETAIL)

        assert.is_true(files[base .. "700000-1/abandoned.jpg"])
        assert.is_true(files[base .. "700001-2/recent.jpg"])
        assert.is_true(files[base .. "other/b.jpg"])
        assert.is_true(files[sessions[1].exportSettings.LR_export_destinationPathPrefix .. "/a.jpg"])
    end)

    for _, case in ipairs({
        { name = "an export error", opts = { renderError = "render engine failed" }, reason = "render engine failed" },
        {
            name = "a refused render",
            opts = { renderMessage = "AI Updates Recommended: Cancel" },
            reason = "AI Updates Recommended: Cancel",
        },
    }) do
        for _, args in ipairs({ DETAIL }) do
            it(
                "reports "
                    .. case.name
                    .. " of a "
                    .. args.tool
                    .. " render as unknown, naming the export, and leaves no"
                    .. " file behind",
                function()
                    local Handler, _, files = detailSetup(case.opts)
                    local r = Handler.renderSource(args)
                    assert.is_nil(r.data)
                    assert.is_nil(r.failed)
                    assert.are.same({
                        {
                            photo_id = "7",
                            reason = case.reason
                                .. "; written before this stopped: Export photo 7 (one Export history step and the"
                                .. " exported mark)",
                        },
                    }, r.unknown)
                    assert.are.same({}, files)
                end
            )
        end
    end

    for _, case in ipairs({ { name = "existing base" }, { name = "new base", noBase = true } }) do
        it("hands cleanup to the server after session refusal with " .. case.name, function()
            local run = renderWith(DETAIL, { sessionError = "session refused", noBase = case.noBase })
            assert.are.same({ failed = { { photo_id = "7", reason = "session refused" } } }, run.reply)
            assert.are.same({}, run.files)
            assert.are.same({ "/tmp/lightroom-agent-detail/0-1" }, run.created)
            assert.are.same({}, run.written)
            assert.are.same(
                { ["/tmp/lightroom-agent-detail"] = true, ["/tmp/lightroom-agent-detail/0-1"] = true },
                run.folders
            )
        end)
    end

    it("answers an unknown photo with not_found", function()
        local Handler = detailSetup()
        assert.are.same({ 404 }, Handler.renderSource({ photo_id = 404, tool = "get_photo_detail" }).not_found)
    end)

    for _, args in ipairs({ DETAIL }) do
        it(
            "refuses a " .. args.tool .. " render while export_photos holds the lock, naming it and exporting nothing",
            function()
                local Handler, sessions = detailSetup()
                local inner
                local context = helper.requestContext(nil, {
                    title = "an_internal_action",
                    isCanceled = function()
                        inner = helper.failedOf(function() Handler.renderSource(args) end)
                        return false
                    end,
                })
                Handler.exportPhotos({ photo_ids = { "7" }, destination = "/tmp/lightroom-agent-detail" }, context)
                assert.are.equal("export_photos is already running; wait for it to finish, then call again", inner)
                assert.are.equal(1, #sessions)
            end
        )
    end

    for _, tool in ipairs({ "get_photo_detail" }) do
        it(
            "names " .. tool .. ", the tool the call gives, not its internal action, when its render holds the lock",
            function()
                local Handler
                local inner
                Handler = detailSetup({
                    duringRender = function()
                        inner = helper.failedOf(
                            function()
                                Handler.exportPhotos(
                                    { photo_ids = { "7" }, destination = "/tmp/out" },
                                    helper.requestContext(nil, { title = "export_photos" })
                                )
                            end
                        )
                    end,
                })
                Handler.renderSource(
                    { photo_id = 7, tool = tool },
                    helper.requestContext(nil, { title = "render_source" })
                )
                assert.are.equal(tool .. " is already running; wait for it to finish, then call again", inner)
            end
        )
    end

    it("exports the original only at full resolution, whatever long edge the request names", function()
        local Handler, sessions = detailSetup()
        Handler.renderSource(DETAIL)
        local Sized, sizedSessions = detailSetup()
        Sized.renderSource({ photo_id = 7, long_edge = 864, tool = "get_photo_detail" })
        assert.is_false(sizedSessions[1].exportSettings.LR_size_doConstrain)
        assert.are.same(plainSessions(sessions), plainSessions(sizedSessions))
    end)
end)

describe("HandlerExport.exportPhotos HDR output", function()
    local HDR_ON = { enableHDRDisplay = true }

    local function modeRow(id, mode) return { photo_id = id, settings = { HDREditMode = mode } } end

    local function hdrModes(photos, modes)
        local rows = {}
        for index, photo in ipairs(photos) do
            rows[index] = modes and modes[index] or modeRow(photo.localIdentifier, 1)
        end
        return rows
    end

    local function hdrRun(args, opts)
        opts = opts or {}
        local photos = opts.photos or { photoOf("1", nil, "/a.jpg") }
        local setupOpts = { photos = photos, paths = { ["/new"] = false }, onExport = opts.onExport }
        local _, Handler, exported, createdDirs, sessions = setup(setupOpts)
        local request = requestFor(photos, args)
        if opts.modes ~= false then request.hdr_modes = hdrModes(photos, opts.modes) end
        local context = helper.requestContext()
        local class, reply = helper.outcomeOf(function() return Handler.exportPhotos(request, context) end, context)
        return {
            class = class,
            reply = reply,
            exported = exported,
            sessions = sessions,
            createdDirs = createdDirs,
            written = context.ledger:live(),
        }
    end

    local function settingsOf(args)
        local run = hdrRun(args)
        assert.are.equal("answered", run.class, tostring(run.reply))
        assert.are.equal(1, #run.exported)
        return run.exported[1].exportSettings
    end

    local function hdrKeys(settings)
        for key in pairs(settings) do
            assert.is_nil(key:find("^LR_LR_"), key)
        end
        return {
            format = settings.LR_format,
            hdr = settings.LR_enableHDRDisplay,
            colorSpace = settings.LR_export_colorSpace,
            bitDepth = settings.LR_export_bitDepth,
            compatibility = settings.LR_maximumCompatibility,
            quality = settings.LR_jpeg_quality,
        }
    end

    for _, case in ipairs({
        {
            what = "a JPEG in Rec2020_hdr with no bit depth or compatibility",
            args = { settings = HDR_ON },
            expected = { format = "JPEG", hdr = true, colorSpace = "Rec2020_hdr", quality = 0.9 },
        },
        {
            what = "an AVIF at 10 bits with a gain map",
            args = { format = "avif", settings = HDR_ON },
            expected = { format = "AVIF", hdr = true, colorSpace = "Rec2020_hdr", bitDepth = 10, compatibility = true },
        },
        {
            what = "a native PQ AVIF when compatibility is off",
            args = { format = "avif", settings = { enableHDRDisplay = true, maximumCompatibility = false } },
            expected = { format = "AVIF", hdr = true, colorSpace = "Rec2020_hdr", bitDepth = 10, compatibility = false },
        },
        {
            what = "an sRGB AVIF at 8 bits with no compatibility key",
            args = { format = "avif", settings = { enableHDRDisplay = true, export_colorSpace = "sRGB" } },
            expected = { format = "AVIF", hdr = true, colorSpace = "sRGB", bitDepth = 8 },
        },
        {
            what = "a JPEG XL at 16 bits with a gain map",
            args = { format = "jxl", settings = HDR_ON },
            expected = { format = "JXL", hdr = true, colorSpace = "Rec2020_hdr", bitDepth = 16, compatibility = true },
        },
        {
            what = "a native PQ JPEG XL when compatibility is off",
            args = { format = "jxl", settings = { enableHDRDisplay = true, maximumCompatibility = false } },
            expected = { format = "JXL", hdr = true, colorSpace = "Rec2020_hdr", bitDepth = 16, compatibility = false },
        },
    }) do
        it(
            "hdr_session_settings: exports " .. case.what,
            function() assert.are.same(case.expected, hdrKeys(settingsOf(case.args))) end
        )
    end

    for _, case in ipairs({
        { what = "PNG quality", args = { format = "png", quality = 70 }, names = { "quality", "PNG" } },
        { what = "TIFF quality", args = { format = "tiff", quality = 70 }, names = { "quality", "TIFF" } },
        { what = "original quality", args = { format = "original", quality = 0 }, names = { "quality", "ORIGINAL" } },
        { what = "original width", args = { format = "original", width = 20 }, names = { "width", "ORIGINAL" } },
        { what = "original height", args = { format = "original", height = 20 }, names = { "height", "ORIGINAL" } },
        {
            what = "original colour space",
            args = { format = "original", settings = { export_colorSpace = "sRGB" } },
            names = { "export_colorSpace", "ORIGINAL" },
        },
        {
            what = "original sharpening",
            args = { format = "original", settings = { outputSharpeningOn = false } },
            names = { "outputSharpeningOn", "ORIGINAL" },
        },
        {
            what = "an HDR JPEG in sRGB",
            args = { settings = { enableHDRDisplay = true, export_colorSpace = "sRGB" } },
            names = { "enableHDRDisplay", "export_colorSpace sRGB", "Rec2020_hdr" },
        },
        {
            what = "an AVIF without HDR output",
            args = { format = "avif" },
            names = { "format avif", "enableHDRDisplay" },
        },
        {
            what = "a JPEG XL without HDR output",
            args = { format = "jxl", settings = { export_colorSpace = "sRGB" } },
            names = { "format jxl", "enableHDRDisplay" },
        },
        {
            what = "a quality with JPEG XL",
            args = { format = "jxl", quality = 80, settings = HDR_ON },
            names = { "quality", "JXL" },
        },
        {
            what = "a quality with AVIF",
            args = { format = "avif", quality = 80, settings = HDR_ON },
            names = { "quality", "AVIF" },
        },
        {
            what = "maximumCompatibility on an HDR JPEG",
            args = { settings = { enableHDRDisplay = true, maximumCompatibility = true } },
            names = { "maximumCompatibility true", "format JPEG" },
        },
        {
            what = "an HDR PNG",
            args = { format = "png", settings = HDR_ON },
            names = { "format PNG", "enableHDRDisplay" },
        },
        {
            what = "an HDR AVIF in Rec2020_hdr at 8 bits",
            args = { format = "avif", settings = { enableHDRDisplay = true, export_bitDepth = 8 } },
            names = { "export_bitDepth 8", "format AVIF" },
        },
        {
            what = "compatibility on an sRGB AVIF",
            args = {
                format = "avif",
                settings = { enableHDRDisplay = true, export_colorSpace = "sRGB", maximumCompatibility = true },
            },
            names = { "maximumCompatibility true", "export_colorSpace sRGB" },
        },
    }) do
        it("output_rule_refuses: fails " .. case.what .. " naming the settings, with nothing written", function()
            local run = hdrRun(case.args, { modes = false })
            assert.are.equal("failed", run.class, tostring(run.reply))
            for _, part in ipairs(case.names) do
                assert.truthy(run.reply:find(part, 1, true), run.reply .. " lacks " .. part)
            end
            assert.are.same({}, run.sessions)
            assert.are.same({}, run.written)
        end)
    end

    it("hdr_rule_comes_before_the_folder: creates no destination folder for a refused request", function()
        local run = hdrRun(
            { destination = "/new", settings = { enableHDRDisplay = true, export_colorSpace = "sRGB" } },
            { modes = false }
        )
        assert.are.equal("failed", run.class)
        assert.are.same({}, run.createdDirs)
    end)

    for _, case in ipairs({
        { what = "maximumCompatibility on a JPEG", args = { settings = { maximumCompatibility = true } } },
        { what = "maximumCompatibility false on a JPEG", args = { settings = { maximumCompatibility = false } } },
        { what = "Rec2020_hdr", args = { settings = { export_colorSpace = "Rec2020_hdr" } } },
        { what = "a bit depth on a TIFF", args = { format = "tiff", settings = { export_bitDepth = 16 } } },
    }) do
        it("sdr_settings_need_hdr_output: fails " .. case.what .. " asked without HDR output", function()
            local run = hdrRun(case.args, { modes = false })
            assert.are.equal("failed", run.class, tostring(run.reply))
            local key = next(case.args.settings)
            assert.truthy(run.reply:find(key, 1, true), run.reply)
            assert.truthy(run.reply:find("enableHDRDisplay", 1, true), run.reply)
            assert.are.same({}, run.sessions)
            assert.are.same({}, run.written)
        end)
    end

    for _, case in ipairs({
        { what = "a missing folder", paths = { ["/new"] = false } },
        { what = "a file at the destination", paths = { ["/new"] = "file" } },
    }) do
        it("hdr_all_held_creates_nothing: answers each photo's mode with " .. case.what, function()
            local photos = { photoOf("1", nil, "/a.jpg"), photoOf("2", nil, "/b.jpg"), photoOf("3", nil, "/c.jpg") }
            local _, Handler, exported, createdDirs = setup({ photos = photos, paths = case.paths })
            local request = requestFor(photos, { destination = "/new", settings = HDR_ON })
            request.hdr_modes = { modeRow("1", 0), { photo_id = "2", settings = {} }, { remaining = true } }
            local context = helper.requestContext()
            local class, reply = helper.outcomeOf(function() return Handler.exportPhotos(request, context) end, context)
            assert.are.equal("answered", class, tostring(reply))
            local ids = {}
            for index, item in ipairs(reply.failed) do
                ids[index] = item.photo_id
                assert.truthy(item.reason:find("HDREditMode", 1, true), item.reason)
            end
            assert.are.same({ "1", "2" }, ids)
            assert.are.same({ "3" }, reply.remaining)
            assert.is_nil(reply.data)
            assert.are.same({}, exported)
            for _, dir in ipairs(createdDirs) do
                assert.are_not.equal("/new", dir)
            end
            assert.are.same({}, context.ledger:live())
        end)
    end

    it("hdr_held_rows_survive_a_destination_error: keeps the mode failures beside the refusal", function()
        local photos = { photoOf("1", nil, "/a.jpg"), photoOf("2", nil, "/b.jpg"), photoOf("3", nil, "/c.jpg") }
        local _, Handler, exported = setup({ photos = photos, paths = { ["/new"] = "file" } })
        local request = requestFor(photos, { destination = "/new", settings = HDR_ON })
        request.hdr_modes = { modeRow("1", 1), modeRow("2", 0), { remaining = true } }
        local context = helper.requestContext()
        local class, reply = helper.outcomeOf(function() return Handler.exportPhotos(request, context) end, context)
        assert.are.equal("answered", class, tostring(reply))
        assert.are.equal("destination is not a directory: /new", reply.problem)
        assert.are.same({ "1", "2" }, { reply.failed[1].photo_id, reply.failed[2].photo_id })
        assert.are.equal(2, #reply.failed)
        assert.are.equal("destination is not a directory: /new", reply.failed[1].reason)
        assert.truthy(reply.failed[2].reason:find("HDREditMode 0", 1, true), reply.failed[2].reason)
        assert.are.same({ "3" }, reply.remaining)
        assert.is_nil(reply.data)
        assert.is_nil(reply.written)
        assert.are.same({}, exported)
        assert.are.same({}, context.ledger:live())
    end)

    it("sdr_preset_keys_pass_back_unchanged: refuses only a value the preset does not supply", function()
        local files = FakeExportPresets.defaultFiles()
        files[FakeExportPresets.ROOT .. "/User Presets/Plain AVIF.lrtemplate"] = [[
s = {
	title = "Plain AVIF",
	type = "Export",
	value = {
		exportServiceProvider = "com.adobe.ag.export.file",
		format = "AVIF",
		export_colorSpace = "Rec2020_hdr",
		export_bitDepth = 10,
		maximumCompatibility = true,
	},
	version = 0,
}
]]
        local _, Handler, exported =
            FakeExportPresets.setup({ files = files, photos = { photoOf("1", nil, "/a.jpg") } })
        local function run(settings)
            local request =
                { photo_ids = { "1" }, destination = "/out", export_preset = "Plain AVIF", settings = settings }
            local context = helper.requestContext()
            return helper.outcomeOf(function() return Handler.exportPhotos(request, context) end, context)
        end
        assert.are.equal(
            "answered",
            (run({ export_colorSpace = "Rec2020_hdr", export_bitDepth = 10, maximumCompatibility = true }))
        )
        assert.are.equal(1, #exported)
        for _, settings in ipairs({ { export_bitDepth = 16 }, { export_colorSpace = "sRGB", export_bitDepth = 10 } }) do
            local class = run(settings)
            if settings.export_colorSpace then
                assert.are.equal("answered", class)
            else
                assert.are.equal("failed", class)
            end
        end
    end)

    it("hdr_waits_for_no_running_export: refuses at once while another export runs, asking no modes", function()
        local now = 1000
        local p = photoOf("1", nil, "/a.jpg")
        local _, Handler = setup({ photos = { p }, clock = function() return now end })
        local outcomes, asked = {}, false
        Handler.exportPhotos(
            { photo_ids = { "1" }, destination = "/out" },
            helper.requestContext(nil, {
                isCanceled = function()
                    if asked then return false end
                    asked = true
                    outcomes.running = helper.failedOf(
                        function()
                            Handler.exportPhotos({ photo_ids = { "1" }, destination = "/out", settings = HDR_ON })
                        end
                    )
                    now = now + 300
                    outcomes.stale =
                        Handler.exportPhotos({ photo_ids = { "1" }, destination = "/out", settings = HDR_ON })
                    return false
                end,
            })
        )
        assert.are.same({
            running = "export_photos is already running; wait for it to finish, then call again",
            stale = { needs_hdr_modes = true },
        }, outcomes)
    end)

    it("hdr_mode_question_takes_no_lock: an export right after it runs", function()
        local p = photoOf("1", nil, "/a.jpg")
        local _, Handler = setup({ photos = { p } })
        local request = { photo_ids = { "1" }, destination = "/out", settings = HDR_ON }
        assert.are.same({ needs_hdr_modes = true }, Handler.exportPhotos(request))
        assert.are.equal(1, #Handler.exportPhotos({ photo_ids = { "1" }, destination = "/out" }).data.files)
    end)

    it("hdr_asks_for_modes_first: answers that it needs the modes before taking the lock or the folder", function()
        local run = hdrRun({ destination = "/new", settings = HDR_ON }, { modes = false })
        assert.are.equal("answered", run.class)
        assert.are.same({ needs_hdr_modes = true }, run.reply.data)
        assert.are.same({}, run.sessions)
        assert.are.same({}, run.createdDirs)
        assert.are.same({}, run.written)
    end)

    it("sdr_exports_without_modes: an export without HDR output never asks for modes", function()
        local run = hdrRun({}, { modes = false })
        assert.are.equal(1, #run.reply.data.files)
        assert.is_nil(run.exported[1].exportSettings.LR_enableHDRDisplay)
        assert.are.equal("sRGB", run.exported[1].exportSettings.LR_export_colorSpace)
    end)

    it(
        "hdr_mode_holds_each_photo: fails a photo whose HDR mode is not 1 before its export, exporting the rest",
        function()
            local photos = {
                photoOf("1", nil, "/a.jpg"),
                photoOf("2", nil, "/b.jpg"),
                photoOf("3", nil, "/c.jpg"),
                photoOf("4", nil, "/d.jpg"),
                photoOf("5", nil, "/e.jpg"),
            }
            local run = hdrRun({ settings = HDR_ON }, {
                photos = photos,
                modes = {
                    modeRow("1", 1),
                    { photo_id = "2", settings = {} },
                    modeRow("3", 0),
                    { photo_id = "4", failed = "no settings" },
                    { remaining = true },
                },
            })
            assert.are.equal("answered", run.class)
            assert.are.same(
                { { photos = { "1" } } },
                (function()
                    local exported = {}
                    for index, session in ipairs(plainSessions(run.exported)) do
                        exported[index] = { photos = session.photos }
                    end
                    return exported
                end)()
            )
            assert.are.same({ "1" }, { run.reply.data.files[1].photo_id })
            local reasons = {}
            for _, item in ipairs(run.reply.failed) do
                reasons[item.photo_id] = item.reason
            end
            assert.are.same(
                { "2", "3", "4" },
                (function()
                    local ids = {}
                    for index, item in ipairs(run.reply.failed) do
                        ids[index] = item.photo_id
                    end
                    return ids
                end)()
            )
            for _, id in ipairs({ "2", "3" }) do
                assert.truthy(reasons[id]:find("HDREditMode", 1, true), reasons[id])
                assert.is_nil(reasons[id]:find("written before this stopped", 1, true))
            end
            assert.truthy(reasons["2"]:find("no HDREditMode", 1, true), reasons["2"])
            assert.truthy(reasons["3"]:find("HDREditMode 0", 1, true), reasons["3"])
            assert.truthy(reasons["4"]:find("no settings", 1, true), reasons["4"])
            assert.are.same({ "5" }, run.reply.remaining)
        end
    )

    it("hdr_error_after_start_stays_unknown: names the export left on the photo", function()
        local ai = { stale = false }
        local photos = { photoOf("1", nil, "/a.jpg", ai) }
        local run = hdrRun({ settings = HDR_ON }, { photos = photos, onExport = function() ai.stale = true end })
        assert.are.same({
            {
                photo_id = "1",
                reason = "<AgErrorID>canceled</AgErrorID>; written before this stopped: Export photo 1 (one Export"
                    .. " history step and the exported mark)",
            },
        }, run.reply.unknown)
    end)

    describe("with saved presets", function()
        local HDR_JPEG_PRESET = [[
s = {
	title = "HDR Feed",
	type = "Export",
	value = {
		exportServiceProvider = "com.adobe.ag.export.file",
		export_destinationPathPrefix = "/hdr",
		export_destinationType = "specificFolder",
		export_useSubfolder = false,
		format = "JPEG",
		jpeg_quality = 0.9,
		enableHDRDisplay = true,
		export_colorSpace = "Rec2020_hdr",
	},
	version = 0,
}
]]
        local HDR_PQ_AVIF_PRESET = [[
s = {
	title = "HDR PQ",
	type = "Export",
	value = {
		exportServiceProvider = "com.adobe.ag.export.file",
		export_destinationPathPrefix = "/hdr",
		export_destinationType = "specificFolder",
		format = "AVIF",
		enableHDRDisplay = true,
		export_colorSpace = "Rec2020_hdr",
		export_bitDepth = 10,
		maximumCompatibility = false,
	},
	version = 0,
}
]]
        local SDR_AVIF_PRESET = [[
s = {
	title = "Plain AVIF",
	type = "Export",
	value = {
		exportServiceProvider = "com.adobe.ag.export.file",
		export_destinationPathPrefix = "/avif",
		export_destinationType = "specificFolder",
		format = "AVIF",
		export_colorSpace = "sRGB",
		export_bitDepth = 8,
		maximumCompatibility = true,
	},
	version = 0,
}
]]

        local function presetRun(args, withModes)
            local files = FakeExportPresets.defaultFiles()
            files[FakeExportPresets.ROOT .. "/User Presets/HDR Feed.lrtemplate"] = HDR_JPEG_PRESET
            files[FakeExportPresets.ROOT .. "/User Presets/Defaults.lrtemplate"] =
                HDR_JPEG_PRESET:gsub("HDR Feed", "Defaults"):gsub('export_colorSpace = "Rec2020_hdr",', "")
            files[FakeExportPresets.ROOT .. "/User Presets/HDR PQ.lrtemplate"] = HDR_PQ_AVIF_PRESET
            files[FakeExportPresets.ROOT .. "/User Presets/Plain AVIF.lrtemplate"] = SDR_AVIF_PRESET
            local photo = helper.fakePhoto({ id = "1", path = "/a.jpg" })
            local _, Handler, exported = FakeExportPresets.setup({ files = files, photos = { photo } })
            local request = { photo_ids = { "1" } }
            for key, value in pairs(args) do
                request[key] = value
            end
            if withModes then request.hdr_modes = { modeRow("1", 1) } end
            local context = helper.requestContext()
            local class, reply = helper.outcomeOf(function() return Handler.exportPhotos(request, context) end, context)
            return class, reply, exported, (import "LrFileUtils").exists
        end

        for _, request in ipairs({
            { export_preset = "Defaults", settings = { enableHDRDisplay = false } },
            { export_preset = "HDR PQ", format = "jpeg", settings = { enableHDRDisplay = false } },
            { export_preset = "HDR Feed", settings = { enableHDRDisplay = false, export_colorSpace = "sRGB" } },
        }) do
            it("refuses SDR over HDR preset " .. request.export_preset, function()
                local class, reply, exported, exists = presetRun(request, false)
                assert.are.equal("failed", class)
                assert.matches("without the preset or with HDR", reply, 1, true)
                assert.are.same({}, exported)
                assert.is_false(exists("/hdr"))
            end)
        end

        it("hdr_preset_with_png_fails: names the settings and creates no folder", function()
            local class, reply, exported, exists = presetRun({ export_preset = "HDR Feed", format = "png" }, true)
            assert.are.equal("failed", class)
            assert.truthy(reply:find("format PNG", 1, true), reply)
            assert.truthy(reply:find("enableHDRDisplay", 1, true), reply)
            assert.are.same({}, exported)
            assert.is_false(exists("/hdr"))
        end)

        it("hdr_preset_completes_the_request: exports with the preset's HDR settings and the format asked", function()
            local class, reply, exported = presetRun({ export_preset = "HDR Feed", format = "jxl" }, true)
            assert.are.equal("answered", class, tostring(reply))
            local jxl = hdrKeys(exported[1].exportSettings)
            assert.are.same(
                { format = "JXL", hdr = true, colorSpace = "Rec2020_hdr", bitDepth = 16, compatibility = true },
                {
                    format = jxl.format,
                    hdr = jxl.hdr,
                    colorSpace = jxl.colorSpace,
                    bitDepth = jxl.bitDepth,
                    compatibility = jxl.compatibility,
                }
            )
            assert.is_nil(jxl.quality)

            class, reply, exported = presetRun({ export_preset = "HDR PQ" }, true)
            assert.are.equal("answered", class, tostring(reply))
            assert.are.same(
                { format = "AVIF", hdr = true, colorSpace = "Rec2020_hdr", bitDepth = 10, compatibility = false },
                hdrKeys(exported[1].exportSettings)
            )
        end)

        it("hdr_preset_asks_for_modes: an HDR preset needs the photos' modes first", function()
            local class, reply, exported = presetRun({ export_preset = "HDR PQ" }, false)
            assert.are.equal("answered", class)
            assert.are.same({ needs_hdr_modes = true }, reply.data)
            assert.are.same({}, exported)
        end)

        it("sdr_avif_preset_passes_through: exports a saved AVIF preset with HDR off as in 0.4.0", function()
            local class, reply, exported = presetRun({ export_preset = "Plain AVIF" }, false)
            assert.are.equal("answered", class, tostring(reply))
            assert.are.same(
                { format = "AVIF", colorSpace = "sRGB", bitDepth = 8, compatibility = true },
                hdrKeys(exported[1].exportSettings)
            )
        end)

        it("sdr_avif_preset_refuses_quality: the quality argument is judged, not the preset's own", function()
            local class, reply, exported = presetRun({ export_preset = "Plain AVIF", quality = 70 }, false)
            assert.are.equal("failed", class)
            assert.truthy(reply:find("quality", 1, true), reply)
            assert.are.same({}, exported)
        end)
    end)
end)

describe("HandlerExport.renderCopy of saved settings", function()
    it("exports the temporary copy at the given long edge at quality 0.8, never enlarged and unsharpened", function()
        local trial = helper.temporaryRender({})
        assert.are.equal("answered", trial.class, tostring(trial.answer))
        assert.are.equal("9", trial.exported)
        local s = trial.sessions[1].exportSettings
        assert.matches("^/tmp/lightroom%-agent%-detail/[^/]+$", s.LR_export_destinationPathPrefix)
        assert.are.same({ "JPEG", 0.8, "sRGB", true, "longEdge", "pixels", 864, 864, true, false, false }, {
            s.LR_format,
            s.LR_jpeg_quality,
            s.LR_export_colorSpace,
            s.LR_size_doConstrain,
            s.LR_size_resizeType,
            s.LR_size_units,
            s.LR_size_maxWidth,
            s.LR_size_maxHeight,
            s.LR_size_doNotEnlarge,
            s.LR_outputSharpeningOn,
            s.LR_reimportExportedPhoto,
        })
        assert.are.same({ "temporary_copy", {} }, { trial.answer.data.route, trial.answer.data.left_on_photo })
        assert.are.same({ "9" }, trial.removed)
    end)

    for _, case in ipairs({
        { name = "an export error", opts = { renderError = true }, reason = "render failed" },
        {
            name = "a refused render",
            opts = { renderMessage = "AI Updates Recommended: Cancel" },
            reason = "AI Updates Recommended: Cancel",
        },
    }) do
        it("fails " .. case.name .. " of the temporary copy and removes the copy", function()
            local trial = helper.temporaryRender({}, case.opts)
            assert.are.equal("failed", trial.class)
            assert.matches("Temporary copy 9 was removed. Render failed: " .. case.reason, trial.answer, 1, true)
            assert.are.equal("9", trial.exported)
            assert.are.same({ "9" }, trial.removed)
            assert.are.same({}, trial.written)
        end)
    end

    it("refuses while export_photos holds the lock, creating no copy", function()
        local trial = helper.temporaryRender({}, { locked = true })
        assert.are.equal("failed", trial.class)
        assert.are.equal("export_photos is already running; wait for it to finish, then call again", trial.answer)
        assert.are.equal(0, trial.created)
    end)

    it("names render_photo, the tool the call gives, while its copy's export holds the lock", function()
        local trial = helper.temporaryRender({}, {
            duringExport = function(running)
                running.inner = helper.failedOf(
                    function()
                        running.handler.exportPhotos(
                            { photo_ids = { "7" }, destination = "/tmp/out" },
                            helper.requestContext(nil, { title = "export_photos" })
                        )
                    end
                )
            end,
        })
        assert.are.equal("render_photo is already running; wait for it to finish, then call again", trial.inner)
    end)
end)

describe("HandlerExport.renderCopy on a copy Lightroom is still settling", function()
    local SAVED = {
        CameraProfile = "Adobe Standard",
        Exposure2012 = 0,
        WhiteBalance = "As Shot",
        Temperature = 5600,
        Tint = 8,
        CropLeft = 0.284,
        CropTop = 0.354,
        CropRight = 0.816,
        CropBottom = 0.886,
    }
    local DEVELOPMENTS = {
        {
            "Auto white balance",
            { WhiteBalance = "Auto" },
            'Lightroom did not confirm Auto white balance. expected WhiteBalance "Auto"',
        },
        {
            "crop",
            { CropLeft = 0.22, CropTop = 0.25, CropRight = 0.9, CropBottom = 0.93 },
            "Lightroom stored other values than written: CropBottom 0.886 on photo 9 (written 0.93), CropLeft 0.284"
                .. " on photo 9 (written 0.22), CropRight 0.816 on photo 9 (written 0.9), CropTop 0.354 on photo 9 (written 0.25)",
        },
    }

    local function render(settings, opts)
        local saved = {}
        for key, value in pairs(SAVED) do
            saved[key] = value
        end
        opts.saved = saved
        opts.copyApplyAlso = opts.copyApplyAlso or { AutoWhiteVersion = 134348800 }
        return helper.temporaryRender({ settings = settings }, opts)
    end

    local function writesOf(trial)
        local count = 0
        for _, write in ipairs(trial.copy.__writes or {}) do
            if write == "apply" then count = count + 1 end
        end
        return count
    end

    local function assertRendered(trial, settings)
        assert.are.equal("answered", trial.class, tostring(trial.answer))
        for key, value in pairs(settings) do
            assert.are.equal(value, trial.rendered[key], key)
        end
        assert.are.same({ "9" }, trial.removed)
    end

    for _, development in ipairs(DEVELOPMENTS) do
        local name, settings, replacedReason = development[1], development[2], development[3]

        it("writes " .. name .. " only after Lightroom's late write over the new copy", function()
            local trial = render(settings, { lateWriteAt = 0.8 })
            assertRendered(trial, settings)
            assert.are.equal(1, trial.lateWrites)
            assert.are.equal(1, writesOf(trial))
        end)

        it(
            "fails " .. name .. " through its read-back when Lightroom replaces the write after the copy settled",
            function()
                local trial = render(settings, { writesReplaced = 1 })
                assert.are.equal("failed", trial.class)
                assert.matches("Temporary copy 9 was removed. Render failed: " .. replacedReason, trial.answer, 1, true)
                assert.are.equal(1, writesOf(trial))
                assert.is_nil(trial.exported)
                assert.are.same({ "9" }, trial.removed)
                assert.are.same({}, trial.written)
            end
        )
    end

    it("writes once after the new copy's settings stop changing", function()
        local trial = render(DEVELOPMENTS[2][2], { changingUntil = 1.6, lateWriteAt = 1.6 })
        assertRendered(trial, DEVELOPMENTS[2][2])
        assert.are.equal(1, writesOf(trial))
    end)

    it("fails with Lightroom's stored value when Lightroom adjusted the written values", function()
        local trial = render(DEVELOPMENTS[2][2], { copyApplyAlso = { CropLeft = 0.3 } })
        assert.are.equal("failed", trial.class)
        assert.matches("Lightroom stored other values than written: CropLeft 0.3", trial.answer, 1, true)
        assert.are.equal(1, writesOf(trial))
    end)

    it("fails with the refusal when the development is refused before any write", function()
        local trial = render({ IncrementalTemperature = 10, IncrementalTint = 0 }, {})
        assert.are.equal("failed", trial.class)
        assert.matches("Temporary copy 9 was removed. Render failed: IncrementalTemperature", trial.answer, 1, true)
        assert.are.equal(0, writesOf(trial))
    end)

    it("leaves the photo remaining before creating a copy when the time left cannot cover the settle wait", function()
        local trial = render(DEVELOPMENTS[2][2], { seconds = 161 })
        assert.are.same({ "7" }, trial.answer.remaining)
        assert.are.equal(0, trial.created)
        assert.are.same({}, trial.written)
    end)

    for _, case in ipairs({
        { "before the settle wait", { cancel = true } },
        { "during the settle wait", { cancelAt = 0.5 } },
    }) do
        it("removes the new copy at once when the call is cancelled " .. case[1], function()
            local options = { changingUntil = math.huge }
            for key, value in pairs(case[2]) do
                options[key] = value
            end
            local trial = render(DEVELOPMENTS[1][2], options)
            assert.are.equal("failed", trial.class)
            assert.matches("Temporary copy 9 was removed. Render failed: the call was cancelled", trial.answer, 1, true)
            assert.is_true(trial.sentAt < 1)
            assert.are.equal(0, writesOf(trial))
            assert.are.same({ "9" }, trial.removed)
            assert.are.same({}, trial.written)
        end)
    end

    it("removes a settled copy without opening it when the call is cancelled on the last settle read", function()
        local phases = helper.capturePhases(finally)
        package.loaded["bridge/RequestContext"] = nil
        local trial = helper.temporaryRender({ auto_tone = true }, { cancelAt = 1 })
        local opened = {}
        for _, phase in ipairs(phases) do
            if phase:match("^photo_open") then opened[#opened + 1] = phase end
        end
        assert.are.equal("failed", trial.class)
        assert.matches(
            "Temporary copy 9 was removed. Render failed: the call was cancelled before developing the new copy",
            trial.answer,
            1,
            true
        )
        assert.truthy(phases[1], "no phase was captured")
        assert.are.same({}, opened)
        assert.are.same({ "9" }, trial.removed)
        assert.is_nil(trial.exported)
        assert.are.same({}, trial.written)
    end)

    it("removes a new copy whose settings never settle within the call's time", function()
        local trial = render(DEVELOPMENTS[1][2], { changingUntil = math.huge })
        assert.are.equal("failed", trial.class)
        assert.matches("Temporary copy 9 was removed. Render failed:", trial.answer, 1, true)
        assert.matches("still changing the new copy's settings", trial.answer, 1, true)
        assert.are.equal(0, writesOf(trial))
        assert.is_nil(trial.exported)
        assert.are.same({ "9" }, trial.removed)
        assert.are.same({}, trial.written)
    end)
end)
