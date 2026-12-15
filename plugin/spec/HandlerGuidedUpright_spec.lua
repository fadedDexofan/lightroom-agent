local helper = require "spec_helper"

local IDENTITY =
    "1.000000000,0.000000000,0.000000000,0.000000000,1.000000000,0.000000000,0.000000000,-0.000000000,1.000000000"
local COMPUTED =
    "1.056007888,0.111240451,-0.028052118,0.000000000,1.222371470,-0.000000000,0.000000000,0.222371470,1.000000000"
local FACADE_GUIDES = {
    { start = { x = 0.2647, y = 0.12 }, ["end"] = { x = 0.2259, y = 0.88 } },
    { start = { x = 0.7364, y = 0.12 }, ["end"] = { x = 0.7753, y = 0.88 } },
}
local FACADE_STORED = {
    "0.264694859,0.120000017,0.225915470,0.879999983",
    "0.736431971,0.120000017,0.775305118,0.879999983",
}
local EXPORT = "Export photo 1 (one Export history step and the exported mark)"
local DEVELOP_LOADS_SECONDS = 1.4
local CONTROLLER_LANDS_SECONDS = 1.5

local function copied(settings)
    local copy = {}
    for key, value in pairs(settings) do
        copy[key] = value
    end
    return copy
end

local function segment(marker, payload)
    local length = #payload + 2
    return string.char(255, marker, math.floor(length / 256), length % 256) .. payload
end

local function jpeg(metadata, image, quantisation)
    return "\255\216"
        .. segment(0xE1, metadata)
        .. segment(0xDB, quantisation or "quantisation")
        .. segment(0xFE, metadata)
        .. segment(0xDA, "scan header")
        .. image
        .. "\255\217"
end

