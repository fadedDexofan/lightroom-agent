local helper = require "spec_helper"

local DIGEST_A = "A99F7395834D15B95C44C01A6CB8E27F"
local DIGEST_B = "0123456789ABCDEF0123456789ABCDEF"
local BASE = "/tmp/lightroom-agent-detail"
local LEFT = { "one Export history step", "the exported mark" }

local function u16(value) return string.char(value % 256, math.floor(value / 256) % 256) end

local function u32(value)
    return string.char(
        value % 256,
        math.floor(value / 256) % 256,
        math.floor(value / 65536) % 256,
        math.floor(value / 16777216) % 256
    )
end

local function u64(low, high) return u32(low) .. u32(high or 0) end

local function bytesOfHex(hex)
    return (hex:gsub("%x%x", function(pair) return string.char(tonumber(pair, 16)) end))
end

local function tiff(opts)
    local tags = {
        { 256, 4, opts.width or 653 },
        { 257, 4, opts.height or 401 },
        { 258, 3, 8 },
        { 259, 3, 52546 },
        { 277, 3, 1 },
    }
    local kept = {}
    for _, tag in ipairs(tags) do
        if tag[1] ~= opts.withoutTag then kept[#kept + 1] = tag end
    end
    local ifd = { u16(#kept) }
    for _, tag in ipairs(kept) do
        local value = tag[2] == 3 and (u16(tag[3]) .. u16(0)) or u32(tag[3])
        ifd[#ifd + 1] = u16(tag[1]) .. u16(tag[2]) .. u32(1) .. value
    end
    ifd[#ifd + 1] = u32(0)
    return (opts.signature or "II*\0") .. u32(8) .. table.concat(ifd) .. "dummy tile"
end

local function block(opts) return u32(opts.type or 2) .. u32(opts.version or 1) .. string.rep("\0", 8) .. tiff(opts) end

local function sidecar(blocks, opts)
    opts = opts or {}
    local header = (opts.magic or "ACR\0") .. u32(opts.version or 1) .. "CR3\0" .. u64(#blocks, opts.countHigh)
    local offset = #header + 32 * #blocks
    local entries, bodies = {}, {}
    for index, spec in ipairs(blocks) do
        local body = block(spec)
        entries[index] = bytesOfHex(spec.digest) .. u64(spec.length or #body) .. u64(offset)
        bodies[index] = body
        offset = offset + #body
    end
    local bytes = header .. table.concat(entries) .. table.concat(bodies)
    if opts.trailing then bytes = bytes .. opts.trailing end
    if opts.cutAt then bytes = bytes:sub(1, opts.cutAt) end
    return bytes
end

local function subject(fields)
    local component = {
        What = "Mask/Image",
        MaskSubType = 1,
        MaskID = "8E9413C3-9747-46A5-A381-18198382ECD8",
        MaskDigest = DIGEST_A,
        Origin = "1275,671",
        WholeImageArea = "0/1,0/1,1920/1,2880/1",
        FullMaskSize = "2880,1920",
    }
    for key, value in pairs(fields or {}) do
        component[key] = value
    end
    if fields and fields.pending then
        component.pending, component.MaskDigest = nil, nil
    end
    return component
end

local function birdA(overrides)
    local settings = {
        CropLeft = 0.05,
        CropTop = 0.12,
        CropRight = 0.72,
        CropBottom = 0.97,
        CropAngle = 0,
        MaskGroupBasedCorrections = {
            {
                CorrectionID = "C1",
                CorrectionMasks = { { What = "Mask/Paint", MaskID = "P1" }, subject() },
            },
        },
    }
    for key, value in pairs(overrides or {}) do
        settings[key] = value
    end
    return settings
end

local function withSubjects(settings, components)
    settings.MaskGroupBasedCorrections = { { CorrectionID = "C1", CorrectionMasks = components } }
    return settings
end

local function setup(opts)
    local files, folders, sessions = {}, { [BASE] = true }, {}
    local photo = helper.fakePhoto({
        localIdentifier = 156874,
        path = "/p/f70-bird-a.cr3",
        fileFormat = "RAW",
        smartPreviewInfo = opts.smartPreviewInfo,
        orientation = opts.orientation or "AB",
        dimensions = opts.dimensions or { width = 6960, height = 4640 },
        developSettings = opts.settings or birdA(),
        __aiSettings = opts.ai,
    })
    local catalog = helper.fakeCatalog({ photos = { photo } })
    local function under(path, directory) return path:sub(1, #directory + 1) == directory .. "/" end
    helper.installImport({
        LrApplication = { activeCatalog = function() return catalog end },
        LrTasks = { pcall = pcall, sleep = function() end },
        LrFileUtils = {
            exists = function(path)
                if path == "/p/f70-bird-a.cr3" and not opts.offline then return "file" end
                if opts.onExists then opts.onExists(path, files) end
                if path == "/tmp" or folders[path] then return "directory" end
                for name in pairs(files) do
                    if under(name, path) then return "directory" end
                end
                return files[path] and "file" or false
            end,
            files = function(directory)
                local list = {}
                for path in pairs(files) do
                    if under(path, directory) and not path:find("/", #directory + 2, true) then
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
            directoryEntries = function()
                return function() return nil end
            end,
            delete = function(path)
                for name in pairs(files) do
                    if name == path or under(name, path) then files[name] = nil end
                end
                folders[path] = nil
            end,
            createAllDirectories = function(path)
                folders[path] = true
                return true, true
            end,
            readFile = function(path) return files[path] end,
        },
        LrPathUtils = {
            parent = function(path) return path:match("^(.+)/[^/]+$") end,
            child = function(dir, name) return dir .. "/" .. name end,
            leafName = function(path) return path:match("[^/]+$") end,
            replaceExtension = function(path, extension) return (path:gsub("%.[^./]*$", "")) .. "." .. extension end,
            getStandardFilePath = function() return "/tmp" end,
        },
        LrExportSession = function(args)
            sessions[#sessions + 1] = args
            return {
                doExportOnCurrentTask = function() end,
                renditions = function()
                    local done = false
                    return function()
                        if done then return nil end
                        done = true
                        local directory = args.exportSettings.LR_export_destinationPathPrefix
                        local path = directory .. "/f70-bird-a.cr3"
                        files[path] = "raw"
                        files[directory .. "/f70-bird-a.xmp"] = "<x:xmpmeta/>"
                        if opts.sidecar and not opts.sidecarLater then
                            files[directory .. "/f70-bird-a.acr"] = opts.sidecar
                        end
                        return 1,
                            {
                                photo = args.photosToExport[1],
                                waitForRender = function()
                                    local problem = helper.aiUpdatesCancelled(args.photosToExport[1])
                                    if problem then return false, problem end
                                    return true, path
                                end,
                            }
                    end
                end,
            }
        end,
    })
    for _, name in ipairs({ "export/ExportPresets", "export/HandlerExport", "masks/HandlerSubjectBox" }) do
        package.loaded[name] = nil
    end
    return require "masks/HandlerSubjectBox", { files = files, folders = folders, sessions = sessions }
end

local function readWith(opts)
    local Handler, state = setup(opts)
    local context = helper.requestContext()
    local class, reply, created = helper.outcomeOf(
        function() return Handler.read({ photo_ids = { "156874" } }, context) end,
        context
    )
    state.class, state.reply, state.context, state.created = class, reply, context, created
    return state
end

local function assertRenderGone(state)
    for path in pairs(state.files) do
        assert.is_nil(path:find(BASE .. "/", 1, true), "left behind: " .. path)
    end
    assert.are.same({ BASE .. "/0-1" }, state.created)
    assert.are.same({ [BASE] = true, [BASE .. "/0-1"] = true }, state.folders)
end

local function assertNear(expected, actual)
    for key, value in pairs(expected) do
        assert.is_true(math.abs(actual[key] - value) < 1e-9, key .. " " .. tostring(actual[key]) .. " ~= " .. value)
    end
end

local function assertFits(box)
    assert.is_true(box.x >= 0 and box.x < 1 and box.y >= 0 and box.y < 1)
    assert.is_true(box.width > 0 and box.height > 0)
    assert.is_true(box.x + box.width <= 1 and box.y + box.height <= 1)
end

local BIRD_SIDECAR = sidecar({ { digest = DIGEST_A } })

describe("HandlerSubjectBox.read", function()
    it("subject_box_of_bird_a: maps the recorded Subject through the crop and removes the render", function()
        local state = readWith({ sidecar = BIRD_SIDECAR })
        assert.are.equal("answered", state.class)
        local data = state.reply.data
        assert.are.equal("156874", data.photo_id)
        assertNear({ x = 0.5861, y = 0.2699, width = 0.3385, height = 0.2458 }, data.box)
        for key, value in pairs({ x = 0.5861, y = 0.2700, width = 0.3384, height = 0.2457 }) do
            assert.is_true(math.abs(data.box[key] - value) <= 1e-4 + 1e-9, key)
        end
        assert.are.same(LEFT, data.left_on_photo)
        assert.is_nil(data.absent)
        assert.are.same({}, state.context.warnings)
        assertRenderGone(state)
    end)

    it("keeps the computed Subject with unrelated unavailable increments", function()
        local state = readWith({
            sidecar = BIRD_SIDECAR,
            settings = birdA({ IncrementalTint = -999999, IncrementalTemperature = -999999 }),
        })
        assert.are.equal("answered", state.class, tostring(state.reply))
        assertNear({ x = 0.5861, y = 0.2699, width = 0.3385, height = 0.2458 }, state.reply.data.box)
    end)

    it("cannot export an offline original from its Smart Preview", function()
        local state = readWith({ offline = true, smartPreviewInfo = { smartPreviewPath = "/previews/a.dng" } })
        assert.are.same({ { photo_id = "156874", reason = "The file could not be found." } }, state.reply.failed)
        assert.is_nil(state.reply.data)
        assert.are.same({}, state.context.ledger:live())
    end)

    it("original_export_settings: exports the original with all metadata and no rendering keys", function()
        local state = readWith({ sidecar = BIRD_SIDECAR })
        assert.are.equal(1, #state.sessions)
        local settings = state.sessions[1].exportSettings
        assert.are.equal("ORIGINAL", settings.LR_format)
        assert.are.equal("all", settings.LR_embeddedMetadataOption)
        assert.are.equal("overwrite", settings.LR_collisionHandling)
        assert.are.equal(false, settings.LR_reimportExportedPhoto)
        for _, key in ipairs({
            "LR_jpeg_quality",
            "LR_export_colorSpace",
            "LR_outputSharpeningOn",
            "LR_size_doConstrain",
        }) do
            assert.is_nil(settings[key], key)
        end
    end)

    it("sidecar_written_after_the_reply: polls until the .acr appears", function()
        local polls = 0
        local state = readWith({
            sidecar = BIRD_SIDECAR,
            sidecarLater = true,
            onExists = function(path, files)
                if path:match("%.acr$") then
                    polls = polls + 1
                    if polls == 3 then files[path] = BIRD_SIDECAR end
                end
            end,
        })
        assert.is_not_nil(state.reply.data.box)
        assert.are.equal(3, polls)
    end)

    for _, case in ipairs({ { after = 1.85, absent = nil }, { after = 2.25, absent = "no_sidecar" } }) do
        it("sidecar_wait: an .acr that appears " .. case.after .. " s into the wait", function()
            local started
            local state = readWith({
                sidecar = BIRD_SIDECAR,
                sidecarLater = true,
                onExists = function(path, files)
                    if path:match("%.acr$") then
                        started = started or helper.clock
                        if helper.clock - started >= case.after then files[path] = BIRD_SIDECAR end
                    end
                end,
            })
            assert.are.equal(case.absent, state.reply.data.absent)
            assert.are.equal(case.absent == nil, state.reply.data.box ~= nil)
        end)
    end

    local frames = {
        {
            what = "orientation BC without a crop",
            orientation = "BC",
            crop = { CropLeft = 0, CropTop = 0, CropRight = 1, CropBottom = 1, CropAngle = 0 },
            box = { x = 0.4416, y = 0.4427, width = 0.2090, height = 0.2268 },
            ticket = { x = 0.4417, y = 0.4427, width = 0.2089, height = 0.2267 },
        },
        {
            what = "orientation BC with L2's crop",
            orientation = "BC",
            crop = { CropLeft = 0.2, CropTop = 0.15, CropRight = 0.9, CropBottom = 0.9, CropAngle = 0 },
            box = { x = 0.4555, y = 0.3467, width = 0.2786, height = 0.3240 },
        },
        {
            what = "orientation BC with L2's 4 degree crop",
            orientation = "BC",
            crop = {
                CropLeft = 0.218292,
                CropTop = 0.114291,
                CropRight = 0.881708,
                CropBottom = 0.935709,
                CropAngle = 4,
            },
            box = { x = 0.4406, y = 0.3354, width = 0.3096, height = 0.3371 },
        },
    }
    for _, case in ipairs(frames) do
        it("subject_box_in_the_displayed_frame: " .. case.what, function()
            local state = readWith({
                sidecar = BIRD_SIDECAR,
                orientation = case.orientation,
                dimensions = { width = 4640, height = 6960 },
                settings = birdA(case.crop),
            })
            local box = state.reply.data.box
            assertNear(case.box, box)
            for key, value in pairs(case.ticket or {}) do
                assert.is_true(math.abs(box[key] - value) <= 1e-4 + 1e-9, key)
            end
            assertFits(box)
        end)
    end

    it("warp_warning_beside_the_box: passes ImageFrame's warning on", function()
        local state = readWith({ sidecar = BIRD_SIDECAR, settings = birdA({ PerspectiveVertical = 12 }) })
        assert.is_not_nil(state.reply.data.box)
        assert.are.equal(1, #state.context.warnings)
        assert.truthy(state.context.warnings[1]:find("Upright, Transform or manual distortion is active", 1, true))
        assert.truthy(state.context.warnings[1]:find("PerspectiveVertical 12", 1, true))
    end)

    local beforeExport = {
        {
            what = "no Subject component",
            components = {
                { What = "Mask/Paint", MaskID = "P1" },
                { What = "Mask/Image", MaskSubType = 2, MaskID = "S2" },
            },
            absent = "no_subject",
            names = { "create_mask" },
        },
        {
            what = "only a pending Subject",
            components = { subject({ pending = true }) },
            absent = "not_computed",
            names = { "8E9413C3-9747-46A5-A381-18198382ECD8", "not computed yet" },
        },
        {
            what = "a pending and a failed Subject",
            components = { subject({ pending = true }), subject({ MaskID = "F2", ErrorReason = 1 }) },
            absent = "not_computed",
            names = { "not computed yet", "Subject F2: ErrorReason 1, no result" },
        },
        {
            what = "a malformed Origin",
            components = { subject({ Origin = "1275" }) },
            absent = "undecodable",
            names = { "Origin 1275" },
        },
        {
            what = "a malformed WholeImageArea",
            components = { subject({ WholeImageArea = "0/1,0/1,1920/0,2880/1" }) },
            absent = "undecodable",
            names = { "WholeImageArea 0/1,0/1,1920/0,2880/1" },
        },
        {
            what = "a grid whose aspect is not the stored frame's",
            components = { subject({ WholeImageArea = "0/1,0/1,1920/1,2000/1" }) },
            absent = "undecodable",
            names = { "aspect", "6960x4640" },
        },
    }
    for _, case in ipairs(beforeExport) do
        it("absent_before_export: " .. case.what .. " exports nothing and records nothing", function()
            local state = readWith({ sidecar = BIRD_SIDECAR, settings = withSubjects(birdA(), case.components) })
            assert.are.equal("answered", state.class)
            local data = state.reply.data
            assert.are.equal(case.absent, data.absent)
            assert.is_nil(data.box)
            assert.is_nil(data.left_on_photo)
            for _, name in ipairs(case.names) do
                assert.truthy(data.detail:find(name, 1, true), data.detail)
            end
            assert.are.equal(0, #state.sessions)
            assert.are.same({}, state.context.ledger:live())
            assert.are.same({ [BASE] = true }, state.folders)
        end)
    end

    it("equal_rectangles_one_box: two computed Subjects with different digests give one box", function()
        local state = readWith({
            sidecar = sidecar({ { digest = DIGEST_A }, { digest = DIGEST_B } }),
            settings = withSubjects(
                birdA(),
                { subject(), subject({ MaskID = "S2", MaskDigest = DIGEST_B, MaskInverted = true }) }
            ),
        })
        assertNear({ x = 0.5861, y = 0.2699, width = 0.3385, height = 0.2458 }, state.reply.data.box)
    end)

    it("subjects_disagree: names both tool ids and rectangles", function()
        local state = readWith({
            sidecar = sidecar({ { digest = DIGEST_A }, { digest = DIGEST_B } }),
            settings = withSubjects(
                birdA(),
                { subject(), subject({ MaskID = "S2", MaskDigest = DIGEST_B, Origin = "1300,671" }) }
            ),
        })
        local data = state.reply.data
        assert.are.equal("subjects_disagree", data.absent)
        assert.truthy(
            data.detail:find("8E9413C3-9747-46A5-A381-18198382ECD8 at 1275,671 size 653x401", 1, true),
            data.detail
        )
        assert.truthy(data.detail:find("S2 at 1300,671 size 653x401", 1, true), data.detail)
        assert.are.same(LEFT, data.left_on_photo)
        assertRenderGone(state)
    end)

    it("failed_beside_computed_warns: keeps the box and names the failed Subject", function()
        local state = readWith({
            sidecar = BIRD_SIDECAR,
            settings = withSubjects(birdA(), { subject(), subject({ MaskID = "F2", ErrorReason = 1 }) }),
        })
        assert.is_not_nil(state.reply.data.box)
        assert.are.equal(1, #state.context.warnings)
        assert.truthy(state.context.warnings[1]:find("Subject F2: ErrorReason 1, no result", 1, true))
    end)

    local afterExport = {
        { what = "no .acr", absent = "no_sidecar", names = { ".acr", "beside f70-bird-a.cr3" } },
        {
            what = "no block for the digest",
            sidecar = sidecar({ { digest = DIGEST_B } }),
            absent = "digest_not_in_sidecar",
            names = { DIGEST_A, DIGEST_B },
        },
        {
            what = "a wrong magic",
            sidecar = sidecar({ { digest = DIGEST_A } }, { magic = "ACX\0" }),
            names = { "magic is 41435800" },
        },
        {
            what = "a wrong version",
            sidecar = sidecar({ { digest = DIGEST_A } }, { version = 2 }),
            names = { "version is 2, not 1" },
        },
        {
            what = "a block count past 32 bits",
            sidecar = sidecar({ { digest = DIGEST_A } }, { countHigh = 1 }),
            names = { "block count does not fit in 32 bits" },
        },
        {
            what = "a block whose TIFF directory lies past the block's end",
            sidecar = sidecar({ { digest = DIGEST_A, length = 24 } }),
            names = { "block " .. DIGEST_A .. " ends at byte 24", "IFD entry count" },
        },
        {
            what = "a truncated sidecar",
            sidecar = sidecar({ { digest = DIGEST_A } }, { cutAt = 40 }),
            names = { "ends at byte 40", "directory entry 1" },
        },
        {
            what = "a wrong block type",
            sidecar = sidecar({ { digest = DIGEST_A, type = 5, version = 2 } }),
            names = { "type 5 version 2, not type 2 version 1" },
        },
        {
            what = "a wrong TIFF signature",
            sidecar = sidecar({ { digest = DIGEST_A, signature = "MM\0*" } }),
            names = { "signature is 4D4D002A" },
        },
        {
            what = "no tag 256",
            sidecar = sidecar({ { digest = DIGEST_A, withoutTag = 256 } }),
            names = { "no tag 256" },
        },
        {
            what = "no tag 257",
            sidecar = sidecar({ { digest = DIGEST_A, withoutTag = 257 } }),
            names = { "no tag 257" },
        },
        {
            what = "a rectangle past the grid",
            sidecar = sidecar({ { digest = DIGEST_A, width = 1700 } }),
            names = { "size 1700x401", "passes its grid" },
        },
    }
    for _, case in ipairs(afterExport) do
        it("absent_after_export: " .. case.what .. " leaves the export named and removes the render", function()
            local state = readWith({ sidecar = case.sidecar })
            assert.are.equal("answered", state.class)
            local data = state.reply.data
            assert.are.equal(case.absent or "undecodable", data.absent)
            assert.is_nil(data.box)
            for _, name in ipairs(case.names) do
                assert.truthy(data.detail:find(name, 1, true), data.detail)
            end
            assert.are.same(LEFT, data.left_on_photo)
            assert.are.equal(1, #state.sessions)
            assertRenderGone(state)
        end)
    end

    it("trailing_bytes_after_the_block: still read the block's own size", function()
        local state =
            readWith({ sidecar = sidecar({ { digest = DIGEST_A } }, { trailing = "padding after the last block" }) })
        assertNear({ x = 0.5861, y = 0.2699, width = 0.3385, height = 0.2458 }, state.reply.data.box)
    end)

    it("outside_frame_keeps_the_warp_warning: a warped photo whose Subject falls outside the crop", function()
        local state =
            readWith({ sidecar = BIRD_SIDECAR, settings = birdA({ CropRight = 0.44, PerspectiveVertical = 12 }) })
        assert.are.equal("outside_frame", state.reply.data.absent)
        assert.are.equal(1, #state.context.warnings)
        assert.truthy(state.context.warnings[1]:find("PerspectiveVertical 12", 1, true))
    end)

    local unmappable = {
        { what = "no pixel size", dimensions = {} },
        { what = "an unknown orientation", orientation = "ZZ" },
    }
    for _, case in ipairs(unmappable) do
        it("absent_without_frame_metadata: no Subject is no_subject with " .. case.what, function()
            local state = readWith({
                orientation = case.orientation,
                dimensions = case.dimensions,
                settings = withSubjects(birdA(), { { What = "Mask/Paint", MaskID = "P1" } }),
            })
            assert.are.equal("no_subject", state.reply.data.absent)
            assert.are.equal(0, #state.sessions)
        end)

        it("absent_without_frame_metadata: a failed Subject is not_computed with " .. case.what, function()
            local state = readWith({
                orientation = case.orientation,
                dimensions = case.dimensions,
                settings = withSubjects(birdA(), { subject({ MaskID = "F2", ErrorReason = 1 }) }),
            })
            assert.are.equal("not_computed", state.reply.data.absent)
            assert.truthy(state.reply.data.detail:find("Subject F2: ErrorReason 1, no result", 1, true))
            assert.are.equal(0, #state.sessions)
        end)

        it("computed_subject_needs_the_frame: fails before the export with " .. case.what, function()
            local Handler, state =
                setup({ sidecar = BIRD_SIDECAR, orientation = case.orientation, dimensions = case.dimensions })
            local context = helper.requestContext()
            helper.failedOf(function() Handler.read({ photo_ids = { "156874" } }, context) end)
            assert.are.equal(0, #state.sessions)
            assert.are.same({}, context.ledger:live())
        end)
    end

    it("outside_frame: a Subject wholly outside the crop has no box", function()
        local state = readWith({ sidecar = BIRD_SIDECAR, settings = birdA({ CropRight = 0.4 }) })
        local data = state.reply.data
        assert.are.equal("outside_frame", data.absent)
        assert.truthy(data.detail:find("left 0.4427, top 0.3495, right 0.6694, bottom 0.5583", 1, true), data.detail)
        assert.are.same(LEFT, data.left_on_photo)
        assertRenderGone(state)
    end)

    it("clipped_to_the_frame: a Subject partly outside the crop is clipped and fits the frame", function()
        local state = readWith({ sidecar = BIRD_SIDECAR, settings = birdA({ CropRight = 0.6 }) })
        local box = state.reply.data.box
        assertNear({ x = 0.7140, y = 0.2699, width = 0.2860, height = 0.2458 }, box)
        assertFits(box)
    end)

    it("outdated_ai_settings_export_nothing: fails before the export", function()
        local state = readWith({ sidecar = BIRD_SIDECAR, ai = { stale = true } })
        assert.are.equal("answered", state.class)
        assert.is_nil(state.reply.data)
        assert.are.equal("156874", state.reply.failed[1].photo_id)
        assert.truthy(state.reply.failed[1].reason:find("update_ai_settings", 1, true))
        assert.are.equal(0, #state.sessions)
        assert.are.same({}, state.context.ledger:live())
    end)

    it("running_export_refuses: fails with nothing exported while another export runs", function()
        local Handler, state = setup({ sidecar = BIRD_SIDECAR })
        local HandlerExport = require "export/HandlerExport"
        local context = helper.requestContext()
        HandlerExport.withExportLock("export_photos", function()
            local reason = helper.failedOf(function() Handler.read({ photo_ids = { "156874" } }, context) end)
            assert.truthy(reason:find("export_photos is already running", 1, true), reason)
        end)
        assert.are.equal(0, #state.sessions)
        assert.are.same({}, context.ledger:live())
    end)

    it("unknown_photo: is not_found with nothing exported", function()
        local Handler, state = setup({ sidecar = BIRD_SIDECAR })
        helper.notFoundOf(function() Handler.read({ photo_ids = { "999" } }, helper.requestContext()) end)
        assert.are.equal(0, #state.sessions)
    end)
end)