local function near(expected, actual)
    local numbers = {}
    for number in actual:gmatch("[^,]+") do
        numbers[#numbers + 1] = tonumber(number)
    end
    local index = 0
    for number in expected:gmatch("[^,]+") do
        index = index + 1
        if math.abs(tonumber(number) - numbers[index]) > 1e-4 then return false end
    end
    return index == #numbers
end

local function setup(opts)
    opts = opts or {}
    local settings = {
        PerspectiveUpright = 0,
        PerspectiveVertical = 0,
        PerspectiveHorizontal = 0,
        PerspectiveRotate = 0,
        PerspectiveScale = 100,
        PerspectiveAspect = 0,
        PerspectiveX = 0,
        PerspectiveY = 0,
        UprightFourSegmentsCount = 0,
        CropLeft = 0,
        CropTop = 0,
        CropRight = 1,
        CropBottom = 1,
        CropAngle = 0,
        CropConstrainToWarp = 0,
        LensManualDistortionAmount = 0,
        LensProfileEnable = 0,
        Exposure2012 = 0.5,
    }
    for key, value in pairs(opts.settings or {}) do
        settings[key] = value
    end
    local world = { settings = settings, events = {}, files = {}, folders = {}, now = 0, module = "library" }
    local counts = { read = 0, render = 0, gate = 0 }
    world.counts = counts
    world.metadata = {
        id = "1",
        path = "/1.png",
        smartPreviewInfo = opts.smartPreviewInfo,
        orientation = opts.orientation or "AB",
        dimensions = { width = 1500, height = 1000 },
        __aiSettings = opts.ai,
    }
    local photo = helper.fakePhoto(world.metadata)
    local other = helper.fakePhoto({ id = "2", path = "/2.png" })
    local catalog = helper.fakeCatalog({ photos = { photo, other } })
    local active, selection = other, { other }
    function world.switch()
        active, selection = other, { other }
    end
    local function record(event) world.events[#world.events + 1] = event end
    local function happen(kind)
        counts[kind] = counts[kind] + 1
        local hook = opts[kind .. counts[kind]]
        if hook then return hook(world) end
    end

    world.catalog, world.photo, world.other = catalog, photo, other
    local switchAfterCheck = false
    function world.switchAfterChecks() switchAfterCheck = true end
    catalog.getTargetPhoto = function()
        catalog.markQuery()
        local current = active
        if switchAfterCheck then
            switchAfterCheck = false
            world.switch()
        end
        return current
    end
    catalog.getTargetPhotos = function() return selection end
    catalog.setSelectedPhotos = function(_, chosen, photos)
        active, selection = chosen, photos
    end
    catalog.getActiveSources = function() return { "collection" } end
    catalog.setActiveSources = function() end
    local openGate = catalog.withWriteAccessDo
    catalog.withWriteAccessDo = function(...)
        happen("gate")
        return openGate(...)
    end

    local saved = { at = -math.huge, previous = settings }
    local pending, landing
    local function land()
        if landing and world.now >= landing.at then
            world.settings, landing = landing.settings, nil
        end
    end
    local function developState()
        land()
        if world.now - saved.at < DEVELOP_LOADS_SECONDS then return copied(saved.previous) end
        return copied(world.settings)
    end

    photo.getDevelopSettings = function()
        land()
        local read = copied(world.settings)
        happen("read")
        return read
    end
    photo.applyDevelopSettings = function(_, written, title)
        land()
        record({ apply = copied(written), title = title })
        saved = { at = world.now, previous = copied(world.settings) }
        for key, value in pairs(written) do
            world.settings[key] = value
        end
        for key in pairs(copied(world.settings)) do
            local index = tostring(key):match("^UprightFourSegments_(%d+)$")
            if index and tonumber(index) >= world.settings.UprightFourSegmentsCount then world.settings[key] = nil end
        end
        counts.apply = (counts.apply or 0) + 1
        local hook = opts["apply" .. counts.apply]
        if hook then hook(world) end
    end

    local function compute(develop)
        develop.PerspectiveUpright = 5
        develop.PerspectiveVertical = 0
        develop.UprightTransform_5 = COMPUTED
        if develop.CropAngle ~= 0 then
            for key, value in pairs(opts.unturned) do
                develop[key] = value
            end
            develop.CropAngle = 0
        end
        if opts.afterCompute then opts.afterCompute(develop) end
    end

    helper.installImport({
        LrApplication = { activeCatalog = function() return catalog end },
        LrApplicationView = {
            getCurrentModuleName = function() return world.module end,
            switchToModule = function(name) world.module = name end,
        },
        LrDate = { currentTime = function() return world.now end },
        LrDevelopController = {
            stopTracking = function()
                if pending then
                    landing = { at = world.now + CONTROLLER_LANDS_SECONDS, settings = pending }
                    pending = nil
                end
            end,
            setValue = function(name, value)
                record({ set = name, value = value, active = active == photo })
                if opts.setValueRaises and value == 5 then
                    if opts.setValueRaises == "switched" then world.switch() end
                    error("Lightroom could not set it", 0)
                end
                local develop = developState()
                if value == 5 then
                    compute(develop)
                else
                    develop[name] = value
                end
                pending = develop
            end,
        },
        LrFileUtils = {
            exists = function(path)
                if path == "/1.png" and not opts.offline then return "file" end
                if path == "/tmp" or world.folders[path] then return "directory" end
                return world.files[path] and "file" or false
            end,
            files = function(directory)
                local path = next(world.files)
                return function()
                    local found = path and path:sub(1, #directory + 1) == directory .. "/" and path or nil
                    path = nil
                    return found
                end
            end,
            directoryEntries = function()
                return function() end
            end,
            delete = function(path)
                if opts.deleteFails then return end
                world.files[path], world.folders[path] = nil, nil
            end,
            createAllDirectories = function(path)
                world.folders[path] = true
                return true, true
            end,
            readFile = function(path) return world.files[path] end,
        },
        LrPathUtils = {
            parent = function(path) return path:match("^(.+)/[^/]+$") end,
            child = function(directory, name) return directory .. "/" .. name end,
            leafName = function(path) return path:match("[^/]+$") end,
            getStandardFilePath = function() return "/tmp" end,
        },
        LrTasks = {
            pcall = pcall,
            sleep = function(seconds) world.now = world.now + seconds end,
        },
        LrExportSession = function(session)
            return {
                doExportOnCurrentTask = function()
                    record({ export = session.exportSettings.LR_size_maxWidth, photos = session.photosToExport })
                end,
                renditions = function()
                    local index = 0
                    return function()
                        index = index + 1
                        local rendered = session.photosToExport[index]
                        if not rendered then return nil end
                        local path = session.exportSettings.LR_export_destinationPathPrefix
                            .. "/"
                            .. rendered.localIdentifier
                            .. ".jpg"
                        return index,
                            {
                                photo = rendered,
                                waitForRender = function()
                                    land()
                                    local s = rendered == photo and world.settings or rendered:getDevelopSettings()
                                    local image = opts.sameImage and "image"
                                        or table.concat({
                                            tostring(s.PerspectiveUpright),
                                            tostring(s.UprightTransform_5),
                                            tostring(s.PerspectiveVertical),
                                            tostring(s.CropAngle),
                                        }, ";")
                                    local content = jpeg("rendition " .. counts.render, image)
                                    local answer = happen("render")
                                    local problem = answer and answer.failed or helper.aiUpdatesCancelled(rendered)
                                    if problem then return false, problem end
                                    world.files[path] = answer and answer.content or content
                                    return true, path
                                end,
                            }
                    end
                end,
            }
        end,
    })
    for _, name in ipairs({
        "develop/DevelopSession",
        "catalog/PhotoSources",
        "develop/DevelopReadBack",
        "develop/ImageFrame",
        "export/ExportPresets",
        "export/HandlerExport",
        "develop/HandlerGuidedUpright",
    }) do
        package.loaded[name] = nil
    end
    local context = helper.requestContext(opts.budget or 300, { title = "apply_guided_upright" })
    world.context = context
    function world.call(guides)
        return helper.outcomeOf(
            function()
                return require("develop/HandlerGuidedUpright").apply(
                    { photo_ids = { "1" }, guides = guides or FACADE_GUIDES },
                    context
                )
            end,
            context
        )
    end
    return world
end

local function geometryEvents(world)
    local found = {}
    for _, event in ipairs(world.events) do
        if not event.export then found[#found + 1] = event end
    end
    return found
end

local function contains(text, part)
    assert.is_truthy(tostring(text):find(part, 1, true), "expected '" .. part .. "' in: " .. tostring(text))
end

local function lacks(text, part)
    assert.is_nil(tostring(text):find(part, 1, true), "unexpected '" .. part .. "' in: " .. tostring(text))
end

local AUTO = {
    PerspectiveUpright = 1,
    PerspectiveVertical = -20,
    UprightTransform_5 = IDENTITY,
}

describe("HandlerGuidedUpright.apply", function()
    it("confirms the change with Smart Preview renders and warns once", function()
        local world = setup({ offline = true, smartPreviewInfo = { smartPreviewPath = "/previews/1.dng" } })
        local class, reply = world.call()
        assert.are.equal("answered", class, tostring(reply))
        assert.are.equal("1", reply.data.photo_id)
        assert.are.same(
            { "Photo 1: Guided Upright confirmation rendered from a Smart Preview (original missing)" },
            reply.warnings
        )
    end)

    it("guided_upright_applies_guides_then_mode: writes the guides once, then the mode on the active photo", function()
        local world = setup()

        local class, reply = world.call()

        assert.are.equal("answered", class)
        local events = world.events
        assert.are.equal(4, #events)
        assert.are.equal(864, events[1].export)
        assert.are.equal(2, events[2].apply.UprightFourSegmentsCount)
        assert.are.equal("0.264700000,0.120000000,0.225900000,0.880000000", events[2].apply.UprightFourSegments_0)
        assert.is_nil(events[2].apply.PerspectiveUpright)
        assert.are.same({ set = "PerspectiveUpright", value = 5, active = true }, events[3])
        assert.are.equal(864, events[4].export)
        for _, event in ipairs({ events[1], events[4] }) do
            assert.are.equal(1, #event.photos)
            assert.are.equal(world.photo, event.photos[1])
        end
        assert.are.same({ photo_id = "1" }, { photo_id = reply.data.photo_id })
        assert.are.equal(COMPUTED, reply.data.upright_transform)
        assert.are.same(
            { "0.264700000,0.120000000,0.225900000,0.880000000", "0.736400000,0.120000000,0.775300000,0.880000000" },
            reply.data.stored_guides
        )
        assert.are.same({ CropLeft = 0, CropTop = 0, CropRight = 1, CropBottom = 1, CropAngle = 0 }, reply.data.crop)
        assert.is_nil(reply.data.reset)
        assert.are.same({ "one Export history step", "the exported mark" }, reply.data.left_on_photo)
        assert.are.equal(2, reply.data.exports)
        assert.is_nil(reply.warnings)
        assert.are.same({}, world.files)
    end)

    local TURNED = {
        CropLeft = 0.096621,
        CropTop = 0.015421,
        CropRight = 0.903379,
        CropBottom = 0.984579,
        CropAngle = 5,
    }
    local UNTURNED = { CropLeft = 0.07, CropTop = 0.07, CropRight = 0.93, CropBottom = 0.93 }

    for _, case in ipairs({
        { state = "no orientation or crop", guides = FACADE_GUIDES, stored = FACADE_STORED },
        {
            state = "rotate-left",
            orientation = "DA",
            guides = {
                { start = { x = 0.12, y = 0.2636 }, ["end"] = { x = 0.88, y = 0.2247 } },
                { start = { x = 0.12, y = 0.7353 }, ["end"] = { x = 0.88, y = 0.7741 } },
            },
            stored = {
                "0.736422152,0.120077244,0.775289567,0.879922874",
                "0.264736180,0.120077244,0.225868726,0.879922874",
            },
        },
        {
            state = "the crop turned by 5 degrees",
            settings = TURNED,
            guides = {
                { start = { x = 0.2013, y = 0.12 }, ["end"] = { x = 0.2084, y = 0.88 } },
                { start = { x = 0.2013, y = 0.12 }, ["end"] = { x = 0.2084, y = 0.88 } },
            },
            stored = {
                "0.263096375,0.140862245,0.231153019,0.792766588",
                "0.263096375,0.140862245,0.231153019,0.792766588",
            },
            reset = { { key = "CropAngle", was = 5, now = 0 } },
            crop = { CropLeft = 0.07, CropTop = 0.07, CropRight = 0.93, CropBottom = 0.93, CropAngle = 0 },
        },
        {
            state = "the same rectangle at angle 0",
            settings = UNTURNED,
            guides = {
                { start = { x = 0.759, y = 0.12 }, ["end"] = { x = 0.8419, y = 0.88 } },
                { start = { x = 0.759, y = 0.12 }, ["end"] = { x = 0.8419, y = 0.88 } },
            },
            stored = {
                "0.722711777,0.173200015,0.794015004,0.826799985",
                "0.722711777,0.173200015,0.794015004,0.826799985",
            },
        },
    }) do
        it("guided_upright_stores_measured_guides: as Lightroom stored them for " .. case.state, function()
            local world = setup({
                orientation = case.orientation,
                settings = case.settings,
                unturned = UNTURNED,
            })

            local class, reply = world.call(case.guides)

            assert.are.equal("answered", class)
            assert.are.equal(#case.stored, #(reply.data.stored_guides or {}))
            for index, expected in ipairs(case.stored) do
                local written = geometryEvents(world)[1].apply["UprightFourSegments_" .. (index - 1)]
                assert.is_true(near(expected, written), written)
            end
            assert.are.same(case.reset, reply.data.reset)
            if case.crop then assert.are.same(case.crop, reply.data.crop) end
        end)
    end

    it("guided_upright_names_vertical_reset: succeeds under Auto and names the reset and the warp", function()
        local world = setup({ settings = AUTO })

        local class, reply = world.call()

        assert.are.equal("answered", class)
        assert.are.same({ { key = "PerspectiveVertical", was = -20, now = 0 } }, reply.data.reset)
        assert.are.equal(1, #reply.warnings)
        contains(reply.warnings[1], "PerspectiveUpright 1, PerspectiveVertical -20")
    end)

    for _, case in ipairs({
        { "LensManualDistortionAmount", { LensManualDistortionAmount = 60 } },
        { "LensProfileDistortionScale", { LensProfileEnable = 1, LensProfileDistortionScale = 100 } },
        { "LensProfileDistortionScale", { LensProfileEnable = 1 }, "not stored" },
        { "PerspectiveHorizontal", { PerspectiveHorizontal = 10 } },
        { "PerspectiveRotate", { PerspectiveRotate = -1.5 } },
        { "PerspectiveScale", { PerspectiveScale = 90 } },
        { "PerspectiveAspect", { PerspectiveAspect = 5 } },
        { "PerspectiveX", { PerspectiveX = 0.1 } },
        { "PerspectiveY", { PerspectiveY = -0.1 } },
        { "CropConstrainToWarp", { CropConstrainToWarp = 1 } },
        { "CropConstrainToWarp", { CropConstrainToWarp = true } },
    }) do
        local key, settings, also = case[1], case[2], case[3]
        local how = also and (key .. " " .. also) or (key .. " " .. tostring(settings[key]))
        it("guided_upright_refuses_unmapped_geometry: refuses " .. how .. " before writing", function()
            local world = setup({ settings = settings })

            local class, problem = world.call()

            assert.are.equal("failed", class)
            contains(problem, key)
            if also then contains(problem, also) end
            assert.are.same({}, world.events)
        end)
    end

    it("guided_upright_admits_neutral_geometry: takes absent keys and a profile without distortion", function()
        local world = setup({
            settings = { LensProfileEnable = 1, LensProfileDistortionScale = 0, CropConstrainToWarp = false },
        })
        for _, key in ipairs({ "PerspectiveX", "PerspectiveScale", "LensManualDistortionAmount" }) do
            world.settings[key] = nil
        end

        local class = world.call()

        assert.are.equal("answered", class)
    end)

    it("guided_upright_rechecks_in_the_gate: refuses a setting the user changed during the first rendition", function()
        local world = setup({ render1 = function(w) w.settings.PerspectiveScale = 90 end })

        local class, problem = world.call()

        assert.are.equal("unknown", class)
        contains(problem, "PerspectiveScale 90")
        assert.are.equal(EXPORT, problem:match("written before this stopped: (.*)$"))
        assert.are.same({}, geometryEvents(world))
    end)

    for _, case in ipairs({
        { "UprightTransform_5 is absent", { afterCompute = function(s) s.UprightTransform_5 = nil end } },
        { "UprightTransform_5 is the identity", { afterCompute = function(s) s.UprightTransform_5 = IDENTITY end } },
        { "PerspectiveUpright", { afterCompute = function(s) s.PerspectiveUpright = 4 end } },
        { "UprightFourSegmentsCount", { afterCompute = function(s) s.UprightFourSegmentsCount = 1 end } },
        {
            "UprightFourSegments_1",
            { afterCompute = function(s) s.UprightFourSegments_1 = "0.7366,0.12,0.7753,0.88" end },
        },
        { "is not nine numbers", { afterCompute = function(s) s.UprightTransform_5 = "" end } },
        { "is not nine numbers", { afterCompute = function(s) s.UprightTransform_5 = "1,0,0" end } },
        { "is not nine numbers", { afterCompute = function(s) s.UprightTransform_5 = "nan,0,0,0,2,0,0,0,1" end } },
        { "is not nine numbers", { afterCompute = function(s) s.UprightTransform_5 = "inf,0,0,0,2,0,0,0,1" end } },
        {
            "UprightTransform_5 is the identity",
            { afterCompute = function(s) s.UprightTransform_5 = "1.000000001,0,0,0,1,0,0,0,1" end },
        },
        {
            "UprightFourSegments_0",
            { afterCompute = function(s) s.UprightFourSegments_0 = "0.2647,word,0.12,0.2259,0.88" end },
        },
        {
            "UprightFourSegments_0",
            { afterCompute = function(s) s.UprightFourSegments_0 = "nan,0.12,0.2259,0.88" end },
        },
        { "the rendered image did not change", { sameImage = true } },
        {
            "cannot be compared",
            { render2 = function() return { content = "XX" .. jpeg("start", "other"):sub(3) } end },
        },
        { "cannot be compared", { render2 = function() return { content = "not a JPEG" } end } },
        {
            "cannot be compared",
            { render2 = function() return { content = jpeg("cut", "image"):sub(1, -3) } end },
        },
        { "no space left", { render2 = function() return { failed = "no space left" } end } },
        { "Lightroom could not set it", { setValueRaises = true } },
    }) do
        local reason, opts = case[1], case[2]
        it("guided_upright_restores_previous_geometry: when " .. reason, function()
            opts.settings = AUTO
            local world = setup(opts)
            local before = copied(world.settings)

            local class, problem = world.call()

            assert.are.equal("unknown", class)
            contains(problem, reason)
            contains(problem, "the previous geometry was restored and read back")
            lacks(problem, "/tmp/")
            local events = geometryEvents(world)
            assert.are.equal(4, #events)
            contains(
                problem,
                "written before this stopped: "
                    .. table.concat({ EXPORT, events[1].title, "setValue", events[4].title }, ", ")
            )
            assert.are.same({ set = "PerspectiveUpright", value = 1, active = true }, events[3])
            assert.are.same({
                title = events[4].title,
                apply = {
                    PerspectiveVertical = -20,
                    PerspectiveHorizontal = 0,
                    PerspectiveRotate = 0,
                    PerspectiveScale = 100,
                    PerspectiveAspect = 0,
                    PerspectiveX = 0,
                    PerspectiveY = 0,
                    CropLeft = 0,
                    CropTop = 0,
                    CropRight = 1,
                    CropBottom = 1,
                    CropAngle = 0,
                    UprightFourSegmentsCount = 0,
                },
            }, events[4])
            local leftover = world.settings.UprightTransform_5
            if leftover ~= nil and leftover ~= before.UprightTransform_5 then
                contains(problem, "UprightTransform_5 keeps the value this call left, inactive")
            else
                lacks(problem, "inactive")
            end
            before.UprightTransform_5, world.settings.UprightTransform_5 = nil, nil
            assert.are.same(before, world.settings)
            assert.are.same({}, world.files)
        end)
    end

    it("guided_upright_restores_the_gate_read: puts back an edit made during the first rendition", function()
        local world = setup({
            sameImage = true,
            render1 = function(w)
                w.settings.PerspectiveUpright, w.settings.PerspectiveVertical = 1, -20
            end,
        })

        local class, problem = world.call()

        assert.are.equal("unknown", class)
        contains(problem, "the previous geometry was restored and read back")
        local events = geometryEvents(world)
        assert.are.equal(1, events[3].value)
        assert.are.equal(-20, events[4].apply.PerspectiveVertical)
        assert.are.equal(1, world.settings.PerspectiveUpright)
        assert.are.equal(-20, world.settings.PerspectiveVertical)
    end)

    it("requires dynamic geometry in the gate before sending guides", function()
        local world = setup({ render1 = function(w) w.settings.PerspectiveFuture = -999999 end })
        local _, problem = world.call()
        assert.are.same({}, geometryEvents(world))
        contains(problem, "PerspectiveFuture")
    end)

    it("guided_upright_restores_held_keys_only: puts back the turned crop and writes no default", function()
        local world = setup({ sameImage = true, settings = TURNED, unturned = UNTURNED })
        world.settings.PerspectiveX = nil
        world.settings.IncrementalTint, world.settings.IncrementalTemperature = -999999, -999999

        local _, problem = world.call()

        contains(problem, "the previous geometry was restored and read back")
        local written = geometryEvents(world)[4].apply
        assert.is_nil(written.PerspectiveX)
        assert.is_nil(written.IncrementalTint)
        assert.is_nil(written.IncrementalTemperature)
        for key, value in pairs(TURNED) do
            assert.are.equal(value, written[key])
            assert.are.equal(value, world.settings[key])
        end
    end)

    it("guided_upright_reports_unconfirmed_restore: names the geometry that reads differently", function()
        local world = setup({
            sameImage = true,
            settings = AUTO,
            apply2 = function(w) w.settings.UprightVersion = 151388160 end,
        })

        local class, problem = world.call()

        assert.are.equal("unknown", class)
        contains(problem, "the previous geometry was not confirmed")
        contains(problem, "UprightVersion (was absent, now 151388160)")
        contains(problem, "read the photo before retrying")
    end)

    it("guided_upright_restore_compares_crop: names a crop key that reads differently", function()
        local world = setup({ sameImage = true, apply2 = function(w) w.settings.CropTop = 0.2 end })

        local class, problem = world.call()

        assert.are.equal("unknown", class)
        contains(problem, "the previous geometry was not confirmed")
        contains(problem, "CropTop (was 0, now 0.2)")
    end)

    it("guided_upright_counts_header_data: takes changed quantisation tables as a changed image", function()
        local world = setup({
            sameImage = true,
            render2 = function() return { content = jpeg("after", "image", "other tables") } end,
        })

        local class = world.call()

        assert.are.equal("answered", class)
    end)

    it("guided_upright_switch_writes_no_guides: stores nothing after a switch in the first rendition", function()
        local world = setup({ render1 = function(w) w.switch() end })

        local class, problem = world.call()

        assert.are.equal("unknown", class)
        contains(problem, "another photo became active before the guides were written")
        lacks(problem, "the guides stay stored")
        assert.are.equal(EXPORT, problem:match("written before this stopped: (.*)$"))
        assert.are.same({}, geometryEvents(world))
    end)

    for _, case in ipairs({
        { "a full success", "answered", 1, {} },
        { "a full restore", "unknown", 2, { sameImage = true } },
    }) do
        local what, outcome, gates, opts = case[1], case[2], case[3], case[4]
        it("guided_upright_asks_for_the_active_photo_outside_gates: during " .. what, function()
            local world = setup(opts)

            local class = world.call()

            assert.are.equal(outcome, class)
            assert.are.equal(gates, world.counts.gate)
            assert.is_false(world.catalog.getQueriedInsideWriteAccess())
        end)
    end

    for _, case in ipairs({
        { "crop", function(w) w.settings.CropLeft = 0.2 end },
        { "orientation", function(w) w.metadata.orientation = "DA" end },
    }) do
        local what, change = case[1], case[2]
        it("guided_upright_refuses_a_moved_frame: stops when the " .. what .. " changes before the write", function()
            local world = setup({ render1 = change })

            local class, problem = world.call()

            assert.are.equal("unknown", class)
            contains(problem, "crop or orientation changed")
            contains(problem, "fresh preview")
            assert.are.equal(EXPORT, problem:match("written before this stopped: (.*)$"))
            assert.are.same({}, geometryEvents(world))
        end)
    end

    for _, case in ipairs({
        { "before the first rendition", "failed", 0, 0, {} },
        { "before the time check", "unknown", 1, 0, { render1 = function(w) w.context.cancelled = true end } },
        { "while the guide gate waits", "unknown", 1, 1, { gate1 = function(w) w.context.cancelled = true end } },
    }) do
        local when, outcome, exports, gates, opts = case[1], case[2], case[3], case[4], case[5]
        it("guided_upright_cancel_writes_no_guides: stops when cancelled " .. when, function()
            local world = setup(opts)
            world.context.cancelled = exports == 0

            local class, problem = world.call()

            assert.are.equal(outcome, class)
            contains(problem, "cancelled")
            assert.are.equal(exports, #world.events)
            assert.are.equal(gates, world.counts.gate)
            assert.are.same({}, geometryEvents(world))
        end)
    end

    it(
        "guided_upright_restores_after_cancel: a cancel once the guides are written sends no mode and restores them",
        function()
            local world = setup({ apply1 = function(w) w.context.cancelled = true end })

            local class, problem = world.call()

            assert.are.equal("unknown", class)
            contains(problem, "the call was cancelled before writing setValue")
            contains(problem, "the previous geometry was restored")
        end
    )

    it(
        "guided_upright_keeps_guides_at_the_deadline: no mode and no restore once the time ends after the guides",
        function()
            local world = setup({ apply1 = function(w) w.now = w.now + 300 end })

            local class, problem = world.call()

            assert.are.equal("unknown", class)
            contains(problem, "the call's time ran out before writing setValue")
            contains(problem, "too little time is left to restore it (restore writes made: none)")
            assert.are.equal(2, world.settings.UprightFourSegmentsCount)
            assert.are.equal(1, #geometryEvents(world))
        end
    )

    for _, case in ipairs({
        { name = "successful", class = "answered" },
        { name = "failed", class = "unknown", sameImage = true },
        { name = "file removal refused", class = "answered", deleteFails = true },
    }) do
        it("hands both render directories to the server on a " .. case.name .. " Guided Upright call", function()
            local world = setup({ deleteFails = case.deleteFails, sameImage = case.sameImage })
            local class, reply, folders = world.call()
            assert.are.equal(case.class, class)
            if case.sameImage then
                contains(reply, "the rendered image did not change")
                contains(reply, "written before this stopped: Export photo 1")
                lacks(reply, "/tmp/lightroom-agent-detail")
            else
                assert.is_nil(reply.warnings)
            end
            assert.is_true(world.folders["/tmp/lightroom-agent-detail"])
            assert.are.same({
                "/tmp/lightroom-agent-detail/600-1",
                "/tmp/lightroom-agent-detail/4100-2",
            }, folders)
            for _, folder in ipairs(folders) do
                assert.is_true(world.folders[folder])
            end
            if not case.deleteFails then assert.are.same({}, world.files) end
        end)
    end

    it("guided_upright_takes_the_export_lock_first: names the export when both are held", function()
        local world = setup()
        local DevelopSession, HandlerExport = require "develop/DevelopSession", require "export/HandlerExport"
        local class, problem

        HandlerExport.withExportLock("export_photos", function()
            DevelopSession.run(helper.requestContext(nil, { title = "apply_denoise" }), nil, nil, function()
                class, problem = world.call()
            end)
        end)

        assert.are.equal("failed", class)
        contains(problem, "export_photos is already running")
    end)

    local PREVIOUS_GUIDED = {
        PerspectiveUpright = 5,
        UprightFourSegmentsCount = 2,
        UprightFourSegments_0 = "0.3,0.1,0.3,0.9",
        UprightFourSegments_1 = "0.7,0.1,0.7,0.9",
        UprightTransform_5 = "1.1,0,0,0,1.1,0,0,0,1",
    }

    it("guided_upright_restores_previous_guides: compares the active matrix of a photo already in Guided", function()
        local world = setup({ sameImage = true, settings = PREVIOUS_GUIDED })

        local class, problem = world.call()

        assert.are.equal("unknown", class)
        local events = geometryEvents(world)
        assert.are.same({ set = "PerspectiveUpright", value = 5, active = true }, events[3])
        for _, key in ipairs({ "UprightFourSegmentsCount", "UprightFourSegments_0", "UprightFourSegments_1" }) do
            assert.are.equal(PREVIOUS_GUIDED[key], events[4].apply[key])
        end
        contains(problem, "the previous geometry was not confirmed")
        contains(problem, "UprightTransform_5 (was ")
        lacks(problem, "inactive")
    end)

    local HELD_GUIDED = {
        PerspectiveUpright = 5,
        UprightFourSegmentsCount = 2,
        UprightFourSegments_0 = FACADE_STORED[1],
        UprightFourSegments_1 = FACADE_STORED[2],
        UprightTransform_5 = COMPUTED,
    }

    it("guided_upright_reapplies_held_guides: answers done with a warning and restores nothing", function()
        local world = setup({ settings = HELD_GUIDED })

        local class, reply = world.call()

        assert.are.equal("answered", class, tostring(reply))
        assert.are.equal(COMPUTED, reply.data.upright_transform)
        assert.are.equal(
            "Photo 1 already held these guides under Guided Upright, so its rendered image is unchanged",
            reply.warnings[#reply.warnings]
        )
        local events = geometryEvents(world)
        assert.are.equal(2, #events)
        assert.are.same({ set = "PerspectiveUpright", value = 5, active = true }, events[2])
    end)

    for _, case in ipairs({
        { "the guides differ", { UprightFourSegments_1 = "0.7,0.1,0.7,0.9" } },
        { "the mode was Auto", { PerspectiveUpright = 1 } },
        { "the matrix was another", { UprightTransform_5 = "1.1,0,0,0,1.1,0,0,0,1" } },
    }) do
        it("guided_upright_unchanged_image_after_a_change: stays unknown when " .. case[1], function()
            local settings = copied(HELD_GUIDED)
            for key, value in pairs(case[2]) do
                settings[key] = value
            end
            local world = setup({ sameImage = true, settings = settings })

            local class, problem = world.call()

            assert.are.equal("unknown", class)
            contains(problem, "the rendered image did not change")
            assert.are.equal(4, #geometryEvents(world))
        end)
    end

    for _, case in ipairs({
        { "as they are written", { apply1 = function(w) w.switch() end } },
        { "while their gate waits", { gate1 = function(w) w.switch() end } },
    }) do
        local when, opts = case[1], case[2]
        it("guided_upright_switch_before_mode: leaves the guides stored after a switch " .. when, function()
            local world = setup(opts)

            local class, problem = world.call()

            assert.are.equal("unknown", class)
            local events = geometryEvents(world)
            assert.are.equal(1, #events)
            assert.are.equal(2, world.settings.UprightFourSegmentsCount)
            assert.are.equal(0, world.settings.PerspectiveUpright)
            assert.is_nil(world.other:getRawMetadata("__appliedSettings"))
            contains(problem, "another photo became active before setValue")
            contains(problem, "the guides stay stored and the Upright mode is unchanged")
            contains(problem, "read the photo before retrying")
            assert.are.equal(EXPORT .. ", " .. events[1].title, problem:match("written before this stopped: (.*)$"))
        end)
    end

    for _, case in ipairs({
        { "the settings read-back", { read3 = function(w) w.switch() end } },
        { "the second rendition", { render2 = function(w) w.switch() end } },
        {
            "a second rendition that fails",
            {
                render2 = function(w)
                    w.switch()
                    return { failed = "no space left" }
                end,
            },
        },
    }) do
        local when, opts = case[1], case[2]
        it("guided_upright_switch_starts_no_restore: during " .. when, function()
            opts.sameImage = true
            local world = setup(opts)

            local class, problem = world.call()

            assert.are.equal("unknown", class)
            assert.are.equal(2, #geometryEvents(world))
            contains(problem, "another photo became active")
            contains(problem, "the previous geometry was not restored")
            contains(problem, "read the photo before retrying")
            assert.are.same({}, world.files)
        end)
    end

    for _, case in ipairs({
        { "before its first write", 2, {}, { setValueRaises = "switched" } },
        { "between its writes", 3, { "setValue" }, { read4 = function(w) w.switch() end } },
        { "just before its settings write", 3, { "setValue" }, { read4 = function(w) w.switchAfterChecks() end } },
        { "while its gate waits", 4, { "setValue", "title" }, { gate2 = function(w) w.switch() end } },
        { "in its final read", 4, { "setValue", "title" }, { read5 = function(w) w.switch() end } },
    }) do
        local when, writes, made, opts = case[1], case[2], case[3], case[4]
        it("guided_upright_switch_stops_the_restore: " .. when, function()
            opts.sameImage = true
            local world = setup(opts)

            local class, problem = world.call()

            assert.are.equal("unknown", class)
            assert.are.equal(writes, #geometryEvents(world))
            assert.is_nil(world.other:getRawMetadata("__appliedSettings"))
            contains(problem, "the previous geometry was not confirmed: another photo became active")
            for index, write in ipairs(made) do
                if write == "title" then made[index] = geometryEvents(world)[4].title end
            end
            contains(problem, "restore writes made: " .. (#made > 0 and table.concat(made, ", ") or "none") .. ")")
        end)
    end

    it("guided_upright_keeps_time_to_restore: writes no geometry when the rest would not fit", function()
        local world = setup({ render1 = function(w) w.now = w.now + 210 end })

        local class, problem = world.call()

        assert.are.equal("unknown", class)
        contains(problem, "written before this stopped: " .. EXPORT)
        assert.are.same({}, geometryEvents(world))
        assert.are.same({}, world.files)
    end)

    for _, case in ipairs({
        { "refuses with nothing written when the rest would not fit", 90, "failed", 0 },
        { "goes on when the rest still fits", 110, "answered", 2 },
    }) do
        local what, budget, outcome, exports = case[1], case[2], case[3], case[4]
        it("guided_upright_checks_the_time_before_exporting: " .. what, function()
            local world = setup({ budget = budget })

            local class, answer = world.call()

            assert.are.equal(outcome, class)
            if exports == 0 then
                contains(answer, "too little time is left")
                assert.are.same({}, world.context.ledger:live())
                assert.are.same({}, geometryEvents(world))
            end
            assert.are.equal(exports, world.counts.render)
        end)
    end

    it("guided_upright_starts_no_late_restore: leaves the write when the restore no longer fits", function()
        local world = setup({ sameImage = true, render2 = function(w) w.now = w.now + 280 end })

        local class, problem = world.call()

        assert.are.equal("unknown", class)
        assert.are.equal(2, #geometryEvents(world))
        contains(problem, "the previous geometry was not confirmed")
        contains(problem, "restore writes made: none")
    end)

    for _, case in ipairs({
        { "fails", "no space left", { failed = "no space left" } },
        { "cannot be parsed", "cannot be compared", { content = "\255\216\255" } },
    }) do
        local how, reason, answer = case[1], case[2], case[3]
        it("guided_upright_needs_a_first_rendition: writes no geometry when it " .. how, function()
            local world = setup({ render1 = function() return answer end })

            local class, problem = world.call()

            assert.are.equal("unknown", class)
            contains(problem, reason)
            assert.are.same({}, geometryEvents(world))
            assert.are.same({}, world.files)
        end)
    end

    local OUTDATED = "AI settings are out of date"

    it("guided_upright_refuses_outdated_ai_settings: fails before its first rendition, with nothing written", function()
        local ai = { stale = true }
        local world = setup({ ai = ai, deleteFails = true })

        local class, problem = world.call()

        assert.are.equal("failed", class)
        contains(problem, OUTDATED)
        contains(problem, "update_ai_settings")
        assert.are.same({}, world.events)
        assert.are.same({}, world.context.ledger:live())
        for folder in pairs(world.folders) do
            lacks(folder, "/tmp/lightroom-agent-detail/")
        end
        assert.are.equal("library", world.module)
        assert.are.equal(1, ai.asked)
    end)

    it("guided_upright_restores_when_ai_settings_go_out_of_date: refuses its second rendition", function()
        local ai = { stale = false }
        local world = setup({ ai = ai, afterCompute = function() ai.stale = true end })

        local class, problem = world.call()

        assert.are.equal("unknown", class)
        contains(problem, OUTDATED)
        contains(problem, "the previous geometry was restored and read back")
        local events = geometryEvents(world)
        assert.are.equal(4, #events)
        assert.are.equal(5, #world.events)
        assert.are.equal(1, world.counts.render)
        assert.are.equal(
            table.concat({ EXPORT, events[1].title, "setValue", events[4].title }, ", "),
            problem:match("written before this stopped: (.*)$")
        )
        assert.are.equal(0, world.settings.PerspectiveUpright)
        assert.are.equal(2, ai.asked)
    end)

    it("guided_upright_starts_no_late_restore: names outdated AI settings when the restore no longer fits", function()
        local ai = { stale = false }
        local world = setup({
            ai = ai,
            afterCompute = function() ai.stale = true end,
            read3 = function(w) w.now = w.now + 280 end,
        })

        local class, problem = world.call()

        assert.are.equal("unknown", class)
        contains(problem, OUTDATED)
        contains(problem, "restore writes made: none")
        assert.are.equal(2, #geometryEvents(world))
        assert.are.equal(1, world.counts.render)
    end)

    it("guided_upright_switch_starts_no_restore: when another photo opens during the second AI check", function()
        local world
        local ai = { stale = false }
        ai.onAsk = function()
            if ai.asked == 2 then
                ai.stale = true
                world.switch()
            end
        end
        world = setup({ ai = ai })

        local class, problem = world.call()

        assert.are.equal("unknown", class)
        contains(problem, "another photo became active")
        contains(problem, "the previous geometry was not restored")
        assert.are.equal(2, #geometryEvents(world))
        assert.are.equal(1, world.counts.render)
    end)

    it("guided_upright_warns_of_unreadable_ai_state: goes on and names the cause for each rendition", function()
        local world = setup({ ai = { answer = function() error("the query failed", 0) end } })

        local class, reply = world.call()

        assert.are.equal("answered", class)
        assert.are.equal(2, #(reply.warnings or {}))
        for _, warning in ipairs(reply.warnings) do
            contains(warning, "the query failed")
        end
        assert.are.equal(2, reply.data.exports)
    end)

    it("guided_upright_asks_for_ai_state_outside_gates: asks before each rendition", function()
        local world
        local ai = { stale = false, onAsk = function() world.catalog.markQuery() end }
        world = setup({ ai = ai })

        local class = world.call()

        assert.are.equal("answered", class)
        assert.are.equal(2, ai.asked)
        assert.is_false(world.catalog.getQueriedInsideReadAccess())
        assert.is_false(world.catalog.getQueriedInsideWriteAccess())
    end)

    it("guided_upright_refuses_a_busy_develop_session: with nothing written", function()
        local world = setup()
        local DevelopSession = require "develop/DevelopSession"
        local class, problem

        DevelopSession.run(helper.requestContext(nil, { title = "apply_denoise" }), nil, nil, function()
            class, problem = world.call()
        end)

        assert.are.equal("failed", class)
        contains(problem, "apply_denoise is already running")
        assert.are.same({}, world.events)
    end)
end)
