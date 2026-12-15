local helper = require "spec_helper"

local function deepCopy(value)
    if type(value) ~= "table" then return value end
    local result = {}
    for key, child in pairs(value) do
        result[key] = deepCopy(child)
    end
    return result
end

local function namesKey(text, key) return text ~= nil and text:find("%f[%w_]" .. key .. "%f[^%w_]") ~= nil end

local function fakePreset(name, opts)
    opts = opts or {}
    local minted = 0
    return {
        getName = function() return name end,
        getUuid = function() return opts.uuid or ("uuid-" .. name) end,
        getFile = function() return opts.file end,
        getSetting = function()
            local settings = deepCopy(opts.settings or {})
            for _, entry in
                ipairs(type(settings.MaskGroupBasedCorrections) == "table" and settings.MaskGroupBasedCorrections or {})
            do
                minted = minted + 1
                entry.CorrectionID = name .. "-read-" .. minted
            end
            return settings
        end,
    }
end

local LONG_CURVE = {
    0,
    0,
    13,
    15,
    27,
    31,
    40,
    46,
    54,
    61,
    67,
    76,
    81,
    91,
    94,
    105,
    107,
    119,
    121,
    133,
    134,
    146,
    148,
    160,
    161,
    172,
    174,
    186,
    188,
    199,
    201,
    212,
    214,
    226,
    228,
    238,
    241,
    249,
    255,
    255,
}

local AI_MASK_SETTINGS = {
    Exposure2012 = 1.0,
    MaskGroupBasedCorrections = {
        { CorrectionMasks = { { What = "Mask/Image", MaskSubType = 1 } } },
    },
}

local function fakeFolder(name, presets)
    return {
        getName = function() return name end,
        getDevelopPresets = function() return presets end,
    }
end

local function setup(opts)
    opts = opts or {}
    local catalog = helper.fakeCatalog({ photos = opts.photos or {}, writeAccessAborts = opts.writeAccessAborts })
    local pluginPresets = opts.pluginPresets or {}
    local files = opts.files or {}
    local contents = {}
    local copies = {}
    local function leafName(path) return path:match("([^/\\]+)$") or path end
    local function extension(path) return leafName(path):match("%.([^%.]+)$") or "" end
    _G._PLUGIN = { id = "io.github.fadeddexofan.lightroomagent" }
    helper.installImport({
        LrApplication = {
            activeCatalog = function() return catalog end,
            developPresetFolders = function() return opts.folders or {} end,
            getDevelopPresetsForPlugin = function() return pluginPresets end,
            addDevelopPresetForPlugin = function(_, name, settings)
                local preset = fakePreset(name, {
                    uuid = "plugin-" .. tostring(#pluginPresets + 1),
                    file = "/plugin/" .. name .. ".xmp",
                    settings = opts.savedPreset or settings,
                })
                table.insert(pluginPresets, preset)
                files[preset:getFile()] = "file"
                contents[preset:getFile()] = deepCopy(settings)
                return preset
            end,
        },
        LrFileUtils = {
            exists = function(path) return files[path] or false end,
            createAllDirectories = function(path)
                files[path] = "directory"
                return true
            end,
            copy = function(source, destination)
                if opts.copyFails or files[source] ~= "file" or files[destination] then return false, "copy refused" end
                files[destination] = "file"
                contents[destination] = deepCopy(contents[source])
                table.insert(copies, { source = source, destination = destination })
                return true
            end,
        },
        LrPathUtils = {
            leafName = leafName,
            extension = extension,
            parent = function(path) return path:match("^(.+)/[^/]+$") end,
            child = function(parent, child) return parent .. "/" .. child end,
            getStandardFilePath = function(name)
                assert(name == "home")
                return "/home/u"
            end,
        },
        LrApplicationView = opts.applicationView or {
            getCurrentModuleName = function() return "library" end,
            switchToModule = function() end,
        },
        LrDate = opts.date,
        LrDevelopController = opts.developController or {},
        LrSelection = opts.selection or { selectNone = function() end },
        LrStringUtils = opts.stringUtils or { lower = string.lower },
        LrTasks = opts.tasks or { sleep = function() end, pcall = pcall },
    })
    local Store = require "fake_mask_store"
    local function storedMasks(photo) return (photo:getDevelopSettings() or {}).MaskGroupBasedCorrections or {} end
    package.loaded["masks/GuardedMaskWrite"] = nil
    local realGuard = require "masks/GuardedMaskWrite"
    package.loaded["masks/GuardedMaskWrite"] = not opts.realGuard
            and (opts.guardedMaskWrite or {
                firstUnnamed = realGuard.firstUnnamed,
                formatProblems = realGuard.formatProblems,
                constructionProblems = realGuard.constructionProblems,
                constructionMismatches = realGuard.constructionMismatches,
                readBack = realGuard.readBack,
                withoutOwned = realGuard.withoutOwned,
                apply = function(context, _, photo, spec)
                    local reading = require("develop/DevelopReadBack").read(photo)
                    local previous = Store.clone(storedMasks(photo))
                    context.ledger:record(spec.description)
                    photo:applyDevelopSettings({
                        MaskGroupBasedCorrections = Store.clone(spec.build(Store.clone(previous))),
                    })
                    return { previous = previous, reading = reading }
                end,
                precheck = function() end,
                restore = function(context, _, photo, previous, mark)
                    photo:applyDevelopSettings({ MaskGroupBasedCorrections = Store.clone(previous) })
                    context.ledger:undone(mark)
                    return true
                end,
                readEntries = function(_, photo) return Store.clone(storedMasks(photo)) end,
            })
        or nil
    package.loaded["masks/AIMaskCompute"] = nil
    package.loaded["masks/MaskWriteAdmission"] = opts.maskWriteAdmission
        or { status = function() return {} end, requireAdmitted = function() end }
    package.loaded["masks/PresetMasks"] = nil
    package.loaded["develop/HandlerDevelop"] = nil
    package.loaded["develop/HandlerEnhance"] = nil
    package.loaded["catalog/CatalogWrite"] = nil
    package.loaded["develop/DevelopSession"] = nil
    package.loaded["develop/DevelopBatch"] = nil
    package.loaded["develop/DevelopReadBack"] = nil
    package.loaded["develop/LensProfile"] = nil
    package.loaded["develop/SettingsPaste"] = nil
    package.loaded["develop/WhiteBalance"] = nil
    return catalog,
        require "develop/HandlerDevelop",
        {
            pluginPresets = pluginPresets,
            copies = copies,
            contents = contents,
        }
end

describe("HandlerDevelop.listDevelopPresets", function()
    it("returns flat list with name + folder", function()
        local folders = {
            fakeFolder("User Presets", { fakePreset("Vibrant"), fakePreset("Moody") }),
            fakeFolder("Adobe Color", { fakePreset("Standard") }),
        }
        local _, Handler = setup({ folders = folders })

        local r = Handler.listDevelopPresets({})

        assert.are.equal(3, r.count)
        assert.are.equal(3, #r.presets)
        assert.are.equal("Vibrant", r.presets[1].name)
        assert.are.equal("User Presets", r.presets[1].folder)
        assert.are.equal("Standard", r.presets[3].name)
        assert.are.equal("Adobe Color", r.presets[3].folder)
    end)

    it("returns empty list when no folders", function()
        local _, Handler = setup({ folders = {} })
        local r = Handler.listDevelopPresets({})
        assert.are.equal(0, r.count)
        assert.are.same({}, r.presets)
    end)

    it("includes UUID, scope, and plugin-managed checkpoints", function()
        local visible = fakePreset("Visible", { uuid = "visible-1", file = "/user/Visible.xmp" })
        local checkpoint = fakePreset("Look-v2", { uuid = "plugin-1", file = "/plugin/Look-v2.xmp" })
        local _, Handler = setup({
            folders = { fakeFolder("User Presets", { visible }) },
            pluginPresets = { checkpoint },
        })

        local r = Handler.listDevelopPresets({})

        assert.are.equal(2, r.count)
        assert.are.equal("lightroom", r.presets[1].scope)
        assert.are.equal("visible-1", r.presets[1].uuid)
        assert.are.equal("plugin", r.presets[2].scope)
        assert.are.equal("Plugin Develop Presets", r.presets[2].folder)
        assert.are.same(
            { name = "Visible", folder = "User Presets", scope = "lightroom", uuid = "visible-1" },
            r.presets[1]
        )
        assert.is_false(r.has_more)
    end)

    for _, case in ipairs(helper.pageCases()) do
        it("pages_by_limit_and_offset: " .. case.name .. ", across folders", function()
            local first, second = {}, {}
            for i = 1, 75 do
                first[i] = fakePreset("P" .. i)
                second[i] = fakePreset("P" .. (75 + i))
            end
            local _, Handler = setup({ folders = { fakeFolder("A", first), fakeFolder("B", second) } })

            assert.are.same(
                case.page,
                helper.pageOf(
                    Handler.listDevelopPresets(case.args),
                    "presets",
                    function(preset) return tonumber(preset.name:sub(2)) end
                )
            )
        end)
    end

    it("filters names literally ignoring case and folders exactly before paging", function()
        local _, Handler = setup({
            folders = {
                fakeFolder("User Presets", { fakePreset("Vibrant"), fakePreset("Moody"), fakePreset("Vivid Skies") }),
                fakeFolder("Adobe Color", { fakePreset("Vivid Color"), fakePreset("100%") }),
            },
            pluginPresets = { fakePreset("Checkpoint") },
        })
        local names = Handler.listDevelopPresets({ query = "vI" })
        assert.are.equal(3, names.count)
        local filtered = Handler.listDevelopPresets({ query = "VI", folder = "User Presets", offset = 1, limit = 1 })
        assert.are.equal(2, filtered.count)
        assert.are.equal("Vivid Skies", filtered.presets[1].name)
        assert.is_false(filtered.has_more)
        assert.are.equal(2, Handler.listDevelopPresets({ folder = "Adobe Color" }).count)
        assert.are.equal(1, Handler.listDevelopPresets({ folder = "Plugin Develop Presets" }).count)
        assert.are.equal(1, Handler.listDevelopPresets({ query = "100%" }).count)
        for _, query in ipairs({ "%", "-", " - , " }) do
            assert.matches(
                "has no word to search",
                helper.failedOf(function() Handler.listDevelopPresets({ query = query }) end),
                1,
                true
            )
        end
        for _, args in ipairs({ { query = "absent" }, { folder = "Adobe" }, { folder = "adobe color" } }) do
            local none = Handler.listDevelopPresets(args)
            assert.are.equal(0, none.count)
            assert.are.same({}, none.presets)
            assert.is_false(none.has_more)
        end
    end)

    it("matches every word of the query in the preset's folder or name, ignoring punctuation-only words", function()
        local _, Handler = setup({
            folders = {
                fakeFolder("Adaptive: Sky", { fakePreset("Blue Drama") }),
                fakeFolder("User Presets", { fakePreset("Soft Portrait") }),
                fakeFolder("日本語", { fakePreset("空のドラマ") }),
            },
        })
        local function names(query)
            local found = {}
            for _, preset in ipairs(Handler.listDevelopPresets({ query = query }).presets) do
                found[#found + 1] = preset.name
            end
            return found
        end

        for _, query in ipairs({ "sky", "adaptive", "Adaptive Sky - Blue Drama", "drama" }) do
            assert.are.same({ "Blue Drama" }, names(query), query)
        end
        assert.are.same({}, names("sky portrait"))
        assert.are.same({ "Soft Portrait" }, names("soft"))
        assert.are.same({ "空のドラマ" }, names("空"))
        assert.are.same({}, names("雪"))
        assert.are.equal(3, Handler.listDevelopPresets({}).count)
    end)

    it("uses Lightroom case folding for non-ASCII preset names", function()
        local function lower(value) return (value:gsub("É", "é")):lower() end
        local _, Handler = setup({
            folders = { fakeFolder("A", { fakePreset("Éclat") }) },
            stringUtils = { lower = lower },
        })
        assert.are.equal(1, Handler.listDevelopPresets({ query = "éCLAT" }).count)
    end)
end)

describe("HandlerDevelop.getDevelopPreset", function()
    it("returns exact preset settings", function()
        local preset = fakePreset("John Warm", {
            uuid = "warm-1",
            file = "/user/John Warm.xmp",
            settings = { Exposure2012 = 0.25, ToneCurvePV2012 = { 0, 0, 255, 255 } },
        })
        local _, Handler = setup({ folders = { fakeFolder("John", { preset }) } })

        local r = Handler.getDevelopPreset({ preset_uuid = "warm-1" })

        assert.are.equal("John Warm", r.name)
        assert.are.equal("warm-1", r.uuid)
        assert.are.equal("/user/John Warm.xmp", r.file)
        assert.are.equal(2, r.setting_count)
        assert.are.same({ 0, 0, 255, 255 }, r.settings.ToneCurvePV2012)
    end)

    it("rejects ambiguous names", function()
        local folders = {
            fakeFolder("A", { fakePreset("Same", { uuid = "same-a" }) }),
            fakeFolder("B", { fakePreset("Same", { uuid = "same-b" }) }),
        }
        local _, Handler = setup({ folders = folders })

        assert.are.equal(
            "Preset selector is ambiguous; provide preset_uuid or preset_folder",
            helper.failedOf(function() Handler.getDevelopPreset({ preset_name = "Same" }) end)
        )
    end)

    it("accepts a name that resolves to one aliased preset", function()
        local shared = fakePreset("Portrait", {
            uuid = "portrait-1",
            settings = { Contrast2012 = 8 },
        })
        local folders = {
            fakeFolder("Favorites", { shared }),
            fakeFolder("John", { shared }),
        }
        local _, Handler = setup({ folders = folders })

        local r = Handler.getDevelopPreset({ preset_name = "Portrait" })

        assert.are.equal("portrait-1", r.uuid)
    end)

    it("accepts duplicate Lightroom aliases selected by UUID", function()
        local shared = fakePreset("John Warm", {
            uuid = "warm-1",
            file = "/user/John Warm.xmp",
            settings = { Contrast2012 = 12 },
        })
        local folders = {
            fakeFolder("Favorites", { shared }),
            fakeFolder("John", { shared }),
        }
        local _, Handler = setup({ folders = folders })

        local r = Handler.getDevelopPreset({ preset_uuid = "warm-1" })

        assert.are.equal("warm-1", r.uuid)
        assert.are.equal(12, r.settings.Contrast2012)
    end)
end)

describe("HandlerDevelop.compareDevelopPresets volatile ids", function()
    local function maskedPreset(name, uuid, maskId, extra)
        return fakePreset(name, {
            uuid = uuid,
            settings = {
                Contrast2012 = extra or 10,
                MaskGroupBasedCorrections = {
                    {
                        CorrectionActive = true,
                        CorrectionMasks = { { MaskID = maskId, MaskInverted = false } },
                    },
                },
            },
        })
    end

    it("ignores the per-read CorrectionID and MaskID Lightroom regenerates", function()
        local base = maskedPreset("Masked A", "a", "mask-1")
        local candidate = maskedPreset("Masked B", "b", "mask-2")
        local _, Handler = setup({ folders = { fakeFolder("F", { base, candidate }) } })

        local r = Handler.compareDevelopPresets({
            base = { preset_uuid = "a" },
            candidate = { preset_uuid = "b" },
        })

        assert.are.equal(0, r.changed_count)
        assert.are.same({}, r.changes)
    end)

    it("still reports a real difference inside a masked preset", function()
        local base = maskedPreset("Masked A", "a", "mask-1", 10)
        local candidate = maskedPreset("Masked B", "b", "mask-2", 40)
        local _, Handler = setup({ folders = { fakeFolder("F", { base, candidate }) } })

        local r = Handler.compareDevelopPresets({
            base = { preset_uuid = "a" },
            candidate = { preset_uuid = "b" },
        })

        assert.are.equal(1, r.changed_count)
        assert.are.equal("Contrast2012", r.changes[1].key)
        assert.are.equal(10, r.changes[1].before)
        assert.are.equal(40, r.changes[1].after)
    end)

    for _, case in ipairs({
        { "ignores the entry reference point Lightroom owns", { 0.5, 0.5, 0 }, 0 },
        { "still reports a changed mask adjustment beside it", { 0.5, 0.5, 0.25 }, 1 },
    }) do
        it(case[1], function()
            local function referenced(name, uuid, x, y, exposure)
                return fakePreset(name, {
                    uuid = uuid,
                    settings = {
                        MaskGroupBasedCorrections = {
                            {
                                What = "Correction",
                                CorrectionActive = true,
                                CorrectionReferenceX = x,
                                CorrectionReferenceY = y,
                                LocalExposure2012 = exposure,
                                CorrectionMasks = { { What = "Mask/Image", MaskSubType = 1 } },
                            },
                        },
                    },
                })
            end
            local base = referenced("Subject A", "a", 0.456098, 0.654297, 0)
            local candidate = referenced("Subject B", "b", case[2][1], case[2][2], case[2][3])
            local _, Handler = setup({ folders = { fakeFolder("F", { base, candidate }) } })

            local r = Handler.compareDevelopPresets({ base = { preset_uuid = "a" }, candidate = { preset_uuid = "b" } })

            assert.are.equal(case[3], r.changed_count)
        end)
    end

    it("strips volatile ids from the reported diff values", function()
        local base = maskedPreset("Masked A", "a", "mask-1")
        local candidate = fakePreset("Plain", {
            uuid = "b",
            settings = { Contrast2012 = 10 },
        })
        local _, Handler = setup({ folders = { fakeFolder("F", { base, candidate }) } })

        local r = Handler.compareDevelopPresets({
            base = { preset_uuid = "a" },
            candidate = { preset_uuid = "b" },
        })

        assert.are.equal(1, r.changed_count)
        assert.are.equal("MaskGroupBasedCorrections", r.changes[1].key)
        assert.is_true(r.changes[1].before_present)
        assert.is_false(r.changes[1].after_present)
        assert.is_nil(r.changes[1].before[1].CorrectionID)
        assert.is_nil(r.changes[1].before[1].CorrectionMasks[1].MaskID)
        assert.is_true(r.changes[1].before[1].CorrectionActive)
    end)
end)

describe("HandlerDevelop.compareDevelopPresets", function()
    it("returns deterministic setting differences", function()
        local base = fakePreset("Approved", {
            uuid = "base",
            settings = { Contrast2012 = 10, Vibrance = 5, Saturation = -2 },
        })
        local candidate = fakePreset("Candidate", {
            uuid = "candidate",
            settings = { Contrast2012 = 15, Vibrance = 5, Dehaze = 3 },
        })
        local _, Handler = setup({ folders = { fakeFolder("John", { base, candidate }) } })

        local r = Handler.compareDevelopPresets({
            base = { preset_uuid = "base" },
            candidate = { preset_uuid = "candidate" },
        })

        assert.are.equal(3, r.changed_count)
        assert.are.equal("Contrast2012", r.changes[1].key)
        assert.are.equal(10, r.changes[1].before)
        assert.are.equal(15, r.changes[1].after)
        assert.are.equal("Dehaze", r.changes[2].key)
        assert.is_false(r.changes[2].before_present)
        assert.are.equal("Saturation", r.changes[3].key)
        assert.is_false(r.changes[3].after_present)
    end)
end)

local GUIDES_LEFT_BEHIND = "The source is in Guided Upright, and PerspectiveUpright alone leaves its guides behind"

describe("HandlerDevelop.createDevelopPreset", function()
    for _, case in ipairs({ { "missing", {} }, { "changed", { Contrast2012 = 7 } } }) do
        it("reports an unconfirmed checkpoint when a preset setting is " .. case[1], function()
            local _, Handler = setup({ savedPreset = case[2] })
            local class, reason = helper.outcomeOf(
                function(context)
                    return Handler.createDevelopPreset(
                        { preset_name = "Contrast", values = { Contrast2012 = 12 } },
                        context
                    )
                end
            )
            assert.are.equal("unknown", class)
            assert.matches("Contrast2012", reason)
            assert.matches("the plugin preset Contrast", reason)
        end)
    end

    it("creates a versioned plugin checkpoint from explicit photo settings", function()
        local photo = helper.fakePhoto({
            id = "7",
            path = "/raw/source.nef",
            developSettings = {
                Exposure2012 = 0.5,
                Contrast2012 = 12,
                ToneCurvePV2012 = { 0, 0, 64, 58, 255, 255 },
                CropTop = 0.1,
                RedHue = 18,
            },
        })
        local _, Handler, state = setup({ photos = { photo } })

        local r = Handler.createDevelopPreset({
            photo_ids = { "7" },
            preset_name = "John Warm v2",
            settings = { "Contrast2012", "ToneCurvePV2012", "RedHue" },
        })

        assert.is_false(r.visible_in_develop)
        assert.is_nil(r.source_photo_id)
        assert.is_nil(r.settings)
        assert.are.equal("plugin", r.scope)
        assert.are.equal(1, #state.pluginPresets)
        assert.are.same({
            Contrast2012 = 12,
            ToneCurvePV2012 = { 0, 0, 64, 58, 255, 255 },
            ExtendedToneCurvePV2012 = { 0, 0, 64, 58, 255, 255 },
            RedHue = 18,
        }, state.pluginPresets[1]:getSetting())
    end)

    it(
        "create_develop_preset_from_values_holds_those_values: with curves as written and Custom white balance",
        function()
            local _, Handler, state = setup({ photos = {} })
            local context = helper.requestContext()

            local class, r = helper.outcomeOf(
                function()
                    return Handler.createDevelopPreset({
                        preset_name = "Computed v1",
                        values = {
                            Exposure2012 = 0.5,
                            ConvertToGrayscale = true,
                            GrayMixerRed = 20,
                            ToneCurvePV2012 = { 0, 0, 64, 58, 255, 255 },
                            Temperature = 5500,
                            Tint = 10,
                        },
                    }, context)
                end,
                context
            )

            assert.are.equal("answered", class)
            assert.is_false(r.data.visible_in_develop)
            assert.are.equal("plugin", r.data.scope)
            assert.are.same({
                Exposure2012 = 0.5,
                ConvertToGrayscale = true,
                GrayMixerRed = 20,
                ToneCurvePV2012 = { 0, 0, 64, 58, 255, 255 },
                ExtendedToneCurvePV2012 = { 0, 0, 64, 58, 255, 255 },
                Temperature = 5500,
                Tint = 10,
                WhiteBalance = "Custom",
            }, state.pluginPresets[1]:getSetting())

            Handler.createDevelopPreset({ preset_name = "Contrast v1", values = { Contrast2012 = 12 } })

            assert.are.same({ Contrast2012 = 12 }, state.pluginPresets[2]:getSetting())
        end
    )

    it("refuses a mode with explicit preset values and captures only the mode from a photo", function()
        local stored = { WhiteBalance = "As Shot", Temperature = 5000, Tint = 10 }
        local source = helper.fakePhoto({ id = "7", fileFormat = "RAW", developSettings = stored })
        local _, Handler, state = setup({ photos = { source } })
        local reason = helper.failedOf(
            function()
                Handler.createDevelopPreset({ preset_name = "Explicit", values = stored }, helper.requestContext())
            end
        )
        assert.matches("Custom", reason)
        assert.are.same({}, state.pluginPresets)
        Handler.createDevelopPreset({
            photo_ids = { "7" },
            preset_name = "Captured",
            settings = { "WhiteBalance", "Temperature", "Tint" },
        }, helper.requestContext())
        assert.are.same({ WhiteBalance = "As Shot" }, state.pluginPresets[1]:getSetting())
    end)

    it("resolves the source photo OUTSIDE the read-access gate", function()
        local photo = helper.fakePhoto({
            id = "7",
            path = "/raw/source.nef",
            developSettings = { Contrast2012 = 12 },
        })
        local catalog, Handler = setup({ photos = { photo } })

        Handler.createDevelopPreset({
            photo_ids = { "/raw/source.nef" },
            preset_name = "Contrast v1",
            settings = { "Contrast2012" },
        })

        assert.is_false(catalog.getQueriedInsideReadAccess())
    end)

    it("captures curves Lightroom stores off the 0-255 anchors, with the companion a preset always carries", function()
        local photo = helper.fakePhoto({
            id = "7",
            path = "/raw/source.nef",
            developSettings = {
                ToneCurvePV2012 = { 17, 0, 127.5, 130.2, 255, 240 },
            },
        })
        local _, Handler, state = setup({ photos = { photo } })

        Handler.createDevelopPreset({
            photo_ids = { "7" },
            preset_name = "Clipped v1",
            settings = { "ToneCurvePV2012" },
        })

        assert.are.same({
            ToneCurvePV2012 = { 17, 0, 127.5, 130.2, 255, 240 },
            ExtendedToneCurvePV2012 = { 17, 0, 127.5, 130.2, 255, 240 },
        }, state.pluginPresets[1]:getSetting())
    end)

    it("captures a curve from its Extended field first, with the companion", function()
        local photo = helper.fakePhoto({
            id = "7",
            path = "/raw/source.nef",
            developSettings = {
                ToneCurvePV2012 = { 0, 0, 128, 120, 255, 255 },
                ExtendedToneCurvePV2012 = LONG_CURVE,
            },
        })
        local _, Handler, state = setup({ photos = { photo } })

        Handler.createDevelopPreset({ photo_ids = { "7" }, preset_name = "Long v1", settings = { "ToneCurvePV2012" } })

        assert.are.same(
            { ToneCurvePV2012 = LONG_CURVE, ExtendedToneCurvePV2012 = LONG_CURVE },
            state.pluginPresets[1]:getSetting()
        )
    end)

    local function presetFromMode(mode, settings)
        local photo = helper.fakePhoto({
            id = "7",
            path = "/raw/source.nef",
            developSettings = { Contrast2012 = 12, PerspectiveUpright = mode },
        })
        local _, Handler, state = setup({ photos = { photo } })
        local context = helper.requestContext()
        local class, answer = helper.outcomeOf(
            function()
                return Handler.createDevelopPreset(
                    { photo_ids = { "7" }, preset_name = "Geometry v1", settings = settings },
                    context
                )
            end,
            context
        )
        return class, answer, state.pluginPresets, context.ledger:live()
    end

    it("reads an unavailable Upright mode only when capturing that key", function()
        local class, problem, presets, written = presetFromMode(-999999, { "PerspectiveUpright" })
        assert.are.equal("failed", class)
        assert.matches("PerspectiveUpright is unavailable for photo 7", problem)
        assert.are.same({}, presets)
        assert.are.same({}, written)
        local saved, _, captured = presetFromMode(-999999, { "Contrast2012" })
        assert.are.equal("answered", saved)
        assert.are.same({ Contrast2012 = 12 }, captured[1]:getSetting())
    end)

    it("preset_refuses_guided_upright_source: creates nothing for a list with PerspectiveUpright", function()
        local class, problem, presets, written = presetFromMode(5, { "Contrast2012", "PerspectiveUpright" })

        assert.are.equal("failed", class)
        assert.are.equal(GUIDES_LEFT_BEHIND .. ": leave PerspectiveUpright out", problem)
        assert.are.same({}, presets)
        assert.are.same({}, written)
    end)

    for _, case in ipairs({
        { "mode 0", 0, { "PerspectiveUpright" }, { PerspectiveUpright = 0 } },
        { "mode 1", 1, { "PerspectiveUpright" }, { PerspectiveUpright = 1 } },
        { "mode 2", 2, { "PerspectiveUpright" }, { PerspectiveUpright = 2 } },
        { "mode 3", 3, { "PerspectiveUpright" }, { PerspectiveUpright = 3 } },
        { "mode 4", 4, { "PerspectiveUpright" }, { PerspectiveUpright = 4 } },
        { "other keys of a Guided source", 5, { "Contrast2012" }, { Contrast2012 = 12 } },
    }) do
        local what, mode, settings, saved = case[1], case[2], case[3], case[4]
        it("preset_keeps_other_upright_settings: still saves " .. what, function()
            local class, _, presets = presetFromMode(mode, settings)

            assert.are.equal("answered", class)
            assert.are.same(saved, presets[1]:getSetting())
        end)
    end

    it("refuses duplicate names and missing source settings", function()
        local existing = fakePreset("Existing")
        local photo = helper.fakePhoto({
            id = "7",
            path = "/raw/source.nef",
            developSettings = { Exposure2012 = 0.5 },
        })
        local _, Handler = setup({ photos = { photo }, pluginPresets = { existing } })

        assert.are.equal(
            "Plugin preset already exists; use a versioned preset_name",
            helper.failedOf(
                function()
                    Handler.createDevelopPreset({
                        photo_ids = { "7" },
                        preset_name = "Existing",
                        settings = { "Exposure2012" },
                    })
                end
            )
        )
        assert.are.equal(
            "Source photo has no develop setting: Contrast2012",
            helper.failedOf(
                function()
                    Handler.createDevelopPreset({
                        photo_ids = { "7" },
                        preset_name = "New",
                        settings = { "Contrast2012" },
                    })
                end
            )
        )
    end)
end)

describe("HandlerDevelop.exportDevelopPreset", function()
    it("copies the backing file without overwriting", function()
        local preset = fakePreset("John Warm", {
            uuid = "warm-1",
            file = "/user/John Warm.xmp",
        })
        local _, Handler, state = setup({
            folders = { fakeFolder("John", { preset }) },
            files = { ["/user/John Warm.xmp"] = "file" },
        })

        local r = Handler.exportDevelopPreset({
            preset_uuid = "warm-1",
            destination_dir = "/exports",
            filename = "John-Warm-v2",
        })

        assert.are.equal("/exports/John-Warm-v2.xmp", r.destination)
        assert.are.equal("/user/John Warm.xmp", state.copies[1].source)
        assert.are.equal("/exports/John-Warm-v2.xmp", state.copies[1].destination)
    end)

    it("fails a copy Lightroom refused when no file reached the destination, naming its reason", function()
        local preset = fakePreset("John Warm", { uuid = "warm-1", file = "/user/Warm.xmp" })
        local _, Handler, state = setup({
            folders = { fakeFolder("John", { preset }) },
            files = { ["/user/Warm.xmp"] = "file", ["/exports"] = "directory" },
            copyFails = true,
        })

        local message = helper.failedOf(
            function() Handler.exportDevelopPreset({ preset_uuid = "warm-1", destination_dir = "/exports" }) end
        )

        assert.are.equal("could not copy /user/Warm.xmp to /exports/Warm.xmp: copy refused", message)
        assert.are.same({}, state.copies)
    end)

    it("expands a leading ~/ in destination_dir", function()
        local preset = fakePreset("John Warm", { uuid = "warm-1", file = "/user/Warm.xmp" })
        local _, Handler, state = setup({
            folders = { fakeFolder("John", { preset }) },
            files = { ["/user/Warm.xmp"] = "file", ["/home/u/exports"] = "directory" },
        })

        local r = Handler.exportDevelopPreset({ preset_uuid = "warm-1", destination_dir = "~/exports" })

        assert.are.equal("/home/u/exports/Warm.xmp", r.destination)
        assert.are.equal("/home/u/exports/Warm.xmp", state.copies[1].destination)
    end)

    it("refuses path traversal, extension changes, and existing files", function()
        local preset = fakePreset("John Warm", { uuid = "warm-1", file = "/user/Warm.xmp" })
        local base = {
            folders = { fakeFolder("John", { preset }) },
            files = { ["/user/Warm.xmp"] = "file", ["/exports"] = "directory" },
        }
        local _, Handler = setup(base)

        assert.are.equal(
            "filename must be a leaf filename without path separators",
            helper.failedOf(
                function()
                    Handler.exportDevelopPreset({
                        preset_uuid = "warm-1",
                        destination_dir = "/exports",
                        filename = "../escape.xmp",
                    })
                end
            )
        )
        assert.are.equal(
            "filename extension must match preset backing file: .xmp",
            helper.failedOf(
                function()
                    Handler.exportDevelopPreset({
                        preset_uuid = "warm-1",
                        destination_dir = "/exports",
                        filename = "Warm.lrtemplate",
                    })
                end
            )
        )

        for _, case in ipairs({
            { dir = "exports", refusal = "destination_dir must be an absolute path" },
            { dir = "/exports/../user", refusal = "destination_dir must be written canonically" },
        }) do
            local refusal = helper.failedOf(
                function() Handler.exportDevelopPreset({ preset_uuid = "warm-1", destination_dir = case.dir }) end
            )
            assert.truthy(refusal:find(case.refusal, 1, true), refusal)
        end

        base.files["/exports/Warm.xmp"] = "file"
        local _, ExistingHandler = setup(base)
        assert.are.equal(
            "destination preset already exists; choose a new filename",
            helper.failedOf(
                function()
                    ExistingHandler.exportDevelopPreset({
                        preset_uuid = "warm-1",
                        destination_dir = "/exports",
                        filename = "Warm.xmp",
                    })
                end
            )
        )
    end)
end)

describe("HandlerDevelop.applyDevelopPreset", function()
    local function droppingAfterApply(photo, ...)
        local keys = { ... }
        local apply = photo.applyDevelopPreset
        photo.applyDevelopPreset = function(...)
            apply(...)
            for _, key in ipairs(keys) do
                photo:getDevelopSettings()[key] = nil
            end
        end
        return photo
    end

    for _, route in ipairs({ "apply", "temporary copy" }) do
        it("reports a lost preset key outside the develop table on " .. route, function()
            local photo = droppingAfterApply(
                helper.fakePhoto({ id = "1", developSettings = { LensProfileSetup = "LensDefaults" } }),
                "LensProfileSetup"
            )
            local preset = fakePreset("Lens", { settings = { LensProfileSetup = "Custom" } })
            local catalog, Handler = setup({ photos = { photo }, folders = { fakeFolder("User", { preset }) } })
            local context = helper.requestContext()
            if route == "apply" then
                local reply = Handler.applyDevelopPreset({ photo_ids = { "1" }, preset_name = "Lens" }, context)
                assert.are.same({
                    { photo_id = "1", reason = "Lightroom shows no LensProfileSetup after the write" },
                }, reply.unknown)
                assert.is_nil(reply.data)
            else
                local apply = Handler.temporaryDevelopment(context, catalog, { preset = { preset_name = "Lens" } })
                local class, reason = helper.outcomeOf(function() apply(photo, {}, 0) end, context)
                assert.are.equal("unknown", class)
                assert.matches("Lightroom shows no LensProfileSetup after the write", reason, 1, true)
            end
        end)
    end

    local HUES = { "Red", "Orange", "Yellow", "Green", "Aqua", "Blue", "Purple", "Magenta" }
    local COLOUR_KEYS, GRAY_MIXER_KEYS = { "Saturation", "Vibrance" }, {}
    for _, hue in ipairs(HUES) do
        for _, part in ipairs({ "Hue", "Saturation", "Luminance" }) do
            COLOUR_KEYS[#COLOUR_KEYS + 1] = part .. "Adjustment" .. hue
        end
        GRAY_MIXER_KEYS[#GRAY_MIXER_KEYS + 1] = "GrayMixer" .. hue
    end
    table.sort(COLOUR_KEYS)
    table.sort(GRAY_MIXER_KEYS)

    local function heldKeys(keys, extra)
        local settings = {}
        for _, key in ipairs(keys) do
            settings[key] = 0
        end
        for key, value in pairs(extra) do
            settings[key] = value
        end
        return settings
    end

    local function treatedAfterApply(photo, grayscale, keys)
        local apply = photo.applyDevelopPreset
        photo.applyDevelopPreset = function(...)
            apply(...)
            local stored = photo:getDevelopSettings()
            stored.ConvertToGrayscale = grayscale
            for _, key in ipairs(keys) do
                stored[key] = nil
            end
        end
        return photo
    end

    local function presetCall(route, photo, presetName, settings)
        local preset = fakePreset(presetName, { settings = settings })
        local catalog, Handler = setup({ photos = { photo }, folders = { fakeFolder("Lightroom", { preset }) } })
        local context = helper.requestContext()
        if route == "apply" then
            return Handler.applyDevelopPreset({ photo_ids = { "1" }, preset_name = presetName }, context), context
        end
        local apply = Handler.temporaryDevelopment(context, catalog, { preset = { preset_name = presetName } })
        local class, reason = helper.outcomeOf(function() apply(photo, {}, 0) end, context)
        return { class = class, reason = reason }, context
    end

    local function colourPhoto()
        return helper.fakePhoto({
            id = "1",
            fileFormat = "RAW",
            developSettings = heldKeys(COLOUR_KEYS, {
                ConvertToGrayscale = false,
                HueAdjustmentBlue = -10,
                SaturationAdjustmentRed = 20,
                LuminanceAdjustmentGreen = 15,
                GrainAmount = 0,
            }),
        })
    end

    local function blackAndWhitePhoto()
        return helper.fakePhoto({
            id = "1",
            fileFormat = "RAW",
            developSettings = heldKeys(GRAY_MIXER_KEYS, { ConvertToGrayscale = true, GrayMixerRed = -12 }),
        })
    end

    for _, case in ipairs({
        {
            name = "the colour keys the recorded Muted B&W preset removes through its Look",
            photo = colourPhoto,
            preset = "muted_bw",
            grayscale = true,
            dropped = COLOUR_KEYS,
            warning = "Lightroom removed "
                .. table.concat(COLOUR_KEYS, ", ")
                .. " from photo 1 on the switch to black and white",
        },
        {
            name = "the Gray Mixer keys Lightroom's colour preset PG02 removes from a black and white photo",
            photo = blackAndWhitePhoto,
            preset = "pg02",
            grayscale = false,
            dropped = GRAY_MIXER_KEYS,
            warning = "Lightroom removed "
                .. table.concat(GRAY_MIXER_KEYS, ", ")
                .. " from photo 1 on the switch to color",
        },
    }) do
        for _, route in ipairs({ "apply", "temporary copy" }) do
            it("names " .. case.name .. " on " .. route .. " and answers done", function()
                local photo = treatedAfterApply(case.photo(), case.grayscale, case.dropped)
                local reply, context = presetCall(route, photo, case.preset, helper.recordedPreset(case.preset))
                if route == "apply" then
                    assert.is_nil(reply.unknown)
                    assert.are.equal(1, reply.data.applied)
                    assert.are.same({ { photo_id = "1", keys = case.dropped } }, reply.data.removed)
                    assert.are.same({ case.warning }, reply.warnings)
                else
                    assert.are.equal("answered", reply.class, tostring(reply.reason))
                    assert.are.same({ case.warning }, context.warnings)
                end
            end)
        end
    end

    for _, route in ipairs({ "apply", "temporary copy" }) do
        it("keeps a key Lightroom lost beside the Muted B&W conversion unknown on " .. route, function()
            local dropped = { "GrainAmount" }
            for _, key in ipairs(COLOUR_KEYS) do
                dropped[#dropped + 1] = key
            end
            local photo = treatedAfterApply(colourPhoto(), true, dropped)
            local reply = presetCall(route, photo, "muted_bw", helper.recordedPreset("muted_bw"))
            local reason = route == "apply" and reply.unknown[1].reason or reply.reason
            if route ~= "apply" then assert.are.equal("unknown", reply.class) end
            assert.are.equal("Lightroom shows no GrainAmount after the write", reason:match("^[^;]*"))
        end)

        it("keeps colour keys lost without a conversion unknown on " .. route, function()
            local photo = treatedAfterApply(colourPhoto(), false, COLOUR_KEYS)
            local reply = presetCall(route, photo, "muted_bw", helper.recordedPreset("muted_bw"))
            local reason = route == "apply" and reply.unknown[1].reason or reply.reason
            if route ~= "apply" then assert.are.equal("unknown", reply.class) end
            assert.matches("Lightroom shows no HueAdjustmentAqua, HueAdjustmentBlue", reason, 1, true)
        end)
    end

    it("names the colour keys a temporary black and white profile removes", function()
        local photo = helper.fakePhoto({
            id = "1",
            fileFormat = "RAW",
            cameraModel = "Canon EOS R7",
            applyClears = { "Vibrance", "HueAdjustmentBlue" },
            developSettings = {
                CameraProfile = "Adobe Standard",
                ConvertToGrayscale = false,
                Look = { Name = "Adobe Color", UUID = "COLOR" },
                Vibrance = 0,
                HueAdjustmentBlue = -10,
            },
        })
        local catalog, Handler = setup({ photos = { photo } })
        local context = helper.requestContext()
        local apply = Handler.temporaryDevelopment(context, catalog, {
            profile = {
                candidates = {
                    {
                        kind = "look",
                        group = "Adobe Raw",
                        name = "Adobe Monochrome",
                        uuid = "MONO",
                        base = "Adobe Standard",
                        raw = true,
                        monochrome = true,
                        settings = {
                            CameraProfile = "Adobe Standard",
                            ConvertToGrayscale = true,
                            Look = { Name = "Adobe Monochrome", UUID = "MONO" },
                        },
                    },
                },
                bases = { { kind = "dcp", camera = "Canon EOS R7", name = "Adobe Standard" } },
            },
        })
        apply(photo, {}, 0)
        assert.are.same({
            "Lightroom removed HueAdjustmentBlue, Vibrance from photo 1 on the switch to black and white",
        }, context.warnings)
    end)

    for _, route in ipairs({ "apply", "temporary copy" }) do
        for _, case in ipairs({
            { "a mask-only preset", { MaskGroupBasedCorrections = AI_MASK_SETTINGS.MaskGroupBasedCorrections } },
            { "a preset that also sets Exposure2012", AI_MASK_SETTINGS },
        }) do
            it("warns on " .. route .. " of " .. case[1] .. " about what Update AI Settings refreshed", function()
                local photo = helper.fakePhoto({
                    id = "1",
                    path = "/a.jpg",
                    aiUpdate = "ok",
                    aiAlso = { LensBlur = { Active = true, Depth = 2 } },
                    developSettings = { Exposure2012 = 0, LensBlur = { Active = true, Depth = 1 } },
                })
                local preset = fakePreset("Subject", { settings = case[2] })
                local catalog, Handler = setup({ photos = { photo }, folders = { fakeFolder("User", { preset }) } })
                local context = helper.requestContext()
                if route == "apply" then
                    local r = Handler.applyDevelopPreset({ photo_ids = { "1" }, preset_name = "Subject" }, context)
                    assert.is_nil(r.unknown)
                    assert.are.equal(1, r.data.applied)
                else
                    local apply =
                        Handler.temporaryDevelopment(context, catalog, { preset = { preset_name = "Subject" } })
                    apply(photo, {}, 0)
                end
                assert.are.same({
                    "Photo 1: Update AI Settings also changed LensBlur (was a table, now a table) on the photo, which"
                        .. " is not rolled back",
                }, context.warnings)
            end)
        end
    end

    for _, route in ipairs({ "apply", "temporary copy" }) do
        it("warns once on " .. route .. " about a key Update AI Settings left unavailable", function()
            local photo = helper.fakePhoto({
                id = "1",
                path = "/a.jpg",
                aiUpdate = "ok",
                aiAlso = { IncrementalTint = -999999 },
                developSettings = { Exposure2012 = 0, IncrementalTint = 0 },
            })
            local preset = fakePreset("Subject", { settings = AI_MASK_SETTINGS })
            local catalog, Handler = setup({ photos = { photo }, folders = { fakeFolder("User", { preset }) } })
            local context = helper.requestContext()
            local warnings = {}
            if route == "apply" then
                local r = Handler.applyDevelopPreset({ photo_ids = { "1" }, preset_name = "Subject" }, context)
                assert.are.equal(1, r.data.applied)
                warnings = r.warnings or {}
            else
                Handler.temporaryDevelopment(context, catalog, { preset = { preset_name = "Subject" } })(photo, {}, 0)
            end
            for _, warning in ipairs(context.warnings) do
                warnings[#warnings + 1] = warning
            end
            assert.are.same({
                "IncrementalTint is unavailable for photo 1. Open the photo in Develop and read it again.",
            }, warnings)
        end)
    end

    it("resolves photos OUTSIDE the write-access gate", function()
        local p1 = helper.fakePhoto({ id = "1", path = "/a.jpg" })
        local preset = fakePreset("Vibrant")
        local catalog, Handler = setup({ photos = { p1 }, folders = { fakeFolder("User", { preset }) } })

        Handler.applyDevelopPreset({ photo_ids = { "1" }, preset_name = "Vibrant" })

        assert.is_false(catalog.getQueriedInsideWriteAccess())
    end)

    it("applies preset to resolved photos", function()
        local p1 = helper.fakePhoto({ id = "1", path = "/a.jpg" })
        local p2 = helper.fakePhoto({ id = "2", path = "/b.jpg" })
        local preset = fakePreset("Vibrant")
        local folders = { fakeFolder("User", { preset }) }
        local _, Handler = setup({ photos = { p1, p2 }, folders = folders })

        local r = Handler.applyDevelopPreset({ photo_ids = { "1", "2" }, preset_name = "Vibrant" })

        assert.is_nil(r.problem)
        assert.are.equal(2, r.data.applied)
        assert.is_nil(r.warnings and r.warnings[1])
        assert.are.equal("Vibrant", r.data.preset)
        assert.are.equal("User", r.data.folder)
        assert.are.equal(preset, p1.getRawMetadata(p1, "__appliedPreset"))
        assert.are.equal(preset, p2.getRawMetadata(p2, "__appliedPreset"))
    end)

    it("answers unknown, with no data, for the photos the read-back did not reach within the budget", function()
        local p1 = helper.fakePhoto({ id = "1", path = "/a.jpg" })
        local p2 = helper.fakePhoto({ id = "2", path = "/b.jpg" })
        local _, Handler = setup({ photos = { p1, p2 }, folders = { fakeFolder("User", { fakePreset("Vibrant") }) } })
        local context =
            helper.requestContext(nil, { stopping = function() return false end, timeLeft = function() return 1 end })

        local r = Handler.applyDevelopPreset({ photo_ids = { "1", "2" }, preset_name = "Vibrant" }, context)

        assert.are.same({ "1", "2" }, { r.unknown[1].photo_id, r.unknown[2].photo_id })
        assert.is_nil(r.data)
    end)

    it(
        "preset_continues_after_failed_apply: fails the photo the catalog stayed busy for, keeps the photo before it and applies the photo after it",
        function()
            local photos = {}
            for _, id in ipairs({ "1", "2", "3" }) do
                photos[#photos + 1] = helper.fakePhoto({ id = id, path = "/" .. id .. ".jpg" })
            end
            local preset = fakePreset("Vibrant", { settings = { Exposure2012 = 0.5 } })
            local applies = 0
            local _, Handler = setup({
                photos = photos,
                folders = { fakeFolder("User", { preset }) },
                writeAccessAborts = function(name)
                    if name ~= "Apply Develop Preset" then return false end
                    applies = applies + 1
                    return applies == 2
                end,
            })

            local r = Handler.applyDevelopPreset({ photo_ids = { "1", "2", "3" }, preset_name = "Vibrant" })

            assert.are.equal(preset, photos[1]:getRawMetadata("__appliedPreset"))
            assert.are.equal(preset, photos[3]:getRawMetadata("__appliedPreset"))
            assert.are.equal(2, r.data.applied)
            assert.are.same({ { photo_id = "2", reason = helper.catalogBusy("Apply Develop Preset") } }, r.failed)
            assert.is_nil(r.unknown)
            assert.is_nil(r.remaining)
        end
    )

    it("answers unknown for a photo whose apply raised and applies the photos after it", function()
        local photos = {}
        for _, id in ipairs({ "1", "2", "3" }) do
            photos[#photos + 1] = helper.fakePhoto({ id = id, path = "/" .. id .. ".jpg" })
        end
        photos[2].applyDevelopPreset = function() error("preset file vanished", 0) end
        local preset = fakePreset("Vibrant")
        local _, Handler = setup({ photos = photos, folders = { fakeFolder("User", { preset }) } })

        local r = Handler.applyDevelopPreset({ photo_ids = { "1", "2", "3" }, preset_name = "Vibrant" })

        assert.are.equal(preset, photos[3]:getRawMetadata("__appliedPreset"))
        assert.are.equal(2, r.data.applied)
        assert.is_nil(r.failed)
        assert.are.equal(1, #r.unknown)
        assert.are.equal("2", r.unknown[1].photo_id)
        assert.truthy(r.unknown[1].reason:find("preset file vanished", 1, true))
        assert.is_nil(r.remaining)
    end)

    for _, case in ipairs({
        { name = "returns no data when the read-back confirms no photo" },
        {
            name = "keeps only a separate call write",
            earlier = "the crop of photo 9",
            written = { "the crop of photo 9" },
        },
    }) do
        it("preset_no_data_unconfirmed: " .. case.name, function()
            local before = { Exposure2012 = 0, Contrast2012 = 0 }
            local p1 = droppingAfterApply(
                helper.fakePhoto({ id = "1", path = "/a.jpg", developSettings = deepCopy(before) }),
                "Exposure2012"
            )
            local p2 = droppingAfterApply(
                helper.fakePhoto({ id = "2", path = "/b.jpg", developSettings = deepCopy(before) }),
                "Contrast2012"
            )
            local preset = fakePreset("Vibrant", { settings = { Exposure2012 = 0.5, Contrast2012 = 10 } })
            local _, Handler = setup({ photos = { p1, p2 }, folders = { fakeFolder("User", { preset }) } })

            local class, r = helper.outcomeOf(function(context)
                if case.earlier then context.ledger:record(case.earlier) end
                return Handler.applyDevelopPreset({ photo_ids = { "1", "2" }, preset_name = "Vibrant" }, context)
            end)
            assert.are.equal("answered", class)
            assert.are.same(case.written, r.written)

            assert.are.same({
                { photo_id = "1", reason = "Lightroom shows no Exposure2012 after the write" },
                { photo_id = "2", reason = "Lightroom shows no Contrast2012 after the write" },
            }, r.unknown)
            assert.is_nil(r.failed)
            assert.is_nil(r.data)
        end)
    end

    it("preset_progress_per_photo: reports progress for each photo under its title, then Done", function()
        local photos = {
            helper.fakePhoto({ id = "1", path = "/a.jpg", fileName = "a.jpg" }),
            helper.fakePhoto({ id = "2", path = "/b.jpg", fileName = "b.jpg" }),
        }
        local _, Handler = setup({ photos = photos, folders = { fakeFolder("User", { fakePreset("Vibrant") }) } })
        local progress = {}
        local context = helper.requestContext(nil, {
            report = function(_, completed, total, message, title)
                progress[#progress + 1] = { completed, total, message, title }
            end,
        })

        Handler.applyDevelopPreset({ photo_ids = { "1", "2" }, preset_name = "Vibrant" }, context)

        assert.are.same({
            { 0, 2, "a.jpg", "Applying develop preset" },
            { 1, 2, "b.jpg", "Applying develop preset" },
            { 2, 2, "Done", "Applying develop preset" },
        }, progress)
    end)

    it("skips unresolved photos", function()
        local p1 = helper.fakePhoto({ id = "1", path = "/a.jpg" })
        local folders = { fakeFolder("User", { fakePreset("Moody") }) }
        local _, Handler = setup({ photos = { p1 }, folders = folders })

        local r = Handler.applyDevelopPreset({ photo_ids = { "1", "missing" }, preset_name = "Moody" })

        assert.are.equal(1, r.data.applied)
        assert.are.same({ "missing" }, r.not_found)
    end)

    it("passes the plugin object when applying a plugin-managed checkpoint", function()
        local p1 = helper.fakePhoto({ id = "1", path = "/a.jpg" })
        local preset = fakePreset("Checkpoint", { uuid = "plugin-1" })
        local _, Handler = setup({ photos = { p1 }, pluginPresets = { preset } })

        local r = Handler.applyDevelopPreset({
            photo_ids = { "1" },
            preset_uuid = "plugin-1",
            preset_scope = "plugin",
        })

        assert.is_nil(r.problem)
        assert.are.equal(preset, p1.getRawMetadata(p1, "__appliedPreset"))
        assert.are.equal(_G._PLUGIN, p1.getRawMetadata(p1, "__appliedPresetPlugin"))
    end)

    it("applies the preset once to a photo named twice, by id and by path, and names a missing id once", function()
        local p1 = helper.fakePhoto({ id = "1", path = "/a.jpg", aiUpdate = "ok" })
        local p2 = helper.fakePhoto({ id = "2", path = "/b.jpg", aiUpdate = "ok" })
        local preset = fakePreset("Subject", { settings = AI_MASK_SETTINGS })
        local _, Handler = setup({ photos = { p1, p2 }, folders = { fakeFolder("User", { preset }) } })

        local r = Handler.applyDevelopPreset({
            photo_ids = { "1", "404", "2", "/a.jpg", "1", "404" },
            preset_name = "Subject",
        })

        assert.are.equal(2, r.data.applied)
        assert.are.equal(2, r.data.ai_updated)
        assert.are.equal(1, p1.getRawMetadata(p1, "__aiUpdateCalls"))
        assert.are.same({ "404" }, r.not_found)
    end)

    it("recomputes AI masks on each target after a preset with an AI mask", function()
        local p1 = helper.fakePhoto({ id = "1", path = "/a.jpg", aiUpdate = "ok" })
        local p2 = helper.fakePhoto({ id = "2", path = "/b.jpg", aiUpdate = "ok" })
        local preset = fakePreset("Subject", { settings = AI_MASK_SETTINGS })
        local catalog, Handler = setup({ photos = { p1, p2 }, folders = { fakeFolder("User", { preset }) } })

        local r = Handler.applyDevelopPreset({ photo_ids = { "1", "2" }, preset_name = "Subject" })

        assert.are.equal(2, r.data.ai_updated)
        assert.is_nil(r.unknown)
        assert.are.equal(1, p1.getRawMetadata(p1, "__aiUpdateCalls"))
        assert.are.equal(1, p2.getRawMetadata(p2, "__aiUpdateCalls"))
        assert.are.equal(4, catalog.getWriteAccessCount())
        assert.is_false(catalog.getQueriedInsideWriteAccess())
    end)

    local function busyOnce(opts)
        local preset = fakePreset("Bright", { settings = { Exposure2012 = 1 } })
        local pending, busy = opts.pendingEdit, true
        local _, Handler = setup({
            photos = opts.photos,
            folders = { fakeFolder("User", { preset }) },
            applicationView = {
                getCurrentModuleName = function() return "develop" end,
                switchToModule = function() end,
            },
            developController = {
                stopTracking = function(commit)
                    if commit and pending then
                        pending = false
                        opts.photos[1]:getDevelopSettings().Exposure2012 = 0.5
                    end
                end,
            },
            writeAccessAborts = function(title)
                if title ~= "Apply Develop Preset" or not busy then return false end
                busy = false
                return true
            end,
        })
        local ids = {}
        for index, photo in ipairs(opts.photos) do
            ids[index] = tostring(photo.localIdentifier)
        end
        return Handler.applyDevelopPreset({ photo_ids = ids, preset_name = "Bright" }), preset
    end

    it("preset_raise_reads_back: reads back a photo whose apply the catalog refused after an edit landed", function()
        local p1 = helper.fakePhoto({ id = "1", path = "/a.jpg", developSettings = { Exposure2012 = 0 } })
        local p2 = helper.fakePhoto({ id = "2", path = "/b.jpg", developSettings = { Exposure2012 = 0 } })

        local r, preset = busyOnce({ photos = { p1, p2 }, pendingEdit = true })

        assert.are.equal(0.5, p1:getDevelopSettings().Exposure2012)
        assert.is_nil(r.failed)
        assert.are.equal(1, #r.unknown)
        assert.are.equal("1", r.unknown[1].photo_id)
        assert.truthy(
            r.unknown[1].reason:find(helper.catalogBusy("Apply Develop Preset"), 1, true),
            r.unknown[1].reason
        )
        assert.truthy(r.unknown[1].reason:find("settings Lightroom now shows changed", 1, true), r.unknown[1].reason)
        assert.is_nil(p1:getRawMetadata("__appliedPreset"))
        assert.are.equal(preset, p2:getRawMetadata("__appliedPreset"))
        assert.are.equal(1, r.data.applied)
    end)

    it("preset_busy_unchanged_failed: fails a photo whose apply the catalog refused with nothing changed", function()
        local p1 = helper.fakePhoto({ id = "1", path = "/a.jpg", developSettings = { Exposure2012 = 0 } })
        local p2 = helper.fakePhoto({ id = "2", path = "/b.jpg", developSettings = { Exposure2012 = 0 } })

        local r, preset = busyOnce({ photos = { p1, p2 }, pendingEdit = false })

        assert.is_nil(r.unknown)
        assert.are.same({ { photo_id = "1", reason = helper.catalogBusy("Apply Develop Preset") } }, r.failed)
        assert.are.equal(preset, p2:getRawMetadata("__appliedPreset"))
        assert.are.equal(1, r.data.applied)
    end)

    it(
        "preset_failures_in_input_order: lists a refused apply and an unreadable photo as failed, in input order",
        function()
            local p1 = helper.fakePhoto({ id = "1", path = "/a.jpg", developSettings = { Exposure2012 = 0 } })
            local p2 = helper.fakePhoto({ id = "2", path = "/b.jpg" })
            p2.getDevelopSettings = function() return nil end

            local r = busyOnce({ photos = { p1, p2 }, pendingEdit = false })

            assert.is_nil(r.data)
            assert.is_nil(r.unknown)
            assert.are.same({
                { photo_id = "1", reason = helper.catalogBusy("Apply Develop Preset") },
                { photo_id = "2", reason = "Lightroom returned no saved settings for photo 2" },
            }, r.failed)
        end
    )

    it("preset_cancel_with_ai_masks: applies no photo after a cancel during one photo's AI compute", function()
        local p1 = helper.fakePhoto({ id = "1", path = "/a.jpg", aiUpdate = "ok" })
        local p2 = helper.fakePhoto({ id = "2", path = "/b.jpg", aiUpdate = "ok" })
        local p3 = helper.fakePhoto({ id = "3", path = "/c.jpg", aiUpdate = "ok" })
        local preset = fakePreset("Subject", { settings = AI_MASK_SETTINGS })
        local _, Handler = setup({ photos = { p1, p2, p3 }, folders = { fakeFolder("User", { preset }) } })
        local cancelled = false
        local compute = p1.updateAISettings
        p1.updateAISettings = function(...)
            cancelled = true
            return compute(...)
        end
        local context = helper.requestContext()
        context.report = getmetatable(context).report
        context.scope = {
            setCancelable = function() end,
            setPortionComplete = function() end,
            setCaption = function() end,
            isCanceled = function() return cancelled end,
            done = function() end,
        }

        local r = Handler.applyDevelopPreset({ photo_ids = { "1", "2", "3" }, preset_name = "Subject" }, context)

        assert.are.equal(1, r.data.applied)
        assert.are.equal(1, r.data.ai_updated)
        assert.are.equal(preset, p1:getRawMetadata("__appliedPreset"))
        assert.are.equal(1, p1:getRawMetadata("__aiUpdateCalls"))
        assert.are.same({ "2", "3" }, r.remaining)
        assert.is_nil(r.failed)
        assert.is_nil(r.unknown)
        assert.is_nil(p2:getRawMetadata("__appliedPreset"))
        assert.is_nil(p3:getRawMetadata("__appliedPreset"))
    end)

    it("preset_ai_updated_confirmed: counts in ai_updated only the photos the read-back confirmed", function()
        local p1 = helper.fakePhoto({ id = "1", path = "/a.jpg", aiUpdate = "ok" })
        local p2 = droppingAfterApply(
            helper.fakePhoto({ id = "2", path = "/b.jpg", aiUpdate = "ok", developSettings = { Exposure2012 = 0 } }),
            "Exposure2012"
        )
        local preset = fakePreset("Subject", { settings = AI_MASK_SETTINGS })
        local _, Handler = setup({ photos = { p1, p2 }, folders = { fakeFolder("User", { preset }) } })

        local r = Handler.applyDevelopPreset({ photo_ids = { "1", "2" }, preset_name = "Subject" })

        assert.are.equal(1, p1.getRawMetadata(p1, "__aiUpdateCalls"))
        assert.are.equal(1, p2.getRawMetadata(p2, "__aiUpdateCalls"))
        assert.are.same({ { photo_id = "2", reason = "Lightroom shows no Exposure2012 after the write" } }, r.unknown)
        assert.are.equal(1, r.data.applied)
        assert.are.equal(1, r.data.ai_updated)
    end)

    local pendingText = "Lightroom has not finished computing the AI masks of photo 1 within "
        .. require("Contract").AI_MASK_COMPUTE_WAIT_SECONDS
        .. " s, so nothing more was"
        .. " written to it. Do not write to this photo until its masks show in Develop: a write while Lightroom still"
        .. " computes can freeze Lightroom."
    for _, case in ipairs({
        {
            aiUpdate = "fail",
            reason = "Lightroom could not compute the preset's AI masks: AI update failed; " .. pendingText,
        },
        { aiUpdate = "nothing", reason = pendingText },
        {
            aiUpdate = "error",
            errorReason = 3,
            reason = "Lightroom could not compute the preset's AI masks on photo 1"
                .. " (an unnamed component: ErrorReason 3, another failure)",
        },
    }) do
        local label = case.aiUpdate .. (case.errorReason and " " .. case.errorReason or "")
        it("answers unknown for a photo whose AI masks Lightroom did not compute (" .. label .. ")", function()
            local p1 = helper.fakePhoto({ id = "1", path = "/a.jpg", aiUpdate = case.aiUpdate })
            if case.errorReason then
                local compute = p1.updateAISettings
                p1.updateAISettings = function(...)
                    compute(...)
                    for _, correction in ipairs(p1:getDevelopSettings().MaskGroupBasedCorrections) do
                        correction.CorrectionMasks[1].ErrorReason = case.errorReason
                    end
                end
            end
            local p2 = helper.fakePhoto({ id = "2", path = "/b.jpg", aiUpdate = "ok" })
            local preset = fakePreset("Subject", { settings = AI_MASK_SETTINGS })
            local _, Handler = setup({ photos = { p1, p2 }, folders = { fakeFolder("User", { preset }) } })

            local r = Handler.applyDevelopPreset({ photo_ids = { "1", "2" }, preset_name = "Subject" })

            assert.are.equal(1, r.data.applied)
            assert.are.equal(1, r.data.ai_updated)
            assert.are.same({
                {
                    photo_id = "1",
                    reason = case.reason
                        .. "; check the photo's AI masks in Develop before"
                        .. " writing to it; written before this stopped: applyDevelopPreset, Apply Develop Preset, updateAISettings, Update AI Settings",
                },
            }, r.unknown)
            assert.is_nil(r.warnings)
            assert.are.equal(1, p2.getRawMetadata(p2, "__aiUpdateCalls"))
        end)
    end

    it(
        "an_adaptive_preset_with_a_mask_that_found_nothing_is_done_with_a_warning: names exactly the empty masks"
            .. " and leaves them as Lightroom did",
        function()
            local photo = helper.fakePhoto({ id = "1", path = "/a.jpg", aiUpdate = "ok" })
            photo.updateAISettings = function()
                for _, correction in ipairs(photo:getDevelopSettings().MaskGroupBasedCorrections) do
                    local component = correction.CorrectionMasks[1]
                    if correction.CorrectionName == "Teeth" then
                        component.InputDigest, component.ErrorReason = "input", 1
                    else
                        component.MaskDigest = "digest"
                    end
                end
            end
            local preset = fakePreset("Enhance Portrait", {
                settings = {
                    Exposure2012 = 1.0,
                    MaskGroupBasedCorrections = {
                        {
                            CorrectionName = "Facial Skin",
                            CorrectionMasks = { { What = "Mask/Image", MaskID = "FACE", MaskSubType = 3 } },
                        },
                        {
                            CorrectionName = "Teeth",
                            CorrectionMasks = { { What = "Mask/Image", MaskID = "TEETH", MaskSubType = 3 } },
                        },
                    },
                },
            })
            local _, Handler = setup({ photos = { photo }, folders = { fakeFolder("Adaptive: Portrait", { preset }) } })
            local context = helper.requestContext()

            local r = Handler.applyDevelopPreset({ photo_ids = { "1" }, preset_name = "Enhance Portrait" }, context)

            local masks = photo:getDevelopSettings().MaskGroupBasedCorrections
            local teeth = masks[2]
            assert.are.equal("Teeth", teeth.CorrectionName)
            assert.are.equal(1, teeth.CorrectionMasks[1].ErrorReason)
            assert.are.equal(2, #masks)
            assert.is_nil(r.unknown)
            assert.is_nil(r.failed)
            assert.are.equal(1, r.data.applied)
            assert.are.equal(1, r.data.ai_updated)
            assert.are.same({
                "Photo 1: Lightroom found nothing for the preset's AI masks "
                    .. teeth.CorrectionID
                    .. " (Teeth); they stay as empty masks, which delete_masks removes by mask id",
            }, context.warnings)
        end
    )

    it(
        "an_adaptive_preset_with_a_mask_that_found_nothing_is_done_with_a_warning: names only the failed tools of a"
            .. " mask that also holds a working tool",
        function()
            local photo = helper.fakePhoto({ id = "1", path = "/a.jpg", aiUpdate = "ok" })
            photo.updateAISettings = function()
                for _, correction in ipairs(photo:getDevelopSettings().MaskGroupBasedCorrections) do
                    for _, component in ipairs(correction.CorrectionMasks) do
                        if component.MaskName == "Body Skin" or component.MaskName == "Sky" then
                            component.InputDigest, component.ErrorReason = "input", 1
                        elseif component.What == "Mask/Image" then
                            component.MaskDigest = "digest"
                        end
                    end
                end
            end
            local preset = fakePreset("Skin and Sky", {
                settings = {
                    Exposure2012 = 1.0,
                    MaskGroupBasedCorrections = {
                        {
                            CorrectionName = "Skin",
                            CorrectionMasks = {
                                { What = "Mask/Image", MaskID = "FACE", MaskName = "Facial Skin" },
                                { What = "Mask/Image", MaskID = "BODY", MaskName = "Body Skin" },
                            },
                        },
                        {
                            CorrectionName = "Sky",
                            CorrectionMasks = {
                                { What = "Mask/Gradient", MaskID = "GRAD" },
                                { What = "Mask/Image", MaskID = "SKY", MaskName = "Sky" },
                            },
                        },
                    },
                },
            })
            local _, Handler = setup({ photos = { photo }, folders = { fakeFolder("User", { preset }) } })
            local context = helper.requestContext()

            local r = Handler.applyDevelopPreset({ photo_ids = { "1" }, preset_name = "Skin and Sky" }, context)

            local masks = photo:getDevelopSettings().MaskGroupBasedCorrections
            assert.is_nil(r.unknown)
            assert.are.equal(1, r.data.applied)
            assert.are.same({
                "Photo 1: Lightroom found nothing for tools of the preset's AI masks: BODY (Body Skin) in mask "
                    .. masks[1].CorrectionID
                    .. " (Skin), SKY (Sky) in mask "
                    .. masks[2].CorrectionID
                    .. " (Sky); the other tools of those masks stay, and delete_masks removes the failed ones"
                    .. " by these tool_ids",
            }, context.warnings)
        end
    )

    it(
        "nothing_found_warning_without_ids_offers_no_delete_by_id: names an empty mask or a failed tool without an id"
            .. " by its name or its place in list_masks, and points only those with an id to delete_masks, once every"
            .. " entry has one",
        function()
            local photo = helper.fakePhoto({ id = "1", path = "/a.jpg", aiUpdate = "error" })
            local preset = fakePreset("Unnamed", { settings = AI_MASK_SETTINGS })
            preset.stores = {
                Exposure2012 = 1.0,
                MaskGroupBasedCorrections = {
                    {
                        CorrectionID = "FACE",
                        CorrectionName = "Face",
                        CorrectionMasks = { { What = "Mask/Image", MaskID = "FACE-TOOL", MaskSubType = 3 } },
                    },
                    { CorrectionName = "Teeth", CorrectionMasks = { { What = "Mask/Image", MaskSubType = 3 } } },
                    { CorrectionMasks = { { What = "Mask/Image", MaskSubType = 3 } } },
                    {
                        CorrectionID = "SKY",
                        CorrectionName = "Sky",
                        CorrectionMasks = {
                            { What = "Mask/Gradient", MaskID = "GRAD" },
                            { What = "Mask/Image", MaskID = "SKY-TOOL", MaskName = "Sky" },
                            { What = "Mask/Image", MaskName = "Clouds" },
                        },
                    },
                },
            }
            local _, Handler = setup({ photos = { photo }, folders = { fakeFolder("User", { preset }) } })
            local context = helper.requestContext()

            local r = Handler.applyDevelopPreset({ photo_ids = { "1" }, preset_name = "Unnamed" }, context)

            assert.is_nil(r.unknown)
            assert.are.equal(1, r.data.applied)
            assert.are.same({
                "Photo 1: Lightroom found nothing for the preset's AI masks FACE (Face); they stay as empty masks,"
                    .. " which delete_masks removes by mask id once Lightroom has given every mask and tool on the"
                    .. " photo an id",
                'Photo 1: Lightroom found nothing for the preset\'s AI masks "Teeth", the mask at position 2 in'
                    .. " list_masks; they stay as empty masks",
                "Photo 1: Lightroom found nothing for tools of the preset's AI masks: SKY-TOOL (Sky) in mask SKY (Sky);"
                    .. " the other tools of those masks stay, and delete_masks removes the failed ones by these tool_ids"
                    .. " once Lightroom has given every mask and tool on the photo an id",
                'Photo 1: Lightroom found nothing for tools of the preset\'s AI masks: "Clouds" in mask SKY (Sky);'
                    .. " the other tools of those masks stay",
            }, context.warnings)
        end
    )

    it("answers unknown for a photo whose masks cannot be read after the preset and goes on with the next", function()
        local p1 = helper.fakePhoto({ id = "1", path = "/a.jpg", aiUpdate = "ok" })
        local p2 = helper.fakePhoto({ id = "2", path = "/b.jpg", aiUpdate = "ok" })
        local preset = fakePreset("Subject", { settings = AI_MASK_SETTINGS })
        local _, Handler = setup({ photos = { p1, p2 }, folders = { fakeFolder("User", { preset }) } })
        local guarded = package.loaded["masks/GuardedMaskWrite"]
        local readEntries = guarded.readEntries
        guarded.readEntries = function(catalog, photo)
            if photo.localIdentifier == "1" and photo:getRawMetadata("__aiUpdateCalls") then
                error("Lightroom returned mask data that is not a list")
            end
            return readEntries(catalog, photo)
        end

        local r = Handler.applyDevelopPreset({ photo_ids = { "1", "2" }, preset_name = "Subject" })

        assert.are.equal(1, r.data.applied)
        assert.are.same({
            {
                photo_id = "1",
                reason = "Lightroom returned mask data that is not a list; check the photo's"
                    .. " AI masks in Develop before writing to it; written before this stopped: applyDevelopPreset, Apply Develop Preset, updateAISettings, Update AI Settings",
            },
        }, r.unknown)
        assert.is_nil(r.remaining)
    end)

    it(
        "answers a photo whose masks cannot be read before the preset as failed and applies the photos after it",
        function()
            local p1 = helper.fakePhoto({ id = "1", path = "/a.jpg", aiUpdate = "ok" })
            local p2 = helper.fakePhoto({ id = "2", path = "/b.jpg", aiUpdate = "ok" })
            local p3 = helper.fakePhoto({ id = "3", path = "/c.jpg", aiUpdate = "ok" })
            local preset = fakePreset("Subject", { settings = AI_MASK_SETTINGS })
            local catalog, Handler = setup({ photos = { p1, p2, p3 }, folders = { fakeFolder("User", { preset }) } })
            local gate, applying = catalog.withWriteAccessDo, false
            catalog.withWriteAccessDo = function(self, title, fn, ...)
                return gate(self, title, function()
                    applying = title == "Apply Develop Preset"
                    local ok, err = pcall(fn)
                    applying = false
                    if not ok then error(err, 0) end
                end, ...)
            end
            local read = p2.getDevelopSettings
            p2.getDevelopSettings = function(self)
                if applying then error("Lightroom returned mask data that is not a list", 0) end
                return read(self)
            end

            local r = Handler.applyDevelopPreset({ photo_ids = { "1", "2", "3" }, preset_name = "Subject" })

            assert.are.equal(1, p3.getRawMetadata(p3, "__aiUpdateCalls"))
            assert.are.equal(2, r.data.applied)
            assert.are.same(
                { { photo_id = "2", reason = "Lightroom returned mask data that is not a list" } },
                r.failed
            )
            assert.is_nil(r.unknown)
            assert.is_nil(r.remaining)
        end
    )

    it("says nothing about an existing AI mask the recompute left as it was", function()
        local held = helper.fakePhoto({
            id = "1",
            path = "/a.jpg",
            aiUpdate = "ok",
            developSettings = {
                MaskGroupBasedCorrections = {
                    { CorrectionID = "kept", CorrectionMasks = { { What = "Mask/Image", MaskDigest = "own" } } },
                },
            },
        })
        local preset = fakePreset("Subject", { settings = AI_MASK_SETTINGS })
        local _, Handler = setup({ photos = { held }, folders = { fakeFolder("User", { preset }) } })
        local context = helper.requestContext()

        local r = Handler.applyDevelopPreset({ photo_ids = { "1" }, preset_name = "Subject" }, context)

        assert.are.equal(1, r.data.applied)
        assert.are.same({}, context.warnings)
    end)

    it("does not warn about a recompute when the catalog stays busy for Update AI Settings", function()
        local held = helper.fakePhoto({
            id = "1",
            path = "/a.jpg",
            aiUpdate = "ok",
            developSettings = {
                MaskGroupBasedCorrections = { { CorrectionMasks = { { What = "Mask/Image", MaskDigest = "own" } } } },
            },
        })
        local preset = fakePreset("Subject", { settings = AI_MASK_SETTINGS })
        local _, Handler = setup({
            photos = { held },
            folders = { fakeFolder("User", { preset }) },
            writeAccessAborts = function(name) return name == "Update AI Settings" end,
        })
        local context = helper.requestContext()

        local r = Handler.applyDevelopPreset({ photo_ids = { "1" }, preset_name = "Subject" }, context)

        assert.is_nil(r.data)
        assert.are.same({
            {
                photo_id = "1",
                reason = "Lightroom could not compute the preset's AI masks: The catalog"
                    .. " stayed busy with another write for 10 s, so Lightroom did not run Update AI Settings; check the photo's"
                    .. " AI masks in Develop before writing to it; written before this stopped: applyDevelopPreset, Apply Develop Preset",
            },
        }, r.unknown)
        assert.is_nil(held:getRawMetadata("__aiUpdateCalls"))
        assert.are.same({}, context.warnings)
    end)

    it("names an AI mask that was already failed before the preset and does not let it decide", function()
        local held = helper.fakePhoto({
            id = "1",
            path = "/a.jpg",
            aiUpdate = "ok",
            developSettings = {
                MaskGroupBasedCorrections = {
                    {
                        CorrectionID = "own-mask",
                        CorrectionMasks = { { What = "Mask/Image", MaskDigest = "own", ErrorReason = 1 } },
                    },
                },
            },
        })
        local preset = fakePreset("Subject", { settings = AI_MASK_SETTINGS })
        local _, Handler = setup({ photos = { held }, folders = { fakeFolder("User", { preset }) } })
        local context = helper.requestContext()

        local r = Handler.applyDevelopPreset({ photo_ids = { "1" }, preset_name = "Subject" }, context)

        assert.are.equal(1, r.data.applied)
        assert.is_nil(r.unknown)
        assert.are.same(
            { "Photo 1: mask own-mask was already failed (ErrorReason 1, no result) before this call" },
            context.warnings
        )
    end)

    it(
        "names, and does not judge, an existing mask the recompute failed: the preset's own entries are new ids",
        function()
            local developSettings = {
                MaskGroupBasedCorrections = {
                    { CorrectionID = "own-mask", CorrectionMasks = { { What = "Mask/Image", MaskDigest = "own" } } },
                },
            }
            local held =
                helper.fakePhoto({ id = "1", path = "/a.jpg", aiUpdate = "ok", developSettings = developSettings })
            held.updateAISettings = function()
                for _, correction in ipairs(developSettings.MaskGroupBasedCorrections) do
                    local component = correction.CorrectionMasks[1]
                    if correction.CorrectionID == "own-mask" then
                        component.MaskDigest, component.ErrorReason = "own-recomputed", 1
                    else
                        component.MaskDigest = "digest-1"
                    end
                end
            end
            local preset = fakePreset("Subject", { settings = AI_MASK_SETTINGS })
            local _, Handler = setup({ photos = { held }, folders = { fakeFolder("User", { preset }) } })
            local context = helper.requestContext()

            local r = Handler.applyDevelopPreset({ photo_ids = { "1" }, preset_name = "Subject" }, context)

            assert.are.equal(1, r.data.applied)
            assert.is_nil(r.unknown)
            assert.are.same(
                { "Photo 1: Lightroom's photo-wide AI recompute changed mask own-mask; check it" },
                context.warnings
            )
        end
    )

    it("does not touch AI settings for a preset without AI masks", function()
        local p1 = helper.fakePhoto({ id = "1", path = "/a.jpg", aiUpdate = "ok" })
        local gradient = { MaskGroupBasedCorrections = { { CorrectionMasks = { { What = "Mask/Gradient" } } } } }
        local preset = fakePreset("Plain", { settings = gradient })
        local catalog, Handler = setup({ photos = { p1 }, folders = { fakeFolder("User", { preset }) } })

        local r = Handler.applyDevelopPreset({ photo_ids = { "1" }, preset_name = "Plain" })

        assert.are.equal(0, r.data.ai_updated)
        assert.is_nil(p1.getRawMetadata(p1, "__aiUpdateCalls"))
        assert.are.equal(1, catalog.getWriteAccessCount())
    end)

    it("skips the AI update when no photo resolved", function()
        local preset = fakePreset("Subject", { settings = AI_MASK_SETTINGS })
        local catalog, Handler = setup({ photos = {}, folders = { fakeFolder("User", { preset }) } })

        local r = Handler.applyDevelopPreset({ photo_ids = { "ghost" }, preset_name = "Subject" })

        assert.is_nil(r.data)
        assert.are.same({ "ghost" }, r.not_found)
        assert.are.equal(0, catalog.getWriteAccessCount())
    end)
end)

describe("HandlerDevelop presets that carry masks", function()
    local function subjectCorrection()
        return {
            What = "Correction",
            CorrectionName = "Subject",
            CorrectionID = "61BB3DC4-6ACF-40C2-84C0-6D32DEC50277",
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
                    MaskID = "1889C00F-FF81-4B62-9F55-EBFC3F3C6C8E",
                    MaskSyncID = "0F9F74C0959B4245A14685BE0828F9E5",
                    MaskName = "Subject 1",
                    MaskSubType = 1,
                    MaskVersion = 1,
                    MaskActive = true,
                    MaskBlendMode = 0,
                    MaskInverted = false,
                    MaskValue = 1,
                    MaskDigest = "210129518E156B287E7024183BED1BB9",
                    InputDigest = "81F7199CE3B14085B1B6FE30C429D816",
                    InputDigestVersion = 2,
                    LocalInputDigest = "C4C54FD7F640D1924F07F929CBB53F2E",
                    LocalInputDigestVersion = 1,
                    ModelVersion = 318769633,
                    FullMaskSize = "4608,1920",
                    Origin = "0,0",
                    ReferencePoint = "0.154297 0.328638",
                    WholeImageArea = "0/1,0/1,1920/1,4608/1",
                    ErrorReason = 0,
                },
            },
        }
    end

    local SUBJECT_SEED = {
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
    }

    local function profileAndMaskPreset(admission)
        return helper.temporaryRender({
            profile = {
                candidates = {
                    {
                        kind = "look",
                        raw = true,
                        name = "Adobe Color",
                        group = "Adobe",
                        settings = { Look = { Name = "Adobe Color", UUID = "COLOR" } },
                    },
                },
                bases = {},
            },
            preset = { preset_name = "Trial" },
        }, {
            preset = { MaskGroupBasedCorrections = { SUBJECT_SEED } },
            admission = admission,
        })
    end

    it("applies an admitted temporary mask preset after the profile", function()
        local trial = profileAndMaskPreset()
        assert.are.equal("answered", trial.class, tostring(trial.answer))
        assert.are.same({ Name = "Adobe Color", UUID = "COLOR" }, trial.beforePreset.Look)
        assert.are.equal("digest-9", trial.rendered.MaskGroupBasedCorrections[1].CorrectionMasks[1].MaskDigest)
        assert.are.same({ "9" }, trial.removed)
    end)

    it("refuses the mask preset on an uncertified temporary copy before applying the profile", function()
        local trial = profileAndMaskPreset({ refuse = "uncertified build" })
        assert.are.equal("failed", trial.class)
        assert.is_nil(trial.copy.__writes)
        assert.is_nil(trial.copy.__appliedPreset)
        assert.matches("uncertified build", trial.answer, 1, true)
        assert.is_nil(trial.exported)
        assert.are.same({ "9" }, trial.removed)
        assert.are.same({}, trial.written)
    end)

    local function lensThumbnail(lightroom)
        return function(photo, _, _, callback)
            local stored = photo:getDevelopSettings()
            if stored.LensProfileEnable == 1 then
                if lightroom.resolves then
                    stored.LensProfileName = "Adobe (zoom lens)"
                else
                    stored.LensProfileDistortionScale = 100
                end
            end
            callback("jpeg")
            helper.clock = helper.clock + (lightroom.renderSeconds or 0)
            return {
                requestSet = { hasLivePreviewData = function() return false end },
                preview = { validated = true, quality = "final" },
            }
        end
    end

    local function everyStepOnCopy(seconds, lightroom, more)
        local preset = { MaskGroupBasedCorrections = { SUBJECT_SEED } }
        preset.LensProfileEnable, preset.LensProfileDistortionScale = 1, 150
        local options = {
            preset = preset,
            seconds = seconds,
            copyThumbnail = lensThumbnail({ resolves = true, renderSeconds = lightroom and lightroom.renderSeconds }),
        }
        for key, value in pairs(more or {}) do
            options[key] = value
        end
        return helper.temporaryRender({
            profile = {
                candidates = {
                    {
                        kind = "look",
                        raw = true,
                        name = "Adobe Color",
                        group = "Adobe",
                        settings = { Look = { Name = "Adobe Color", UUID = "COLOR" } },
                    },
                },
                bases = {},
            },
            preset = { preset_name = "Trial" },
            settings = { Clarity2012 = 10 },
            auto_tone = true,
        }, options)
    end

    it(
        "temporary_admission_per_step: develops a profile, a lens mask preset, settings and Auto Tone left after preparation",
        function()
            local trial = everyStepOnCopy(280)

            assert.are.equal("answered", trial.class, tostring(trial.answer))
            assert.is_nil(trial.answer.remaining)
            assert.are.equal("temporary_copy", trial.answer.data.route)
            assert.are.same({ Name = "Adobe Color", UUID = "COLOR" }, trial.rendered.Look)
            assert.are.equal("digest-9", trial.rendered.MaskGroupBasedCorrections[1].CorrectionMasks[1].MaskDigest)
            assert.are.equal(150, trial.rendered.LensProfileDistortionScale)
            assert.are.equal(10, trial.rendered.Clarity2012)
            assert.are.equal(2, trial.rendered.Exposure2012)
            assert.are.same({ "9" }, trial.removed)
        end
    )

    it("temporary_admission_per_step: starts no copy when its longest step, export and cleanup cannot fit", function()
        local trial = everyStepOnCopy(219)

        assert.are.equal("answered", trial.class, tostring(trial.answer))
        assert.are.same({ "7" }, trial.answer.remaining)
        assert.are.equal(0, trial.created)
    end)

    it(
        "temporary_step_rechecks_the_time_left: a slow lens render leaves no room for Auto Tone and the copy goes",
        function()
            local trial = everyStepOnCopy(280, { renderSeconds = 70 })

            assert.are.equal("failed", trial.class)
            assert.matches("Temporary copy 9 was removed", trial.answer, 1, true)
            assert.matches("export the copy and finish cleanup", trial.answer, 1, true)
            assert.is_nil(trial.auto)
            assert.is_nil(trial.exported)
            assert.are.same({ "9" }, trial.removed)
        end
    )

    it(
        "temporary_lens_preset_over_a_resolved_profile: a copy whose profile was resolved keeps the scale of a lens"
            .. " mask preset developed with a profile, settings and Auto Tone",
        function()
            local LENS = { "LensProfileDistortionScale", "LensProfileVignettingScale" }
            local function render(stored)
                if stored.LensProfileEnable ~= 1 then return end
                if stored.LensProfileName == nil then
                    stored.LensProfileName, stored.LensProfileSetup = "Adobe (zoom lens)", "LensDefaults"
                    for _, key in ipairs(LENS) do
                        stored[key] = stored[key] or 100
                    end
                end
                for _, key in ipairs(LENS) do
                    if stored[key] ~= 100 then stored.LensProfileSetup = "Custom" end
                end
            end
            local trial = everyStepOnCopy(280, nil, {
                saved = {
                    CameraProfile = "Adobe Standard",
                    Exposure2012 = 0,
                    LensProfileEnable = 1,
                    LensProfileSetup = "LensDefaults",
                    LensProfileName = "Adobe (zoom lens)",
                    LensProfileDistortionScale = 100,
                    LensProfileVignettingScale = 100,
                },
                afterPreset = function(stored)
                    for _, key in ipairs({ "LensProfileSetup", "LensProfileName", LENS[1], LENS[2] }) do
                        stored[key] = nil
                    end
                end,
                afterAI = render,
                copyThumbnail = function(photo, _, _, callback)
                    render(photo:getDevelopSettings())
                    callback("jpeg")
                    return {
                        requestSet = { hasLivePreviewData = function() return false end },
                        preview = { validated = true, quality = "final" },
                    }
                end,
            })

            assert.are.equal("answered", trial.class, tostring(trial.answer))
            assert.is_nil(trial.answer.warnings)
            assert.are.equal(150, trial.rendered.LensProfileDistortionScale)
            assert.are.equal("Custom", trial.rendered.LensProfileSetup)
            assert.are.equal("Adobe (zoom lens)", trial.rendered.LensProfileName)
            assert.are.equal("digest-9", trial.rendered.MaskGroupBasedCorrections[1].CorrectionMasks[1].MaskDigest)
            assert.are.equal(10, trial.rendered.Clarity2012)
            assert.are.equal(2, trial.rendered.Exposure2012)
            assert.are.same({ "9" }, trial.removed)
        end
    )

    for _, route in ipairs({
        { "preset", { preset = { preset_name = "Trial" } } },
        { "settings", { settings = { LensProfileEnable = 1, LensProfileDistortionScale = 150 } } },
    }) do
        it(
            "temporary_adjusted_keeps_warnings: names the source photo's lens warning on the " .. route[1] .. " route",
            function()
                local trial = helper.temporaryRender(route[2], {
                    preset = { LensProfileEnable = 1, LensProfileDistortionScale = 150 },
                    copyThumbnail = lensThumbnail({ resolves = false }),
                })

                assert.are.equal("failed", trial.class)
                assert.matches("Temporary copy 9 was removed", trial.answer, 1, true)
                assert.matches("LensProfileDistortionScale 100 on photo 9 (written 150)", trial.answer, 1, true)
                assert.matches(
                    "LensProfileDistortionScale on photo 7 has no effect until a lens profile resolves:"
                        .. " Lightroom resolved no lens profile for it, even after Lightroom rendered it",
                    trial.answer,
                    1,
                    true
                )
                assert.are.same({ "9" }, trial.removed)
            end
        )
    end

    it("keeps inherited masks unless replacement was authorized on the temporary copy", function()
        local trial = helper.temporaryRender({ preset = { preset_name = "Trial" } }, {
            preset = { MaskGroupBasedCorrections = { SUBJECT_SEED } },
            inherited = { subjectCorrection() },
        })
        assert.are.equal("failed", trial.class)
        assert.matches("inherited masks", trial.answer, 1, true)
        assert.matches("preset without masks", trial.answer, 1, true)
        assert.is_nil(trial.answer:find("replace_masks", 1, true))
        assert.is_nil(trial.answer:find("Photo 9", 1, true))
        assert.is_nil(trial.copy.__appliedPreset)
        assert.are.same({ "9" }, trial.removed)
    end)

    local function gradientCorrection(id, name)
        return {
            What = "Correction",
            CorrectionID = id,
            CorrectionName = name,
            CorrectionActive = true,
            CorrectionAmount = 1,
            LocalExposure2012 = 0.125,
            CorrectionMasks = {
                {
                    What = "Mask/Gradient",
                    MaskID = id .. "-tool",
                    ZeroX = 0.5,
                    ZeroY = 0.7,
                    FullX = 0.5,
                    FullY = 0.9,
                },
            },
        }
    end

    local function source(id, masks)
        return helper.fakePhoto({
            id = id,
            path = "/raw/" .. id .. ".nef",
            developSettings = { Exposure2012 = 0.3, ProcessVersion = "15.4", MaskGroupBasedCorrections = masks },
        })
    end

    local function target(masks)
        return helper.fakePhoto({
            id = "9",
            path = "/raw/target.nef",
            aiUpdate = "ok",
            developSettings = { Exposure2012 = 0, ProcessVersion = "15.4", MaskGroupBasedCorrections = masks },
        })
    end

    local function capture(Handler, photoId, name, settings)
        local context = helper.requestContext()
        local class, answer = helper.outcomeOf(
            function()
                return Handler.createDevelopPreset(
                    { photo_ids = { photoId }, preset_name = name, settings = settings, masks = true },
                    context
                )
            end,
            context
        )
        return class, answer, context.ledger:live()
    end

    local function maskPreset(name)
        return fakePreset(name, {
            uuid = "plugin-" .. name,
            settings = { MaskGroupBasedCorrections = { deepCopy(SUBJECT_SEED) } },
        })
    end

    local function onPresetGate(catalog, change)
        local gate = catalog.withWriteAccessDo
        catalog.withWriteAccessDo = function(self, title, fn, ...)
            if title == "Apply Develop Preset" then change() end
            return gate(self, title, fn, ...)
        end
    end

    local function apply(Handler, args)
        local context = helper.requestContext()
        args.preset_scope = "plugin"
        local class, answer = helper.outcomeOf(function() return Handler.applyDevelopPreset(args, context) end, context)
        return class, answer, context.ledger:live()
    end

    local function idsIn(value, found)
        found = found or {}
        if type(value) ~= "table" then return found end
        for key, item in pairs(value) do
            if key == "CorrectionID" or key == "MaskID" then found[#found + 1] = item end
            idsIn(item, found)
        end
        return found
    end

    it("confirms a Subject preset and reads its masks while JPEG increments are unavailable in Library", function()
        local photo = target({ gradientCorrection("G1", "Linear Gradient") })
        photo:setRawMetadata("fileFormat", "JPG")
        local saved = photo:getDevelopSettings()
        saved.WhiteBalance, saved.IncrementalTemperature, saved.IncrementalTint = "As Shot", 0, 0
        local write = photo.applyDevelopPreset
        photo.applyDevelopPreset = function(...)
            write(...)
            saved.IncrementalTemperature, saved.IncrementalTint = -999999, -999999
        end
        local _, Handler = setup({ photos = { photo }, pluginPresets = { maskPreset("Subject v1") } })
        local _, answer = apply(Handler, { photo_ids = { "9" }, preset_name = "Subject v1", replace_masks = true })
        assert.is_nil(answer.unknown)
        assert.are.equal(1, answer.data.applied)
        assert.are.equal(1, answer.data.ai_updated)
        assert.matches("IncrementalTemperature.*IncrementalTint", table.concat(answer.warnings or {}))
        package.loaded["develop/HandlerRawDevelopSettings"] = nil
        local read = require "develop/HandlerRawDevelopSettings"
        local reply = read.get(
            { photo_ids = { "9" }, keys = { "MaskGroupBasedCorrections", "ProcessVersion" } },
            helper.requestContext()
        )
        assert.is_nil(reply.problem)
        local settings = reply.data.photos[1].settings
        assert.are.equal("15.4", settings.ProcessVersion)
        assert.are.equal("digest-9", settings.MaskGroupBasedCorrections[1].CorrectionMasks[1].MaskDigest)
    end)

    local function recordedSeed()
        local seed = deepCopy(SUBJECT_SEED)
        seed.CorrectionReferenceX, seed.CorrectionReferenceY = 0.456098, 0.654297
        return seed
    end

    local function referenceReset(settings)
        for _, entry in ipairs(settings.MaskGroupBasedCorrections or {}) do
            entry.CorrectionReferenceX, entry.CorrectionReferenceY = 0.5, 0.5
        end
    end

    it("mask_preset_leaves_the_reference_point_to_lightroom: a reset reference is not a mask difference", function()
        local photo = target(nil)
        local applyPreset = photo.applyDevelopPreset
        photo.applyDevelopPreset = function(self, ...)
            applyPreset(self, ...)
            referenceReset(self:getDevelopSettings())
        end
        local preset = fakePreset("Subject v1", {
            uuid = "plugin-Subject v1",
            settings = { MaskGroupBasedCorrections = { recordedSeed() } },
        })
        local _, Handler = setup({ photos = { photo }, pluginPresets = { preset } })

        local class, answer = apply(Handler, { photo_ids = { "9" }, preset_name = "Subject v1" })

        assert.are.equal("answered", class)
        assert.is_nil(answer.unknown)
        assert.are.equal(1, answer.data.applied)
        assert.are.equal(0.5, photo:getDevelopSettings().MaskGroupBasedCorrections[1].CorrectionReferenceX)
    end)

    it("temporary_mask_preset_leaves_the_reference_point_to_lightroom: renders after a reset reference", function()
        local trial = helper.temporaryRender({ preset = { preset_name = "Trial" } }, {
            preset = { MaskGroupBasedCorrections = { recordedSeed() } },
            afterPreset = referenceReset,
        })
        assert.are.equal("answered", trial.class, tostring(trial.answer))
        assert.are.equal(0.5, trial.rendered.MaskGroupBasedCorrections[1].CorrectionReferenceY)
    end)

    it("mask_preset_recomputes_on_the_target: the Update computes the stripped seed for the target", function()
        local donor = source("7", { subjectCorrection() })
        local failedSky = gradientCorrection("S1", "Sky")
        failedSky.CorrectionMasks[1] = { What = "Mask/Image", MaskID = "S1-tool", MaskSubType = 2, ErrorReason = 3 }
        local photo = target({ gradientCorrection("G1", "Linear Gradient"), failedSky })
        local _, Handler = setup({ photos = { donor, photo } })
        assert.are.equal("answered", (capture(Handler, "7", "Subject v1", { "Exposure2012" })))

        local class, answer = apply(Handler, { photo_ids = { "9" }, preset_name = "Subject v1", replace_masks = true })

        assert.are.equal("answered", class)
        assert.is_nil(answer.warnings)
        assert.are.equal(1, answer.data.applied)
        assert.are.equal(1, answer.data.ai_updated)
        assert.are.equal(1, photo:getRawMetadata("__aiUpdateCalls"))
        local masks = photo:getDevelopSettings().MaskGroupBasedCorrections
        assert.are.equal(1, #masks)
        local subject = masks[1].CorrectionMasks[1]
        assert.are.equal("digest-9", subject.MaskDigest)
        assert.are.equal("0F9F74C0959B4245A14685BE0828F9E5", subject.MaskSyncID)
        assert.is_nil(subject.InputDigest)
        assert.is_nil(subject.ReferencePoint)
        assert.are.equal(0.154297, masks[1].CorrectionReferenceX)
    end)

    it(
        "mask_preset_admission_and_replacement_are_checked_at_the_write: refused inside the gate before applying",
        function()
            local preset = maskPreset("Subject v1")
            local photo = target(nil)
            local catalog, Handler = setup({ photos = { photo }, pluginPresets = { preset } })
            onPresetGate(
                catalog,
                function() photo:getDevelopSettings().MaskGroupBasedCorrections = { gradientCorrection("G1", "Late") } end
            )

            local class, answer, written = apply(Handler, { photo_ids = { "9" }, preset_name = "Subject v1" })

            assert.are.same({ "answered", nil }, { class, answer.data })
            assert.truthy(answer.failed[1].reason:find("G1", 1, true))
            assert.is_nil(photo:getRawMetadata("__appliedPreset"))
            assert.are.same({}, written)

            local judged = {}
            local certified = helper.fakePhoto({
                id = "8",
                path = "/raw/certified.nef",
                developSettings = { ProcessVersion = "15.4" },
            })
            catalog, Handler = setup({
                photos = { certified },
                pluginPresets = { maskPreset("Subject v2") },
                maskWriteAdmission = {
                    status = function() return {} end,
                    requireAdmitted = function(_, processVersion, family)
                        judged[#judged + 1] = { processVersion, family }
                        if processVersion ~= "15.4" then require("shared/Reply").refuse("not certified") end
                    end,
                },
            })
            onPresetGate(catalog, function() certified:getDevelopSettings().ProcessVersion = "6.7" end)

            class, answer, written = apply(Handler, { photo_ids = { "8" }, preset_name = "Subject v2" })

            assert.are.same({ "answered", nil }, { class, answer.data })
            assert.are.same({ { photo_id = "8", reason = "not certified" } }, answer.failed)
            assert.are.same({ { "6.7", "masks" } }, judged)
            assert.is_nil(certified:getRawMetadata("__appliedPreset"))
            assert.are.same({}, written)
        end
    )

    for _, case in ipairs({
        { "an unnamed AI selection", { MaskSubType = 4 }, "MaskSubType 4 and MaskSubCategoryID nil" },
        {
            "a People selection outside the parts",
            { MaskSubType = 3, MaskSubCategoryID = 99 },
            "MaskSubType 3 and MaskSubCategoryID 99",
        },
    }) do
        local what, selector, named = case[1], case[2], case[3]
        it("mask_preset_refuses_place_bound_components: refuses " .. what .. ", writing no preset", function()
            local correction = subjectCorrection()
            correction.CorrectionMasks[1].MaskSubType = selector.MaskSubType
            correction.CorrectionMasks[1].MaskSubCategoryID = selector.MaskSubCategoryID
            local donor = source("7", { gradientCorrection("G1", "Sky line"), correction })
            local _, Handler, state = setup({ photos = { donor } })

            local class, problem, written = capture(Handler, "7", "Objects v1", { "Exposure2012" })

            assert.are.equal("failed", class)
            assert.truthy(problem:find(named, 1, true))
            assert.truthy(problem:find("object scribble or a person instance", 1, true))
            assert.are.same({}, state.pluginPresets)
            assert.are.same({}, written)
        end)
    end

    it(
        "mask_preset_checks_the_pinned_entry_format: captures the Subject ID-free and refuses a multi-sample range",
        function()
            local range = gradientCorrection("R1", "Color Range")
            range.CorrectionMasks[1] = {
                What = "Mask/RangeMask",
                MaskID = "R1-tool",
                CorrectionRangeMask = {
                    Type = 1,
                    ColorAmount = 0.5,
                    PointModels = { "0.1 0.2 0.3 0.1 0.1 0", "0.4 0.5 0.6 0.1 0.1 0" },
                },
            }
            local subjectSource, rangeSource = source("7", { subjectCorrection() }), source("6", { range })
            local photo = target(nil)
            local _, Handler, state = setup({ photos = { subjectSource, rangeSource, photo } })

            local class, problem, written = capture(Handler, "6", "Range v1", { "Exposure2012" })

            assert.are.equal("failed", class)
            assert.truthy(problem:find("a color range needs exactly one PointModels entry", 1, true))
            assert.are.same({}, state.pluginPresets)
            assert.are.same({}, written)

            assert.are.equal("answered", (capture(Handler, "7", "Subject v1")))
            local captured = state.pluginPresets[1]
            assert.are.same({}, idsIn(state.contents[captured:getFile()]))
            assert.are.same({ deepCopy(SUBJECT_SEED) }, state.contents[captured:getFile()].MaskGroupBasedCorrections)
            assert.is_nil(photo:getRawMetadata("__appliedPreset"))
        end
    )

    it("mask_preset_with_brush_and_range_applies: reads a preset holding a brush stroke and a colour range", function()
        local brush = {
            What = "Correction",
            CorrectionName = "Brush",
            CorrectionMasks = {
                {
                    What = "Mask/Aggregate",
                    Masks = {
                        {
                            What = "Mask/Paint",
                            Dabs = { "d 0.100000 0.850000", "d 0.125000 0.850000" },
                            Radius = 0.05,
                            Flow = 1,
                            CenterWeight = 0,
                        },
                    },
                },
            },
        }
        local range = {
            What = "Correction",
            CorrectionName = "Color Range",
            CorrectionMasks = {
                {
                    What = "Mask/RangeMask",
                    CorrectionRangeMask = { Type = 1, ColorAmount = 0.5, PointModels = { "0.1 0.2 0.3 0.1 0.1 0" } },
                },
            },
        }
        local stored = { MaskGroupBasedCorrections = { brush, range } }
        local preset = fakePreset("Local v1", { uuid = "plugin-local", settings = stored })
        preset.getSetting = function() return deepCopy(stored) end
        local photo = target(nil)
        local _, Handler = setup({ photos = { photo }, pluginPresets = { preset } })

        local class, answer = apply(Handler, { photo_ids = { "9" }, preset_name = "Local v1" })

        assert.are.same({ "answered", 1 }, { class, answer.data and answer.data.applied })
        assert.are.equal(2, #photo:getDevelopSettings().MaskGroupBasedCorrections)
    end)

    it(
        "mask_preset_format_is_checked_at_apply: refuses a preset whose masks are off the format, applying nothing",
        function()
            local range = {
                What = "Correction",
                CorrectionName = "Color Range",
                CorrectionMasks = {
                    {
                        What = "Mask/RangeMask",
                        CorrectionRangeMask = {
                            Type = 1,
                            ColorAmount = 0.5,
                            PointModels = { "0.1 0.2 0.3 0.1 0.1 0", "0.4 0.5 0.6 0.1 0.1 0" },
                        },
                    },
                },
            }
            local edited =
                fakePreset("Range v1", { uuid = "plugin-range", settings = { MaskGroupBasedCorrections = { range } } })
            local photo = target(nil)
            local _, Handler = setup({ photos = { photo }, pluginPresets = { edited } })

            local class, answer, written = apply(Handler, { photo_ids = { "9" }, preset_name = "Range v1" })

            assert.are.same({ "answered", nil }, { class, answer.data })
            assert.truthy(answer.failed[1].reason:find("a color range needs exactly one PointModels entry", 1, true))
            assert.is_nil(photo:getRawMetadata("__appliedPreset"))
            assert.are.same({}, written)
        end
    )

    it("mask_preset_read_back_mismatch_is_unknown: names the masks and restores nothing", function()
        local photo = target({ gradientCorrection("G1", "Linear Gradient") })
        local applyPreset = photo.applyDevelopPreset
        photo.applyDevelopPreset = function(...)
            applyPreset(...)
            photo:getDevelopSettings().MaskGroupBasedCorrections[1].CorrectionMasks[1].MaskSubType = 2
        end
        local _, Handler = setup({ photos = { photo }, pluginPresets = { maskPreset("Subject v1") } })

        local class, answer = apply(Handler, { photo_ids = { "9" }, preset_name = "Subject v1", replace_masks = true })

        assert.are.same({ "answered", nil }, { class, answer.data })
        local reason = answer.unknown[1].reason
        assert.truthy(reason:find("MaskSubType", 1, true))
        assert.truthy(reason:find('G1 ("Linear Gradient")', 1, true))
        assert.is_nil(photo:getRawMetadata("__writes"))
        assert.is_nil(photo:getRawMetadata("__aiUpdateCalls"))
    end)

    it("mask_preset_is_read_inside_the_gate: a preset that changed or cannot be read applies nothing", function()
        local stored = { Exposure2012 = 0.5 }
        local changing = fakePreset("Changing v1", { uuid = "plugin-changing" })
        changing.getSetting = function() return deepCopy(stored) end
        local photo = target({ gradientCorrection("G1", "Linear Gradient") })
        local catalog, Handler = setup({
            photos = { photo },
            pluginPresets = { changing },
            maskWriteAdmission = {
                status = function() return {} end,
                requireAdmitted = function() require("shared/Reply").refuse("not certified") end,
            },
        })
        onPresetGate(catalog, function() stored.MaskGroupBasedCorrections = { deepCopy(SUBJECT_SEED) } end)

        local class, answer, written = apply(Handler, { photo_ids = { "9" }, preset_name = "Changing v1" })

        assert.are.same({ "answered", nil }, { class, answer.data })
        assert.are.equal("9", answer.failed[1].photo_id)
        assert.is_nil(photo:getRawMetadata("__appliedPreset"))
        assert.are.same({}, written)

        local reads = 0
        local flaky = fakePreset("Flaky v1", { uuid = "plugin-flaky" })
        flaky.getSetting = function()
            reads = reads + 1
            if reads > 1 then error("preset file unreadable") end
            return { MaskGroupBasedCorrections = { deepCopy(SUBJECT_SEED) } }
        end
        local other = target(nil)
        local _, flakyHandler = setup({ photos = { other }, pluginPresets = { flaky } })

        class, answer, written = apply(flakyHandler, { photo_ids = { "9" }, preset_name = "Flaky v1" })

        assert.are.same({ "answered", nil }, { class, answer.data })
        assert.are.equal("9", answer.failed[1].photo_id)
        assert.is_nil(other:getRawMetadata("__appliedPreset"))
        assert.are.same({}, written)
    end)

    it(
        "mask_preset_refusal_before_write_is_failed: another editor's change does not make a refused photo unknown",
        function()
            local photo = target(nil)
            local preset = fakePreset("Subject v1", {
                uuid = "plugin-subject",
                settings = { Exposure2012 = 0.2, MaskGroupBasedCorrections = { deepCopy(SUBJECT_SEED) } },
            })
            local catalog, Handler = setup({ photos = { photo }, pluginPresets = { preset } })
            onPresetGate(catalog, function()
                local settings = photo:getDevelopSettings()
                settings.Exposure2012 = 1.5
                settings.MaskGroupBasedCorrections = { gradientCorrection("G9", "Their Gradient") }
            end)

            local class, answer, written = apply(Handler, { photo_ids = { "9" }, preset_name = "Subject v1" })

            assert.are.same({ "answered", nil, nil }, { class, answer.data, answer.unknown })
            assert.truthy(answer.failed[1].reason:find("replace_masks", 1, true))
            assert.are.same({}, written)
        end
    )

    it(
        "mask_preset_capture_refuses_what_apply_refuses: a long brush stroke travels, a too-deep entry is refused",
        function()
            local dabs = { "f 1.000000" }
            for index = 1, 2000 do
                dabs[#dabs + 1] = string.format("d %.6f 0.500000", index / 4000)
            end
            local brush = gradientCorrection("B1", "Brush")
            brush.CorrectionMasks[1] = {
                What = "Mask/Aggregate",
                MaskID = "B1-tool",
                Masks = { { What = "Mask/Paint", Dabs = dabs, Radius = 0.05, Flow = 1, CenterWeight = 0 } },
            }
            local photo = target(nil)
            local _, Handler = setup({ photos = { source("7", { brush }), photo } })

            assert.are.equal("answered", (capture(Handler, "7", "Brush v1")))
            local class, answer = apply(Handler, { photo_ids = { "9" }, preset_name = "Brush v1" })

            assert.are.same({ "answered", 1 }, { class, answer.data and answer.data.applied })

            local deep = subjectCorrection()
            deep.CorrectionMasks[1].Extra = { { { { 1 } } } }
            local _, deepHandler, state = setup({ photos = { source("6", { deep }) } })

            local refused, problem, written = capture(deepHandler, "6", "Deep v1")

            assert.are.equal("failed", refused)
            assert.truthy(problem:find("unsupported nested values", 1, true))
            assert.are.same({}, state.pluginPresets)
            assert.are.same({}, written)
        end
    )

    it("mask_preset_capture_needs_named_source: an unnamed source mask writes nothing", function()
        local unnamed = subjectCorrection()
        unnamed.CorrectionID = nil
        local _, Handler, state = setup({ photos = { source("7", { unnamed }) } })

        local class, problem, written = capture(Handler, "7", "Unnamed v1")

        assert.are.equal("failed", class)
        assert.truthy(problem:find("CorrectionID", 1, true))
        assert.are.same({}, state.pluginPresets)
        assert.are.same({}, written)
    end)

    it("mask_preset_read_back_polls_and_compares_both_ways: extra local adjustments are a mismatch", function()
        local function applied(change)
            local photo = target(nil)
            local applyPreset = photo.applyDevelopPreset
            photo.applyDevelopPreset = function(...)
                applyPreset(...)
                change(photo:getDevelopSettings().MaskGroupBasedCorrections)
            end
            local _, Handler = setup({ photos = { photo }, pluginPresets = { maskPreset("Subject v1") } })
            return photo, apply(Handler, { photo_ids = { "9" }, preset_name = "Subject v1" })
        end

        local photo, class, answer = applied(function(masks) masks[1].LocalClarity2012 = 0.8 end)

        assert.are.same({ "answered", nil }, { class, answer.data })
        assert.truthy(answer.unknown[1].reason:find("LocalClarity2012", 1, true))
        assert.is_nil(photo:getRawMetadata("__aiUpdateCalls"))

        local _, neutralClass, neutralAnswer = applied(function(masks)
            masks[1].LocalClarity2012 = 0
            masks[1].CorrectionID = "NEW1"
            masks[1].CorrectionMasks[1].MaskInverted = false
        end)

        assert.are.same({ "answered", 1 }, { neutralClass, neutralAnswer.data and neutralAnswer.data.applied })

        local late = target(nil)
        local applyPreset, landed = late.applyDevelopPreset, nil
        late.applyDevelopPreset = function(...)
            applyPreset(...)
            landed = late:getDevelopSettings().MaskGroupBasedCorrections
            late:getDevelopSettings().MaskGroupBasedCorrections = {}
        end
        local read, reads = late.getDevelopSettings, 0
        late.getDevelopSettings = function(self)
            local settings = read(self)
            if landed then
                reads = reads + 1
                if reads == 3 then settings.MaskGroupBasedCorrections = landed end
            end
            return settings
        end
        local _, Handler = setup({ photos = { late }, pluginPresets = { maskPreset("Subject v1") } })

        class, answer = apply(Handler, { photo_ids = { "9" }, preset_name = "Subject v1" })

        assert.are.same({ "answered", 1 }, { class, answer.data and answer.data.applied })
    end)

    it("mask_preset_unknown_names_replaced_masks: a failed final read still names the replaced masks", function()
        local photo = target({ gradientCorrection("G1", "Linear Gradient") })
        local confirming = false
        local read = photo.getDevelopSettings
        photo.getDevelopSettings = function(self)
            if confirming then error("catalog unreadable") end
            return read(self)
        end
        local _, Handler = setup({
            photos = { photo },
            pluginPresets = { maskPreset("Subject v1") },
            tasks = {
                sleep = function(seconds)
                    if seconds >= 1 then confirming = true end
                end,
                pcall = pcall,
            },
        })

        local class, answer = apply(Handler, { photo_ids = { "9" }, preset_name = "Subject v1", replace_masks = true })

        assert.are.same({ "answered", nil }, { class, answer.data })
        assert.truthy(
            answer.unknown[1].reason:find('the preset replaced the photo\'s masks G1 ("Linear Gradient")', 1, true)
        )
    end)

    it("mask_preset_unknown_outcomes_name_replaced_masks: a raising apply and a lost scalar still name them", function()
        local raising = target({ gradientCorrection("G1", "Linear Gradient") })
        local applyPreset = raising.applyDevelopPreset
        raising.applyDevelopPreset = function(...)
            applyPreset(...)
            error("Lightroom raised after applying")
        end
        local _, Handler = setup({ photos = { raising }, pluginPresets = { maskPreset("Subject v1") } })

        local class, answer = apply(Handler, { photo_ids = { "9" }, preset_name = "Subject v1", replace_masks = true })

        assert.are.same({ "answered", nil }, { class, answer.data })
        assert.truthy(
            answer.unknown[1].reason:find(
                'the preset may have replaced the photo\'s masks G1 ("Linear Gradient")',
                1,
                true
            )
        )

        local losing = target({ gradientCorrection("G1", "Linear Gradient") })
        local confirming = false
        local read = losing.getDevelopSettings
        losing.getDevelopSettings = function(self)
            local settings = read(self)
            if confirming then settings.Exposure2012 = nil end
            return settings
        end
        local mixed = fakePreset("Mixed v1", {
            uuid = "plugin-mixed",
            settings = { Exposure2012 = 0.4, MaskGroupBasedCorrections = { deepCopy(SUBJECT_SEED) } },
        })
        local _, mixedHandler = setup({
            photos = { losing },
            pluginPresets = { mixed },
            tasks = {
                sleep = function(seconds)
                    if seconds >= 1 then confirming = true end
                end,
                pcall = pcall,
            },
        })

        local mixedClass, mixedAnswer =
            apply(mixedHandler, { photo_ids = { "9" }, preset_name = "Mixed v1", replace_masks = true })

        assert.are.same({ "answered", nil }, { mixedClass, mixedAnswer.data })
        local reason = mixedAnswer.unknown[1].reason
        assert.truthy(reason:find("Exposure2012", 1, true))
        assert.truthy(reason:find('the preset replaced the photo\'s masks G1 ("Linear Gradient")', 1, true))
    end)

    it("mask_preset_read_back_judges_visibility: a hidden mask shown, or a shown one hidden, is unknown", function()
        local function applied(seedActive, storedActive)
            local seed = deepCopy(SUBJECT_SEED)
            seed.CorrectionActive = seedActive
            local preset =
                fakePreset("Seen v1", { uuid = "plugin-seen", settings = { MaskGroupBasedCorrections = { seed } } })
            local photo = target(nil)
            local applyPreset = photo.applyDevelopPreset
            photo.applyDevelopPreset = function(...)
                applyPreset(...)
                photo:getDevelopSettings().MaskGroupBasedCorrections[1].CorrectionActive = storedActive
            end
            local _, Handler = setup({ photos = { photo }, pluginPresets = { preset } })
            local class, answer = apply(Handler, { photo_ids = { "9" }, preset_name = "Seen v1" })
            return class, answer, photo
        end

        for _, case in ipairs({ { false, nil }, { nil, false } }) do
            local class, answer, photo = applied(case[1], case[2])
            assert.are.same({ "answered", nil }, { class, answer.data })
            assert.truthy(answer.unknown[1].reason:find("CorrectionActive", 1, true))
            assert.is_nil(photo:getRawMetadata("__aiUpdateCalls"))
        end
        local class, answer = applied(true, nil)
        assert.are.same({ "answered", 1 }, { class, answer.data and answer.data.applied })
    end)

    it(
        "mask_preset_read_back_judges_mask_activity: a tool switched off by an unwritten MaskActive is unknown",
        function()
            local function applied(seedActive, storedActive)
                local seed = deepCopy(SUBJECT_SEED)
                seed.CorrectionMasks[1].MaskActive = seedActive
                local preset = fakePreset(
                    "Active v1",
                    { uuid = "plugin-active", settings = { MaskGroupBasedCorrections = { seed } } }
                )
                local photo = target(nil)
                local applyPreset = photo.applyDevelopPreset
                photo.applyDevelopPreset = function(...)
                    applyPreset(...)
                    photo:getDevelopSettings().MaskGroupBasedCorrections[1].CorrectionMasks[1].MaskActive = storedActive
                end
                local _, Handler = setup({ photos = { photo }, pluginPresets = { preset } })
                local class, answer = apply(Handler, { photo_ids = { "9" }, preset_name = "Active v1" })
                return class, answer, photo
            end

            for _, case in ipairs({ { nil, false }, { false, nil } }) do
                local class, answer, photo = applied(case[1], case[2])
                assert.are.same({ "answered", nil }, { class, answer.data })
                assert.truthy(answer.unknown[1].reason:find("MaskActive", 1, true))
                assert.is_nil(photo:getRawMetadata("__aiUpdateCalls"))
            end
            for _, case in ipairs({ { nil, true }, { true, nil } }) do
                local class, answer = applied(case[1], case[2])
                assert.are.same({ "answered", 1 }, { class, answer.data and answer.data.applied })
            end
        end
    )

    it("mask_preset_geometry_only_runs_one_update: a gradient-only preset is updated once", function()
        local seed = gradientCorrection("G1", "Linear Gradient")
        seed.CorrectionID, seed.CorrectionMasks[1].MaskID = nil, nil
        local preset = fakePreset("Gradient v1", {
            uuid = "plugin-gradient",
            settings = { MaskGroupBasedCorrections = { seed } },
        })
        local photo = target(nil)
        local _, Handler = setup({ photos = { photo }, pluginPresets = { preset } })

        local class, answer = apply(Handler, { photo_ids = { "9" }, preset_name = "Gradient v1" })

        assert.are.same({ "answered", 1 }, { class, answer.data and answer.data.applied })
        assert.are.equal(1, photo:getRawMetadata("__aiUpdateCalls"))
    end)

    it("mask_preset_needs_source_masks: refuses a source without masks, writing no preset", function()
        local _, Handler, state = setup({ photos = { source("7", nil) } })

        local class, problem, written = capture(Handler, "7", "Empty v1", { "Exposure2012" })

        assert.are.same({ "failed", "The source photo has no masks to save" }, { class, problem })
        assert.are.same({}, state.pluginPresets)
        assert.are.same({}, written)
    end)

    it(
        "mask_preset_replacement_needs_consent_and_names_masks: refuses without replace_masks, names them with it",
        function()
            local held = { gradientCorrection("G1", "Linear Gradient") }
            local photo = target(deepCopy(held))
            local catalog, Handler = setup({ photos = { photo }, pluginPresets = { maskPreset("Subject v1") } })

            local class, answer, written = apply(Handler, { photo_ids = { "9" }, preset_name = "Subject v1" })

            assert.are.same({ "answered", nil }, { class, answer.data })
            assert.truthy(answer.failed[1].reason:find("replace_masks", 1, true))
            assert.are.same({}, written)
            assert.are.same(held, photo:getDevelopSettings().MaskGroupBasedCorrections)

            onPresetGate(catalog, function()
                local masks = photo:getDevelopSettings().MaskGroupBasedCorrections
                masks[#masks + 1] = gradientCorrection("G2", "Late Gradient")
            end)
            class, answer = apply(Handler, { photo_ids = { "9" }, preset_name = "Subject v1", replace_masks = true })

            assert.are.equal("answered", class)
            assert.are.same({
                {
                    photo_id = "9",
                    masks = { { mask_id = "G1", name = "Linear Gradient" }, { mask_id = "G2", name = "Late Gradient" } },
                },
            }, answer.data.replaced_masks)
        end
    )

    it("exported_mask_preset_is_stripped: the exported file holds the kept selectors and no donor data", function()
        local donor = source("7", { subjectCorrection() })
        local _, Handler, state = setup({ photos = { donor } })
        capture(Handler, "7", "Subject v1", { "Exposure2012" })

        local exported = Handler.exportDevelopPreset({
            preset_name = "Subject v1",
            preset_scope = "plugin",
            destination_dir = "/exports",
        })

        local file = state.contents[exported.destination]
        local correction = file.MaskGroupBasedCorrections[1]
        local component = correction.CorrectionMasks[1]
        assert.are.equal(0.3, file.Exposure2012)
        assert.are.same(
            { 1, "0F9F74C0959B4245A14685BE0828F9E5", "199981E456734B3CAC2055657E8DD25B", 0.154297, 0.328638 },
            {
                component.MaskSubType,
                component.MaskSyncID,
                correction.CorrectionSyncID,
                correction.CorrectionReferenceX,
                correction.CorrectionReferenceY,
            }
        )
        for _, key in ipairs({
            "MaskDigest",
            "InputDigest",
            "InputDigestVersion",
            "LocalInputDigest",
            "LocalInputDigestVersion",
            "ModelVersion",
            "FullMaskSize",
            "Origin",
            "ReferencePoint",
            "WholeImageArea",
            "ErrorReason",
            "MaskID",
        }) do
            assert.is_nil(component[key], key)
        end
        assert.is_nil(correction.CorrectionID)
    end)
end)

local function editedBeforeGate(target, title, edit)
    local gate = {}
    local read, metadata = target.getDevelopSettings, target.getRawMetadata
    target.getDevelopSettings = function(...) return deepCopy(read(...)) end
    target.getRawMetadata = function(self, key)
        if key == "fileFormat" and gate.kindReads then
            gate.kindReads[#gate.kindReads + 1] = gate.open and "inside" or "outside"
        end
        return metadata(self, key)
    end
    function gate.arrange(catalog)
        local withWriteAccessDo = catalog.withWriteAccessDo
        gate.kindReads = {}
        catalog.withWriteAccessDo = function(self, name, fn, ...)
            if name == title then
                local stored = target:getDevelopSettings()
                edit(stored)
                target:setRawMetadata("developSettings", stored)
            end
            return withWriteAccessDo(self, name, function()
                gate.open = true
                local ok, value = pcall(fn)
                gate.open = false
                if not ok then error(value, 0) end
            end, ...)
        end
    end
    return gate
end

describe("HandlerDevelop.setProfile", function()
    local COLOR =
        { Name = "Adobe Color", UUID = "B952C231111CD8E0ECCF14B86BAA7077", Amount = 1, SupportsAmount = false }
    local LISTED = (function()
        local file = assert(io.open("server/tests/fixtures/profiles/listed.json", "r"))
        local listed = require("shared/JSON"):decode(file:read("*a"))
        file:close()
        return listed
    end)()
    local WRITES = {
        ["Camera Monochrome"] = { CameraProfile = "Camera Monochrome", Look = {}, ConvertToGrayscale = true },
        ["B&W 01"] = {
            ConvertToGrayscale = true,
            Look = {
                Name = "B&W 01",
                UUID = "D4C8F3E1A9B24B6C8E7F0A1B2C3D4E01",
                Amount = 1,
                SupportsAmount = true,
                Parameters = { ConvertToGrayscale = true, RGBTable = "0A0B0C0D0E0F10111213141516171819" },
            },
            Table_0A0B0C0D0E0F10111213141516171819 = "fixture-bw-table",
        },
        ["Adobe Color"] = {
            CameraProfile = "Adobe Standard",
            Look = {
                Name = "Adobe Color",
                UUID = "B952C231111CD8E0ECCF14B86BAA7077",
                Amount = 1,
                SupportsAmount = false,
                SupportsMonochrome = false,
                SupportsOutputReferred = false,
                Copyright = "© 2018 Adobe Systems, Inc.",
                Group = { ["x-default"] = "Profiles" },
                Parameters = {
                    Version = "10.3",
                    CameraProfile = "Adobe Standard",
                    LookTable = "E1095149FDB39D7A057BAB208837E2E1",
                    ToneCurvePV2012 = { 0, 0, 22, 16, 255, 255 },
                },
            },
            Table_E1095149FDB39D7A057BAB208837E2E1 = "fixture-look-table",
        },
        ["Artistic 01"] = {
            Look = {
                Name = "Artistic 01",
                UUID = "DEA6FAEE53043AC17C1EB384D11F32F7",
                Amount = 1,
                SupportsAmount = true,
                SupportsMonochrome = false,
                SupportsOutputReferred = true,
                Copyright = "© 2018 Adobe Systems, Inc.",
                Group = { ["x-default"] = "Artistic" },
                Parameters = { Version = "10.3", RGBTable = "BD510A12D9BF555B0328CD473B1392E0", RGBTableAmount = 0.5 },
            },
            Table_BD510A12D9BF555B0328CD473B1392E0 = "fixture-rgb-table",
        },
    }

    local function listedAs(name, camera)
        for _, profile in ipairs(LISTED) do
            if profile.name == name and (camera == nil or profile.camera == camera) then return deepCopy(profile) end
        end
        error("no listed profile " .. name)
    end

    local function candidate(name, camera)
        local profile = listedAs(name, camera)
        profile.settings = WRITES[name] and deepCopy(WRITES[name]) or { CameraProfile = name, Look = {} }
        return profile
    end

    local function basesOf(candidates)
        local wanted, bases = {}, {}
        for _, profile in ipairs(candidates) do
            if profile.base then wanted[profile.base] = true end
        end
        for _, profile in ipairs(LISTED) do
            if profile.kind == "dcp" and wanted[profile.name] then bases[#bases + 1] = deepCopy(profile) end
        end
        return bases
    end

    local function photoOf(settings, opts)
        opts = opts or {}
        local meta = {
            id = "1",
            path = "/a.cr3",
            fileFormat = opts.format or "RAW",
            cameraMake = opts.make == nil and "Canon" or opts.make or nil,
            cameraModel = opts.model or "Canon EOS R7",
            developSettings = settings,
            applyAlso = opts.also,
        }
        return helper.fakePhoto(meta)
    end

    local function colorRaw(extra)
        local settings = {
            CameraProfile = "Adobe Standard",
            ConvertToGrayscale = false,
            Look = deepCopy(COLOR),
            Exposure2012 = 0.3,
        }
        for key, value in pairs(extra or {}) do
            settings[key] = value
        end
        return photoOf(settings)
    end

    local function rawPhoto(settings) return photoOf(settings) end

    local function setProfile(Handler, candidates)
        return helper.onePhoto(
            Handler.setProfile(
                { photo_ids = { "1" }, candidates = candidates, bases = basesOf(candidates) },
                helper.requestContext()
            )
        )
    end

    local function setColor(Handler) return setProfile(Handler, { candidate("Adobe Color") }) end

    it("lists and sets the one camera profile made for a model another model's name extends by a suffix", function()
        local photo = photoOf(
            { CameraProfile = "Adobe Standard", ConvertToGrayscale = false, Look = deepCopy(COLOR) },
            { make = "Phase One", model = "P45+" }
        )
        local candidates = {}
        for index, camera in ipairs({ "Phase One P45", "Phase One P45+" }) do
            candidates[index] = candidate("Camera Standard", "Canon EOS R7")
            candidates[index].camera = camera
        end
        local _, Handler = setup({ photos = { photo } })

        local listed = Handler.profileChoices({ photo_ids = { "1" }, profiles = candidates })
        local reply = setProfile(Handler, candidates)

        assert.are.same({ { index = 2, treatment = "color", settable = true } }, listed.choices)
        assert.are.same({ photo_id = "1", treatment = "color", profile = "Camera Standard" }, reply)
        assert.are.equal("Camera Standard", photo:getDevelopSettings().CameraProfile)
    end)

    it("confirms a profile with a warning when unrelated increments become unavailable", function()
        local photo = colorRaw({ IncrementalTemperature = 0, IncrementalTint = 0 })
        local apply = photo.applyDevelopSettings
        photo.applyDevelopSettings = function(...)
            apply(...)
            local saved = photo:getDevelopSettings()
            saved.IncrementalTemperature, saved.IncrementalTint = -999999, -999999
        end
        local _, Handler = setup({ photos = { photo } })
        local context = helper.requestContext()
        local candidates = { candidate("Adobe Color") }
        local reply =
            Handler.setProfile({ photo_ids = { "1" }, candidates = candidates, bases = basesOf(candidates) }, context)
        assert.is_nil(reply.unknown)
        assert.matches("IncrementalTemperature.*IncrementalTint", table.concat(context.warnings))
    end)

    it("confirms an amount with an unrelated unavailable pair", function()
        local photo = colorRaw({
            Look = deepCopy(WRITES["Artistic 01"].Look),
            IncrementalTemperature = -999999,
            IncrementalTint = -999999,
        })
        local _, Handler = setup({ photos = { photo } })
        local context = helper.requestContext()
        local reply = Handler.setProfile({ photo_ids = { "1" }, amount = 70 }, context)
        assert.is_nil(reply.unknown)
        assert.is_nil(reply.failed)
        assert.are.equal(70, reply.data.results[1].amount)
        assert.are.same({}, context.warnings)
    end)

    it("sets the profile photo by photo, each photo with its own outcome", function()
        local function raw(id, settings)
            return helper.fakePhoto({
                id = id,
                path = "/" .. id .. ".cr3",
                fileFormat = "RAW",
                cameraMake = "Canon",
                cameraModel = "Canon EOS R7",
                developSettings = settings,
            })
        end
        local color = { CameraProfile = "Adobe Standard", ConvertToGrayscale = false, Look = deepCopy(COLOR) }
        local photos = {
            raw("1", deepCopy(color)),
            raw("2", { CameraProfile = "Adobe Standard", ConvertToGrayscale = true, Look = deepCopy(COLOR) }),
            raw("3", deepCopy(color)),
        }
        local _, Handler = setup({ photos = photos })
        local candidates = { candidate("Artistic 01") }

        local reply = Handler.setProfile(
            { photo_ids = { "1", "2", "3" }, candidates = candidates, bases = basesOf(candidates) },
            helper.requestContext()
        )

        assert.are.same({
            results = {
                { photo_id = "1", treatment = "color", profile = "Artistic 01", amount = 100 },
                { photo_id = "3", treatment = "color", profile = "Artistic 01", amount = 100 },
            },
        }, reply.data)
        assert.are.equal(1, #reply.failed)
        assert.are.equal("2", reply.failed[1].photo_id)
        assert.matches("set_treatment", reply.failed[1].reason)
        assert.is_nil(photos[2]:getRawMetadata("__appliedSettings"))
        assert.are.same(WRITES["Artistic 01"].Look, photos[3]:getDevelopSettings().Look)
    end)

    it(
        "lists_the_profiles_a_photo_can_take: each photo gets its compatible profiles, settable or with the reason",
        function()
            local function listed(photo)
                local _, Handler = setup({ photos = { photo } })
                local reply = Handler.profileChoices({ photo_ids = { "1" }, profiles = LISTED })
                local choices = {}
                for _, choice in ipairs(reply.choices) do
                    local profile = LISTED[choice.index]
                    if profile.monochrome then assert.are.equal("black_and_white", choice.treatment) end
                    local name = profile.name .. (profile.camera and " (" .. profile.camera .. ")" or "")
                    assert.are.equal(choice.settable, choice.reason == nil)
                    choices[name] = choice.reason or true
                end
                return choices, reply
            end
            local function expect(expected, actual)
                local names = {}
                for name in pairs(actual) do
                    names[name] = true
                end
                for name, reason in pairs(expected) do
                    assert.is_true(names[name], name)
                    if reason == true then
                        assert.are.equal(true, actual[name], name)
                    else
                        assert.is_string(actual[name], name)
                        assert.matches(reason, actual[name], 1, true)
                    end
                    names[name] = nil
                end
                assert.are.same({}, names)
            end
            local ADAPTIVE = "requires per-photo AI data"
            local APPLE = "its base camera profile Apple Embedded Color Profile is not installed for this camera"
            local RENDERED = "a profile on a rendered photo (JPEG, TIFF) is not settable yet"

            local r7, r7Reply = listed(colorRaw())
            expect({
                ["Adobe Color"] = true,
                ["Adobe Monochrome"] = true,
                ["Artistic 01"] = true,
                ["B&W 01"] = true,
                ["Apple Embedded Look"] = APPLE,
                ["Adaptive: Portrait"] = ADAPTIVE,
                ["Warm Base"] = true,
                ["Adobe Standard (Canon EOS R7)"] = true,
                ["Camera Monochrome (Canon EOS R7)"] = true,
                ["Camera Standard (Canon EOS R7)"] = true,
                ["My Portrait (Canon EOS R7)"] = true,
                ["ND Filter (Canon EOS R7)"] = true,
                ["Studio (B&W) (Canon EOS R7)"] = true,
            }, r7)
            assert.are.same(
                { photo_id = "1", camera = "Canon EOS R7", camera_matched = true },
                { photo_id = r7Reply.photo_id, camera = r7Reply.camera, camera_matched = r7Reply.camera_matched }
            )

            local fuji =
                listed(photoOf({ CameraProfile = "Camera PROVIA/Standard" }, { make = "FUJIFILM", model = "X-T4" }))
            expect({
                ["Adobe Color"] = true,
                ["Adobe Monochrome"] = true,
                ["Artistic 01"] = "settable only on a photo on Adobe Standard; this photo is on Camera PROVIA/Standard",
                ["B&W 01"] = "settable only on a photo on Adobe Standard",
                ["Camera Sepia"] = "its table 918A032B5CD5DD34BC6CEF2DADD6372B is not in its file",
                ["Apple Embedded Look"] = APPLE,
                ["Adaptive: Portrait"] = ADAPTIVE,
                ["Warm Base"] = true,
                ["Adobe Standard (Fujifilm X-T4)"] = true,
                ["Camera Monotone (Fujifilm X-T4)"] = true,
                ["Camera PROVIA/Standard (Fujifilm X-T4)"] = true,
            }, fuji)

            local jpeg, jpegReply = listed(photoOf({ CameraProfile = "Embedded" }, { format = "JPG" }))
            expect({ ["Artistic 01"] = RENDERED, ["B&W 01"] = RENDERED, ["Adaptive: Portrait"] = RENDERED }, jpeg)
            assert.is_nil(jpegReply.camera_matched)

            local _, unmatched = listed(photoOf({ CameraProfile = "Adobe Standard" }, { model = "Canon EOS Kiss X10" }))
            assert.are.equal(false, unmatched.camera_matched)

            local sony, sonyReply =
                listed(photoOf({ CameraProfile = "Adobe Standard" }, { make = "SONY", model = "ILCE-7M4" }))
            local SONY_BASE = "its base camera profile Adobe Standard is not installed for this camera"
            expect({
                ["Adobe Color"] = SONY_BASE,
                ["Adobe Monochrome"] = SONY_BASE,
                ["Artistic 01"] = true,
                ["B&W 01"] = true,
                ["Apple Embedded Look"] = APPLE,
                ["Adaptive: Portrait"] = ADAPTIVE,
                ["Warm Base"] = SONY_BASE,
                ["Camera BW (Sony ILCE-7M4)"] = true,
            }, sony)
            assert.are.equal("SONY ILCE-7M4", sonyReply.camera)

            local _, makeless = listed(photoOf({ CameraProfile = "Adobe Standard" }, { make = false }))
            assert.are.same({ "Canon EOS R7", true }, { makeless.camera, makeless.camera_matched })

            local DNG = "a profile on a DNG is not settable yet: whether this DNG holds raw data is not established"
            local dng = listed(photoOf({ CameraProfile = "Adobe Standard" }, { format = "DNG" }))
            expect({ ["Artistic 01"] = DNG, ["B&W 01"] = DNG, ["Adaptive: Portrait"] = DNG }, dng)
        end
    )

    it("lists_unaddressable_duplicates_as_not_settable: two profiles no selector tells apart", function()
        local profiles = deepCopy(LISTED)
        local copy = listedAs("Camera Standard", "Canon EOS R7")
        local artistic = listedAs("Artistic 01")
        artistic.uuid = "0000000000000000000000000000A001"
        profiles[#profiles + 1] = copy
        profiles[#profiles + 1] = artistic
        local _, Handler = setup({ photos = { colorRaw() } })

        local reply = Handler.profileChoices({ photo_ids = { "1" }, profiles = profiles })

        local seen = {}
        for _, choice in ipairs(reply.choices) do
            local profile = profiles[choice.index]
            if profile.name == "Camera Standard" or profile.name == "Artistic 01" then
                seen[#seen + 1] = { profile.name, choice.settable, choice.reason }
            end
        end
        local SAME = "another profile listed for this photo has the same name and group, so set_profile cannot pick it"
        assert.are.same({
            { "Artistic 01", true },
            { "Camera Standard", false, SAME },
            { "Camera Standard", false, SAME },
            { "Artistic 01", true },
        }, seen)
    end)

    it(
        "set_profile_writes_look_or_dcp: one ordinary write the photo reads back, and the amount mode after it",
        function()
            local ARTISTIC = deepCopy(WRITES["Artistic 01"].Look)
            for _, case in ipairs({
                {
                    start = { CameraProfile = "Adobe Standard", ConvertToGrayscale = true },
                    name = "B&W 01",
                    reply = { photo_id = "1", treatment = "black_and_white", profile = "B&W 01", amount = 100 },
                    amount = 70,
                },
                {
                    start = { CameraProfile = "Adobe Standard", ConvertToGrayscale = false, Look = deepCopy(COLOR) },
                    name = "Camera Monochrome",
                    reply = { photo_id = "1", treatment = "black_and_white", profile = "Camera Monochrome" },
                },
                {
                    start = { CameraProfile = "Adobe Standard", Look = deepCopy(ARTISTIC) },
                    name = "Adobe Color",
                    reply = { photo_id = "1", treatment = "color", profile = "Adobe Color", amount = 100 },
                },
                {
                    start = { CameraProfile = "Camera Standard", ConvertToGrayscale = false },
                    name = "Adobe Color",
                    reply = { photo_id = "1", treatment = "color", profile = "Adobe Color", amount = 100 },
                },
                {
                    start = { CameraProfile = "Adobe Standard", Look = deepCopy(COLOR) },
                    name = "Artistic 01",
                    reply = { photo_id = "1", treatment = "color", profile = "Artistic 01", amount = 100 },
                    amount = 70,
                },
                {
                    start = { CameraProfile = "Adobe Standard", Look = deepCopy(COLOR) },
                    name = "Camera Standard",
                    camera = "Canon EOS R7",
                    reply = { photo_id = "1", treatment = "color", profile = "Camera Standard" },
                },
            }) do
                local photo = rawPhoto(case.start)
                local _, Handler = setup({ photos = { photo } })
                local written = candidate(case.name, case.camera)

                local reply = setProfile(Handler, { written })

                assert.are.same(case.reply, reply)
                assert.are.same({ "apply" }, photo:getRawMetadata("__writes"))
                assert.are.equal("Set Profile", photo:getRawMetadata("__appliedHistoryName"))
                assert.are.same(written.settings, photo:getRawMetadata("__appliedSettings"))
                local stored = photo:getDevelopSettings()
                assert.are.equal(written.settings.CameraProfile or case.start.CameraProfile, stored.CameraProfile)
                assert.are.same(written.settings.Look, stored.Look)
                if case.amount then
                    assert.are.same(
                        { photo_id = "1", treatment = case.reply.treatment, profile = case.name, amount = case.amount },
                        helper.onePhoto(
                            Handler.setProfile({ photo_ids = { "1" }, amount = case.amount }, helper.requestContext())
                        )
                    )
                    assert.are.equal(case.amount / 100, photo:getDevelopSettings().Look.Amount)
                end
            end
        end
    )

    it(
        "set_profile_refusals_write_nothing: refuses inside the gate a profile it does not set, writing nothing",
        function()
            local fiveCameras = {}
            for index = 1, 5 do
                local other = candidate("Camera PROVIA/Standard", "Fujifilm X-T4")
                other.camera = "Fujifilm X-T" .. index
                fiveCameras[index] = other
            end
            local twin = candidate("Camera Standard", "Canon EOS R7")
            twin.group = "My Profiles"
            for _, case in ipairs({
                {
                    photoOf({ CameraProfile = "Adobe Standard" }, { format = "DNG" }),
                    { candidate("Camera Standard", "Canon EOS R7") },
                    "whether this DNG holds raw data is not established",
                },
                { colorRaw(), { candidate("Adaptive: Portrait") }, "Adaptive profile requires per%-photo AI data" },
                { colorRaw({ CameraProfile = "Camera Standard" }), { candidate("B&W 01") }, "Adobe Standard" },
                { colorRaw(), { candidate("Apple Embedded Look") }, "Apple Embedded Color Profile is not installed" },
                {
                    colorRaw(),
                    { candidate("Camera PROVIA/Standard", "Fujifilm X-T4") },
                    "No profile of that name is listed for photo 1 %(Canon EOS R7%): .*for the Fujifilm X%-T4",
                },
                { colorRaw(), fiveCameras, "Fujifilm X%-T3; 2 more$" },
                { colorRaw(), { candidate("Camera Standard"), twin }, "2 profiles of that name are listed" },
                { colorRaw({ ConvertToGrayscale = true }), { candidate("Adobe Color") }, "set_treatment" },
                {
                    rawPhoto({ Look = { Name = "Adaptive Color", isAdobeAdaptive = true, Amount = 1 } }),
                    { candidate("Adobe Color") },
                    "Adaptive profile Adaptive Color.*per%-photo AI data",
                },
                {
                    photoOf({ Look = deepCopy(COLOR) }, { format = "JPG" }),
                    { candidate("Artistic 01") },
                    "rendered photo",
                },
            }) do
                local photo = case[1]
                local catalog, Handler = setup({ photos = { photo } })
                local gates = {}
                local withWriteAccessDo = catalog.withWriteAccessDo
                catalog.withWriteAccessDo = function(self, name, ...)
                    gates[#gates + 1] = name
                    return withWriteAccessDo(self, name, ...)
                end

                assert.matches(case[3], helper.failedOf(function() setProfile(Handler, case[2]) end))
                assert.are.same({ "Set Profile" }, gates)
                assert.is_nil(photo:getRawMetadata("__appliedSettings"))
            end
        end
    )

    it("confirms a profile whose write bumped Lightroom's writer stamp Version on an older photo", function()
        local photo = photoOf(
            { CameraProfile = "Adobe Standard", Look = deepCopy(COLOR), Version = "15.0" },
            { also = { Version = "19.0.1" } }
        )
        local _, Handler = setup({ photos = { photo } })

        assert.are.same(
            { photo_id = "1", treatment = "color", profile = "Artistic 01", amount = 100 },
            setProfile(Handler, { candidate("Artistic 01") })
        )
    end)

    it("confirms a profile whose write left an empty table where the photo had none", function()
        local photo = photoOf(
            { CameraProfile = "Adobe Standard", Look = deepCopy(COLOR) },
            { also = { MaskGroupBasedCorrections = {} } }
        )
        local _, Handler = setup({ photos = { photo } })

        assert.are.same(
            { photo_id = "1", treatment = "color", profile = "Artistic 01", amount = 100 },
            setProfile(Handler, { candidate("Artistic 01") })
        )
    end)

    it("set_profile_ignores_as_shot_materialisation: confirms Adobe Color on an untouched raw", function()
        for _, label in ipairs({ { WhiteBalance = "As Shot" }, {} }) do
            local settings = { CameraProfile = "Adobe Standard", ConvertToGrayscale = false, Look = deepCopy(COLOR) }
            settings.WhiteBalance = label.WhiteBalance
            local photo = photoOf(settings, { also = { Temperature = 5750, Tint = 12 } })
            local _, Handler = setup({ photos = { photo } })

            local reply = setColor(Handler)

            assert.are.same({ photo_id = "1", treatment = "color", profile = "Adobe Color", amount = 100 }, reply)
            assert.are.equal(5750, photo:getDevelopSettings().Temperature)
            assert.are.equal(12, photo:getDevelopSettings().Tint)
        end
    end)

    it("names only the label when it appears or disappears as Lightroom fills in Temperature and Tint", function()
        for _, case in ipairs({
            { after = "As Shot", text = "WhiteBalance (was absent, now As Shot)" },
            { before = "As Shot", clears = { "WhiteBalance" }, text = "WhiteBalance (was As Shot, now absent)" },
        }) do
            local photo = helper.fakePhoto({
                id = "1",
                path = "/a.cr2",
                fileFormat = "RAW",
                applyAlso = { WhiteBalance = case.after, Temperature = 5750, Tint = 12 },
                applyClears = case.clears,
                developSettings = {
                    CameraProfile = "Adobe Standard",
                    Look = { Name = "Artistic 03", UUID = "A3", Amount = 0.5, Parameters = { Saturation = 20 } },
                    WhiteBalance = case.before,
                },
            })
            local _, Handler = setup({ photos = { photo } })

            local reason = helper.unknownOf(
                function()
                    helper.onePhoto(Handler.setProfile({ photo_ids = { "1" }, amount = 70 }, helper.requestContext()))
                end
            )

            assert.truthy(reason:find(case.text, 1, true), reason)
            assert.is_nil(reason:find("Temperature", 1, true), reason)
            assert.is_nil(reason:find("Tint", 1, true), reason)
        end
    end)

    it("outside_check_keeps_real_white_balance_changes: names a Temperature Lightroom did not fill in", function()
        for _, case in ipairs({
            {
                { WhiteBalance = "As Shot" },
                { WhiteBalance = "Custom", Temperature = 5750 },
                "Temperature (was absent, now 5750)",
            },
            {
                { WhiteBalance = "Custom" },
                { WhiteBalance = "As Shot", Temperature = 5750 },
                "Temperature (was absent, now 5750)",
            },
            {
                { WhiteBalance = "As Shot", Temperature = 5200 },
                { Temperature = 5750 },
                "Temperature (was 5200, now 5750)",
            },
        }) do
            local settings = { CameraProfile = "Adobe Standard", ConvertToGrayscale = false, Look = deepCopy(COLOR) }
            for key, value in pairs(case[1]) do
                settings[key] = value
            end
            local _, Handler = setup({ photos = { photoOf(settings, { also = case[2] }) } })

            local reason = helper.unknownOf(function() setProfile(Handler, { candidate("Artistic 01") }) end)

            assert.truthy(reason:find(case[3], 1, true), reason)
        end
        local cleared = helper.fakePhoto({
            id = "1",
            path = "/a.cr2",
            fileFormat = "RAW",
            applyClears = { "Temperature" },
            developSettings = {
                CameraProfile = "Adobe Standard",
                Look = { Name = "Artistic 03", UUID = "A3", Amount = 0.5, Parameters = { Saturation = 20 } },
                WhiteBalance = "As Shot",
                Temperature = 5200,
            },
        })
        local _, Handler = setup({ photos = { cleared } })

        local reason = helper.unknownOf(
            function()
                helper.onePhoto(Handler.setProfile({ photo_ids = { "1" }, amount = 70 }, helper.requestContext()))
            end
        )

        assert.truthy(reason:find("Temperature (was 5200, now absent)", 1, true), reason)
    end)

    it("set_profile_refuses_on_its_gate_read: judges the settings the profile is written over", function()
        local photo = colorRaw()
        local catalog, Handler = setup({ photos = { photo } })
        editedBeforeGate(photo, "Set Profile", function(stored) stored.ConvertToGrayscale = true end).arrange(catalog)

        assert.matches("set_treatment", helper.failedOf(function() setColor(Handler) end))
        assert.is_nil(photo:getRawMetadata("__appliedSettings"))
    end)

    it("reports a missing B&W treatment and unrelated edits as unknown", function()
        for _, case in ipairs({
            { { ConvertToGrayscale = false }, "treatment" },
            { { Exposure2012 = 1 }, "Exposure2012" },
            { { Saturation = 12 }, "Saturation" },
            { { GrayMixerRed = 20 }, "GrayMixerRed", true },
        }) do
            local photo = photoOf({
                CameraProfile = "Adobe Standard",
                ConvertToGrayscale = case[3] or false,
                Saturation = 0,
                GrayMixerRed = case[3] and 0 or nil,
            }, { also = case[1] })
            local _, Handler = setup({ photos = { photo } })
            assert.matches(case[2], helper.unknownOf(function() setProfile(Handler, { candidate("B&W 01") }) end))
        end
    end)

    it("answers unknown, naming what is wrong, when the stored result is not the written profile", function()
        for _, case in ipairs({
            { { Exposure2012 = 1 }, "Exposure2012" },
            { { ConvertToGrayscale = true }, "treatment" },
            { { CameraProfile = "Camera Standard" }, "CameraProfile" },
            { { MissingCameraProfile = true }, "missing" },
            { { Look = deepCopy(WRITES["Artistic 01"].Look) }, "Artistic 01" },
        }) do
            local photo = photoOf(
                { CameraProfile = "Adobe Standard", ConvertToGrayscale = false, Look = deepCopy(COLOR) },
                { also = case[1] }
            )
            local _, Handler = setup({ photos = { photo } })

            assert.matches(case[2], helper.unknownOf(function() setColor(Handler) end))
        end
    end)

    local CREATIVE = {
        Name = "Artistic 03",
        UUID = "5E446105ADA1B13B89A0B673FB16ABA1",
        Amount = 0.5,
        Group = { ["x-default"] = "Artistic" },
        Parameters = { Version = "19.0.1", RGBTable = "F048", Saturation = 20 },
    }

    local function amount(Handler)
        return helper.onePhoto(Handler.setProfile({ photo_ids = { "1" }, amount = 70 }, helper.requestContext()))
    end

    it("sets the amount of a creative Look, keeping the rest of the profile", function()
        local photo = rawPhoto({ CameraProfile = "Adobe Standard", Look = deepCopy(CREATIVE), Exposure2012 = 0.3 })
        local _, Handler = setup({ photos = { photo } })

        local reply = amount(Handler)

        local stored = photo:getDevelopSettings().Look
        assert.are.equal(0.7, stored.Amount)
        assert.are.same(CREATIVE.Parameters, stored.Parameters)
        assert.are.same({ photo_id = "1", treatment = "color", profile = "Artistic 03", amount = 70 }, reply)
    end)

    it("set_profile_amount_changes_the_look_its_gate_reads: keeps a Look chosen just before the gate", function()
        local photo = rawPhoto({ CameraProfile = "Adobe Standard", Look = deepCopy(CREATIVE) })
        local catalog, Handler = setup({ photos = { photo } })
        local chosen = deepCopy(CREATIVE)
        chosen.Name, chosen.Amount, chosen.Parameters.Saturation = "Artistic 05", 0.2, -10
        editedBeforeGate(photo, "Set Profile Amount", function(stored) stored.Look = deepCopy(chosen) end).arrange(
            catalog
        )

        local reply = amount(Handler)

        chosen.Amount = 0.7
        assert.are.same(chosen, photo:getDevelopSettings().Look)
        assert.are.same({ photo_id = "1", treatment = "color", profile = "Artistic 05", amount = 70 }, reply)
    end)

    it("confirms an amount whose write bumped Lightroom's writer stamp Version", function()
        local photo = helper.fakePhoto({
            id = "1",
            path = "/a.cr2",
            fileFormat = "RAW",
            applyAlso = { Version = "19.0.1" },
            developSettings = { CameraProfile = "Adobe Standard", Look = deepCopy(CREATIVE), Version = "15.0" },
        })
        local _, Handler = setup({ photos = { photo } })

        assert.are.same({ photo_id = "1", treatment = "color", profile = "Artistic 03", amount = 70 }, amount(Handler))
    end)

    it("answers unknown when anything but the Look's amount changed with the write", function()
        for _, also in ipairs({ { ToggleStyleAmount = 3 }, { Table_ABC = "x" }, { AILook = { 1 } } }) do
            local photo = helper.fakePhoto({
                id = "1",
                path = "/a.cr2",
                fileFormat = "RAW",
                applyAlso = also,
                developSettings = { CameraProfile = "Adobe Standard", Look = deepCopy(CREATIVE) },
            })
            local _, Handler = setup({ photos = { photo } })

            assert.matches(next(also), helper.unknownOf(function() amount(Handler) end))
        end
    end)

    it("refuses an amount for any Look but an active expanded one, and for a photo without a Look", function()
        local function creative(change)
            local look = deepCopy(CREATIVE)
            for key, value in pairs(change) do
                look[key] = value
            end
            if change.Parameters == false then look.Parameters = nil end
            if change.Amount == false then look.Amount = nil end
            return look
        end
        for _, settings in ipairs({
            { Look = deepCopy(COLOR) },
            {
                Look = {
                    Name = "Adaptive Color",
                    UUID = "A",
                    isAdobeAdaptive = true,
                    Amount = 1,
                    Parameters = { X = 1 },
                },
            },
            { Look = creative({ Stubbed = true }) },
            { Look = creative({ Stubbed = "true" }) },
            { Look = creative({ Parameters = false }) },
            { Look = creative({ Parameters = {} }) },
            { Look = creative({ UUID = "" }) },
            { Look = creative({ Name = "" }) },
            { Look = creative({ Amount = false }) },
            { Look = creative({ Amount = "0.5" }) },
            { Look = creative({ Amount = -0.1 }) },
            { Exposure2012 = 0.3 },
        }) do
            local photo = rawPhoto(settings)
            local _, Handler = setup({ photos = { photo } })

            local reason = helper.failedOf(function() amount(Handler) end)
            if settings.Look and settings.Look.isAdobeAdaptive then
                assert.matches("per-photo AI data", reason, 1, true)
            end

            assert.is_nil(photo:getRawMetadata("__appliedSettings"))
        end
    end)
end)

local function copySettings(Handler, settings, ids, dryRun, context)
    return Handler.copyDevelopSettings(
        { source_photo_id = "10", photo_ids = ids or { "11" }, settings = settings, dry_run = dryRun },
        context or helper.requestContext()
    )
end

local function copyPhoto(id, settings, meta)
    local fields = { id = id, path = "/" .. id, fileFormat = "RAW", cameraModel = "Canon EOS 6D" }
    for key, value in pairs(meta or {}) do
        fields[key] = value
    end
    fields.developSettings = settings
    return helper.fakePhoto(fields)
end

describe("HandlerDevelop.copyDevelopSettings profile unit", function()
    local copy, photo = copySettings, copyPhoto
    local COLOR = { Name = "Adobe Color", UUID = "B952C231111CD8E0ECCF14B86BAA7077", Amount = 1 }
    local LANDSCAPE = { Name = "Adobe Landscape", UUID = "6F9C877E84273F4E8271E6B91BEB36A1", Amount = 1 }

    local function landscapeSource(extra, meta)
        local settings = { CameraProfile = "Adobe Standard", Look = deepCopy(LANDSCAPE), Exposure2012 = 1 }
        for key, value in pairs(extra or {}) do
            settings[key] = value
        end
        return photo("10", settings, meta)
    end

    local function colorTarget(id, meta, extra)
        local settings = { CameraProfile = "Adobe Standard", Look = deepCopy(COLOR), Exposure2012 = 0 }
        for key, value in pairs(extra or {}) do
            settings[key] = value
        end
        return photo(id, settings, meta)
    end

    it("moves only the profile when the unit is named alone, through Lightroom's own paste", function()
        local source, target = landscapeSource(), colorTarget("11")
        local _, Handler = setup({ photos = { source, target } })
        local context = helper.requestContext()

        local r = copy(Handler, { "profile" }, nil, nil, context)

        assert.are.equal(1, r.data.copied)
        assert.are.equal("Adobe Landscape", target:getDevelopSettings().Look.Name)
        assert.are.equal(0, target:getDevelopSettings().Exposure2012)
        assert.is_nil(target:getRawMetadata("__appliedSettings"))
        assert.are.same({ look = true }, target:getRawMetadata("__pastedFrom").groups)
        assert.matches("clipboard now holds the profile of photo 10", context.warnings[1])
    end)

    it("reports a profile-only target already on the source's profile unchanged, pasting nothing", function()
        local source, target = landscapeSource(), colorTarget("11", nil, { Look = deepCopy(LANDSCAPE) })
        local _, Handler = setup({ photos = { source, target } })
        local context = helper.requestContext()

        local r = copy(Handler, { "profile" }, nil, nil, context)

        assert.are.same({ copied = 0, unchanged = { "11" } }, r.data)
        assert.is_nil(target:getRawMetadata("__pastedFrom"))
        assert.are.same({}, context.warnings)
    end)

    it("leaves the profile family out of a full copy's settings and moves it through the paste", function()
        local source, target = landscapeSource(), colorTarget("11")
        local _, Handler = setup({ photos = { source, target } })

        local r = copy(Handler)

        assert.are.equal(1, r.data.copied)
        local applied = target:getRawMetadata("__appliedSettings")
        assert.are.equal(1, applied.Exposure2012)
        assert.is_nil(applied.Look)
        assert.is_nil(applied.CameraProfile)
        assert.are.equal("Adobe Landscape", target:getDevelopSettings().Look.Name)
    end)

    it("fails a profile-only copy it leaves, with the reason, pasting nothing", function()
        local cases = {
            { colorTarget("11", { fileFormat = "JPG" }), "raw" },
            { colorTarget("11", { fileFormat = "DNG" }), "DNG" },
            { colorTarget("11", { cameraModel = "NIKON Z 6" }), "camera" },
            { colorTarget("11", { cameraModel = "" }), "camera model" },
            { colorTarget("11", { fileFormat = "" }), "file kind" },
            { colorTarget("11", nil, { ConvertToGrayscale = true }), "treatment" },
            { photo("11", { Look = { Name = "Adaptive Color", isAdobeAdaptive = true, Amount = 1 } }), "Adaptive" },
        }
        for _, case in ipairs(cases) do
            local source, target = landscapeSource(), case[1]
            local _, Handler = setup({ photos = { source, target } })

            local r = copy(Handler, { "profile" })

            assert.is_nil(target:getRawMetadata("__pastedFrom"))
            assert.is_nil(r.data)
            assert.are.equal("11", r.failed[1].photo_id)
            assert.matches(case[2], r.failed[1].reason)
        end
    end)

    it("leaves a profile made for another camera model", function()
        local source = landscapeSource({
            Look = { Name = "Fuji Velvia", UUID = "V", Amount = 1, CameraModelRestriction = "X-T4" },
        })
        local target = colorTarget("11")
        local _, Handler = setup({ photos = { source, target } })

        local r = copy(Handler, { "profile" })

        assert.matches("X%-T4", r.failed[1].reason)
        assert.is_nil(target:getRawMetadata("__pastedFrom"))
    end)

    describe("a Look's camera restriction", function()
        local MATCHED = {
            kind = "look",
            group = "Camera Matching",
            name = "Matched",
            uuid = "5E1F0A2B3C4D5E6F708192A3B4C5D6E7",
            raw = true,
            rendered = false,
            monochrome = false,
            adaptive = false,
        }
        local function camera(make, model) return { cameraMake = make, cameraModel = model } end

        for _, case in ipairs({
            {
                "a formatted model without the make's brand",
                camera("SONY", "ILCE-7M3"),
                "Sony ILCE-7M3",
                "SONY ILCE-7M3",
            },
            { "a restriction differing only in case", camera("Canon", "Canon EOS 6D"), "CANON EOS 6D", "Canon EOS 6D" },
            {
                "a restriction naming the model's own brand, not the make",
                camera("Ricoh", "Pentax K-3 Mark III"),
                "PENTAX K-3 Mark III",
                "Ricoh Pentax K-3 Mark III",
            },
            {
                "a model written without the restriction's spaces",
                camera("Olympus", "E-M1MarkIII"),
                "Olympus E-M1 Mark III",
                "Olympus E-M1MarkIII",
            },
            {
                "a model with an underscore where the restriction has a space",
                camera("Nikon", "Z 6_2"),
                "Nikon Z 6 2",
                "Nikon Z 6_2",
            },
            {
                "a model that starts with the make in another case, punctuated differently",
                camera("NIKON CORPORATION", "NIKON Z 6_2"),
                "Nikon Z 6 2",
                "NIKON Z 6_2",
            },
            {
                "a restriction naming the make in full",
                camera("OM Digital Solutions", "OM-1"),
                "OM Digital Solutions OM-1",
                "OM-1",
            },
            { "a model that starts with the make", camera("Canon", "Canon EOS R7"), "Canon EOS R7", "Canon EOS R7" },
            { "an upper-case make", camera("FUJIFILM", "X-T4"), "Fujifilm X-T4", "FUJIFILM X-T4" },
            { "a hyphenated model", camera("Panasonic", "DC-S5"), "Panasonic DC-S5", "Panasonic DC-S5" },
            {
                "two raws whose makes differ in case",
                camera("Sony", "ILCE-7M3"),
                "Sony ILCE-7M3",
                "Sony ILCE-7M3",
                source = camera("SONY", "ILCE-7M3"),
            },
            {
                "another body of the same line",
                camera("Nikon", "Z 6_2"),
                "Nikon Z 6 3",
                "Nikon Z 6_2",
                left = "the profile was left: the profile is made for Nikon Z 6 3 only",
            },
            {
                "a model whose suffix the restriction lacks",
                camera("Phase One", "P45+"),
                "Phase One P45",
                "Phase P45+",
                left = "the profile was left: the profile is made for Phase One P45 only",
            },
        }) do
            local verb = case.left and "leaves " or "fits "
            it(verb .. case[1] .. " alike in the copy and in list_profiles", function()
                local look = deepCopy(LANDSCAPE)
                look.CameraModelRestriction = case[3]
                local source = photo("10", { CameraProfile = "Adobe Standard", Look = look }, case.source or case[2])
                local target = photo("11", { CameraProfile = "Adobe Standard", Look = deepCopy(COLOR) }, case[2])
                local _, Handler = setup({ photos = { source, target } })

                local r = copy(Handler, { "profile" })
                local restricted = deepCopy(MATCHED)
                restricted.restriction = case[3]
                local dcp = { kind = "dcp", group = "Camera Matching", name = "Camera Standard", camera = case[3] }
                local listed = Handler.profileChoices({ photo_ids = { "11" }, profiles = { restricted, dcp } })

                local listedIndices = {}
                for _, choice in ipairs(listed.choices) do
                    listedIndices[#listedIndices + 1] = choice.index
                end

                assert.are.equal(case[4], listed.camera)
                assert.are.same(case.left and {} or { 1, 2 }, listedIndices)
                if case.left then
                    assert.are.equal(case.left, r.failed[1].reason)
                    assert.is_nil(target:getRawMetadata("__pastedFrom"))
                else
                    assert.is_nil(r.failed)
                    assert.are.equal(1, r.data.copied)
                    assert.are.equal(case[3], target:getDevelopSettings().Look.CameraModelRestriction)
                end
            end)
        end

        for _, case in ipairs({
            {
                "of two lines",
                camera("Ricoh", "Pentax K-3 Mark III"),
                camera("Olympus", "E-M1MarkIII"),
                "another camera body (Ricoh Pentax K-3 Mark III, Olympus E-M1MarkIII)",
            },
            {
                "whose models differ only by a suffix",
                camera("Phase One", "P45"),
                camera("Phase One", "P45+"),
                "another camera body (Phase P45, Phase P45+)",
            },
        }) do
            it("leaves a raw profile on two camera bodies " .. case[1] .. ", naming each by its camera name", function()
                local source = photo("10", { CameraProfile = "Adobe Standard", Look = deepCopy(LANDSCAPE) }, case[2])
                local target = photo("11", { CameraProfile = "Adobe Standard", Look = deepCopy(COLOR) }, case[3])
                local _, Handler = setup({ photos = { source, target } })

                local r = copy(Handler, { "profile" })

                assert.is_table(r.failed)
                assert.matches(case[4], r.failed[1].reason, 1, true)
                assert.is_nil(target:getRawMetadata("__pastedFrom"))
            end)
        end
    end)

    it("confirms the other keys of a target it leaves the profile on, listing why, as a partial copy", function()
        local source, target = landscapeSource(), colorTarget("11", { cameraModel = "NIKON Z 6" })
        local _, Handler = setup({ photos = { source, target } })

        local r = copy(Handler, { "profile", "Exposure2012" })

        assert.are.equal(1, r.data.copied)
        assert.are.equal(1, target:getDevelopSettings().Exposure2012)
        assert.is_nil(r.failed)
        assert.are.equal("11", r.data.profiles_left[1].photo_id)
        assert.matches("camera", r.data.profiles_left[1].reason)
        assert.matches("profile was left on photo 11", r.problem)
    end)

    it("keeps a full copy done when it leaves the profile, warning and listing why", function()
        local source, target = landscapeSource(), colorTarget("11", { fileFormat = "TIFF" })
        local _, Handler = setup({ photos = { source, target } })

        local r = copy(Handler)

        assert.is_nil(r.failed)
        assert.is_nil(r.problem)
        assert.are.equal(1, r.data.copied)
        assert.are.equal("11", r.data.profiles_left[1].photo_id)
        assert.is_nil(target:getRawMetadata("__pastedFrom"))
    end)

    it("does not paste a profile the target already has", function()
        local source, target = landscapeSource(), colorTarget("11", nil, { Look = deepCopy(LANDSCAPE) })
        local _, Handler = setup({ photos = { source, target } })

        local r = copy(Handler)

        assert.are.equal(1, r.data.copied)
        assert.is_nil(target:getRawMetadata("__pastedFrom"))
    end)

    it("fails a target, writing nothing, when Lightroom does not copy the source's profile", function()
        local source, target = landscapeSource(nil, { copyFails = true }), colorTarget("11")
        local _, Handler = setup({ photos = { source, target } })

        local r = copy(Handler)

        assert.matches("did not copy", r.failed[1].reason)
        assert.is_nil(target:getRawMetadata("__pastedFrom"))
        assert.is_nil(target:getRawMetadata("__appliedSettings"))
    end)

    it("keeps a false paste unknown when a saved key cannot be compared", function()
        local source = landscapeSource({ Exposure2012 = 1 })
        local target = colorTarget("11", { pasteRefuses = true }, { IncrementalTint = -999999 })
        local _, Handler = setup({ photos = { source, target } })
        local result = copy(Handler)
        assert.is_nil(result.failed)
        assert.is_nil(target:getRawMetadata("__appliedSettings"))
        assert.is_truthy(result.unknown)
        assert.matches("IncrementalTint", result.unknown[1].reason)
    end)

    it("fails a profile-only target Lightroom did not paste onto, once a read shows it unchanged", function()
        for _, meta in ipairs({
            { pasteRefuses = true },
            { pasteRefuses = true, pasteAlso = { MaskGroupBasedCorrections = {} } },
            { pasteRefuses = true, pasteAlso = { Version = "19.0.1" } },
        }) do
            local source, target = landscapeSource(), colorTarget("11", meta, { Version = "15.0" })
            local _, Handler = setup({ photos = { source, target } })

            local r = copy(Handler, { "profile" })

            assert.is_nil(r.unknown)
            assert.matches("did not paste", r.failed[1].reason)
            assert.are.equal("Adobe Color", target:getDevelopSettings().Look.Name)
        end
    end)

    it("refuses a target's masks before pasting its profile", function()
        local source = landscapeSource({ MaskGroupBasedCorrections = { { CorrectionID = "M", CorrectionMasks = {} } } })
        local target = colorTarget("11")
        local _, Handler = setup({
            photos = { source, target },
            guardedMaskWrite = {
                precheck = function() error("mask 1 has no id yet", 0) end,
            },
        })

        local r = copy(Handler)

        assert.matches("mask 1 has no id yet", r.failed[1].reason)
        assert.is_nil(target:getRawMetadata("__pastedFrom"))
        assert.are.equal("Adobe Color", target:getDevelopSettings().Look.Name)
    end)

    it(
        "answers a target unknown, writing nothing more to it, when the paste changed a setting outside the profile",
        function()
            local source, target = landscapeSource(), colorTarget("11", { pasteAlso = { Saturation = 20 } })
            local _, Handler = setup({ photos = { source, target } })

            local r = copy(Handler)

            assert.are.equal("11", r.unknown[1].photo_id)
            assert.matches("Saturation", r.unknown[1].reason)
            assert.matches("pasteSettings", r.unknown[1].reason)
            assert.is_nil(target:getRawMetadata("__appliedSettings"))
        end
    )

    it("answers a target unknown when its treatment changed by the end of the copy", function()
        local source, target = landscapeSource(), colorTarget("11", { applyAlso = { ConvertToGrayscale = true } })
        local _, Handler = setup({ photos = { source, target } })

        local r = copy(Handler)

        assert.are.equal("11", r.unknown[1].photo_id)
        assert.matches("treatment", r.unknown[1].reason)
    end)

    it("answers a target unknown when a setting the copy did not ask for changed by the end", function()
        for _, case in ipairs({
            {
                nil,
                colorTarget("11", { applyAlso = { Saturation = 20 } }),
                "the copy did not write changed: Saturation",
            },
            {
                { "profile", "Exposure2012" },
                colorTarget("11", { applyAlso = { Look = deepCopy(COLOR) } }, { Look = deepCopy(LANDSCAPE) }),
                "Adobe Color",
            },
        }) do
            local source, target = landscapeSource(), case[2]
            local _, Handler = setup({ photos = { source, target } })

            local r = copy(Handler, case[1])

            assert.are.equal("11", r.unknown[1].photo_id)
            assert.matches(case[3], r.unknown[1].reason)
        end
    end)

    it("confirms a paste and a copy whose writes bumped Lightroom's writer stamp Version", function()
        for _, case in ipairs({
            { { "profile" }, colorTarget("11", { pasteAlso = { Version = "19.0.1" } }, { Version = "15.0" }) },
            {
                { "profile", "Exposure2012" },
                colorTarget("11", { applyAlso = { Version = "19.0.1" } }, { Version = "15.0" }),
            },
        }) do
            local source, target = landscapeSource(), case[2]
            local _, Handler = setup({ photos = { source, target } })

            local r = copy(Handler, case[1])

            assert.is_nil(r.unknown)
            assert.are.equal(1, r.data.copied)
        end
    end)

    it("refuses a named copy of settings the source does not have, writing nothing", function()
        local source, target = landscapeSource(), colorTarget("11", nil, { GrayMixerRed = 30 })
        local _, Handler = setup({ photos = { source, target } })

        assert.matches("source has no GrayMixerRed", helper.failedOf(function() copy(Handler, { "GrayMixerRed" }) end))
        assert.are.equal(30, target:getDevelopSettings().GrayMixerRed)
        assert.is_nil(target:getRawMetadata("__pastedFrom"))
    end)

    it("copies the profile but answers partial when a named setting is not on the source", function()
        local source = landscapeSource()
        local target = colorTarget("11", nil, { Look = deepCopy(LANDSCAPE), GrayMixerRed = 30 })
        local _, Handler = setup({ photos = { source, target } })

        local r = copy(Handler, { "profile", "GrayMixerRed" })

        assert.are.same({ "11" }, r.data.unchanged)
        assert.matches("source has no GrayMixerRed", r.problem)
        assert.are.equal(30, target:getDevelopSettings().GrayMixerRed)
    end)

    it(
        "copies a target and warns about the settings Update AI Settings refreshed, apart from the copy's own",
        function()
            local source = landscapeSource({ MaskGroupBasedCorrections = AI_MASK_SETTINGS.MaskGroupBasedCorrections })
            local target = colorTarget("11", {
                aiUpdate = "ok",
                aiAlso = {
                    FilterList = { Filters = { { Name = "Enhance", CompressedSettings = "fresh" } } },
                    Exposure2012 = 0.7,
                },
            }, { FilterList = { Filters = { { Name = "Enhance", CompressedSettings = "stale" } } } })
            local _, Handler = setup({ photos = { source, target } })
            local context = helper.requestContext()

            local r = copy(Handler, nil, nil, nil, context)

            assert.is_nil(r.unknown)
            assert.are.equal(1, r.data.copied)
            assert.are.same({ "11" }, r.data.computed)
            assert.are.equal(1, target:getDevelopSettings().Exposure2012)
            local refreshed = {}
            for _, warning in ipairs(context.warnings) do
                if warning:find("Update AI Settings", 1, true) then refreshed[#refreshed + 1] = warning end
            end
            assert.are.same({
                "Photo 11: Update AI Settings also changed FilterList (was a table, now a table) on the photo, which is"
                    .. " not rolled back",
            }, refreshed)
        end
    )

    for _, case in ipairs({
        { name = "removes", value = nil, now = "absent" },
        {
            name = "replaces",
            value = { Filters = { { Name = "Enhance", CompressedSettings = "user" } } },
            now = "a table",
        },
    }) do
        it(
            "makes a target unknown when a later change " .. case.name .. " a key Update AI Settings refreshed",
            function()
                local masks = AI_MASK_SETTINGS.MaskGroupBasedCorrections
                local fresh = { Filters = { { Name = "Enhance", CompressedSettings = "fresh" } } }
                local stale = { Filters = { { Name = "Enhance", CompressedSettings = "stale" } } }
                local first = colorTarget(
                    "11",
                    { aiUpdate = "ok", aiAlso = { FilterList = fresh } },
                    { FilterList = stale }
                )
                local second = colorTarget("12", { aiUpdate = "ok" })
                local compute = second.updateAISettings
                second.updateAISettings = function(...)
                    compute(...)
                    first:getDevelopSettings().FilterList = case.value
                end
                local _, Handler =
                    setup({ photos = { landscapeSource({ MaskGroupBasedCorrections = masks }), first, second } })

                local r = copy(Handler, nil, { "11", "12" })

                assert.are.same({ "12" }, r.data.computed)
                assert.are.equal(1, r.data.copied)
                assert.are.equal(1, #r.unknown)
                assert.are.equal("11", r.unknown[1].photo_id)
                assert.matches("FilterList (was a table, now " .. case.now .. ")", r.unknown[1].reason, 1, true)
            end
        )
    end

    it("copy_and_ai_compute_ignore_as_shot_materialisation: confirms a full copy onto an untouched raw", function()
        local filled, outcomes = { Temperature = 5750, Tint = 12 }, {}
        for _, case in ipairs({
            { name = "paste", meta = { pasteAlso = filled } },
            { name = "final read", meta = { applyAlso = filled } },
            {
                name = "AI compute",
                meta = { aiUpdate = "ok", aiAlso = filled },
                source = { MaskGroupBasedCorrections = AI_MASK_SETTINGS.MaskGroupBasedCorrections },
            },
        }) do
            local target = colorTarget("11", case.meta, { WhiteBalance = "As Shot" })
            local _, Handler = setup({ photos = { landscapeSource(case.source), target } })

            local r = copy(Handler)

            assert.are.equal(5750, target:getDevelopSettings().Temperature, case.name)
            outcomes[case.name] = {
                copied = r.data and r.data.copied,
                computed = r.data and r.data.computed,
                failed = r.failed,
                unknown = r.unknown,
            }
        end
        assert.are.same({
            paste = { copied = 1 },
            ["final read"] = { copied = 1 },
            ["AI compute"] = { copied = 1, computed = { "11" } },
        }, outcomes)
    end)

    for _, case in ipairs({
        { name = "a profile-only copy", settings = { "profile" } },
        { name = "a full copy" },
    }) do
        it("keeps a paste that returned false in " .. case.name .. " when Temperature and Tint appeared", function()
            local target = colorTarget(
                "11",
                { pasteRefuses = true, pasteAlso = { Temperature = 5750, Tint = 12 } },
                { WhiteBalance = "As Shot" }
            )
            local _, Handler = setup({ photos = { landscapeSource(), target } })

            local r = copy(Handler, case.settings)

            assert.is_nil(r.data)
            assert.is_nil(r.failed)
            assert.are.equal("11", r.unknown[1].photo_id)
            assert.truthy(r.unknown[1].reason:find("pasteSettings", 1, true), r.unknown[1].reason)
            assert.is_nil(target:getRawMetadata("__appliedSettings"))
        end)
    end

    it("expects the keys Lightroom derives from a copied key and flags any other", function()
        local CURVES = { "ToneCurvePV2012", "ToneCurvePV2012Red", "ToneCurvePV2012Green", "ToneCurvePV2012Blue" }
        for _, case in ipairs({
            {
                nil,
                { fileFormat = "JPG", applyAlso = { IncrementalTemperature = 23, IncrementalTint = 7 } },
                nil,
                "JPG",
                unlabelled = true,
            },
            { CURVES, { applyAlso = { ToneCurveName2012 = "Custom" } }, nil },
            { CURVES, { fileFormat = "JPG", applyAlso = { ToneCurveName2012 = "Custom" } }, nil },
            {
                { "Exposure2012" },
                { fileFormat = "JPG", applyAlso = { IncrementalTemperature = 23 } },
                "IncrementalTemperature",
            },
            { { "Exposure2012" }, { applyAlso = { ToneCurveName2012 = "Custom" } }, "ToneCurveName2012" },
        }) do
            local source = landscapeSource({
                WhiteBalance = not case.unlabelled and "Custom" or nil,
                Temperature = 6800,
                Tint = 15,
                ToneCurvePV2012 = { 0, 0, 64, 48, 128, 128, 192, 208, 255, 255 },
                ToneCurvePV2012Red = { 0, 0, 128, 140, 255, 255 },
                ToneCurvePV2012Green = { 0, 0, 255, 255 },
                ToneCurvePV2012Blue = { 0, 0, 128, 118, 255, 255 },
                ToneCurveName2012 = "Medium Contrast",
            }, { fileFormat = case[4] or "RAW" })
            local target = colorTarget("11", case[2], {
                WhiteBalance = "As Shot",
                IncrementalTemperature = 0,
                IncrementalTint = 0,
                ToneCurveName2012 = "Linear",
            })
            local _, Handler = setup({ photos = { source, target } })

            local r = copy(Handler, case[1])

            if case[3] then
                assert.matches(case[3], r.unknown[1].reason)
            else
                assert.is_nil(r.unknown)
                assert.are.equal(1, r.data.copied)
            end
        end
    end)

    it("takes an absent table setting and an empty one as equal, and shows what changed otherwise", function()
        local MASK = { { CorrectionID = "M1", CorrectionMasks = {} } }
        local OTHER = { { CorrectionID = "M2", CorrectionMasks = {} } }
        for _, case in ipairs({
            { {}, { applyAlso = { MaskGroupBasedCorrections = {} } }, nil },
            { { MaskGroupBasedCorrections = {} }, { applyClears = { "MaskGroupBasedCorrections" } }, nil },
            {
                { MaskGroupBasedCorrections = MASK },
                { applyAlso = { MaskGroupBasedCorrections = OTHER } },
                "MaskGroupBasedCorrections %(was a list of 1, now a list of 1%)",
            },
            { { Saturation = 0 }, { applyAlso = { Saturation = 20 } }, "Saturation %(was 0, now 20%)" },
            { {}, { applyAlso = { GrainSeed = 7 } }, "GrainSeed %(was absent, now 7%)" },
            {
                {},
                { applyAlso = { CameraModelNote = string.rep("x", 40) } },
                "CameraModelNote %(was absent, now " .. string.rep("x", 40) .. "%)",
            },
            {
                {},
                { applyAlso = { CameraModelNote = string.rep("x", 41) } },
                "CameraModelNote %(was absent, now a string%)",
            },
        }) do
            local source = landscapeSource(nil, { fileFormat = "JPG" })
            local meta = { fileFormat = "JPG" }
            for key, value in pairs(case[2]) do
                meta[key] = value
            end
            local target = colorTarget("11", meta, case[1])
            local _, Handler = setup({ photos = { source, target } })

            local r = copy(Handler, { "Exposure2012" })

            if case[3] then
                assert.matches(case[3], r.unknown[1].reason)
            else
                assert.is_nil(r.unknown)
                assert.are.equal(1, r.data.copied)
            end
        end
    end)

    it("does not name an absent setting that Update AI Settings leaves as an empty table", function()
        local source = landscapeSource({ MaskGroupBasedCorrections = AI_MASK_SETTINGS.MaskGroupBasedCorrections })
        local target = colorTarget("11", { aiUpdate = "ok", aiAlso = { FilterList = {} } })
        local _, Handler = setup({ photos = { source, target } })

        local r = copy(Handler)

        assert.is_nil(r.unknown)
        assert.are.same({ "11" }, r.data.computed)
    end)

    it("names only a target's own writes when its final read fails", function()
        local source = landscapeSource()
        local kept = colorTarget("11", { applyAlso = { Saturation = 20 } }, { Look = deepCopy(LANDSCAPE) })
        local pasted = colorTarget("12")
        local _, Handler = setup({ photos = { source, kept, pasted } })

        local r = copy(Handler, { "profile", "Exposure2012" }, { "11", "12" })

        assert.are.equal("11", r.unknown[1].photo_id)
        assert.matches("Copy Develop Settings", r.unknown[1].reason)
        assert.is_falsy(r.unknown[1].reason:find("pasteSettings", 1, true))
        assert.are.equal("Adobe Landscape", pasted:getDevelopSettings().Look.Name)
    end)

    it("previews the profile change on the targets it would paste onto, and lists those it would leave", function()
        local source = landscapeSource()
        local kept, left = colorTarget("11"), colorTarget("12", { cameraModel = "NIKON Z 6" })
        local _, Handler = setup({ photos = { source, kept, left } })

        local r = copy(Handler, { "profile" }, { "11", "12" }, true).data

        assert.are.equal(1, r.changed_targets)
        assert.are.same({ key = "profile", before = "Adobe Color", after = "Adobe Landscape" }, r.details[1].changes[1])
        assert.are.equal("12", r.profiles_left[1].photo_id)
        assert.is_nil(kept:getRawMetadata("__pastedFrom"))
    end)

    it("previews a profile name over 128 characters by its length and first 128 characters", function()
        local long = deepCopy(LANDSCAPE)
        long.Name = string.rep("あ", 129)
        local source, target = photo("10", { CameraProfile = "Adobe Standard", Look = long }), colorTarget("11")
        local _, Handler = setup({ photos = { source, target } })

        local r = copy(Handler, { "profile" }, { "11" }, true).data

        assert.are.same({
            key = "profile",
            before = "Adobe Color",
            after = { type = "string", length = 129, prefix = string.rep("あ", 128) },
        }, r.details[1].changes[1])
    end)
end)

local FAMILY = { "WhiteBalance", "Temperature", "Tint" }

local function merged(settings, extra)
    local result = deepCopy(settings)
    for key, value in pairs(extra) do
        result[key] = value
    end
    return result
end

local function photoOfKind(id, kind, settings, meta)
    local fields = { fileFormat = kind }
    for key, value in pairs(meta or {}) do
        fields[key] = value
    end
    return copyPhoto(id, deepCopy(settings), fields)
end

describe("HandlerDevelop.copyDevelopSettings white balance", function()
    local copy, photo = copySettings, photoOfKind

    it(
        "copies settled keys and leaves the white balance as a unit when the source increments are unavailable",
        function()
            local source = photo("10", "JPG", {
                WhiteBalance = "As Shot",
                IncrementalTemperature = -999999,
                IncrementalTint = -999999,
                Exposure2012 = 1,
            })
            local target =
                photo("11", "JPG", { WhiteBalance = "Custom", IncrementalTemperature = 23, IncrementalTint = 7 })
            local _, Handler = setup({ photos = { source, target } })
            local reply = copy(Handler)
            assert.are.equal(1, reply.data.copied)
            assert.matches("IncrementalTemperature", reply.data.white_balance_left[1].reason)
            assert.are.same(
                { WhiteBalance = "Custom", IncrementalTemperature = 23, IncrementalTint = 7, Exposure2012 = 1 },
                target:getDevelopSettings()
            )
        end
    )

    it("keeps targets beyond the required availability budget in remaining", function()
        local ids, photos = {}, { photo("10", "RAW", { Exposure2012 = 1 }) }
        for id = 11, 210 do
            ids[#ids + 1] = tostring(id)
            photos[#photos + 1] = photo(tostring(id), "RAW", { Exposure2012 = -999999 })
        end
        local _, Handler = setup({ photos = photos })
        local preview = copy(Handler, { "Exposure2012" }, ids, true)
        assert.is_true(preview.data.targets < 200)
        assert.are.equal(preview.data.targets, #preview.data.unavailable)
        assert.are.equal(200, preview.data.targets + #preview.remaining)
        assert.are.equal("210", preview.remaining[#preview.remaining])
        assert.are.equal(0, preview.data.changed_targets)
    end)

    it("reports the sixth unavailable target beyond the preview details", function()
        local photos = { photo("10", "RAW", { Exposure2012 = 1 }) }
        for id = 11, 16 do
            photos[#photos + 1] = photo(tostring(id), "RAW", { Exposure2012 = id == 16 and -999999 or 0 })
        end
        local _, Handler = setup({ photos = photos })
        local preview = copy(Handler, { "Exposure2012" }, { "11", "12", "13", "14", "15", "16" }, true).data
        assert.are.equal(5, preview.changed_targets)
        assert.are.same({ { photo_id = "16", keys = { "Exposure2012" } } }, preview.unavailable)
        assert.are.equal(5, #preview.details)
    end)

    it("names every source omission in full copies and refuses named WB in both modes", function()
        for _, dry in ipairs({ true, false }) do
            local source = photo("10", "JPG", {
                WhiteBalance = "As Shot",
                IncrementalTemperature = -999999,
                IncrementalTint = -999999,
                Exposure2012 = 1,
            })
            local _, Handler = setup({ photos = { source, photo("11", "JPG", {}) } })
            local context = helper.requestContext()
            local result = copy(Handler, nil, nil, dry, context)
            assert.matches("IncrementalTemperature.*IncrementalTint", table.concat(context.warnings))
            local reason = dry and result.data.white_balance[1].reason or result.data.white_balance_left[1].reason
            assert.matches("IncrementalTemperature.*IncrementalTint", reason)
            assert.matches(
                "IncrementalTemperature.*IncrementalTint",
                helper.failedOf(function() copy(Handler, { "WhiteBalance" }, nil, dry) end)
            )
        end
    end)

    it("white_balance_copy_same_kind_unchanged: copies two raws or two non-raws as plain settings", function()
        local absolute = { WhiteBalance = "Custom", Temperature = 6800, Tint = 15, Exposure2012 = 1 }
        local incremental =
            { WhiteBalance = "Custom", IncrementalTemperature = 20, IncrementalTint = 5, Exposure2012 = 1 }
        local rawBefore = { WhiteBalance = "As Shot", Temperature = 4950, Tint = 12, Exposure2012 = 0 }
        local renderedBefore =
            { WhiteBalance = "As Shot", IncrementalTemperature = 0, IncrementalTint = 0, Exposure2012 = 0 }
        local named = { WhiteBalance = "Custom", Temperature = 6800, Tint = 15, Exposure2012 = 0 }
        local label = { WhiteBalance = "Custom", IncrementalTemperature = 0, IncrementalTint = 0, Exposure2012 = 0 }
        local lacks = "the source has no Temperature, Tint, so it was not copied"
        for _, case in ipairs({
            { "RAW", "RAW", absolute, rawBefore, FAMILY, named },
            { "RAW", "RAW", absolute, rawBefore, nil, absolute },
            { "RAW", "DNG", absolute, rawBefore, FAMILY, named },
            { "DNG", "RAW", absolute, rawBefore, FAMILY, named },
            { "DNG", "DNG", absolute, rawBefore, nil, absolute },
            { "JPG", "JPG", incremental, renderedBefore, FAMILY, label, lacks },
            { "JPG", "TIFF", incremental, renderedBefore, FAMILY, label, lacks },
            { "TIFF", "JPG", incremental, renderedBefore, nil, incremental },
        }) do
            local name = case[1] .. " to " .. case[2] .. (case[5] and " " .. table.concat(case[5], ",") or " full")
            local source, target = photo("10", case[1], case[3]), photo("11", case[2], case[4])
            local _, Handler = setup({ photos = { source, target } })

            local r = copy(Handler, case[5])

            assert.are.equal(1, r.data.copied, name)
            assert.are.equal(case[7], r.problem, name)
            assert.is_nil(r.failed, name)
            assert.is_nil(r.unknown, name)
            assert.are.same(case[6], target:getDevelopSettings(), name)
            assert.is_nil(target:getRawMetadata("__pastedFrom"), name)
        end
        for _, dryRun in ipairs({ false, true }) do
            local source, target = photo("10", "JPG", incremental), photo("11", "JPG", renderedBefore)
            local _, Handler = setup({ photos = { source, target } })

            assert.are.equal(
                "The source has no Tint: nothing to copy",
                helper.failedOf(function() copy(Handler, { "Tint" }, nil, dryRun) end)
            )
            assert.are.same(renderedBefore, target:getDevelopSettings())
        end
    end)

    it("named_copy_of_temperature_stores_custom_label: writes the label with the value in one write", function()
        local source = photo("10", "RAW", { WhiteBalance = "As Shot", Temperature = 6800, Tint = 15 })
        local target = photo("11", "RAW", { WhiteBalance = "As Shot", Temperature = 4950, Tint = 12 })
        local _, Handler = setup({ photos = { source, target } })

        local preview = copy(Handler, { "Temperature" }, nil, true)
        assert.are.same({ Temperature = 1, WhiteBalance = 1 }, preview.data.setting_totals)
        assert.is_nil(preview.data.white_balance)

        local r = copy(Handler, { "Temperature" })

        assert.are.equal(1, r.data.copied)
        assert.is_nil(r.problem)
        assert.is_nil(r.unknown)
        assert.are.same({ "apply" }, target:getRawMetadata("__writes"))
        assert.are.same({ WhiteBalance = "Custom", Temperature = 6800 }, target:getRawMetadata("__appliedSettings"))
        assert.are.same({ WhiteBalance = "Custom", Temperature = 6800, Tint = 12 }, target:getDevelopSettings())
        assert.are.same({ WhiteBalance = "As Shot", Temperature = 6800, Tint = 15 }, source:getDevelopSettings())
    end)

    it("writes the label in a named copy only with a value the source stores, and never over a named label", function()
        local HALF = { WhiteBalance = "As Shot", Temperature = 6800, Exposure2012 = 1 }
        local UNLABELLED = { Temperature = 6800, Tint = 15 }
        for _, case in ipairs({
            { HALF, { "Temperature", "Tint" }, { WhiteBalance = "Custom", Temperature = 6800 }, "Tint" },
            { HALF, { "Tint", "Exposure2012" }, { Exposure2012 = 1 }, "Tint" },
            { { WhiteBalance = "Cloudy" }, { "WhiteBalance" }, { WhiteBalance = "Cloudy" } },
            { UNLABELLED, { "WhiteBalance", "Temperature" }, { Temperature = 6800 }, "WhiteBalance" },
            { UNLABELLED, nil, UNLABELLED },
        }) do
            local name = table.concat(case[2] or { "full" }, ",")
            local target = photo("11", "RAW", { WhiteBalance = "Daylight", Temperature = 4950, Tint = 12 })
            local _, Handler = setup({ photos = { photo("10", "RAW", case[1]), target } })

            local r = copy(Handler, case[2])

            assert.are.same(case[3], target:getRawMetadata("__appliedSettings"), name)
            assert.are.same({ "apply" }, target:getRawMetadata("__writes"), name)
            assert.are.equal(1, r.data.copied, name)
            if case[4] then
                assert.is_true(namesKey(r.problem, case[4]), name)
            else
                assert.is_nil(r.problem, name)
            end
        end

        local before = { WhiteBalance = "Daylight", Temperature = 4950, Tint = 12 }
        local target = photo("11", "RAW", before)
        local _, Handler = setup({ photos = { photo("10", "RAW", { WhiteBalance = "As Shot" }), target } })

        local failure = helper.failedOf(function() copy(Handler, { "Temperature", "Tint" }) end)
        assert.is_true(namesKey(failure, "Temperature"), failure)
        assert.is_true(namesKey(failure, "Tint"), failure)
        assert.is_nil(target:getRawMetadata("__writes"))
        assert.are.same(before, target:getDevelopSettings())
    end)

    local MASK = { { CorrectionID = "M1", CorrectionMasks = {} } }
    local OWN_MASKS = { { CorrectionID = "T1", CorrectionMasks = {} }, { CorrectionID = "T2", CorrectionMasks = {} } }
    local RAW_CUSTOM = { WhiteBalance = "Custom", Temperature = 3500, Tint = 10, Exposure2012 = 1 }
    local JPG_AS_SHOT = { WhiteBalance = "As Shot", IncrementalTemperature = 0, IncrementalTint = 0, Exposure2012 = 0 }
    local JPG_CUSTOM = { WhiteBalance = "Custom", IncrementalTemperature = 40, IncrementalTint = 10, Exposure2012 = 1 }
    local RAW_AS_SHOT = { WhiteBalance = "As Shot", Temperature = 4950, Tint = 12, Exposure2012 = 0 }
    local ONTO_JPG = { WhiteBalance = "Custom", IncrementalTemperature = -26, IncrementalTint = -7 }
    local ONTO_RAW = { WhiteBalance = "Custom", Temperature = 8100, Tint = 25 }
    local FAMILY_AND_EXPOSURE = { "WhiteBalance", "Temperature", "Tint", "Exposure2012" }

    local function rawSource(extra, meta)
        return photo(
            "10",
            "RAW",
            merged(RAW_CUSTOM, extra or {}),
            merged({ whiteBalancePasted = ONTO_JPG }, meta or {})
        )
    end

    local function jpgSource(meta)
        return photo("10", "JPG", JPG_CUSTOM, merged({ whiteBalancePasted = ONTO_RAW }, meta or {}))
    end

    local function jpgTarget(id, extra, meta) return photo(id, "JPG", merged(JPG_AS_SHOT, extra or {}), meta) end

    local unavailablePair = { IncrementalTemperature = -999999, IncrementalTint = -999999 }
    for _, title in ipairs({ "Copy Develop Settings", "Apply Develop Preset" }) do
        for _, initiallyUnavailable in ipairs({ true, false }) do
            it(
                "keeps an aborted "
                    .. title
                    .. " failed with unavailable increments, initially unavailable="
                    .. tostring(initiallyUnavailable),
                function()
                    local target = jpgTarget("11", initiallyUnavailable and unavailablePair or {})
                    local preset = fakePreset("Custom", { settings = JPG_CUSTOM })
                    local _, Handler = setup({
                        photos = { jpgSource(), target },
                        folders = { fakeFolder("User", { preset }) },
                        writeAccessAborts = function(name)
                            if name ~= title then return false end
                            local settings = target:getDevelopSettings()
                            settings.IncrementalTemperature, settings.IncrementalTint = -999999, -999999
                            return true
                        end,
                    })
                    local context = helper.requestContext()
                    local reply
                    if title == "Copy Develop Settings" then
                        reply = copy(Handler, nil, nil, nil, context)
                    else
                        reply = Handler.applyDevelopPreset({ photo_ids = { "11" }, preset_name = "Custom" }, context)
                    end
                    assert.are.same({}, context.ledger:live())
                    assert.is_nil(target:getRawMetadata("__appliedSettings"))
                    assert.is_nil(target:getRawMetadata("__appliedPreset"))
                    assert.is_nil(reply.unknown)
                    assert.are.same({ { photo_id = "11", reason = helper.catalogBusy(title) } }, reply.failed)
                end
            )
        end
    end

    for _, case in ipairs({
        { name = "derived", source = jpgSource, keys = { "WhiteBalance" }, totals = { WhiteBalance = 6 } },
        { name = "pasted", source = rawSource, keys = FAMILY, totals = {} },
    }) do
        it("names " .. case.name .. " unavailable increments beyond the preview detail limit", function()
            local ids = { "11", "12", "13", "14", "15", "16" }
            local photos = { case.source() }
            for _, id in ipairs(ids) do
                photos[#photos + 1] = jpgTarget(id, id == "16" and unavailablePair or {})
            end
            local _, Handler = setup({ photos = photos })
            local context = helper.requestContext()
            local preview = copy(Handler, case.keys, ids, true, context).data
            assert.are.equal(5, #preview.details)
            assert.are.equal(6, preview.changed_targets)
            assert.are.same(case.totals, preview.setting_totals)
            assert.are.same(
                { { photo_id = "16", keys = { "IncrementalTemperature", "IncrementalTint" } } },
                preview.unavailable
            )
            assert.matches("unavailable", table.concat(context.warnings))
            if case.name == "pasted" then
                assert.are.same({ { disposition = "pasted", photo_ids = ids } }, preview.white_balance)
            end
        end)
    end

    for _, case in ipairs({
        {
            name = "named raw copy",
            kind = "RAW",
            before = { Temperature = 5000, Tint = -999999, Exposure2012 = 0 },
            keys = { "Temperature", "Exposure2012" },
            missing = "Tint",
            other = "RAW",
        },
        {
            name = "full copy onto a DNG",
            kind = "DNG",
            before = unavailablePair,
            missing = "Incremental",
            other = "JPG",
        },
    }) do
        it("isolates an unavailable white balance admission key in a " .. case.name, function()
            local first = photo("11", case.kind, case.before)
            local second = case.other == "RAW" and photo("12", "RAW", RAW_AS_SHOT) or jpgTarget("12")
            local _, Handler = setup({ photos = { rawSource(), first, second } })
            local ids = { "11", "12" }
            local ok, reply = pcall(copy, Handler, case.keys, ids, true)
            assert.is_true(ok, tostring(reply))
            local preview = reply.data
            assert.are.equal(2, preview.targets)
            assert.are.equal(1, preview.changed_targets)
            assert.are.same({}, preview.details[1].changes)
            local row = preview.white_balance[1]
            assert.are.equal("refused", row.disposition)
            assert.are.same({ "11" }, row.photo_ids)
            assert.matches("^" .. case.missing .. ".* is unavailable for photo 11$", row.reason)
            assert.is_nil(second:getRawMetadata("__appliedSettings"))
            local result = copy(Handler, case.keys, ids)
            assert.are.same({ { photo_id = "11", reason = row.reason } }, result.failed)
            assert.is_nil(first:getRawMetadata("__writes"))
            assert.are.equal(1, result.data.copied)
            assert.are.equal(1, second:getDevelopSettings().Exposure2012)
            if case.other == "RAW" then
                assert.are.equal(3500, second:getDevelopSettings().Temperature)
            else
                assert.are.equal(-26, second:getDevelopSettings().IncrementalTemperature)
            end
        end)
    end

    for _, case in ipairs({
        { "as Lightroom maps it", {} },
        {
            "that held absolute values, which the paste removes",
            { WhiteBalance = "Custom", Temperature = 3500, Tint = 10 },
        },
    }) do
        it("white_balance_copy_raw_to_non_raw: pastes the family onto a JPEG " .. case[1], function()
            local source, target = rawSource(), jpgTarget("11", case[2])
            local catalog, Handler = setup({ photos = { source, target } })
            local inGate, pastedInGate = false, nil
            local gate, paste = catalog.withWriteAccessDo, target.pasteSettings
            catalog.withWriteAccessDo = function(...)
                inGate = true
                local outcome = gate(...)
                inGate = false
                return outcome
            end
            target.pasteSettings = function(...)
                pastedInGate = inGate
                return paste(...)
            end
            local context = helper.requestContext()

            local r = copy(Handler, FAMILY, nil, nil, context)

            assert.are.same(merged(JPG_AS_SHOT, ONTO_JPG), target:getDevelopSettings())
            assert.are.equal(1, r.data.copied)
            assert.is_nil(r.problem)
            assert.are.same(
                { { kind = "custom", groups = { whiteBalance = true } } },
                source:getRawMetadata("__copies")
            )
            assert.is_nil(target:getRawMetadata("__copies"))
            assert.are.same({ "paste" }, target:getRawMetadata("__writes"))
            assert.is_nil(source:getRawMetadata("__writes"))
            assert.is_false(pastedInGate)
            assert.are.equal(1, #context.warnings)
            assert.matches("clipboard now holds the white balance of photo 10", context.warnings[1])
        end)
    end

    it("white_balance_copy_non_raw_to_raw: pastes the family onto a raw and answers done", function()
        local source = jpgSource()
        local target = photo("11", "RAW", RAW_AS_SHOT)
        local _, Handler = setup({ photos = { source, target } })

        local r = copy(Handler, FAMILY)

        assert.is_nil(r.problem)
        assert.are.equal(1, r.data.copied)
        assert.are.same(merged(RAW_AS_SHOT, ONTO_RAW), target:getDevelopSettings())
        assert.are.same({ "paste" }, target:getRawMetadata("__writes"))
        assert.are.same({ { kind = "custom", groups = { whiteBalance = true } } }, source:getRawMetadata("__copies"))
    end)

    it("white_balance_paste_read_back_judges_target: stops at a change a white-balance paste does not make", function()
        local saturation = "Saturation %(was 0, now 20%)"
        for _, case in ipairs({
            { "JPG", ONTO_JPG, { pasteAlso = { Saturation = 20 } }, saturation },
            { "JPG", {}, { pasteAlso = { Saturation = 20 } }, saturation },
            { "JPG", ONTO_JPG, { pasteAlso = { Saturation = 20 }, pasteRefuses = true }, saturation },
            {
                "JPG",
                { WhiteBalance = "Custom", Temperature = 3500, Tint = 10 },
                {},
                "Temperature %(was absent, now 3500%), Tint %(was absent, now 10%), WhiteBalance",
            },
            {
                "JPG",
                { IncrementalTemperature = -26, IncrementalTint = -7 },
                {},
                "IncrementalTemperature %(was 0, now %-26%), IncrementalTint",
            },
            { "RAW", ONTO_JPG, {}, "IncrementalTemperature %(was absent, now %-26%)" },
        }) do
            local ontoJpg = case[1] == "JPG"
            local source = photo("10", ontoJpg and "RAW" or "JPG", RAW_CUSTOM, { whiteBalancePasted = case[2] })
            local before = merged(ontoJpg and JPG_AS_SHOT or RAW_AS_SHOT, { Saturation = 0 })
            local target = photo("11", case[1], before, case[3])
            local _, Handler = setup({ photos = { source, target } })

            local r = copy(Handler, FAMILY_AND_EXPOSURE)

            assert.are.equal("11", r.unknown[1].photo_id)
            assert.matches(case[4], r.unknown[1].reason)
            assert.matches("pasteSettings", r.unknown[1].reason)
            assert.are.same({ "paste" }, target:getRawMetadata("__writes"))
        end
    end)

    for _, case in ipairs({
        { name = "a named paste", names = FAMILY },
        { name = "a full copy's paste" },
        { name = "a named paste that returned false", names = FAMILY, refuses = true },
        { name = "a full copy's paste that returned false", refuses = true },
    }) do
        it("stops after " .. case.name .. " stored Temperature and Tint under As Shot on a raw", function()
            local source = jpgSource({ whiteBalancePasted = {} })
            local target = photo(
                "11",
                "RAW",
                { WhiteBalance = "As Shot", Exposure2012 = 0 },
                { pasteAlso = { Temperature = 5750, Tint = 12 }, pasteRefuses = case.refuses }
            )
            local _, Handler = setup({ photos = { source, target } })
            local context = helper.requestContext()

            local r = copy(Handler, case.names, nil, nil, context)

            assert.is_nil(r.data)
            assert.is_nil(r.failed)
            assert.are.equal("11", r.unknown[1].photo_id)
            for _, text in ipairs({ "pasteSettings", "Temperature", "Tint" }) do
                assert.truthy(r.unknown[1].reason:find(text, 1, true), r.unknown[1].reason)
            end
            assert.are.same({ "paste" }, target:getRawMetadata("__writes"))
            assert.is_nil(table.concat(context.warnings, " "):find("changed nothing", 1, true))
        end)
    end

    it("stops before copying other keys when an apparently unchanged paste lacks proof", function()
        local source = rawSource(nil, { whiteBalancePasted = ONTO_JPG })
        local target = jpgTarget("11", merged(ONTO_JPG, { Saturation = -999999 }))
        local _, Handler = setup({ photos = { source, target } })
        local reply = copy(Handler, FAMILY_AND_EXPOSURE)
        assert.are.same({ "paste" }, target:getRawMetadata("__writes"))
        assert.matches("Saturation", reply.unknown[1].reason)
    end)

    it("keeps a refused paste with visible changes unknown even if the pair looks valid", function()
        local target = jpgTarget("11", nil, { pasteRefuses = true, pasteAlso = ONTO_JPG })
        local _, Handler = setup({ photos = { rawSource(), target } })
        local reply = copy(Handler, FAMILY_AND_EXPOSURE)
        assert.are.same({ "paste" }, target:getRawMetadata("__writes"))
        assert.matches("IncrementalTint", reply.unknown[1].reason)
    end)

    it("requires pasted sliders to remain available at the final check", function()
        local target = jpgTarget("11")
        local _, Handler = setup({ photos = { rawSource(nil, { whiteBalancePasted = ONTO_JPG }), target } })
        local paste, read, after = target.pasteSettings, target.getDevelopSettings, nil
        target.pasteSettings = function(...)
            after = 0
            return paste(...)
        end
        target.getDevelopSettings = function(...)
            local settings = read(...)
            if after then
                after = after + 1
                if after == 2 then settings.IncrementalTint = -999999 end
            end
            return settings
        end
        local reply = copy(Handler, FAMILY)
        assert.is_nil(reply.data)
        assert.matches("IncrementalTint", reply.unknown[1].reason)
    end)

    it("white_balance_paste_that_changes_nothing_warns: copies everything else and warns", function()
        for _, case in ipairs({
            { FAMILY, {}, { copied = 0, unchanged = { "11", "12" } }, ONTO_JPG },
            { FAMILY, {}, { copied = 0, unchanged = { "11", "12" } }, {} },
            { FAMILY_AND_EXPOSURE, { Exposure2012 = 1 }, { copied = 2 }, ONTO_JPG },
            { nil, { Exposure2012 = 1, MaskGroupBasedCorrections = MASK }, { copied = 2 }, ONTO_JPG },
        }) do
            local pasted = merged(JPG_AS_SHOT, case[4])
            local source = rawSource({ MaskGroupBasedCorrections = MASK }, { whiteBalancePasted = case[4] })
            local first = jpgTarget("11", case[4], { pasteAlso = { Version = "19.0.1" } })
            local second = jpgTarget("12", case[4])
            local _, Handler = setup({ photos = { source, first, second } })
            local context = helper.requestContext()

            local r = copy(Handler, case[1], { "11", "12" }, nil, context)

            assert.is_nil(r.problem)
            assert.is_nil(r.failed)
            assert.is_nil(r.unknown)
            assert.are.equal(case[3].copied, r.data.copied)
            assert.are.same(case[3].unchanged, r.data.unchanged)
            assert.is_nil(r.data.white_balance_left)
            assert.are.same(merged(pasted, case[2]), second:getDevelopSettings())
            local warnings = {}
            for _, warning in ipairs(context.warnings) do
                if warning:find("clipboard now holds the white balance", 1, true) then warnings.clipboard = true end
                if warning:find("changed nothing", 1, true) then warnings[#warnings + 1] = warning end
            end
            assert.is_true(warnings.clipboard)
            assert.are.equal(1, #warnings)
            assert.matches("photo 11, 12", warnings[1])
            assert.matches("already matched or Lightroom did not apply the paste", warnings[1])
            local reply = require("shared/Reply").outcome(true, r, context)
            assert.is_nil(reply.error)
            assert.is_nil(reply.result.written)
            assert.matches("pasteSettings", table.concat(context.ledger:live(), ","))
        end
    end)

    it("answers unknown when only the final read shows a fill after a paste that changed nothing", function()
        local target = photo("11", "RAW", { WhiteBalance = "As Shot", Exposure2012 = 0 })
        local paste, read, readsAfterPaste = target.pasteSettings, target.getDevelopSettings, nil
        target.pasteSettings = function(...)
            readsAfterPaste = 0
            return paste(...)
        end
        target.getDevelopSettings = function(...)
            local settings = read(...)
            if readsAfterPaste then
                readsAfterPaste = readsAfterPaste + 1
                if readsAfterPaste == 2 then
                    settings.Temperature, settings.Tint = 5750, 12
                end
            end
            return settings
        end
        local _, Handler = setup({ photos = { jpgSource({ whiteBalancePasted = {} }), target } })
        local context = helper.requestContext()

        local r = copy(Handler, FAMILY, nil, nil, context)

        assert.matches("changed nothing", table.concat(context.warnings, "\n"))
        assert.are.same({ "paste" }, target:getRawMetadata("__writes"))
        assert.is_nil(r.data)
        assert.is_nil(r.failed)
        assert.are.equal("11", r.unknown[1].photo_id)
        for _, text in ipairs({ "pasteSettings", "Temperature", "Tint" }) do
            assert.truthy(r.unknown[1].reason:find(text, 1, true), r.unknown[1].reason)
        end
    end)

    it("confirms a copy whose later write shows a fill after a paste that changed nothing", function()
        local target = photo(
            "11",
            "RAW",
            { WhiteBalance = "As Shot", Exposure2012 = 0 },
            { applyAlso = { Temperature = 5750, Tint = 12 } }
        )
        local _, Handler = setup({ photos = { jpgSource({ whiteBalancePasted = {} }), target } })
        local context = helper.requestContext()

        local r = copy(Handler, FAMILY_AND_EXPOSURE, nil, nil, context)

        assert.matches("changed nothing", table.concat(context.warnings, "\n"))
        assert.are.equal(5750, target:getDevelopSettings().Temperature)
        assert.are.equal(12, target:getDevelopSettings().Tint)
        assert.is_nil(r.unknown)
        assert.is_nil(r.failed)
        assert.are.equal(1, r.data.copied)
    end)

    it("white_balance_unchanged_paste_stays_written: names the paste when a later step stops", function()
        local source = rawSource()
        local target = jpgTarget("11", ONTO_JPG)
        target.applyDevelopSettings = function() error("the settings write failed", 0) end
        local _, Handler = setup({ photos = { source, target } })

        local r = copy(Handler, FAMILY_AND_EXPOSURE)

        assert.matches("the settings write failed", r.unknown[1].reason)
        assert.matches("pasteSettings", r.unknown[1].reason)
    end)

    it("white_balance_changed_after_paste: answers unknown when a later write moves the pasted values", function()
        local source = rawSource()
        local target = jpgTarget("11", nil, { applyAlso = { IncrementalTemperature = 5 } })
        local _, Handler = setup({ photos = { source, target } })

        local r = copy(Handler, FAMILY_AND_EXPOSURE)

        assert.matches("IncrementalTemperature %(was %-26, now 5%)", r.unknown[1].reason)
    end)

    it("uncovered_kind_white_balance_writes_nothing: fails a named copy before any write", function()
        for _, kinds in ipairs({ { "RAW", "TIFF" }, { "DNG", "JPG" }, { "PNG", "RAW" }, { "RAW", "" } }) do
            local name = kinds[1] .. " to " .. kinds[2]
            local source, target = photo("10", kinds[1], RAW_CUSTOM), photo("11", kinds[2], JPG_AS_SHOT)
            local _, Handler = setup({ photos = { source, target } })

            local r = copy(Handler, { "profile", "WhiteBalance", "Temperature", "Tint", "Exposure2012" })

            assert.are.equal("11", r.failed[1].photo_id, name)
            assert.matches(kinds[2] == "" and "file kind" or "camera raw and JPEG", r.failed[1].reason, nil, true)
            assert.is_nil(r.data, name)
            assert.is_nil(target:getRawMetadata("__writes"), name)
            assert.are.same(JPG_AS_SHOT, target:getDevelopSettings(), name)
        end
    end)

    it("white_balance_subset_refused_across_kinds: fails a target for a part of the family, naming it", function()
        for _, case in ipairs({
            { rawSource(), jpgTarget("11"), { "Tint" } },
            { rawSource(), jpgTarget("11"), { "WhiteBalance", "Temperature", "Exposure2012" } },
            { jpgSource(), photo("11", "RAW", RAW_AS_SHOT), { "Temperature", "Tint" } },
        }) do
            local source, target = case[1], case[2]
            local before = deepCopy(target:getDevelopSettings())
            local _, Handler = setup({ photos = { source, target } })

            local r = copy(Handler, case[3])

            assert.are.equal("11", r.failed[1].photo_id)
            assert.matches("WhiteBalance, Temperature, Tint", r.failed[1].reason)
            assert.is_nil(target:getRawMetadata("__writes"))
            assert.are.same(before, target:getDevelopSettings())
        end
    end)

    it("white_balance_family_with_other_keys: pastes the family, then writes the other keys", function()
        local source, target = rawSource(), jpgTarget("11")
        local _, Handler = setup({ photos = { source, target } })

        local r = copy(Handler, FAMILY_AND_EXPOSURE)

        assert.is_nil(r.problem)
        assert.are.equal(1, r.data.copied)
        assert.are.same({ "paste", "apply" }, target:getRawMetadata("__writes"))
        assert.are.same({ Exposure2012 = 1 }, target:getRawMetadata("__appliedSettings"))
        assert.are.same(merged(merged(JPG_AS_SHOT, ONTO_JPG), { Exposure2012 = 1 }), target:getDevelopSettings())
    end)

    it("full_copy_pastes_or_leaves_white_balance: copies every other key and the masks either way", function()
        local source = rawSource({ MaskGroupBasedCorrections = MASK })
        local jpg = jpgTarget("11", { MaskGroupBasedCorrections = OWN_MASKS })
        local tiff = photo("12", "TIFF", merged(JPG_AS_SHOT, { MaskGroupBasedCorrections = OWN_MASKS }))
        local _, Handler = setup({ photos = { source, jpg, tiff } })
        local context = helper.requestContext()

        local r = copy(Handler, nil, { "11", "12" }, nil, context)

        local landed = { Exposure2012 = 1, MaskGroupBasedCorrections = MASK }
        assert.is_nil(r.problem)
        assert.are.equal(2, r.data.copied)
        assert.are.same(merged(merged(JPG_AS_SHOT, ONTO_JPG), landed), jpg:getDevelopSettings())
        assert.are.equal("paste", jpg:getRawMetadata("__writes")[1])
        assert.are.same(merged(JPG_AS_SHOT, landed), tiff:getDevelopSettings())
        assert.is_nil(tiff:getRawMetadata("__pastedFrom"))
        assert.are.equal(1, #r.data.white_balance_left)
        assert.are.equal("12", r.data.white_balance_left[1].photo_id)
        assert.matches("TIFF", r.data.white_balance_left[1].reason)
        assert.is_truthy(
            table
                .concat(context.warnings, "\n")
                :find(
                    "A full copy left the white balance of photo 12: " .. r.data.white_balance_left[1].reason,
                    1,
                    true
                )
        )
    end)

    it(
        "white_balance_refused_by_lightroom: fails a named copy with nothing written, leaves it in a full one",
        function()
            for _, case in ipairs({
                { {}, { pasteRefuses = true }, "did not paste the white balance" },
                { { copyFails = true }, {}, "did not copy the source's white balance" },
            }) do
                local function photos() return rawSource(nil, case[1]), jpgTarget("11", nil, case[2]) end
                local source, named = photos()
                local r = copy(select(2, setup({ photos = { source, named } })), FAMILY_AND_EXPOSURE)
                assert.matches(case[3], r.failed[1].reason)
                assert.is_nil(r.unknown)
                assert.are.same(JPG_AS_SHOT, named:getDevelopSettings())

                local fullSource, full = photos()
                local whole = copy((select(2, setup({ photos = { fullSource, full } }))))
                assert.are.equal(1, whole.data.copied)
                assert.matches(case[3], whole.data.white_balance_left[1].reason)
                assert.are.same(merged(JPG_AS_SHOT, { Exposure2012 = 1 }), full:getDevelopSettings())
            end
        end
    )

    it("copy_units_paste_their_own_settings: pastes each target's own unit in one mixed batch", function()
        local look = { Name = "Adobe Landscape", UUID = "L", Amount = 1 }
        local source = rawSource({ CameraProfile = "Adobe Standard", Look = look })
        local before = merged(RAW_AS_SHOT, { CameraProfile = "Adobe Standard" })
        local GROUPS = { RAW = { look = true }, JPG = { whiteBalance = true } }
        for _, case in ipairs({
            { { "RAW", "JPG", "RAW" }, "profile" },
            { { "RAW", "JPG", "RAW", "JPG" }, "white balance" },
        }) do
            local kinds, lastUnit = case[1], case[2]
            local photos, ids = { source }, {}
            for index, kind in ipairs(kinds) do
                ids[index] = tostring(10 + index)
                photos[index + 1] = kind == "RAW" and photo(ids[index], "RAW", before) or jpgTarget(ids[index])
            end
            local _, Handler = setup({ photos = photos })
            local context = helper.requestContext()

            local r = copy(Handler, nil, ids, nil, context)

            assert.are.equal(#kinds, r.data.copied)
            for index, kind in ipairs(kinds) do
                assert.are.same(GROUPS[kind], photos[index + 1]:getRawMetadata("__pastedFrom").groups)
            end
            assert.is_nil(photos[3]:getDevelopSettings().Look)
            assert.matches(
                "clipboard now holds the " .. lastUnit .. " of photo 10",
                context.warnings[#context.warnings]
            )
        end
    end)

    it("white_balance_copied_for_each_target: copies again before each paste and pastes nothing it did not", function()
        local source, first, second = rawSource(), jpgTarget("11"), jpgTarget("12")
        local _, Handler = setup({ photos = { source, first, second } })
        local copyFrom = source.copySettings

        assert.are.equal(2, copy(Handler, FAMILY, { "11", "12" }).data.copied)
        assert.are.equal(2, #source:getRawMetadata("__copies"))

        local calls = 0
        source.copySettings = function(...)
            calls = calls + 1
            return calls == 1 and copyFrom(...)
        end
        local third, fourth = jpgTarget("13"), jpgTarget("14")
        local _, Again = setup({ photos = { source, third, fourth } })

        local r = copy(Again, FAMILY, { "13", "14" })

        assert.are.equal(1, r.data.copied)
        assert.are.equal("14", r.failed[1].photo_id)
        assert.matches("did not copy the source's white balance", r.failed[1].reason)
        assert.is_nil(fourth:getRawMetadata("__writes"))
    end)

    it("copy_left_lists_confirmed_targets: says a unit was left only on a target the final read confirmed", function()
        local moved = { applyAlso = { IncrementalTint = 8 } }
        local source, jpg = rawSource(), jpgTarget("11")
        local changed, kept = photo("12", "TIFF", JPG_AS_SHOT, moved), photo("13", "TIFF", JPG_AS_SHOT)
        local _, Handler = setup({ photos = { source, jpg, changed, kept } })
        local context = helper.requestContext()

        local r = copy(Handler, nil, { "11", "12", "13" }, nil, context)

        assert.are.equal("12", r.unknown[1].photo_id)
        assert.matches("IncrementalTint %(was 0, now 8%)", r.unknown[1].reason)
        assert.are.equal(1, #r.data.white_balance_left)
        assert.are.equal("13", r.data.white_balance_left[1].photo_id)
        assert.are.same({ "11", "13" }, {
            r.data.profiles_left[1].photo_id,
            r.data.profiles_left[2].photo_id,
        })
        assert.is_nil(r.data.profiles_left[3])
        local warnings = table.concat(context.warnings, "\n")
        assert.is_nil(warnings:find("of photo 12", 1, true))
        assert.is_truthy(warnings:find("left the white balance of photo 13", 1, true))
        assert.is_truthy(warnings:find("left the profile of photo 13", 1, true))

        local namedChanged = photo("12", "TIFF", JPG_AS_SHOT, moved)
        local _, Again = setup({ photos = { rawSource(), jpgTarget("11"), namedChanged } })
        local named = copy(Again, { "profile", "Exposure2012" }, { "11", "12" })
        assert.are.equal("12", named.unknown[1].photo_id)
        assert.matches("the profile was left on photo 11: ", named.problem)
        assert.is_nil(named.problem:find("photo 12", 1, true))
    end)

    it("white_balance_masks_refused_before_paste: refuses the target in the copy and the dry run alike", function()
        local function refusing(kind)
            local look = { Name = "Adobe Landscape", UUID = "L", Amount = 1 }
            local source = rawSource({ MaskGroupBasedCorrections = MASK, Look = look })
            local before = kind == "RAW" and RAW_AS_SHOT or JPG_AS_SHOT
            local target = photo("11", kind, merged(before, { MaskGroupBasedCorrections = OWN_MASKS }))
            local _, Handler = setup({
                photos = { source, target },
                guardedMaskWrite = {
                    precheck = function() error("mask 1 has no id yet", 0) end,
                    withoutOwned = function(value) return value end,
                },
            })
            return Handler, target
        end
        local Handler, target = refusing("JPG")

        local r = copy(Handler)

        assert.matches("mask 1 has no id yet", r.failed[1].reason)
        assert.is_nil(r.data)
        assert.is_nil(target:getRawMetadata("__writes"))

        local preview = copy((refusing("JPG")), nil, nil, true).data
        assert.are.same(
            { { disposition = "refused", reason = r.failed[1].reason, photo_ids = { "11" } } },
            preview.white_balance
        )
        assert.are.equal(0, preview.changed_targets)
        assert.are.same({}, preview.details[1].changes)
        assert.are.same({}, preview.setting_totals)
        assert.are.same({}, preview.profiles_left)

        for kind, disposition in pairs({ RAW = false, TIFF = "left" }) do
            local unasked = copy((refusing(kind)), nil, nil, true).data
            local group = (unasked.white_balance or {})[1]
            assert.are.equal(disposition, group and group.disposition or false, kind)
            assert.are.equal(1, unasked.changed_targets, kind)
            assert.are.equal(1, unasked.setting_totals.MaskGroupBasedCorrections, kind)
            assert.are.equal(kind == "RAW" and 1 or nil, unasked.setting_totals.profile, kind)
        end
    end)

    it("copy_profile_paste_that_changes_nothing: answers a profile target unknown", function()
        local source = photo("10", "RAW", merged(RAW_CUSTOM, { Look = { Name = "Adobe Landscape", UUID = "L" } }))
        local target = photo("11", "RAW", RAW_AS_SHOT)
        target.pasteSettings = function() return true end
        local _, Handler = setup({ photos = { source, target } })

        local r = copy(Handler, { "profile", "Exposure2012" })

        assert.matches("not Adobe Landscape", r.unknown[1].reason)
        assert.is_nil(target:getRawMetadata("__appliedSettings"))
    end)

    it("white_balance_absent_keys_by_target: names the photos an absent family key was not copied to", function()
        local MIXED = { "WhiteBalance", "Temperature", "Tint", "GrayMixerRed" }
        local toJpg = "the source has no Temperature, Tint, so it was not copied to photo 12, 13"
        for _, case in ipairs({
            { FAMILY, { "11", "12", "13" }, toJpg },
            { MIXED, { "11", "12", "13" }, "the source has no GrayMixerRed, so it was not copied; " .. toJpg },
            { MIXED, { "11" }, "the source has no GrayMixerRed, so it was not copied" },
            { MIXED, { "12", "13" }, "the source has no Temperature, Tint, GrayMixerRed, so it was not copied" },
        }) do
            local function photos()
                return {
                    jpgSource(),
                    photo("11", "RAW", RAW_AS_SHOT),
                    photo("12", "JPG", JPG_AS_SHOT),
                    photo("13", "TIFF", JPG_AS_SHOT),
                }
            end
            local _, Previewed = setup({ photos = photos() })
            local context = helper.requestContext()
            copy(Previewed, case[1], case[2], true, context)
            assert.are.equal(case[3], context.warnings[1])

            local r = copy((select(2, setup({ photos = photos() }))), case[1], case[2])
            assert.are.equal(#case[2], r.data.copied)
            assert.are.equal(case[3], r.problem)
        end

        local raw, jpg = photo("11", "RAW", RAW_AS_SHOT), photo("12", "JPG", JPG_AS_SHOT)
        local _, Handler = setup({ photos = { jpgSource(), raw, jpg } })
        local subset = copy(Handler, { "Tint" }, { "11", "12" })

        assert.matches("WhiteBalance, Temperature, Tint", subset.failed[1].reason)
        assert.matches("source has no Tint: nothing to copy", subset.failed[2].reason)
        assert.is_nil(subset.problem)
        assert.is_nil(subset.data)
    end)

    it("copy_no_photo_found: answers with the inputs not found in the copy and the dry run", function()
        local _, Handler = setup({ photos = { jpgSource() } })

        local r = copy(Handler, { "Tint" }, { "998", "999" })
        local preview = copy(Handler, { "Tint" }, { "998", "999" }, true)

        assert.are.same({ "998", "999" }, r.not_found)
        assert.is_nil(r.data)
        assert.are.same({ "998", "999" }, preview.data.missing)
        assert.are.equal(0, preview.data.targets)
    end)

    it("copy_dry_run_counts_each_photo_once: counts a photo listed by id and by path once", function()
        local _, Handler = setup({ photos = { rawSource(), jpgTarget("11") } })

        local r = copy(Handler, nil, { "11", "ghost", "/11", "ghost" }, true)

        assert.are.equal(1, r.data.targets)
        assert.are.equal(1, r.data.changed_targets)
        assert.are.equal(1, #r.data.details)
        assert.are.equal(1, r.data.setting_totals.Exposure2012)
        assert.are.equal(1, #r.data.profiles_left)
        assert.are.same({ { disposition = "pasted", photo_ids = { "11" } } }, r.data.white_balance)
        assert.are.same({ 2, 4 }, r.data.missing_indices)
        assert.is_nil(r.remaining)

        local preset = fakePreset("Bright", { settings = { Exposure2012 = 1 } })
        local _, Presets = setup({ photos = { jpgTarget("11") }, folders = { fakeFolder("User", { preset }) } })
        local applied =
            Presets.applyDevelopPreset({ photo_ids = { "11", "/11" }, preset_name = "Bright", dry_run = true })
        assert.are.equal(1, applied.targets)
        assert.are.equal(1, applied.changed_targets)
    end)

    it("white_balance_dry_run_matches_copy: lists what the copy then does to each target", function()
        local function disposition(r, id)
            for _, group in ipairs(r.data.white_balance or {}) do
                for _, listed in ipairs(group.photo_ids) do
                    if listed == id then return group.disposition, group.reason end
                end
            end
        end
        for _, case in ipairs({
            { "RAW", "JPG", FAMILY, "pasted" },
            { "JPG", "RAW", FAMILY, "pasted" },
            { "RAW", "JPG", FAMILY_AND_EXPOSURE, "pasted" },
            { "RAW", "JPG", { "Tint" }, "refused" },
            { "RAW", "TIFF", FAMILY_AND_EXPOSURE, "refused" },
            { "DNG", "JPG", FAMILY_AND_EXPOSURE, "refused" },
            { "RAW", "JPG", nil, "pasted" },
            { "RAW", "TIFF", nil, "left" },
            { "RAW", "RAW", nil, nil },
        }) do
            local name = case[1] .. " to " .. case[2] .. " " .. table.concat(case[3] or { "full" }, ",")
            local source = photo(
                "10",
                case[1],
                case[1] == "JPG" and JPG_CUSTOM or RAW_CUSTOM,
                { whiteBalancePasted = case[2] == "RAW" and ONTO_RAW or ONTO_JPG }
            )
            local before = case[2] == "RAW" and RAW_AS_SHOT or JPG_AS_SHOT
            local target = photo("11", case[2], before)
            local _, Handler = setup({ photos = { source, target } })
            local copyFrom = source.copySettings
            source.copySettings = function() error("dry run copied") end

            local preview = copy(Handler, case[3], nil, true)

            assert.is_nil(target:getRawMetadata("__writes"), name)
            assert.are.same(before, target:getDevelopSettings(), name)
            local planned, reason = disposition(preview, "11")
            assert.are.equal(case[4], planned, name)
            assert.are.equal(case[4] == "refused" and 0 or 1, preview.data.changed_targets, name)
            for _, change in ipairs(preview.data.details[1].changes) do
                if case[4] then assert.are.equal("Exposure2012", change.key, name) end
            end

            source.copySettings = copyFrom
            local r = copy(Handler, case[3])

            local pasted = target:getRawMetadata("__pastedFrom")
            assert.are.equal(planned == "pasted", pasted ~= nil and pasted.groups.whiteBalance == true, name)
            assert.are.equal(planned == "refused" and reason or nil, r.failed and r.failed[1].reason, name)
            local left = r.data and r.data.white_balance_left
            assert.are.equal(planned == "left" and reason or nil, left and left[1].reason, name)
        end

        local source = rawSource()
        local photos, ids = { source }, {}
        for i = 1, 1000 do
            ids[i] = tostring(100000 + i)
            photos[#photos + 1] = jpgTarget(ids[i])
        end
        local encode = function(value) return require("shared/JSON"):encode(value) end
        local function previewOnto(settings, ranges)
            local targets, targetIds = { rawSource() }, {}
            for _, range in ipairs(ranges) do
                for id = range[1], range[2] do
                    targetIds[#targetIds + 1] = tostring(id)
                    targets[#targets + 1] = jpgTarget(tostring(id))
                end
            end
            return copy((select(2, setup({ photos = targets }))), settings, targetIds, true), targetIds
        end
        local limited = previewOnto(nil, { { 11, 70 }, { 101, 104 } })
        assert.is_true(#encode(limited.data.profiles_left) + #encode(limited.data.white_balance) <= 6000)
        assert.are.equal(1, #limited.remaining)
        for _, case in ipairs({
            { { "profile" }, "profiles_left", { { 11, 63 }, { 101, 115 } }, 6000 },
            { { "profile" }, "profiles_left", { { 11, 62 }, { 101, 116 } }, 6001 },
            { FAMILY, "white_balance", { { 100001, 100660 }, { 1000001, 1000002 } }, 6000 },
            { FAMILY, "white_balance", { { 100001, 100659 }, { 1000001, 1000003 } }, 6001 },
        }) do
            local settings, field, ranges, whole = unpack(case)
            local name = field .. " " .. whole
            local r, targetIds = previewOnto(settings, ranges)
            local last = targetIds[#targetIds]
            local listed = deepCopy(r.data[field])
            assert.are.equal(whole == 6000 and #targetIds or #targetIds - 1, r.data.targets, name)
            assert.are.same(whole == 6001 and { last } or nil, r.remaining, name)
            assert.is_nil(r.data[field == "profiles_left" and "white_balance" or "profiles_left"], name)
            if whole == 6001 and field == "profiles_left" then
                listed[#listed + 1] = { photo_id = last, reason = listed[1].reason }
            elseif whole == 6001 then
                table.insert(listed[1].photo_ids, last)
            end
            assert.are.equal(whole, #encode(listed), name)
        end

        local kinds = { rawSource(), photo("11", "TIFF", JPG_AS_SHOT), photo("12", "", JPG_AS_SHOT) }
        local reasons = copy((select(2, setup({ photos = kinds }))), nil, { "11", "12" }, true).data.white_balance
        assert.are.same({ { "11" }, { "12" } }, { reasons[1].photo_ids, reasons[2].photo_ids })
        assert.matches("TIFF", reasons[1].reason)
        assert.matches("file kind", reasons[2].reason)

        local _, Handler = setup({ photos = photos })
        local six = copy(Handler, nil, { unpack(ids, 1, 6) }, true)
        assert.are.equal(5, #six.data.details)
        assert.are.equal("pasted", (disposition(six, ids[6])))
        assert.is_nil(six.remaining)

        for _, settings in ipairs({ false, FAMILY }) do
            local r = copy(Handler, settings or nil, ids, true)
            local listed = #r.data.white_balance[1].photo_ids
            assert.is_true(#encode(r.data) <= 20000)
            assert.are.equal(1, #r.data.white_balance)
            assert.are.equal(5, #r.data.details)
            assert.are.equal(listed, r.data.targets)
            assert.are.equal(1000, listed + #r.remaining)
            assert.are.equal(ids[listed + 1], r.remaining[1])
            assert.are.equal(listed, r.data.changed_targets)
        end
    end)
end)

describe("HandlerDevelop white-balance laws", function()
    local photo = photoOfKind
    local AS_SHOT_PAIR = { WhiteBalance = "As Shot", Temperature = 4950, Tint = 12 }
    local WITHOUT_PAIR = {
        { WhiteBalance = "As Shot" },
        { WhiteBalance = "Custom", Temperature = 9000 },
        { WhiteBalance = "Custom", Tint = 50 },
    }
    local VALUES = { Temperature = 3500, Tint = 10 }
    local OTHER = { Temperature = "Tint", Tint = "Temperature" }

    local function itemOf(reply, id)
        for _, class in ipairs({ "failed", "unknown" }) do
            for _, item in ipairs(reply[class] or {}) do
                if item.photo_id == id then return class, item.reason end
            end
        end
        return reply.problem and "partial" or "done", reply.problem, reply.warnings
    end

    local function answered(opts, target, call)
        local catalog, Handler = setup(merged({ photos = { target } }, opts or {}))
        if opts and opts.arrange then opts.arrange(catalog) end
        local class, answer = helper.outcomeOf(function(context) return call(Handler, context) end)
        if class ~= "answered" then return class, answer end
        return itemOf(answer, "11")
    end

    local function namesOf(settings)
        local names = {}
        for key in pairs(settings) do
            names[#names + 1] = key
        end
        table.sort(names)
        return names
    end

    local ROUTES = {
        setter = function(target, settings, opts)
            return answered(
                opts,
                target,
                function(Handler, context)
                    return Handler.setDevelopSettings({ photo_id = "11", settings = deepCopy(settings) }, context)
                end
            )
        end,
        batch = function(target, settings, opts)
            return answered(
                opts,
                target,
                function(Handler, context)
                    return Handler.setDevelopSettingsBatch(
                        { photos = { { photo_id = "11", settings = deepCopy(settings) } } },
                        context
                    )
                end
            )
        end,
        copy = function(target, settings, opts)
            local source = photo("10", target:getRawMetadata("fileFormat"), opts and opts.sourceSettings or settings)
            return answered(
                merged(opts or {}, { photos = { source, target } }),
                target,
                function(Handler, context) return copySettings(Handler, namesOf(settings), nil, nil, context) end
            )
        end,
    }

    local function asksToAdd(reason, key) return reason:find("add " .. key .. "%f[^%w_]") ~= nil end

    local function assertUnwritten(target, before, name)
        assert.is_nil(target:getRawMetadata("__writes"), name)
        assert.are.same(before, target:getDevelopSettings(), name)
    end

    local function dryRunRefusals(source, targets, names)
        local photos, ids = { source }, {}
        for index, target in ipairs(targets) do
            photos[#photos + 1] = target
            ids[index] = tostring(target.localIdentifier)
        end
        local _, Handler = setup({ photos = photos })
        local preview = copySettings(Handler, names, ids, true)
        local reasons = {}
        for _, group in ipairs(preview.data.white_balance or {}) do
            if group.disposition == "refused" then
                for _, id in ipairs(group.photo_ids) do
                    reasons[id] = group.reason
                end
            end
        end
        return reasons, preview.data
    end

    for _, kind in ipairs({ "RAW", "DNG" }) do
        it("half_white_balance_refused_without_a_stored_pair: on a " .. kind, function()
            for _, stored in ipairs(WITHOUT_PAIR) do
                for key, value in pairs(VALUES) do
                    for _, given in ipairs({ {}, { WhiteBalance = "Custom" } }) do
                        local settings = merged(given, { [key] = value })
                        local name = key .. " over " .. table.concat(namesOf(stored), ",")
                        local target = photo("11", kind, stored)

                        local class, reason = ROUTES.setter(target, settings)

                        assert.are.equal("failed", class, name)
                        if kind == "DNG" then
                            assert.matches("DNG.*unknown", reason)
                        else
                            assert.is_true(asksToAdd(reason, OTHER[key]), reason)
                            assert.truthy(reason:find("leave out " .. key, 1, true), reason)
                            assert.truthy(reason:find('WhiteBalance "Custom" if you named it', 1, true), reason)
                        end
                        assertUnwritten(target, stored, name)
                    end
                end
            end
        end)
    end

    for _, route in ipairs({ "setter", "batch" }) do
        it("half_white_balance_refused_without_a_stored_pair: each step works by the " .. route, function()
            local half = { Temperature = 3500, Exposure2012 = 1 }
            for _, case in ipairs({
                { "failed", half },
                { "done", merged(half, { Tint = 10 }) },
                { "done", { Exposure2012 = 1 } },
                { "failed", merged(half, { WhiteBalance = "Custom" }) },
                { "failed", { WhiteBalance = "Custom", Exposure2012 = 1 } },
                { "done", merged(half, { WhiteBalance = "Custom", Tint = 10 }) },
            }) do
                local class, reason = ROUTES[route](photo("11", "RAW", WITHOUT_PAIR[1]), case[2])
                assert.are.equal(case[1], class, table.concat(namesOf(case[2]), ",") .. ": " .. tostring(reason))
            end
        end)
    end

    for _, route in ipairs({ "setter", "batch", "copy" }) do
        it("custom_label_refused_without_a_stored_pair: by the " .. route, function()
            for _, kind in ipairs({ "RAW", "DNG" }) do
                for _, stored in ipairs(WITHOUT_PAIR) do
                    for _, settings in ipairs({
                        { WhiteBalance = "Custom" },
                        { WhiteBalance = "Custom", Exposure2012 = 1 },
                    }) do
                        local target = photo("11", kind, stored)

                        local class, reason = ROUTES[route](target, settings)

                        assert.are.equal("failed", class, kind)
                        for _, key in ipairs(FAMILY) do
                            assert.is_true(namesKey(reason, key), reason)
                        end
                        assertUnwritten(target, stored, kind)
                    end
                end
            end
        end)

        it("custom_label_refused_without_a_stored_pair: written on a JPEG by the " .. route, function()
            local target = photo("11", "JPG", { WhiteBalance = "As Shot" })

            assert.are.equal("done", (ROUTES[route](target, { WhiteBalance = "Custom" })))
            assert.are.same({ WhiteBalance = "Custom" }, target:getRawMetadata("__appliedSettings"))
        end)

        it("half_white_balance_written_beside_a_stored_pair: by the " .. route, function()
            for _, label in ipairs({ "As Shot", "Custom" }) do
                for key, value in pairs(VALUES) do
                    local stored = merged(AS_SHOT_PAIR, { WhiteBalance = label })
                    local target = photo("11", "RAW", stored)
                    local opts = route == "copy" and { sourceSettings = merged(VALUES, { WhiteBalance = "Custom" }) }
                        or nil

                    local class, problem, warnings = ROUTES[route](target, { [key] = value }, opts)

                    assert.are.equal("done", class, problem)
                    assert.is_nil(warnings)
                    assert.are.same({ "apply" }, target:getRawMetadata("__writes"))
                    assert.are.same(
                        { WhiteBalance = "Custom", [key] = value },
                        target:getRawMetadata("__appliedSettings")
                    )
                    assert.are.same(
                        merged(stored, { WhiteBalance = "Custom", [key] = value }),
                        target:getDevelopSettings()
                    )
                end
            end
        end)
    end

    it("custom_label_refused_without_a_stored_pair: listed as refused in a dry run", function()
        local source = photo("10", "RAW", merged(VALUES, { WhiteBalance = "Custom" }))
        local targets = {}
        for index, stored in ipairs(WITHOUT_PAIR) do
            targets[index] = photo(tostring(10 + index), "RAW", stored)
        end
        targets[4] = photo("14", "RAW", AS_SHOT_PAIR)

        local reasons, data = dryRunRefusals(source, targets, { "WhiteBalance" })

        for _, id in ipairs({ "11", "12", "13" }) do
            assert.is_true(namesKey(reasons[id], "Temperature"), id)
            assert.is_true(namesKey(reasons[id], "Tint"), id)
        end
        assert.is_nil(reasons["14"])
        assert.are.equal(1, data.changed_targets)
        assert.are.same({ WhiteBalance = 1 }, data.setting_totals)
    end)

    it("batch_refuses_only_the_photos_that_break_a_law: writes only the raw that stores a pair", function()
        local untouched, jpg = { WhiteBalance = "As Shot" }, { WhiteBalance = "As Shot", Exposure2012 = 0 }
        local photos = {
            photo("1", "RAW", untouched),
            photo("2", "RAW", AS_SHOT_PAIR),
            photo("3", "JPG", jpg),
            photo("4", "", untouched),
        }
        local _, Handler = setup({ photos = photos })

        local r = Handler.setDevelopSettingsBatch({
            photos = {
                { photo_id = "1", settings = { Tint = 9 } },
                { photo_id = "2", settings = { Tint = 9 } },
                { photo_id = "3", settings = { Tint = 9, Exposure2012 = 0.5 } },
                { photo_id = "4", settings = { Tint = 9 } },
            },
        }, helper.requestContext())

        assert.are.same({ { photo_id = "2", settings = { WhiteBalance = "Custom", Tint = 9 } } }, r.data.results)
        assert.is_nil(r.unknown)
        assert.are.equal(3, #r.failed)
        assert.are.same({ "1", "3", "4" }, { r.failed[1].photo_id, r.failed[2].photo_id, r.failed[3].photo_id })
        assert.is_true(asksToAdd(r.failed[1].reason, "Temperature"), r.failed[1].reason)
        assert.truthy(r.failed[2].reason:find("not predictable", 1, true), r.failed[2].reason)
        assert.truthy(r.failed[3].reason:find("unknown", 1, true), r.failed[3].reason)
        assertUnwritten(photos[1], untouched)
        assertUnwritten(photos[3], jpg)
        assertUnwritten(photos[4], untouched)
    end)

    for _, case in ipairs({
        { name = "Temperature", list = { "Temperature" }, needed = "Tint" },
        { name = "Tint with another key", list = { "Tint", "Exposure2012" }, needed = "Temperature" },
        { name = "Temperature with the label", list = { "WhiteBalance", "Temperature" }, needed = "Tint" },
        { name = "Tint with the label", list = { "WhiteBalance", "Tint" }, needed = "Temperature" },
        {
            name = "both values when the source stores only Temperature",
            list = { "Temperature", "Tint" },
            source = { WhiteBalance = "As Shot", Temperature = 6800 },
            needed = "Tint",
            absent = "Tint",
        },
        {
            name = "both values when the source stores only Tint",
            list = { "Temperature", "Tint" },
            source = { WhiteBalance = "As Shot", Tint = 15 },
            needed = "Temperature",
            absent = "Temperature",
        },
    }) do
        it("named_copy_refuses_half_a_white_balance: " .. case.name, function()
            local function photos()
                local source = case.source
                    or { WhiteBalance = "Custom", Temperature = 6800, Tint = 15, Exposure2012 = 1 }
                local targets = {}
                for index, stored in ipairs(WITHOUT_PAIR) do
                    targets[index] = photo(tostring(10 + index), "RAW", stored)
                end
                targets[4] = photo("14", "RAW", AS_SHOT_PAIR)
                return photo("10", "RAW", source), targets
            end
            local source, targets = photos()
            local reasons, data = dryRunRefusals(source, targets, case.list)
            assert.are.equal(1, data.changed_targets)
            assert.are.equal(4, data.targets)

            local _, Handler = setup({ photos = { source, targets[1], targets[2], targets[3], targets[4] } })
            local r = copySettings(Handler, case.list, { "11", "12", "13", "14" })

            assert.are.equal(1, r.data.copied)
            assert.is_nil(r.unknown)
            assert.are.equal(3, #r.failed)
            for index, item in ipairs(r.failed) do
                assert.are.equal(tostring(10 + index), item.photo_id)
                assert.is_true(asksToAdd(item.reason, case.needed), item.reason)
                assert.are.equal(reasons[item.photo_id], item.reason)
                assertUnwritten(targets[index], WITHOUT_PAIR[index], item.photo_id)
            end
            assert.is_nil(reasons["14"])
            assert.are.same({ "apply" }, targets[4]:getRawMetadata("__writes"))
            if case.absent then
                assert.is_true(namesKey(r.problem, case.absent), r.problem)
            else
                assert.is_nil(r.problem)
            end
        end)
    end

    it("named_copy_refuses_half_a_white_balance: all three keys when the source has only Custom", function()
        local source, target = photo("10", "RAW", { WhiteBalance = "Custom" }), photo("11", "RAW", WITHOUT_PAIR[1])
        local reasons = dryRunRefusals(source, { target }, FAMILY)
        local _, Handler = setup({ photos = { source, target } })

        local r = copySettings(Handler, FAMILY)

        assert.is_nil(r.data)
        assert.are.equal("11", r.failed[1].photo_id)
        assert.are.equal(reasons["11"], r.failed[1].reason)
        assert.is_true(namesKey(r.failed[1].reason, "Temperature"), r.failed[1].reason)
        assert.is_true(namesKey(r.failed[1].reason, "Tint"), r.failed[1].reason)
        assertUnwritten(target, WITHOUT_PAIR[1])
    end)

    it("named_copy_refuses_half_a_white_balance: reports absent values when the label is not Custom", function()
        local target = photo("11", "RAW", { WhiteBalance = "Daylight" })
        local _, Handler = setup({ photos = { photo("10", "RAW", { WhiteBalance = "Cloudy" }), target } })

        local r = copySettings(Handler, FAMILY)

        assert.are.equal(1, r.data.copied)
        assert.is_nil(r.failed)
        assert.is_true(namesKey(r.problem, "Temperature"), r.problem)
        assert.is_true(namesKey(r.problem, "Tint"), r.problem)
        assert.are.same({ WhiteBalance = "Cloudy" }, target:getRawMetadata("__appliedSettings"))
    end)

    it("named_copy_refuses_half_a_white_balance: each step works when the source lacks the second value", function()
        local stored = { WhiteBalance = "Custom", Temperature = 3500, Exposure2012 = 1 }
        for _, labelled in ipairs({ false, true }) do
            local target = photo("11", "RAW", WITHOUT_PAIR[1])
            local _, Handler = setup({ photos = { photo("10", "RAW", stored), target } })
            local list = { "Temperature", "Tint", "Exposure2012" }
            if labelled then list[#list + 1] = "WhiteBalance" end

            local class, reason = itemOf(copySettings(Handler, list), "11")
            assert.are.equal("failed", class, reason)
            assert.is_true(asksToAdd(reason, "Tint"), reason)
            assert.truthy(reason:find("leave out Temperature", 1, true), reason)
            assertUnwritten(target, WITHOUT_PAIR[1])

            local r = copySettings(Handler, { "Tint", "Exposure2012" })
            assert.are.equal(1, r.data.copied)
            assert.is_nil(r.failed)
            assert.are.same({ Exposure2012 = 1 }, target:getRawMetadata("__appliedSettings"))
        end
        assert.are.equal("done", (ROUTES.setter(photo("11", "RAW", WITHOUT_PAIR[1]), VALUES)))
    end)

    local LANDSCAPE = { CameraProfile = "Adobe Standard", Look = { Name = "Adobe Landscape", UUID = "L", Amount = 1 } }
    local COLOR = { CameraProfile = "Adobe Standard", Look = { Name = "Adobe Color", UUID = "C", Amount = 1 } }

    local function profileSource()
        return photo("10", "RAW", merged(LANDSCAPE, merged(VALUES, { WhiteBalance = "Custom", Exposure2012 = 1 })))
    end

    it("named_copy_refuses_half_a_white_balance: pastes no profile, even one that would fill the pair in", function()
        local before = merged(COLOR, { WhiteBalance = "As Shot" })
        local source = profileSource()
        local target = photo("11", "RAW", before, { pasteAlso = { Temperature = 4950, Tint = 12 } })
        local _, Handler = setup({ photos = { source, target } })

        local r = copySettings(Handler, { "profile", "Temperature" })

        assert.is_nil(r.data)
        assert.is_nil(r.unknown)
        assert.are.equal("11", r.failed[1].photo_id)
        assert.is_true(asksToAdd(r.failed[1].reason, "Tint"), r.failed[1].reason)
        assert.is_nil(source:getRawMetadata("__copies"))
        assertUnwritten(target, before)
    end)

    local RENDERED = { "JPG", "TIFF", "PNG", "HEIC" }
    local INCREMENT_KINDS = { "DNG", unpack(RENDERED) }
    local AS_SHOT_INCREMENTS = { WhiteBalance = "As Shot", IncrementalTemperature = 0, IncrementalTint = 0 }
    local DNG_INCREMENTS = { WhiteBalance = "Custom", IncrementalTemperature = 3, IncrementalTint = -1 }

    it("leaves incompatible DNG white balance in a full copy and its preview", function()
        local custom = { WhiteBalance = "Custom", Temperature = 7500, Tint = 22 }
        for _, case in ipairs({
            { "RAW", custom, "DNG", DNG_INCREMENTS },
            { "DNG", DNG_INCREMENTS, "RAW", AS_SHOT_PAIR },
            { "DNG", custom, "DNG", {} },
        }) do
            local source = photo("10", case[1], merged(case[2], { Exposure2012 = 1 }))
            local target = photo("11", case[3], case[4])
            local _, Handler = setup({ photos = { source, target } })
            local preview = copySettings(Handler, nil, nil, true)
            local reply = copySettings(Handler)
            assert.are.same(
                { { Exposure2012 = 1 }, { Exposure2012 = 1 } },
                { preview.data.setting_totals, target:getRawMetadata("__appliedSettings") }
            )
            assert.are.equal("left", preview.data.white_balance[1].disposition)
            assert.are.equal(preview.data.white_balance[1].reason, reply.data.white_balance_left[1].reason)
        end
    end)

    it("checks the DNG pair again inside the full copy gate", function()
        local source = photo("10", "RAW", merged(VALUES, { WhiteBalance = "Custom" }))
        local target = photo("11", "DNG", AS_SHOT_PAIR)
        local catalog, Handler = setup({ photos = { source, target } })
        local gate = editedBeforeGate(target, "Copy Develop Settings", function(stored) stored.Tint = nil end)
        gate.arrange(catalog)
        local class, reason = itemOf(copySettings(Handler), "11")
        assert.are.equal("failed", class)
        assert.matches("DNG.*unknown", reason)
        assertUnwritten(target, { WhiteBalance = "As Shot", Temperature = 4950 })
    end)

    local CUSTOM = { WhiteBalance = "Custom", Temperature = 6000, Tint = 5 }
    local STRAY = merged(AS_SHOT_INCREMENTS, { WhiteBalance = "Custom", Temperature = 4600, Tint = 6 })
    local RAW_AUTO = { WhiteBalance = "Auto", AutoWhiteVersion = 134348800, Temperature = 7500, Tint = 22 }
    local JPEG_AUTO =
        { WhiteBalance = "Auto", AutoWhiteVersion = 134348800, IncrementalTemperature = -25, IncrementalTint = 17 }

    local function modePhoto(kind, before, after, id)
        local target = photo(id or "11", kind, before)
        local writes, apply = {}, target.applyDevelopSettings
        target.applyDevelopSettings = function(self, settings, title, flatten, native)
            writes[#writes + 1] = { settings, native = native, flatten = flatten }
            apply(self, settings, title, flatten)
            if after and native and settings.WhiteBalance ~= "Custom" then
                self:setRawMetadata("developSettings", deepCopy(after))
            end
        end
        return target, writes
    end

    for _, route in ipairs({ "setter", "batch" }) do
        it("accepts Custom increments over unavailable increments by " .. route, function()
            local target = photo(
                "11",
                "JPG",
                { WhiteBalance = "As Shot", IncrementalTemperature = -999999, IncrementalTint = -999999 }
            )
            local class, reason = ROUTES[route](target, { IncrementalTemperature = 12, IncrementalTint = 5 })
            assert.are.equal("done", class, reason)
            assert.are.equal("Custom", target:getDevelopSettings().WhiteBalance)
        end)
        for _, case in ipairs({
            { "RAW", { Temperature = 5000, Tint = -999999 }, { Temperature = 6000 }, "Tint is unavailable" },
            { "DNG", { Temperature = 5000, Tint = -999999 }, { Tint = 2, Temperature = 6000 }, "Tint is unavailable" },
            { "JPG", { IncrementalTint = -999999 }, { Temperature = 6000, Tint = 2 }, "not predictable" },
            {
                "JPG",
                { IncrementalTemperature = -999999, IncrementalTint = -999999 },
                { WhiteBalance = "Auto" },
                "IncrementalTemperature.*IncrementalTint.*unavailable",
            },
        }) do
            it("refuses before writing on " .. case[1] .. " by " .. route .. ": " .. case[4], function()
                local other, writes = modePhoto(case[1], case[2])
                local class, reason = ROUTES[route](other, case[3])
                assert.are.equal("failed", class, reason)
                assert.matches(case[4], reason)
                assert.are.same({}, writes)
            end)
        end
    end

    it("names the unavailable pair when a native white balance write cannot be confirmed", function()
        local target = modePhoto("JPG", JPEG_AUTO, {
            WhiteBalance = "As Shot",
            IncrementalTemperature = -999999,
            IncrementalTint = -999999,
        })
        local class, reason = ROUTES.setter(target, { WhiteBalance = "As Shot", Exposure2012 = 1 })
        assert.are.equal("unknown", class, reason)
        assert.matches("IncrementalTemperature, IncrementalTint are unavailable for photo 11", reason)
        assert.is_nil(target:getDevelopSettings().Exposure2012)
    end)

    for _, route in ipairs({ "setter", "batch" }) do
        for _, case in ipairs({
            { "RAW", CUSTOM, AS_SHOT_PAIR },
            { "RAW", {}, AS_SHOT_PAIR },
            { "DNG", CUSTOM, AS_SHOT_PAIR },
            { "DNG", {}, AS_SHOT_INCREMENTS },
            { "DNG", DNG_INCREMENTS, AS_SHOT_INCREMENTS },
            { "JPG", STRAY, AS_SHOT_INCREMENTS },
            { "TIFF", {}, AS_SHOT_INCREMENTS },
            { "PSD", {}, AS_SHOT_INCREMENTS },
            { "RAW", CUSTOM, RAW_AUTO },
            { "DNG", AS_SHOT_PAIR, RAW_AUTO },
            { "JPG", AS_SHOT_INCREMENTS, JPEG_AUTO },
        }) do
            local kind, before, after = unpack(case)
            local name = kind .. " " .. after.WhiteBalance .. " from " .. table.concat(namesOf(before), ",")
            it("writes a native white balance mode by the " .. route .. " on " .. name, function()
                local target, writes = modePhoto(kind, before, after)
                local class, reason = ROUTES[route](target, { WhiteBalance = after.WhiteBalance })
                assert.are.equal("done", class, reason)
                assert.are.same({ { { WhiteBalance = after.WhiteBalance }, flatten = false, native = true } }, writes)
            end)
        end

        for _, case in ipairs({
            { "stale raw", "RAW", merged(CUSTOM, { WhiteBalance = "As Shot" }), AS_SHOT_PAIR },
            { "healthy raw", "RAW", AS_SHOT_PAIR, AS_SHOT_PAIR },
            { "Auto raw", "RAW", RAW_AUTO, RAW_AUTO },
            { "healthy JPEG", "JPG", AS_SHOT_INCREMENTS, AS_SHOT_INCREMENTS },
            { "incremental DNG", "DNG", merged(DNG_INCREMENTS, { WhiteBalance = "As Shot" }), AS_SHOT_INCREMENTS },
        }) do
            it("re-derives a matching label on the " .. case[1] .. " by the " .. route, function()
                local target, writes = modePhoto(case[2], case[3], case[4])
                local mode = case[4].WhiteBalance
                local class, reason, warnings = ROUTES[route](target, { WhiteBalance = mode, Exposure2012 = 1 })
                assert.are.equal("done", class, reason)
                assert.are.same({
                    { { WhiteBalance = "Custom" }, flatten = false, native = true },
                    { { WhiteBalance = mode }, flatten = false, native = true },
                    { { Exposure2012 = 1 } },
                }, writes)
                assert.are.same(merged(case[4], { Exposure2012 = 1 }), target:getDevelopSettings())
                assert.are.same({}, warnings or {})
            end)
        end
    end

    for _, case in ipairs({
        {
            "Auto marker",
            "RAW",
            RAW_AUTO,
            { WhiteBalance = "Auto", Temperature = 7500, Tint = 22 },
            "AutoWhiteVersion",
        },
        {
            "zero increments",
            "JPG",
            AS_SHOT_INCREMENTS,
            merged(AS_SHOT_INCREMENTS, { IncrementalTint = 1 }),
            "increments at zero",
        },
    }) do
        it("requires " .. case[1] .. " after refreshing a matching label", function()
            local target = modePhoto(case[2], case[3], case[4])
            local class, reason = ROUTES.setter(target, { WhiteBalance = case[3].WhiteBalance })
            assert.are.equal("unknown", class)
            assert.matches(case[5], reason)
        end)
    end

    for _, stop in ipairs({ "cancel", "busy", "raise", "read" }) do
        it("reports only submitted steps when re-derivation stops at " .. stop, function()
            local target, writes = modePhoto("RAW", merged(CUSTOM, { WhiteBalance = "As Shot" }), AS_SHOT_PAIR)
            local catalog, Handler = setup({ photos = { target } })
            local context = helper.requestContext()
            local apply = target.applyDevelopSettings
            target.applyDevelopSettings = function(self, values, ...)
                apply(self, values, ...)
                if values.WhiteBalance == "Custom" then
                    if stop == "cancel" then context.cancelled = true end
                    if stop == "busy" then catalog.withWriteAccessDo = function() return "aborted" end end
                elseif stop == "raise" then
                    error("submitted but raised")
                elseif stop == "read" then
                    self.getDevelopSettings = function() error("mode read failed") end
                end
            end
            local class, reason = helper.outcomeOf(
                function(ctx)
                    return Handler.setDevelopSettings({ photo_id = "11", settings = { WhiteBalance = "As Shot" } }, ctx)
                end,
                context
            )
            assert.are.equal("unknown", class)
            if stop == "cancel" or stop == "busy" then
                assert.are.same({ "Set White Balance Custom" }, context.ledger:live())
                assert.matches("written before this stopped: Set White Balance Custom$", reason)
                assert.matches("request As Shot again", reason)
                assert.are.same(CUSTOM, target:getDevelopSettings())
                assert.are.equal(1, #writes)
            else
                assert.matches(
                    "written before this stopped: Set White Balance Custom, Set White Balance As Shot",
                    reason
                )
                assert.matches("read the photo before any retry", reason)
                assert.matches(stop == "raise" and "submitted but raised" or "mode read failed", reason)
                assert.are.equal(2, #writes)
            end
        end)
    end

    it("stops before the mode if the native Custom step did not land", function()
        local target, writes = modePhoto("RAW", AS_SHOT_PAIR, AS_SHOT_PAIR)
        local apply = target.applyDevelopSettings
        target.applyDevelopSettings = function(self, ...)
            apply(self, ...)
            self:getDevelopSettings().WhiteBalance = "As Shot"
        end
        local class, reason = ROUTES.setter(target, { WhiteBalance = "As Shot" })
        assert.are.equal("unknown", class)
        assert.matches("Custom", reason)
        assert.are.equal(1, #writes)
    end)

    it("asks for a read when first-time As Shot matches the previous slider values", function()
        local target = modePhoto("RAW", CUSTOM, merged(CUSTOM, { WhiteBalance = "As Shot" }))
        local class, reason = ROUTES.setter(target, { WhiteBalance = "As Shot", Exposure2012 = 1 })
        assert.are.equal("unknown", class)
        assert.is_nil(target:getDevelopSettings().Exposure2012)
        assert.are.same({ "apply" }, target:getRawMetadata("__writes"))
        assert.matches("equal.*stored before the write.*may already be at As Shot.*read the photo before", reason)
    end)

    for _, case in ipairs({
        { "absolute values on a rendered file", "PSD", {}, AS_SHOT_PAIR },
        { "missing increments", "JPG", STRAY, { WhiteBalance = "As Shot" } },
        { "missing raw tint", "RAW", CUSTOM, { WhiteBalance = "As Shot", Temperature = 5700 } },
        { "wrong mode", "RAW", CUSTOM, { WhiteBalance = "Custom", Temperature = 5700, Tint = 15 } },
        { "stray temperature", "JPG", STRAY, merged(AS_SHOT_INCREMENTS, { Temperature = 4600 }) },
        { "stray tint", "JPG", STRAY, merged(AS_SHOT_INCREMENTS, { Tint = 6 }) },
        { "nonzero temperature", "JPG", STRAY, merged(AS_SHOT_INCREMENTS, { IncrementalTemperature = 1 }) },
        { "nonzero tint", "DNG", DNG_INCREMENTS, merged(AS_SHOT_INCREMENTS, { IncrementalTint = 1 }) },
        {
            "missing Auto marker",
            "JPG",
            AS_SHOT_INCREMENTS,
            { WhiteBalance = "Auto", IncrementalTemperature = -25, IncrementalTint = 17 },
            "Auto",
        },
        { "Auto without a pair", "RAW", CUSTOM, { WhiteBalance = "Auto", AutoWhiteVersion = 134348800 }, "Auto" },
    }) do
        it("stops before the other keys when the mode read shows " .. case[1], function()
            local target = modePhoto(case[2], case[3], case[4])
            local class, reason = ROUTES.setter(target, { WhiteBalance = case[5] or "As Shot", Exposure2012 = 1 })
            assert.are.equal("unknown", class, reason)
            assert.is_nil(target:getDevelopSettings().Exposure2012)
            assert.are.same({ "apply" }, target:getRawMetadata("__writes"))
        end)
    end

    for _, case in ipairs({
        { "RAW", CUSTOM, { WhiteBalance = "Auto", AutoWhiteVersion = 134348800, Temperature = 6000, Tint = 5 } },
        {
            "JPG",
            AS_SHOT_INCREMENTS,
            { WhiteBalance = "Auto", AutoWhiteVersion = 134348800, IncrementalTemperature = 0, IncrementalTint = 0 },
        },
    }) do
        it("continues after Auto derives the existing pair on " .. case[1], function()
            local target, writes = modePhoto(unpack(case))
            local class, reason = ROUTES.setter(target, { WhiteBalance = "Auto", Exposure2012 = 1 })
            assert.are.equal("done", class, reason)
            assert.are.same({
                { { WhiteBalance = "Auto" }, flatten = false, native = true },
                { { Exposure2012 = 1 } },
            }, writes)
        end)
    end

    for _, case in ipairs({
        { "RAW", { WhiteBalance = "As Shot", Temperature = 5000, Tint = 10 } },
        { "RAW", { WhiteBalance = "Auto", Tint = 0 } },
        { "JPG", { WhiteBalance = "As Shot", IncrementalTemperature = 0 } },
        { "JPG", { WhiteBalance = "Auto", IncrementalTemperature = 20, IncrementalTint = 5 } },
    }) do
        it("refuses an explicit mode with " .. table.concat(namesOf(case[2]), ",") .. " before a write", function()
            local target = photo("11", case[1], {})
            local class, reason = ROUTES.setter(target, case[2])
            assert.are.equal("failed", class, reason)
            assert.matches("Custom", reason)
            assertUnwritten(target, {})
        end)
    end

    it("refuses a mode with explicit values before starting the first batch photo", function()
        local first, second = photo("11", "RAW", CUSTOM), photo("12", "RAW", CUSTOM)
        local _, Handler = setup({ photos = { first, second } })
        local reason = helper.failedOf(
            function()
                Handler.setDevelopSettingsBatch({
                    photos = {
                        { photo_id = "11", settings = { Exposure2012 = 1 } },
                        { photo_id = "12", settings = { WhiteBalance = "Auto", Temperature = 5000, Tint = 10 } },
                    },
                }, helper.requestContext())
            end
        )
        assert.matches("Custom", reason)
        assertUnwritten(first, CUSTOM)
        assertUnwritten(second, CUSTOM)
    end)

    it("confirms the native mode before writing the other keys and returns both", function()
        local target, writes = modePhoto("RAW", CUSTOM, AS_SHOT_PAIR)
        local _, Handler = setup({ photos = { target } })
        local reply = Handler.setDevelopSettings({
            photo_id = "11",
            settings = { WhiteBalance = "As Shot", Exposure2012 = 1 },
        }, helper.requestContext())
        assert.are.same({
            { { WhiteBalance = "As Shot" }, flatten = false, native = true },
            { { Exposure2012 = 1 } },
        }, writes)
        assert.are.same({ photo_id = "11", settings = { WhiteBalance = "As Shot", Exposure2012 = 1 } }, reply.data)
        assert.is_nil(reply.problem)
        assert.is_nil(reply.unknown)
    end)

    for _, case in ipairs({
        { "RAW", CUSTOM, AS_SHOT_PAIR },
        { "JPG", STRAY, AS_SHOT_INCREMENTS },
    }) do
        it("checks the derived white balance again after the ordinary write on " .. case[1], function()
            local target = modePhoto(unpack(case))
            local apply = target.applyDevelopSettings
            target.applyDevelopSettings = function(self, settings, ...)
                apply(self, settings, ...)
                if settings.Exposure2012 then self:getDevelopSettings().Temperature = 6000 end
            end
            local class = ROUTES.batch(target, { WhiteBalance = "As Shot", Exposure2012 = 1 })
            assert.are.equal("unknown", class)
        end)
    end

    it("reserves the two native gates and ordinary gate before starting a mixed batch item", function()
        local target = photo("11", "RAW", CUSTOM)
        local _, Handler = setup({ photos = { target } })
        local reply = Handler.setDevelopSettingsBatch({
            photos = { { photo_id = "11", settings = { WhiteBalance = "As Shot", Exposure2012 = 1 } } },
        }, helper.requestContext(35))
        assertUnwritten(target, CUSTOM)
        assert.are.same({ "11" }, reply.remaining)
    end)

    it("reserves both native writes even for a copy of the label alone", function()
        local target = photo("11", "RAW", AS_SHOT_PAIR)
        local _, Handler = setup({ photos = { photo("10", "RAW", AS_SHOT_PAIR), target } })
        local reply = copySettings(Handler, { "WhiteBalance" }, nil, false, helper.requestContext(25))
        assertUnwritten(target, AS_SHOT_PAIR)
        assert.are.same({ "11" }, reply.remaining)
    end)

    for _, case in ipairs({
        { "As Shot", AS_SHOT_PAIR, { WhiteBalance = "As Shot", Temperature = 5700, Tint = 15 } },
        { "Auto", RAW_AUTO, { WhiteBalance = "Auto", Temperature = 7100, Tint = 16, AutoWhiteVersion = 42 } },
    }) do
        local mode, sourcePair, derived = unpack(case)
        for _, names in ipairs({ { "WhiteBalance" }, FAMILY, { "WhiteBalance", "Temperature" }, false }) do
            local label = names and table.concat(names, ",") or "full"
            it("copies only the native " .. mode .. " mode for " .. label, function()
                local source = photo("10", "RAW", merged(sourcePair, { Exposure2012 = 1 }))
                local target, writes = modePhoto("RAW", CUSTOM, derived)
                local stale, repair = modePhoto("RAW", merged(CUSTOM, { WhiteBalance = mode }), derived, "12")
                local _, Handler = setup({ photos = { source, target, stale } })
                local reply = copySettings(Handler, names or nil, { "11", "12" })
                local native = { { WhiteBalance = mode }, flatten = false, native = true }
                local ordinary = not names and { { Exposure2012 = 1 } } or nil
                assert.are.same({ native, ordinary }, writes)
                assert.are.same(
                    { { { WhiteBalance = "Custom" }, flatten = false, native = true }, native, ordinary },
                    repair
                )
                assert.is_nil(reply.unknown)
                assert.is_nil(reply.failed)
                assert.is_nil(reply.problem)
                assert.are.equal(2, reply.data.copied)
                local expected = names and derived or merged(derived, { Exposure2012 = 1 })
                assert.are.same(expected, target:getDevelopSettings())
                assert.are.same(expected, stale:getDevelopSettings())
            end)
        end

        it("previews " .. mode .. " and names the derived values without predicting them", function()
            local source = photo("10", "RAW", sourcePair)
            local target = photo("11", "RAW", CUSTOM)
            local _, Handler = setup({ photos = { source, target } })
            for _, names in ipairs({ FAMILY, false }) do
                local preview = copySettings(Handler, names or nil, nil, true).data
                assert.are.same({ WhiteBalance = 1 }, preview.setting_totals)
                assert.are.same({
                    {
                        id = "11",
                        derived_on_write = { "Temperature", "Tint" },
                        changes = {
                            {
                                key = "WhiteBalance",
                                before = "Custom",
                                after = mode,
                                before_present = true,
                                after_present = true,
                            },
                        },
                    },
                }, preview.details)
                assertUnwritten(target, CUSTOM)
            end
        end)
    end

    it("discards increments and the Auto marker in a full copy from an incremental DNG to a raw", function()
        local target, writes = modePhoto("RAW", CUSTOM, RAW_AUTO)
        local _, Handler = setup({ photos = { photo("10", "DNG", JPEG_AUTO), target } })
        local reply = copySettings(Handler)
        assert.are.same({ { { WhiteBalance = "Auto" }, native = true, flatten = false } }, writes)
        assert.is_nil(reply.unknown)
        assert.are.equal(1, reply.data.copied)
        assert.are.same(RAW_AUTO, target:getDevelopSettings())
    end)

    it("reports drift since the native read even when only the mode was copied", function()
        local target = modePhoto("RAW", CUSTOM, AS_SHOT_PAIR)
        local read = target.getDevelopSettings
        local seen = false
        target.getDevelopSettings = function(self)
            local settings = read(self)
            if settings.WhiteBalance == "As Shot" then
                if seen then settings.Tint = 17 end
                seen = true
            end
            return settings
        end
        local class, reason = ROUTES.copy(target, { WhiteBalance = "As Shot" })
        assert.are.equal("unknown", class)
        assert.matches("white balance changed after the mode check.*Tint", reason)
    end)

    for _, route in ipairs({ "setter", "batch", "copy" }) do
        it("refuses absolute values on an incremental DNG by the " .. route, function()
            local target = photo("11", "DNG", DNG_INCREMENTS)
            local class, reason = ROUTES[route](target, { Temperature = 6500, Tint = 10, Exposure2012 = 1 })
            assert.are.equal("failed", class)
            assert.matches("IncrementalTemperature and IncrementalTint", reason)
            assertUnwritten(target, DNG_INCREMENTS)
        end)

        it("refuses absolute values when the DNG pair is unclear by the " .. route, function()
            for _, before in ipairs({
                {},
                { Temperature = 3750 },
                { IncrementalTint = 1 },
                merged(DNG_INCREMENTS, { Temperature = 6500, Tint = 10 }),
                merged(AS_SHOT_PAIR, { IncrementalTemperature = 0 }),
            }) do
                local target = photo("11", "DNG", before)
                local class, reason = ROUTES[route](target, VALUES)
                assert.are.equal("failed", class)
                assert.matches("DNG.*unknown", reason)
                assertUnwritten(target, before)
            end
        end)
    end

    for _, kind in ipairs(INCREMENT_KINDS) do
        it("writes and reads back both increments and Custom in one step on " .. kind, function()
            local target = photo("11", kind, AS_SHOT_INCREMENTS)
            local _, Handler = setup({ photos = { target } })
            local r = Handler.setDevelopSettings({
                photo_id = "11",
                settings = { IncrementalTemperature = 20, IncrementalTint = -5 },
            })

            local expected = { WhiteBalance = "Custom", IncrementalTemperature = 20, IncrementalTint = -5 }
            assert.are.same({ photo_id = "11", settings = expected }, r.data)
            assert.is_nil(r.problem)
            assert.are.same({ "apply" }, target:getRawMetadata("__writes"))
            assert.are.same(expected, target:getRawMetadata("__appliedSettings"))
            assert.are.same(expected, target:getDevelopSettings())
        end)
    end

    for _, route in ipairs({ "setter", "batch" }) do
        it("refuses increments on unsupported file kinds by the " .. route, function()
            for _, kind in ipairs({ "PSD", "RAW", "" }) do
                local target = photo("11", kind, AS_SHOT_INCREMENTS)
                local class, reason = ROUTES[route](target, {
                    IncrementalTemperature = 20,
                    IncrementalTint = -5,
                    Exposure2012 = 1,
                })
                assert.are.equal("failed", class, kind)
                assert.matches("JPEG, TIFF, PNG and HEIC", reason)
                assertUnwritten(target, AS_SHOT_INCREMENTS, kind)
            end
        end)

        it("refuses increments without a clear incremental pair on a DNG by the " .. route, function()
            for _, before in ipairs({
                {},
                AS_SHOT_PAIR,
                { IncrementalTemperature = 0 },
                merged(DNG_INCREMENTS, { Tint = 10 }),
            }) do
                local target = photo("11", "DNG", before)
                local class, reason = ROUTES[route](target, { IncrementalTemperature = 20, IncrementalTint = 5 })
                assert.are.equal("failed", class)
                assert.matches("DNG", reason)
                assertUnwritten(target, before)
            end
        end)

        it("refuses mixed absolute and incremental white balance by the " .. route, function()
            for _, kind in ipairs({ "RAW", "JPG" }) do
                local target = photo("11", kind, AS_SHOT_PAIR)
                local class, reason = ROUTES[route](target, {
                    Temperature = 5300,
                    IncrementalTemperature = 20,
                    IncrementalTint = -5,
                })
                assert.are.equal("failed", class, kind)
                assert.matches("mix", reason)
                assertUnwritten(target, AS_SHOT_PAIR, kind)
            end
        end)

        for _, kind in ipairs(RENDERED) do
            it("refuses increments over stored absolute white balance on " .. kind .. " by the " .. route, function()
                for _, stored in ipairs({
                    { WhiteBalance = "Custom", Temperature = 4600, Tint = 6 },
                    { WhiteBalance = "Custom", Temperature = 4600 },
                    { WhiteBalance = "Custom", Tint = 6 },
                }) do
                    local target = photo("11", kind, stored)
                    local class, reason = ROUTES[route](target, { IncrementalTemperature = 20, IncrementalTint = -5 })
                    assert.are.equal("failed", class)
                    assert.matches("absolute", reason)
                    assert.matches("Temperature", reason)
                    assert.matches("Tint", reason)
                    assert.matches("reset.*white balance first", reason)
                    assertUnwritten(target, stored)
                end
            end)
        end

        for _, kind in ipairs(INCREMENT_KINDS) do
            it("requires both increments on " .. kind .. " by the " .. route, function()
                for _, settings in ipairs({ { IncrementalTemperature = 20 }, { IncrementalTint = -5 } }) do
                    local target = photo("11", kind, AS_SHOT_INCREMENTS)
                    local class, reason = ROUTES[route](target, settings)
                    assert.are.equal("failed", class)
                    assert.matches("IncrementalTemperature and IncrementalTint together", reason)
                    assertUnwritten(target, AS_SHOT_INCREMENTS)
                end
            end)
        end
    end

    local function assertOutsideRaw(kind, class, reason)
        assert.are.equal("failed", class, kind)
        assert.is_string(reason, kind)
        assert.truthy(reason:find(kind == "" and "unknown" or "not predictable", 1, true), reason)
        for _, claim in ipairs({ "not store", "n't store", "stores no" }) do
            assert.is_nil(reason:find(claim, 1, true), reason)
        end
    end

    for _, route in ipairs({ "setter", "batch", "copy" }) do
        it("absolute_white_balance_refused_outside_raw: by the " .. route, function()
            for _, kind in
                ipairs(
                    route == "copy" and { "JPG", "TIFF", "PNG", "HEIC", "PSD" }
                        or { "JPG", "TIFF", "PNG", "HEIC", "PSD", "" }
                )
            do
                for _, stored in ipairs({ { WhiteBalance = "As Shot" }, AS_SHOT_PAIR }) do
                    for _, settings in ipairs({
                        { Temperature = 5200 },
                        { Tint = 9 },
                        { Temperature = 5200, Tint = 9 },
                        { WhiteBalance = "Custom", Temperature = 5200 },
                        { WhiteBalance = "Custom", Temperature = 5200, Tint = 9 },
                        { Tint = 9, Exposure2012 = 1 },
                    }) do
                        local target = photo("11", kind, stored)

                        local class, reason = ROUTES[route](target, settings)

                        assertOutsideRaw(kind, class, reason)
                        assertUnwritten(target, stored, kind)
                    end
                end
            end
        end)
    end

    it("absolute_white_balance_refused_outside_raw: listed as refused in a copy's dry run", function()
        local targets = { photo("11", "JPG", {}), photo("12", "TIFF", {}), photo("13", "PNG", {}) }

        local reasons, data = dryRunRefusals(photo("10", "PSD", VALUES), targets, { "Temperature", "Tint" })

        for index, kind in ipairs({ "JPG", "TIFF", "PNG" }) do
            assertOutsideRaw(kind, "failed", reasons[tostring(10 + index)])
        end
        assert.are.equal(0, data.changed_targets)
    end)

    it("absolute_white_balance_refused_outside_raw: a copy between unknown kinds stays refused", function()
        local target = photo("11", "", {})

        local class, reason = ROUTES.copy(target, VALUES)

        assertOutsideRaw("", class, reason)
        assertUnwritten(target, {})
    end)

    it("absolute_white_balance_refused_outside_raw: so does a copy of only the label between them", function()
        local before = { WhiteBalance = "As Shot" }
        local target = photo("11", "", before)

        local class, reason = ROUTES.copy(target, { WhiteBalance = "Custom" })

        assertOutsideRaw("", class, reason)
        assertUnwritten(target, before)
    end)

    local GATES = { setter = "Set Develop Settings", batch = "Set Develop Settings", copy = "Copy Develop Settings" }
    local KIND_READS = { setter = { "inside" }, batch = { "inside" }, copy = { "outside" } }

    for _, route in ipairs({ "setter", "batch", "copy" }) do
        it("white_balance_laws_are_checked_in_the_gate: the " .. route .. " refuses when the pair is gone", function()
            for _, gone in ipairs({ { "Temperature" }, { "Tint" }, { "Temperature", "Tint" } }) do
                local target, slept = photo("11", "RAW", AS_SHOT_PAIR), 0
                local after = deepCopy(AS_SHOT_PAIR)
                for _, key in ipairs(gone) do
                    after[key] = nil
                end
                local gate = editedBeforeGate(target, GATES[route], function(stored)
                    for _, key in ipairs(gone) do
                        stored[key] = nil
                    end
                end)

                local class, reason = ROUTES[route](target, { Temperature = 3500 }, {
                    arrange = gate.arrange,
                    tasks = { pcall = pcall, sleep = function() slept = slept + 1 end },
                })

                assert.are.equal("failed", class, reason)
                assert.is_true(asksToAdd(reason, "Tint"), reason)
                assert.is_nil(reason:find("written before this stopped", 1, true), reason)
                assert.are.equal(0, slept)
                assert.are.same(KIND_READS[route], gate.kindReads)
                assertUnwritten(target, after)
            end
        end)
    end

    for _, route in ipairs({ "setter", "batch" }) do
        it("white_balance_laws_are_checked_in_the_gate: the " .. route .. " writes when a pair appeared", function()
            local target = photo("11", "RAW", WITHOUT_PAIR[1])
            local gate = editedBeforeGate(target, GATES[route], function(stored)
                stored.Temperature, stored.Tint = 4950, 12
            end)

            local class, reason = ROUTES[route](target, { Temperature = 3500 }, { arrange = gate.arrange })

            assert.are.equal("done", class, reason)
            assert.are.same({ WhiteBalance = "Custom", Temperature = 3500 }, target:getRawMetadata("__appliedSettings"))
        end)
    end

    for _, route in ipairs({ "setter", "batch" }) do
        it("white_balance_rule_judges_the_table_sent: by the " .. route .. ", with a point curve", function()
            local curve = { 0, 0, 128, 140, 255, 255 }
            local target, judged = photo("11", "RAW", AS_SHOT_PAIR), {}

            local class, reason = ROUTES[route](target, { Temperature = 3500, ToneCurvePV2012 = curve }, {
                arrange = function()
                    local WhiteBalance = require "develop/WhiteBalance"
                    local refusal = WhiteBalance.refusal
                    WhiteBalance.refusal = function(kind, stored, written)
                        judged[#judged + 1] = written
                        return refusal(kind, stored, written)
                    end
                end,
            })

            local sent = target:getRawMetadata("__appliedSettings")
            assert.are.equal("done", class, reason)
            assert.are.same({ "apply" }, target:getRawMetadata("__writes"))
            assert.are.same({
                WhiteBalance = "Custom",
                Temperature = 3500,
                ToneCurvePV2012 = curve,
            }, sent)
            assert.are.equal(1, #judged)
            assert.are.equal(sent, judged[1])
        end)
    end

    it("white_balance_laws_are_checked_in_the_gate: the copy's first refusal stands when a pair appears", function()
        local target, reads = photo("11", "RAW", WITHOUT_PAIR[1]), 0
        local read = target.getDevelopSettings
        target.getDevelopSettings = function(...)
            reads = reads + 1
            local settings = deepCopy(read(...))
            if reads > 1 then
                settings.Temperature, settings.Tint = 4950, 12
            end
            return settings
        end

        local class, reason = ROUTES.copy(target, { Temperature = 3500 })

        assert.are.equal("failed", class, reason)
        assert.is_true(asksToAdd(reason, "Tint"), reason)
        assert.is_nil(target:getRawMetadata("__writes"))
    end)

    it("white_balance_laws_are_checked_in_the_gate: unknown after a profile paste, naming only the paste", function()
        local source, target = profileSource(), photo("11", "RAW", merged(COLOR, AS_SHOT_PAIR))
        local gate = editedBeforeGate(target, GATES.copy, function(stored) stored.Tint = nil end)
        local catalog, Handler = setup({ photos = { source, target } })
        gate.arrange(catalog)
        local context = helper.requestContext()

        local r = copySettings(Handler, { "profile", "Temperature" }, nil, nil, context)

        assert.is_nil(r.data)
        assert.is_nil(r.failed)
        assert.are.equal("11", r.unknown[1].photo_id)
        assert.is_true(asksToAdd(r.unknown[1].reason, "Tint"), r.unknown[1].reason)
        assert.are.equal("pasteSettings", r.unknown[1].reason:match("written before this stopped: (.*)$"))
        assert.are.same({ "paste" }, target:getRawMetadata("__writes"))
        assert.matches("clipboard now holds the profile", context.warnings[1])
    end)

    for _, case in ipairs({
        { name = "fails a named copy", list = { "Exposure2012" }, class = "failed" },
        { name = "leaves a pasted target unknown", list = { "profile", "Exposure2012" }, class = "unknown" },
        { name = "does not stop a full copy", class = "done" },
    }) do
        it("white_balance_laws_are_checked_in_the_gate: a gate read that returns nothing " .. case.name, function()
            local source, target = profileSource(), photo("11", "RAW", merged(COLOR, AS_SHOT_PAIR))
            local catalog, Handler = setup({ photos = { source, target } })
            local gate, read, inGate = catalog.withWriteAccessDo, target.getDevelopSettings, false
            catalog.withWriteAccessDo = function(self, title, fn, ...)
                return gate(self, title, function()
                    inGate = true
                    local ok, value = pcall(fn)
                    inGate = false
                    if not ok then error(value, 0) end
                end, ...)
            end
            target.getDevelopSettings = function(...)
                if inGate then return nil end
                return read(...)
            end

            local r = copySettings(Handler, case.list)

            local class, reason = itemOf(r, "11")
            assert.are.equal(case.class, class, reason)
            assert.are.equal(case.class == "done", target:getDevelopSettings().Exposure2012 == 1)
            if case.class ~= "done" then
                assert.truthy(reason:find("no saved settings", 1, true), reason)
                assert.are.equal(
                    case.class == "unknown" and "pasteSettings" or nil,
                    reason:match("written before this stopped: (.*)$")
                )
            end
        end)
    end

    it("copies a mode without requiring a stored pair or transferring values between DNG pair types", function()
        for _, case in ipairs({
            { "RAW", {}, AS_SHOT_PAIR },
            { "DNG", {}, AS_SHOT_INCREMENTS },
            { "DNG", DNG_INCREMENTS, AS_SHOT_INCREMENTS },
            { "DNG", AS_SHOT_PAIR, RAW_AUTO },
            { "JPG", AS_SHOT_INCREMENTS, JPEG_AUTO },
            { "TIFF", {}, AS_SHOT_INCREMENTS },
        }) do
            local target, writes = modePhoto(unpack(case))
            local settings = { WhiteBalance = case[3].WhiteBalance }
            local class, reason = ROUTES.copy(target, settings)
            assert.are.equal("done", class, reason)
            assert.are.same({ { settings, flatten = false, native = true } }, writes)
            assert.are.same(case[3], target:getDevelopSettings())
        end
    end)

    for _, route in ipairs({ "setter", "batch", "copy" }) do
        it("kept_white_balance_writes_are_unchanged: by the " .. route, function()
            for _, case in ipairs({
                { "RAW", {}, VALUES, { WhiteBalance = "Custom", Temperature = 3500, Tint = 10 } },
                { "RAW", WITHOUT_PAIR[2], merged(VALUES, { WhiteBalance = "Custom" }) },
                { "RAW", AS_SHOT_PAIR, { WhiteBalance = "Custom" } },
                { "DNG", AS_SHOT_PAIR, VALUES, { WhiteBalance = "Custom", Temperature = 3500, Tint = 10 } },
                { "DNG", {}, { Exposure2012 = 1 } },
                { "RAW", WITHOUT_PAIR[3], { WhiteBalance = "Daylight", Exposure2012 = 1 } },
                { "RAW", {}, { Exposure2012 = 1 } },
                { "JPG", {}, { WhiteBalance = "Custom", Exposure2012 = 1 } },
                { "PSD", {}, { WhiteBalance = "Custom" } },
                { "JPG", AS_SHOT_PAIR, { Exposure2012 = 1 } },
                { "", {}, { Exposure2012 = 1 } },
                { "", {}, { WhiteBalance = "Custom" }, unpaired = true },
            }) do
                if not (case.unpaired and route == "copy") then
                    local name = case[1] .. " " .. table.concat(namesOf(case[3]), ",")
                    local target = photo("11", case[1], case[2])

                    local class, reason = ROUTES[route](target, case[3])

                    assert.are.equal("done", class, name .. ": " .. tostring(reason))
                    assert.are.same(case[4] or case[3], target:getRawMetadata("__appliedSettings"), name)
                    assert.are.same({ "apply" }, target:getRawMetadata("__writes"), name)
                end
            end
        end)
    end

    it("kept_white_balance_writes_are_unchanged: full copies and copies between raw and non-raw", function()
        for _, case in ipairs({
            { "RAW", "RAW", { WhiteBalance = "Custom", Temperature = 9000 } },
            { "RAW", "RAW", { WhiteBalance = "Custom" } },
            { "JPG", "JPG", { WhiteBalance = "Custom", Temperature = 3500, Tint = 10 } },
            { "PSD", "TIFF", { Tint = 10 } },
        }) do
            local target = photo("11", case[2], {})
            local _, Handler = setup({ photos = { photo("10", case[1], case[3]), target } })

            local r = copySettings(Handler)

            assert.are.equal(1, r.data.copied)
            assert.are.same(case[3], target:getRawMetadata("__appliedSettings"))
        end

        local mapped = { WhiteBalance = "Custom", IncrementalTemperature = -26, IncrementalTint = -7 }
        for _, names in ipairs({ FAMILY, false }) do
            local source =
                photo("10", "RAW", merged(VALUES, { WhiteBalance = "Custom" }), { whiteBalancePasted = mapped })
            local target =
                photo("11", "JPG", { WhiteBalance = "As Shot", IncrementalTemperature = 0, IncrementalTint = 0 })
            local _, Handler = setup({ photos = { source, target } })

            local r = copySettings(Handler, names or nil)

            assert.are.equal(1, r.data.copied)
            assert.are.same(mapped, target:getDevelopSettings())
            assert.are.equal("paste", target:getRawMetadata("__writes")[1])
        end
    end)
end)

describe("HandlerDevelop numeric photo ids", function()
    it("accepts the numeric ids the catalog hands out", function()
        local source = helper.fakePhoto({
            id = 10,
            path = "/s.jpg",
            developSettings = { Exposure2012 = 1.0 },
        })
        local target = helper.fakePhoto({ id = 11, path = "/t.jpg" })
        local _, Handler = setup({ photos = { source, target } })

        local set = Handler.setDevelopSettings({
            photo_id = 10,
            settings = { Exposure2012 = 0.25 },
        })
        assert.is_nil(set.problem)

        local copied = Handler.copyDevelopSettings({ source_photo_id = 10, photo_ids = { 11 } })
        assert.are.equal(1, copied.data.copied)
    end)

    it("reports target ids that matched no photo", function()
        local source = helper.fakePhoto({
            id = 10,
            path = "/s.jpg",
            developSettings = { Exposure2012 = 1.0 },
        })
        local target = helper.fakePhoto({ id = 11, path = "/t.jpg" })
        local _, Handler = setup({ photos = { source, target } })

        local r = Handler.copyDevelopSettings({ source_photo_id = 10, photo_ids = { 11, "ghost" } })

        assert.are.equal(1, r.data.copied)
        assert.are.same({ "ghost" }, r.not_found)
        assert.is_nil(r.warnings and r.warnings[1])
    end)
end)

describe("HandlerDevelop.copyDevelopSettings guards", function()
    local function photos()
        return {
            helper.fakePhoto({
                id = "10",
                path = "/s.jpg",
                developSettings = {
                    Exposure2012 = 1,
                    orientation = "BC",
                    MaskGroupBasedCorrections = { { What = "Correction" } },
                },
            }),
            helper.fakePhoto({ id = "11", path = "/t.jpg", developSettings = { orientation = "DC" } }),
        }
    end

    it("refuses a full copy whose source masks the mask-write admission refuses", function()
        local Handler = select(
            2,
            setup({
                photos = photos(),
                maskWriteAdmission = {
                    status = function() return {} end,
                    requireAdmitted = function() error("Mask writes are not certified for this Lightroom build.", 0) end,
                },
            })
        )
        local err = helper.failedOf(
            function() Handler.copyDevelopSettings({ source_photo_id = "10", photo_ids = { "11" } }) end
        )
        assert.are.equal(
            "The source's masks cannot be copied: Mask writes are not certified for this Lightroom build."
                .. " Name the settings to copy with settings to leave masks out.",
            err
        )
    end)

    local function copyUpright(mode, args)
        local source = helper.fakePhoto({
            id = "10",
            path = "/s.jpg",
            developSettings = { Exposure2012 = 1, PerspectiveUpright = mode, CameraProfile = "Camera Neutral" },
        })
        local target = helper.fakePhoto({
            id = "11",
            path = "/t.jpg",
            developSettings = { Exposure2012 = 0, PerspectiveUpright = 0, CameraProfile = "Embedded" },
        })
        local Handler = select(2, setup({ photos = { source, target } }))
        local context = helper.requestContext()
        helper.clipboard = nil
        args.source_photo_id, args.photo_ids = "10", { "11" }
        local class, reply = helper.outcomeOf(function() return Handler.copyDevelopSettings(args, context) end, context)
        local stored = target:getDevelopSettings()
        return {
            class = class,
            copied = class == "answered" and reply.data and reply.data.copied or nil,
            mode = stored.PerspectiveUpright,
            exposure = stored.Exposure2012,
            copiedSettings = helper.clipboard ~= nil,
            written = context.ledger:live(),
        },
            reply
    end

    it("previews other source keys without reading an unavailable Upright mode", function()
        local refused, problem = copyUpright(-999999, { settings = { "PerspectiveUpright" }, dry_run = true })
        assert.are.equal("failed", refused.class)
        assert.matches("PerspectiveUpright is unavailable for photo 10", problem)
        local result, preview = copyUpright(-999999, { settings = { "Exposure2012" }, dry_run = true })
        assert.are.equal("answered", result.class)
        assert.are.same({ Exposure2012 = 1 }, preview.data.setting_totals)
        assert.are.same({}, result.written)
    end)

    for _, case in ipairs({
        { "PerspectiveUpright alone", { settings = { "PerspectiveUpright" } } },
        { "PerspectiveUpright among other keys", { settings = { "Exposure2012", "PerspectiveUpright", "profile" } } },
        { "PerspectiveUpright in a dry run", { settings = { "PerspectiveUpright" }, dry_run = true } },
    }) do
        local what, args = case[1], case[2]
        it("named_copy_refuses_guided_upright_source: writes nothing for " .. what, function()
            local result, problem = copyUpright(5, args)

            assert.are.same({ class = "failed", mode = 0, exposure = 0, copiedSettings = false, written = {} }, result)
            assert.are.equal(1, (problem:find(GUIDES_LEFT_BEHIND, 1, true)))
            assert.is_truthy(problem:find("apply_guided_upright", 1, true))
        end)
    end

    for _, case in ipairs({
        { "a named copy from a source in another mode", 1, { settings = { "PerspectiveUpright" } }, 1, 0 },
        { "a named copy without PerspectiveUpright", 5, { settings = { "Exposure2012" } }, 0, 1 },
        { "a full copy from a Guided source", 5, {}, 0, 1 },
    }) do
        local what, sourceMode, args, mode, exposure = case[1], case[2], case[3], case[4], case[5]
        it("named_copy_keeps_other_upright_copies: still makes " .. what, function()
            local result = copyUpright(sourceMode, args)

            assert.are.same(
                { "answered", 1, mode, exposure },
                { result.class, result.copied, result.mode, result.exposure }
            )
        end)
    end

    it("does not preview or copy the source's orientation", function()
        local Handler = select(2, setup({ photos = photos() }))
        local preview =
            Handler.copyDevelopSettings({ source_photo_id = "10", photo_ids = { "11" }, dry_run = true }).data
        assert.is_nil(preview.setting_totals.orientation)
    end)

    for _, held in ipairs({ true, false }) do
        it("checks the presence of copied RetouchAreas, held before=" .. tostring(held), function()
            local source = copyPhoto("10", { RetouchAreas = { { SpotType = "heal" } } })
            local target = copyPhoto("11", held and { RetouchAreas = { { SpotType = "clone" } } } or {}, {
                applyClears = { "RetouchAreas" },
            })
            local _, Handler = setup({ photos = { source, target } })
            local reply = copySettings(Handler)
            if held then
                assert.are.same(
                    { { photo_id = "11", reason = "Lightroom shows no RetouchAreas after the write" } },
                    reply.unknown
                )
                assert.is_nil(reply.data)
            else
                assert.are.same({ { photo_id = "11", keys = { "RetouchAreas" } } }, reply.data.not_stored)
                assert.are.same({ "Lightroom stores no RetouchAreas for photo 11" }, reply.warnings)
                assert.are.equal(1, reply.data.copied)
                assert.is_nil(reply.unknown)
                assert.is_nil(reply.problem)
            end
        end)
    end

    for _, case in ipairs({
        { "same", "wide", "wide", true },
        { "different", "wide", "tele", false },
        { "unknown source", nil, "tele", false },
        { "unknown target", "wide", nil, false },
        { "empty", "", "", false },
    }) do
        it("previews and writes only transferable settings for " .. case[1] .. " lenses", function()
            local source = copyPhoto("10", {
                LensProfileName = "profile",
                LensProfileFilename = "wide.lcp",
                LensProfileDigest = "digest",
                LensProfileSetup = "Custom",
                LensProfileEnable = 1,
                LensProfileDistortionScale = 75,
                LensProfileVignettingScale = 95,
                PerspectiveUpright = 1,
                UprightTransform_0 = "zero",
                UprightTransform_1 = "one",
            }, { lens = case[2] })
            local target = copyPhoto("11", {}, { lens = case[3] })
            local _, Handler = setup({ photos = { source, target } })
            local dry, context = helper.requestContext(), helper.requestContext()
            local preview = copySettings(Handler, nil, nil, true, dry).data
            local reply = copySettings(Handler, nil, nil, false, context)
            assert.are.equal(1, reply.data.copied)
            local expected = {
                LensProfileSetup = "Custom",
                LensProfileEnable = 1,
                LensProfileDistortionScale = 75,
                LensProfileVignettingScale = 95,
                PerspectiveUpright = 1,
            }
            if case[4] then
                expected.LensProfileName, expected.LensProfileFilename, expected.LensProfileDigest =
                    "profile", "wide.lcp", "digest"
            end
            assert.are.same(expected, target:getDevelopSettings())
            for _, key in ipairs({
                "LensProfileName",
                "LensProfileFilename",
                "LensProfileDigest",
                "UprightTransform_0",
                "UprightTransform_1",
            }) do
                assert.are.equal(expected[key] and 1 or nil, preview.setting_totals[key])
                for _, warnings in ipairs({ dry.warnings, context.warnings }) do
                    assert.are.equal(expected[key] == nil, namesKey(table.concat(warnings), key), key)
                end
            end
        end)
    end

    it("leaves Guided mode and guides on each target and names the next step in preview and copy", function()
        local source = copyPhoto("10", {
            Exposure2012 = 1,
            PerspectiveUpright = 5,
            UprightFourSegmentsCount = 2,
            UprightFourSegments_0 = "0,0,0.1,1",
            UprightFourSegments_1 = "1,0,0.9,1",
            UprightTransform_5 = "source",
        })
        local target = copyPhoto("11", { PerspectiveUpright = 3 })
        local other = copyPhoto("12", { PerspectiveUpright = 0 })
        local _, Handler = setup({ photos = { source, target, other } })
        local dry, context = helper.requestContext(), helper.requestContext()
        local preview = copySettings(Handler, nil, { "11", "12" }, true, dry).data
        local reply = copySettings(Handler, nil, { "11", "12" }, false, context)
        assert.are.same({ Exposure2012 = 2 }, preview.setting_totals)
        assert.are.equal(2, reply.data.copied)
        assert.are.same({ Exposure2012 = 1 }, target:getRawMetadata("__appliedSettings"))
        assert.are.same({ Exposure2012 = 1 }, other:getRawMetadata("__appliedSettings"))
        for _, warnings in ipairs({ dry.warnings, context.warnings }) do
            assert.matches("Guided Upright.*apply_guided_upright.*11, 12", table.concat(warnings))
        end
    end)

    it("confirms an SDR curve when Lightroom drops its HDR companion during a full copy", function()
        local source = copyPhoto("10", { HDREditMode = 0, ToneCurvePV2012 = { 0, 0, 128, 100, 255, 255 } })
        local target = copyPhoto("11", {
            HDREditMode = 1,
            ExtendedToneCurvePV2012 = { 0, 0, 255, 255 },
        }, { applyClears = { "ExtendedToneCurvePV2012" } })
        local _, Handler = setup({ photos = { source, target } })
        local reply = copySettings(Handler)
        assert.is_nil(reply.unknown)
        assert.are.same(
            { "Lightroom removed ExtendedToneCurvePV2012 from photo 11 on the switch of HDREditMode to 0" },
            reply.warnings
        )
        assert.are.same({ { photo_id = "11", keys = { "ExtendedToneCurvePV2012" } } }, reply.data.removed)
        assert.are.equal(1, reply.data.copied)
        assert.are.same({ 0, 0, 128, 100, 255, 255 }, target:getDevelopSettings().ToneCurvePV2012)
    end)

    it("confirms a named copy of HDREditMode alone that turns HDR off and removes the extended curve", function()
        local source = copyPhoto("10", { HDREditMode = 0 })
        local target = copyPhoto("11", {
            HDREditMode = 1,
            ExtendedToneCurvePV2012 = { 0, 0, 255, 255 },
        }, { applyClears = { "ExtendedToneCurvePV2012" } })
        local _, Handler = setup({ photos = { source, target } })
        local reply = copySettings(Handler, { "HDREditMode" })
        assert.is_nil(reply.unknown)
        assert.are.same(
            { "Lightroom removed ExtendedToneCurvePV2012 from photo 11 on the switch of HDREditMode to 0" },
            reply.warnings
        )
        assert.are.same({ { photo_id = "11", keys = { "ExtendedToneCurvePV2012" } } }, reply.data.removed)
    end)

    it("keeps a named HDREditMode copy unknown when a setting it did not write changed beside the removal", function()
        local source = copyPhoto("10", { HDREditMode = 0 })
        local target = copyPhoto("11", {
            HDREditMode = 1,
            Exposure2012 = 0,
            ExtendedToneCurvePV2012 = { 0, 0, 255, 255 },
        }, { applyClears = { "ExtendedToneCurvePV2012" }, applyAlso = { Exposure2012 = 1 } })
        local _, Handler = setup({ photos = { source, target } })
        local reply = copySettings(Handler, { "HDREditMode" })
        assert.are.equal(1, #reply.unknown)
        assert.are.equal(
            "settings the copy did not write changed: Exposure2012 (was 0, now 1)",
            reply.unknown[1].reason:match("^[^;]*")
        )
    end)

    for _, case in ipairs({
        {
            name = "when HDR was already off",
            target = { HDREditMode = 0 },
            meta = { applyClears = { "ExtendedToneCurvePV2012" } },
            changed = "ExtendedToneCurvePV2012 (was a list of 4, now absent)",
        },
        {
            name = "when the target held no HDREditMode",
            target = {},
            meta = { applyClears = { "ExtendedToneCurvePV2012" } },
            changed = "ExtendedToneCurvePV2012 (was a list of 4, now absent)",
        },
        {
            name = "when Lightroom rewrote the extended curve instead of removing it",
            target = { HDREditMode = 1 },
            meta = { applyAlso = { ExtendedToneCurvePV2012 = { 0, 0, 128, 140, 255, 255 } } },
            changed = "ExtendedToneCurvePV2012 (was a list of 4, now a list of 6)",
        },
    }) do
        it("keeps a named HDREditMode copy unknown " .. case.name, function()
            local source = copyPhoto("10", { HDREditMode = 0 })
            local settings = { ExtendedToneCurvePV2012 = { 0, 0, 255, 255 } }
            for key, value in pairs(case.target) do
                settings[key] = value
            end
            local target = copyPhoto("11", settings, case.meta)
            local _, Handler = setup({ photos = { source, target } })
            local reply = copySettings(Handler, { "HDREditMode" })
            assert.are.equal(1, #(reply.unknown or {}))
            assert.are.equal(
                "settings the copy did not write changed: " .. case.changed,
                reply.unknown[1].reason:match("^[^;]*")
            )
            assert.is_nil(reply.data)
        end)
    end

    for _, case in ipairs({
        { { GrainSeed = -999999 }, "GrainSeed is unavailable" },
        { { Exposure2012 = 1 }, "settings the copy did not write changed: Exposure2012" },
    }) do
        it("reports lost retouching alongside " .. case[2], function()
            local source = copyPhoto("10", { RetouchAreas = { { SpotType = "heal" } }, GrainSeed = 3 })
            local target = copyPhoto("11", { RetouchAreas = { { SpotType = "clone" } } }, {
                applyClears = { "RetouchAreas" },
                applyAlso = case[1],
            })
            local _, Handler = setup({ photos = { source, target } })
            local reply = copySettings(Handler)
            assert.are.equal(1, #reply.unknown)
            assert.matches(case[2], reply.unknown[1].reason, 1, true)
            assert.matches("Lightroom shows no RetouchAreas after the write", reply.unknown[1].reason, 1, true)
        end)
    end

    for _, case in ipairs({
        { "Auto", { LensProfileEnable = 1, PerspectiveUpright = 1 } },
        { "mode 2", { LensProfileSetup = "LensDefaults", PerspectiveUpright = 2 } },
        { "mode 3", { LensProfileSetup = "LensDefaults", PerspectiveUpright = 3 } },
        { "mode 4", { LensProfileSetup = "LensDefaults", PerspectiveUpright = 4 } },
        { "unrelated drift", { LensProfileEnable = 1, PerspectiveUpright = 1 }, "Exposure2012" },
        { "off", { LensProfileEnable = 1, PerspectiveUpright = 0 }, "UprightTransform_1" },
        { "no mode", { LensProfileSetup = "Custom" }, "UprightTransform_1" },
        { "no profile request", { PerspectiveUpright = 1 }, "LensProfileDigest" },
    }) do
        it("checks changes outside the copied modes for " .. case[1], function()
            local source = copyPhoto("10", case[2])
            local target = copyPhoto("11", {}, {
                applyAlso = {
                    LensProfileName = "own",
                    LensProfileFilename = "own.lcp",
                    LensProfileDigest = "own digest",
                    UprightTransform_1 = "target auto",
                    UprightTransform_5 = "target guided",
                    Exposure2012 = case[3] == "Exposure2012" and 1 or nil,
                },
            })
            local _, Handler = setup({ photos = { source, target } })
            local reply = copySettings(Handler)
            assert.are.same(case[2], target:getRawMetadata("__appliedSettings"))
            if case[3] then
                assert.matches("settings the copy did not write changed: " .. case[3], reply.unknown[1].reason, 1, true)
                if case[3] ~= "LensProfileDigest" then assert.is_nil(reply.unknown[1].reason:find("LensProfile")) end
                if case[3] ~= "UprightTransform_1" then
                    assert.is_nil(reply.unknown[1].reason:find("UprightTransform"))
                end
            else
                assert.is_nil(reply.unknown)
                assert.are.equal(1, reply.data.copied)
            end
        end)
    end

    for _, case in ipairs({
        { "an automatic mode", 1 },
        { "mode 0", 0, "UprightPreview" },
        { "an automatic mode that reads back Off", 1, "UprightPreview", { PerspectiveUpright = 0 } },
    }) do
        it("checks UprightPreview after a named copy of " .. case[1] .. " by the resulting mode", function()
            local source = copyPhoto("10", { PerspectiveUpright = case[2], UprightPreview = case[2] ~= 0 })
            local flipped = { UprightTransform_1 = "target auto", UprightPreview = true }
            for key, value in pairs(case[4] or {}) do
                flipped[key] = value
            end
            local targets = {
                copyPhoto("11", { PerspectiveUpright = 0, UprightPreview = false }, { applyAlso = flipped }),
                copyPhoto("12", { PerspectiveUpright = 0, UprightPreview = false }, { applyAlso = flipped }),
            }
            local _, Handler = setup({ photos = { source, targets[1], targets[2] } })
            local reply = copySettings(Handler, { "PerspectiveUpright" }, { "11", "12" })
            for _, target in ipairs(targets) do
                assert.are.same({ PerspectiveUpright = case[2] }, target:getRawMetadata("__appliedSettings"))
            end
            if case[3] then
                assert.are.equal(2, #(reply.unknown or {}))
                for _, item in ipairs(reply.unknown) do
                    assert.matches("settings the copy did not write changed: UprightPreview", item.reason, 1, true)
                end
            else
                assert.is_nil(reply.unknown)
                assert.are.equal(2, reply.data.copied)
            end
        end)
    end

    it("allows a target already in an automatic mode to recompute its matrices after a Guided full copy", function()
        local source = copyPhoto("10", {
            LensProfileEnable = 1,
            PerspectiveUpright = 5,
            UprightFourSegmentsCount = 2,
            UprightFourSegments_0 = "0,0,0.1,1",
            UprightFourSegments_1 = "1,0,0.9,1",
            UprightTransform_5 = "source",
        })
        local target = copyPhoto("11", {
            PerspectiveUpright = 1,
            UprightPreview = false,
            UprightTransform_1 = "before the lens write",
        }, { applyAlso = { UprightTransform_1 = "after the lens write", UprightPreview = true } })
        local _, Handler = setup({ photos = { source, target } })
        local reply = copySettings(Handler)
        assert.are.same({ LensProfileEnable = 1 }, target:getRawMetadata("__appliedSettings"))
        assert.is_nil(reply.unknown)
        assert.are.equal(1, reply.data.copied)
    end)

    it("leaves the source's FilterList out of a full copy and its preview and names its filters", function()
        local source = helper.fakePhoto({
            id = "10",
            path = "/s.jpg",
            fileFormat = "JPG",
            developSettings = {
                Exposure2012 = 1,
                FilterList = {
                    Filters = {
                        { Name = "Enhance", CompressedSettings = "source" },
                        { Name = "Reflection", CompressedSettings = "r" },
                    },
                },
            },
        })
        local own = { Filters = { { Name = "Enhance", CompressedSettings = "target" } } }
        local target = helper.fakePhoto({
            id = "11",
            path = "/t.jpg",
            fileFormat = "JPG",
            developSettings = { Exposure2012 = 0, FilterList = own },
        })
        local Handler = select(2, setup({ photos = { source, target } }))

        local previewContext = helper.requestContext()
        local preview = Handler.copyDevelopSettings(
            { source_photo_id = "10", photo_ids = { "11" }, dry_run = true },
            previewContext
        ).data
        local context = helper.requestContext()
        local r = Handler.copyDevelopSettings({ source_photo_id = "10", photo_ids = { "11" } }, context)

        assert.is_nil(preview.setting_totals.FilterList)
        assert.are.equal(1, r.data.copied)
        assert.are.equal(1, target:getDevelopSettings().Exposure2012)
        assert.is_nil(target:getRawMetadata("__appliedSettings").FilterList)
        assert.are.same(own, target:getDevelopSettings().FilterList)
        for _, warnings in ipairs({ previewContext.warnings, context.warnings }) do
            assert.are.same({
                "A full copy leaves out the source's FilterList (Enhance, Reflection): Lightroom computes"
                    .. " those results for each image, so each target keeps its own",
            }, warnings)
        end
    end)

    it("full_copy_carries_created_spot: the target without spots gets the spot create_spot stored", function()
        local created = {
            SpotType = "heal",
            Method = "gaussian",
            SourceState = "sourceSetExplicitly",
            SourceX = 0.35,
            OffsetY = 0.75,
            Opacity = 1,
            Feather = 0.2,
            Seed = 0,
            Masks = {
                {
                    What = "Mask/Ellipse",
                    MaskActive = true,
                    MaskBlendMode = 0,
                    MaskInverted = false,
                    MaskValue = 1,
                    X = 0.4,
                    Y = 0.25,
                    SizeX = 0.04,
                    SizeY = 0.04,
                    Alpha = 0,
                    CenterValue = 1,
                    PerimeterValue = 0,
                    MaskID = "SPOT-1",
                    MaskSyncID = "SPOTSYNC1",
                },
            },
            spotType = "heal",
            sourceState = "sourceSetExplicitly",
            centerX = 0.4,
            centerY = 0.25,
            radius = 0.04,
            opacity = 1,
            seed = 0,
            sourceX = 0.35,
            sourceY = 0.75,
        }
        local derived = {
            {
                Method = "gaussian",
                centerX = 0.4,
                centerY = 0.25,
                opacity = 1,
                radius = 0.04,
                sourceState = "sourceSetExplicitly",
                sourceX = 0.35,
                sourceY = 0.75,
                spotType = "heal",
            },
        }
        local source = helper.fakePhoto({
            id = "10",
            path = "/s.jpg",
            fileFormat = "JPG",
            developSettings = { Exposure2012 = 1, RetouchAreas = { created }, RetouchInfo = derived },
        })
        local target =
            helper.fakePhoto({ id = "11", path = "/t.jpg", fileFormat = "JPG", developSettings = { Exposure2012 = 0 } })
        local Handler = select(2, setup({ photos = { source, target } }))

        local r = Handler.copyDevelopSettings({ source_photo_id = "10", photo_ids = { "11" } }, helper.requestContext())

        assert.are.equal(1, r.data.copied)
        assert.are.same({ created }, target:getDevelopSettings().RetouchAreas)
        assert.are.same(derived, target:getDevelopSettings().RetouchInfo)
    end)

    it("does not warn about FilterList when the source has no filters", function()
        local source = helper.fakePhoto({
            id = "10",
            path = "/s.jpg",
            fileFormat = "JPG",
            developSettings = {
                Exposure2012 = 1,
                FilterList = { Filters = {} },
            },
        })
        local target = helper.fakePhoto({ id = "11", path = "/t.jpg", fileFormat = "JPG" })
        local Handler = select(2, setup({ photos = { source, target } }))
        local context = helper.requestContext()

        Handler.copyDevelopSettings({ source_photo_id = "10", photo_ids = { "11" } }, context)

        assert.are.same({}, context.warnings)
    end)
end)

describe("HandlerDevelop.copyDevelopSettings", function()
    it("names the history step on every target", function()
        local source = helper.fakePhoto({ id = "10", developSettings = { Exposure2012 = 1 } })
        local first = helper.fakePhoto({ id = "11" })
        local second = helper.fakePhoto({ id = "12" })
        local _, Handler = setup({ photos = { source, first, second } })

        Handler.copyDevelopSettings({ source_photo_id = "10", photo_ids = { "11", "12" } })

        for _, photo in ipairs({ first, second }) do
            assert.are.equal("Copy Develop Settings", photo:getRawMetadata("__appliedHistoryName"))
            assert.is_nil(photo:getRawMetadata("__appliedFlattenAutoNow"))
        end
        assert.is_nil(source:getRawMetadata("__appliedHistoryName"))
    end)

    it("copy_progress_per_target: reports progress for each target under its title, then Done", function()
        local source = helper.fakePhoto({ id = "10", fileName = "source.jpg", developSettings = { Exposure2012 = 1 } })
        local first = helper.fakePhoto({ id = "11", fileName = "first.jpg" })
        local second = helper.fakePhoto({ id = "12", fileName = "second.jpg" })
        local _, Handler = setup({ photos = { source, first, second } })
        local progress = {}
        local context = helper.requestContext(nil, {
            report = function(_, completed, total, message, title)
                progress[#progress + 1] = { completed, total, message, title }
            end,
        })

        local r = Handler.copyDevelopSettings(
            { source_photo_id = "10", photo_ids = { "11", "12" }, settings = { "Exposure2012" } },
            context
        )

        assert.are.equal(2, r.data.copied)
        assert.are.same({
            { 0, 2, "first.jpg", "Copying develop settings" },
            { 1, 2, "second.jpg", "Copying develop settings" },
            { 2, 2, "Done", "Copying develop settings" },
        }, progress)
    end)

    it("resolves targets OUTSIDE the write-access gate", function()
        local source = helper.fakePhoto({
            id = "10",
            path = "/s.jpg",
            developSettings = { Exposure2012 = 1.0 },
        })
        local t1 = helper.fakePhoto({ id = "11", path = "/t1.jpg" })
        local catalog, Handler = setup({ photos = { source, t1 } })

        Handler.copyDevelopSettings({ source_photo_id = "10", photo_ids = { "11" } })

        assert.is_false(catalog.getQueriedInsideWriteAccess())
    end)

    it("resolves the source OUTSIDE the read-access gate", function()
        local source = helper.fakePhoto({
            id = "10",
            path = "/s.jpg",
            developSettings = { Exposure2012 = 1.0 },
        })
        local t1 = helper.fakePhoto({ id = "11", path = "/t1.jpg" })
        local catalog, Handler = setup({ photos = { source, t1 } })

        Handler.copyDevelopSettings({ source_photo_id = "/s.jpg", photo_ids = { "11" } })

        assert.is_false(catalog.getQueriedInsideReadAccess())
    end)

    it(
        "fails a target whose saved settings Lightroom does not return, writes nothing to it and copies the others",
        function()
            local source = helper.fakePhoto({ id = "10", developSettings = { Exposure2012 = 1 } })
            local first = helper.fakePhoto({ id = "11" })
            local unread = helper.fakePhoto({ id = "12" })
            local last = helper.fakePhoto({ id = "13" })
            unread.getDevelopSettings = function() return nil end
            local _, Handler = setup({ photos = { source, first, unread, last } })

            local r = Handler.copyDevelopSettings({ source_photo_id = "10", photo_ids = { "11", "12", "13" } })

            assert.are.equal(2, r.data.copied)
            assert.is_nil(unread:getRawMetadata("__appliedSettings"))
            assert.are.same(
                { { photo_id = "12", reason = "Lightroom returned no saved settings for photo 12" } },
                r.failed
            )
        end
    )

    it("copies all settings from source to targets", function()
        local source = helper.fakePhoto({
            id = "10",
            path = "/s.jpg",
            developSettings = { Exposure2012 = 1.0, Contrast2012 = 25, WhiteBalance = "Custom" },
        })
        local t1 = helper.fakePhoto({ id = "11", path = "/t1.jpg" })
        local t2 = helper.fakePhoto({ id = "12", path = "/t2.jpg" })
        local _, Handler = setup({ photos = { source, t1, t2 } })

        local r = Handler.copyDevelopSettings({ source_photo_id = "10", photo_ids = { "11", "12" } })

        assert.is_nil(r.problem)
        assert.are.equal(2, r.data.copied)
        assert.is_nil(r.warnings and r.warnings[1])
        assert.are.same(
            { Exposure2012 = 1.0, Contrast2012 = 25, WhiteBalance = "Custom" },
            t1.getRawMetadata(t1, "__appliedSettings")
        )
        assert.are.same(
            { Exposure2012 = 1.0, Contrast2012 = 25, WhiteBalance = "Custom" },
            t2.getRawMetadata(t2, "__appliedSettings")
        )
    end)

    it("filters by settings whitelist", function()
        local source = helper.fakePhoto({
            id = "20",
            path = "/s.jpg",
            developSettings = { Exposure2012 = 0.5, Contrast2012 = 10, Saturation = 20 },
        })
        local target = helper.fakePhoto({ id = "21", path = "/t.jpg" })
        local _, Handler = setup({ photos = { source, target } })

        Handler.copyDevelopSettings({
            source_photo_id = "20",
            photo_ids = { "21" },
            settings = { "Exposure2012", "Saturation" },
        })

        local applied = target.getRawMetadata(target, "__appliedSettings")
        assert.are.equal(0.5, applied.Exposure2012)
        assert.are.equal(20, applied.Saturation)
        assert.is_nil(applied.Contrast2012)
    end)

    for _, case in ipairs({
        { what = "a named curve", settings = { "ToneCurvePV2012" } },
        { what = "the full copy", settings = nil },
    }) do
        it("copies the source's Extended curve into both fields of the target with " .. case.what, function()
            local source = helper.fakePhoto({
                id = "20",
                path = "/s.jpg",
                developSettings = {
                    ToneCurvePV2012 = { 0, 0, 128, 120, 255, 255 },
                    ExtendedToneCurvePV2012 = LONG_CURVE,
                },
            })
            local target = helper.fakePhoto({ id = "21", path = "/t.jpg" })
            local _, Handler = setup({ photos = { source, target } })

            Handler.copyDevelopSettings({ source_photo_id = "20", photo_ids = { "21" }, settings = case.settings })

            local applied = target.getRawMetadata(target, "__appliedSettings")
            assert.are.same(LONG_CURVE, applied.ToneCurvePV2012)
            assert.are.same(LONG_CURVE, applied.ExtendedToneCurvePV2012)
        end)
    end

    it("writes and previews no Extended curve on a full copy when neither source nor target holds one", function()
        local curve = { 0, 0, 128, 120, 255, 255 }
        local source = copyPhoto("10", { ToneCurvePV2012 = curve })
        local target = copyPhoto("11", { ToneCurvePV2012 = { 0, 0, 255, 255 } })
        local _, Handler = setup({ photos = { source, target } })

        local preview = copySettings(Handler, nil, { "11" }, true).data
        local reply = copySettings(Handler, nil, { "11" })

        assert.are.same({ ToneCurvePV2012 = 1 }, preview.setting_totals)
        assert.is_nil(reply.unknown)
        assert.are.same({ ToneCurvePV2012 = curve }, target.getRawMetadata(target, "__appliedSettings"))
        assert.is_nil(target:getDevelopSettings().ExtendedToneCurvePV2012)
    end)

    for _, case in ipairs({
        { what = "a named curve", settings = { "ToneCurvePV2012" } },
        { what = "the full copy", settings = nil },
    }) do
        it("writes and previews the Extended companion on a target that holds one with " .. case.what, function()
            local curve = { 0, 0, 128, 120, 255, 255 }
            local identity = { 0, 0, 255, 255 }
            local source = copyPhoto("10", { ToneCurvePV2012 = curve })
            local target = copyPhoto("11", { ToneCurvePV2012 = identity, ExtendedToneCurvePV2012 = identity })
            local _, Handler = setup({ photos = { source, target } })

            local preview = copySettings(Handler, case.settings, { "11" }, true).data
            local reply = copySettings(Handler, case.settings, { "11" })

            assert.are.same({ ToneCurvePV2012 = 1, ExtendedToneCurvePV2012 = 1 }, preview.setting_totals)
            assert.is_nil(reply.unknown)
            local applied = target.getRawMetadata(target, "__appliedSettings")
            assert.are.same(curve, applied.ToneCurvePV2012)
            assert.are.same(curve, applied.ExtendedToneCurvePV2012)
        end)
    end

    for _, case in ipairs({
        { what = "a named curve", settings = { "ToneCurvePV2012" } },
        { what = "the full copy", settings = nil },
    }) do
        it("writes the Extended companion a target gains before the copy's write gate with " .. case.what, function()
            local curve = { 0, 0, 128, 120, 255, 255 }
            local identity = { 0, 0, 255, 255 }
            local source = copyPhoto("10", { ToneCurvePV2012 = curve })
            local target = copyPhoto("11", { ToneCurvePV2012 = identity })
            local catalog, Handler = setup({ photos = { source, target } })
            local gate = catalog.withWriteAccessDo
            catalog.withWriteAccessDo = function(self, title, fn, ...)
                if title == "Copy Develop Settings" then
                    target:getDevelopSettings().ExtendedToneCurvePV2012 = identity
                end
                return gate(self, title, fn, ...)
            end

            local reply = copySettings(Handler, case.settings, { "11" })

            assert.is_nil(reply.unknown)
            local applied = target.getRawMetadata(target, "__appliedSettings")
            assert.are.same({ curve, curve }, { applied.ToneCurvePV2012, applied.ExtendedToneCurvePV2012 })
        end)
    end

    it("copies a source curve held only in its Extended field to every target, the base curve included", function()
        local curve = { 0, 0, 128, 120, 255, 255 }
        local source = copyPhoto("10", { ExtendedToneCurvePV2012 = curve })
        local first = copyPhoto("11", { ToneCurvePV2012 = { 0, 0, 64, 70, 255, 255 } })
        local second = copyPhoto("12", { ToneCurvePV2012 = { 0, 0, 255, 255 } })
        local _, Handler = setup({ photos = { source, first, second } })

        local reply = copySettings(Handler, nil, { "11", "12" })

        assert.is_nil(reply.unknown)
        assert.are.equal(2, reply.data.copied)
        for _, target in ipairs({ first, second }) do
            local applied = target.getRawMetadata(target, "__appliedSettings")
            assert.are.same({ curve, curve }, { applied.ToneCurvePV2012, applied.ExtendedToneCurvePV2012 })
        end
    end)

    it("previews a copy onto targets of which one holds an unavailable Extended curve", function()
        local curve = { 0, 0, 128, 120, 255, 255 }
        local identity = { 0, 0, 255, 255 }
        local source = copyPhoto("10", { ToneCurvePV2012 = curve })
        local unread = copyPhoto("11", { ToneCurvePV2012 = identity, ExtendedToneCurvePV2012 = -999999 })
        local plain = copyPhoto("12", { ToneCurvePV2012 = identity })
        local _, Handler = setup({ photos = { source, unread, plain } })

        local preview = copySettings(Handler, { "ToneCurvePV2012" }, { "11", "12" }, true).data

        assert.are.equal(2, preview.targets)
        assert.are.same({ ToneCurvePV2012 = 2 }, preview.setting_totals)
        assert.are.same({ { photo_id = "11", keys = { "ExtendedToneCurvePV2012" } } }, preview.unavailable)
    end)

    it("copies HSL settings by whitelist", function()
        local source = helper.fakePhoto({
            id = "22",
            path = "/s.jpg",
            developSettings = {
                Exposure2012 = 0.5,
                HueAdjustmentOrange = -12,
                SaturationAdjustmentOrange = 18,
                LuminanceAdjustmentOrange = 7,
            },
        })
        local target = helper.fakePhoto({ id = "23", path = "/t.jpg" })
        local _, Handler = setup({ photos = { source, target } })

        Handler.copyDevelopSettings({
            source_photo_id = "22",
            photo_ids = { "23" },
            settings = { "HueAdjustmentOrange", "SaturationAdjustmentOrange", "LuminanceAdjustmentOrange" },
        })

        assert.are.same({
            HueAdjustmentOrange = -12,
            SaturationAdjustmentOrange = 18,
            LuminanceAdjustmentOrange = 7,
        }, target.getRawMetadata(target, "__appliedSettings"))
    end)

    it("copies once to a target named twice, by id and by path, and names a missing id once", function()
        local source = helper.fakePhoto({ id = "10", path = "/s.jpg", developSettings = AI_MASK_SETTINGS })
        local t1 = helper.fakePhoto({ id = "11", path = "/t1.jpg", aiUpdate = "ok" })
        local _, Handler = setup({ photos = { source, t1 } })

        local r =
            Handler.copyDevelopSettings({ source_photo_id = "10", photo_ids = { "11", "404", "/t1.jpg", "11", "404" } })

        assert.are.equal(1, r.data.copied)
        assert.are.same({ "11" }, r.data.computed)
        assert.are.equal(1, t1.getRawMetadata(t1, "__aiUpdateCalls"))
        assert.are.same({ "404" }, r.not_found)
    end)

    it("recomputes AI masks on each target when the copy carries them", function()
        local source = helper.fakePhoto({ id = "10", path = "/s.jpg", developSettings = AI_MASK_SETTINGS })
        local t1 = helper.fakePhoto({ id = "11", path = "/t1.jpg", aiUpdate = "ok" })
        local t2 = helper.fakePhoto({ id = "12", path = "/t2.jpg", aiUpdate = "ok" })
        local catalog, Handler = setup({ photos = { source, t1, t2 } })

        local r = Handler.copyDevelopSettings({ source_photo_id = "10", photo_ids = { "11", "12" } })

        assert.are.equal(2, r.data.copied)
        assert.are.same({ "11", "12" }, r.data.computed)
        assert.are.same({
            Exposure2012 = 1.0,
            MaskGroupBasedCorrections = {
                { CorrectionMasks = { { What = "Mask/Image", MaskSubType = 1, MaskDigest = "digest-11" } } },
            },
        }, t1:getDevelopSettings())
        assert.are.equal(1, t2.getRawMetadata(t2, "__aiUpdateCalls"))
        assert.is_false(catalog.getQueriedInsideWriteAccess())
    end)

    for _, case in ipairs({
        { name = "removing masks", source = { Exposure2012 = 1 }, removed = { { photo_id = "11", count = 1 } } },
        { name = "computing AI masks", source = AI_MASK_SETTINGS, computed = { "11" } },
    }) do
        it("reports only confirmed copies when a read fails after " .. case.name, function()
            local source = helper.fakePhoto({ id = "10", path = "/s.jpg", developSettings = case.source })
            local function target(id)
                return helper.fakePhoto({
                    id = id,
                    path = "/" .. id .. ".jpg",
                    aiUpdate = "ok",
                    developSettings = { MaskGroupBasedCorrections = { { CorrectionID = "old", CorrectionMasks = {} } } },
                })
            end
            local confirmed, unreadable = target("11"), target("12")
            local read = unreadable.getDevelopSettings
            unreadable.getDevelopSettings = function(self)
                local stored = read(self)
                if stored.Exposure2012 == 1 then error("catalog read failed", 0) end
                return stored
            end
            local _, Handler = setup({ photos = { source, confirmed, unreadable } })

            local r = Handler.copyDevelopSettings({ source_photo_id = "10", photo_ids = { "11", "12" } })

            local masks = read(unreadable).MaskGroupBasedCorrections
            if case.computed then
                assert.are.equal("digest-12", masks[1].CorrectionMasks[1].MaskDigest)
            else
                assert.are.same({}, masks)
            end
            assert.are.equal(1, #r.unknown)
            assert.are.equal("12", r.unknown[1].photo_id)
            assert.matches("the read-back failed: catalog read failed", r.unknown[1].reason, 1, true)
            assert.are.same(case.computed, r.data.computed)
            assert.are.same(case.removed, r.data.masks_removed)
            assert.are.equal(1, r.data.copied)
        end)
    end

    it("answers unknown for a target still computing at the limit and writes nothing more to it", function()
        local source = helper.fakePhoto({ id = "10", path = "/s.jpg", developSettings = AI_MASK_SETTINGS })
        local t1 = helper.fakePhoto({ id = "11", path = "/t1.jpg", aiUpdate = "ok" })
        local t2 = helper.fakePhoto({
            id = "12",
            path = "/t2.jpg",
            aiUpdate = "nothing",
            developSettings = { Exposure2012 = 0 },
        })
        local _, Handler = setup({ photos = { source, t1, t2 } })

        local r = Handler.copyDevelopSettings({ source_photo_id = "10", photo_ids = { "11", "12" } })

        assert.are.same({ "11" }, r.data.computed)
        assert.is_nil(r.failed)
        assert.are.equal("12", r.unknown[1].photo_id)
        assert.truthy(
            r.unknown[1].reason:find("has not finished computing the AI masks of photo 12", 1, true),
            r.unknown[1].reason
        )
        local kept = t2:getDevelopSettings()
        assert.are.equal(0, kept.Exposure2012)
        assert.are.equal(1, #kept.MaskGroupBasedCorrections)
    end)

    it(
        "fails a target whose copied AI mask Lightroom could not compute, restoring its masks and writing none of the settings",
        function()
            local source = helper.fakePhoto({ id = "10", path = "/s.jpg", developSettings = AI_MASK_SETTINGS })
            local t1 = helper.fakePhoto({ id = "11", path = "/t1.jpg", aiUpdate = "ok" })
            local t2 = helper.fakePhoto({
                id = "12",
                path = "/t2.jpg",
                aiUpdate = "error",
                developSettings = { Exposure2012 = 0 },
            })
            local _, Handler = setup({ photos = { source, t1, t2 } })

            local r = Handler.copyDevelopSettings({ source_photo_id = "10", photo_ids = { "11", "12" } })

            assert.are.equal(1, r.data.copied)
            assert.are.equal("12", r.failed[1].photo_id)
            assert.truthy(
                r.failed[1].reason:find("Lightroom found nothing for the copied AI masks on photo 12", 1, true),
                r.failed[1].reason
            )
            local kept = t2:getDevelopSettings()
            assert.are.equal(0, kept.Exposure2012)
            assert.are.same({}, kept.MaskGroupBasedCorrections or {})
        end
    )

    it(
        "drops what Lightroom computed for the source's AI masks, frame fields included, so each target gets its own",
        function()
            local sourceSettings = {
                Exposure2012 = 1.0,
                MaskGroupBasedCorrections = {
                    {
                        CorrectionName = "Mask 1",
                        CorrectionMasks = {
                            {
                                What = "Mask/Image",
                                MaskSubType = 1,
                                Origin = "619,0",
                                MaskDigest = "mask-digest",
                                InputDigest = "input-digest",
                                LocalInputDigest = "local-digest",
                            },
                            { What = "Mask/Gradient", MaskDigest = "kept-on-geometry-masks" },
                        },
                    },
                },
            }
            local source = helper.fakePhoto({ id = "10", path = "/s.jpg", developSettings = sourceSettings })
            local t1 = helper.fakePhoto({ id = "11", path = "/t1.jpg", aiUpdate = "ok" })
            local _, Handler = setup({ photos = { source, t1 } })

            Handler.copyDevelopSettings({ source_photo_id = "10", photo_ids = { "11" } })

            local applied = t1:getDevelopSettings()
            assert.are.equal(1.0, applied.Exposure2012)
            assert.are.same({
                { What = "Mask/Image", MaskSubType = 1, MaskDigest = "digest-11" },
                { What = "Mask/Gradient", MaskDigest = "kept-on-geometry-masks" },
            }, applied.MaskGroupBasedCorrections[1].CorrectionMasks)
            assert.are.equal("Mask 1", applied.MaskGroupBasedCorrections[1].CorrectionName)
            assert.are.equal("mask-digest", sourceSettings.MaskGroupBasedCorrections[1].CorrectionMasks[1].MaskDigest)
        end
    )

    it(
        "answers unknown for a target whose AI mask recompute raises and leaves its masks uncomputed, removing nothing",
        function()
            local source = helper.fakePhoto({ id = "10", path = "/s.jpg", developSettings = AI_MASK_SETTINGS })
            local t1 = helper.fakePhoto({ id = "11", path = "/t1.jpg", aiUpdate = "ok" })
            local t2 = helper.fakePhoto({ id = "12", path = "/t2.jpg", aiUpdate = "fail" })
            local _, Handler = setup({ photos = { source, t1, t2 } })

            local r = Handler.copyDevelopSettings({ source_photo_id = "10", photo_ids = { "11", "12" } })

            assert.are.same({ "11" }, r.data.computed)
            assert.is_nil(r.failed)
            assert.are.equal("12", r.unknown[1].photo_id)
            assert.truthy(r.unknown[1].reason:find("AI update failed", 1, true), r.unknown[1].reason)
            assert.truthy(r.unknown[1].reason:find("has not finished computing", 1, true), r.unknown[1].reason)
            assert.are.equal(1, #t2:getDevelopSettings().MaskGroupBasedCorrections)
        end
    )

    it("judges masks a repeat full copy writes under ids the target already holds as its own", function()
        local source = helper.fakePhoto({
            id = "10",
            path = "/s.jpg",
            developSettings = {
                Exposure2012 = 1.0,
                MaskGroupBasedCorrections = {
                    { CorrectionID = "S1", CorrectionMasks = { { What = "Mask/Image", MaskSubType = 1 } } },
                },
            },
        })
        local held = {
            {
                CorrectionID = "S1",
                CorrectionMasks = { { What = "Mask/Image", MaskSubType = 1, MaskDigest = "digest-old" } },
            },
        }
        local target = helper.fakePhoto({
            id = "11",
            path = "/t.jpg",
            aiUpdate = "error",
            developSettings = {
                Exposure2012 = 0,
                MaskGroupBasedCorrections = held,
            },
        })
        local before = {
            {
                CorrectionID = "S1",
                CorrectionMasks = { { What = "Mask/Image", MaskSubType = 1, MaskDigest = "digest-old" } },
            },
        }
        local _, Handler = setup({ photos = { source, target } })

        local r = Handler.copyDevelopSettings({ source_photo_id = "10", photo_ids = { "11" } })

        assert.are.equal("11", r.failed[1].photo_id)
        assert.truthy(r.failed[1].reason:find("the new masks were removed", 1, true), r.failed[1].reason)
        assert.are.same(before, target:getDevelopSettings().MaskGroupBasedCorrections)
        assert.are.equal(0, target:getDevelopSettings().Exposure2012)
    end)

    it(
        "withholds the restore and answers unknown when an own mask has one failed and one uncomputed component",
        function()
            local source = helper.fakePhoto({
                id = "10",
                path = "/s.jpg",
                developSettings = {
                    MaskGroupBasedCorrections = {
                        {
                            CorrectionMasks = {
                                { What = "Mask/Image", MaskSubType = 3, MaskSubCategoryID = 13 },
                                { What = "Mask/Image", MaskSubType = 0, MaskSubCategoryID = 50001 },
                            },
                        },
                    },
                },
            })
            local target = helper.fakePhoto({ id = "11", path = "/t.jpg", aiUpdate = "mixed" })
            local _, Handler = setup({ photos = { source, target } })

            local r = Handler.copyDevelopSettings({ source_photo_id = "10", photo_ids = { "11" } })

            assert.is_nil(r.failed)
            assert.are.equal("11", r.unknown[1].photo_id)
            assert.truthy(
                r.unknown[1].reason:find("has not finished computing the AI masks of photo 11", 1, true),
                r.unknown[1].reason
            )
            local kept = target:getDevelopSettings().MaskGroupBasedCorrections
            assert.are.equal(1, #kept)
            assert.are.equal(1, kept[1].CorrectionMasks[1].ErrorReason)
            assert.is_nil(kept[1].CorrectionMasks[2].MaskDigest)
        end
    )

    it("does not touch AI settings when the copy has no AI masks", function()
        local source = helper.fakePhoto({ id = "10", path = "/s.jpg", developSettings = { Exposure2012 = 1.0 } })
        local t1 = helper.fakePhoto({ id = "11", path = "/t1.jpg", aiUpdate = "ok" })
        local catalog, Handler = setup({ photos = { source, t1 } })

        local r = Handler.copyDevelopSettings({ source_photo_id = "10", photo_ids = { "11" } })

        assert.is_nil(r.data.computed)
        assert.is_nil(t1.getRawMetadata(t1, "__aiUpdateCalls"))
        assert.are.equal(1, catalog.getWriteAccessCount())
    end)

    it("does not touch AI settings when the whitelist drops the masks", function()
        local source = helper.fakePhoto({ id = "10", path = "/s.jpg", developSettings = AI_MASK_SETTINGS })
        local t1 = helper.fakePhoto({ id = "11", path = "/t1.jpg", aiUpdate = "ok" })
        local _, Handler = setup({ photos = { source, t1 } })

        local r = Handler.copyDevelopSettings({
            source_photo_id = "10",
            photo_ids = { "11" },
            settings = { "Exposure2012" },
        })

        assert.is_nil(r.data.computed)
        assert.is_nil(t1.getRawMetadata(t1, "__aiUpdateCalls"))
    end)

    it("answers not_found when the source is missing", function()
        local _, Handler = setup({ photos = {} })
        assert.are.equal(
            "missing",
            helper.notFoundOf(
                function() Handler.copyDevelopSettings({ source_photo_id = "missing", photo_ids = { "t" } }) end
            )
        )
    end)
end)

describe("HandlerDevelop.setDevelopSettingsBatch", function()
    it(
        "writes each photo its own settings, reads all back after one wait, and answers by photo in request order",
        function()
            local one = helper.fakePhoto({ id = "1", path = "/1.jpg" })
            local two = helper.fakePhoto({ id = "2", path = "/2.cr2", fileFormat = "RAW" })
            local sleeps = 0
            local _, Handler =
                setup({ photos = { one, two }, tasks = { pcall = pcall, sleep = function() sleeps = sleeps + 1 end } })

            local reply = Handler.setDevelopSettingsBatch({
                photos = {
                    { photo_id = "2", settings = { Temperature = 5200, Tint = 9 } },
                    { photo_id = "1", settings = { Exposure2012 = 0.5 } },
                },
            }, helper.requestContext())

            local labelled = { WhiteBalance = "Custom", Temperature = 5200, Tint = 9 }
            assert.are.same(labelled, two:getRawMetadata("__appliedSettings"))
            assert.are.same({ Exposure2012 = 0.5 }, one:getRawMetadata("__appliedSettings"))
            assert.are.same({
                { photo_id = "2", settings = labelled },
                { photo_id = "1", settings = { Exposure2012 = 0.5 } },
            }, reply.data.results)
            assert.are.equal(1, sleeps)
        end
    )

    it("reports a value Lightroom normalises after echoing it as adjusted, after the full settle", function()
        local phases, durations = helper.capturePhases(finally)
        local clock = { now = 0 }
        local photo = helper.fakePhoto({ id = "1", path = "/1.cr2", fileFormat = "RAW" })
        local read = photo.getDevelopSettings
        photo.getDevelopSettings = function(self)
            local settings = read(self)
            if settings.Contrast2012 == 100 and clock.now >= 0.75 then settings.Contrast2012 = 90 end
            return settings
        end
        local _, Handler = setup({
            photos = { photo },
            tasks = { pcall = pcall, sleep = function(seconds) clock.now = clock.now + seconds end },
            date = { currentTime = function() return clock.now end },
        })

        local reply = Handler.setDevelopSettingsBatch({
            photos = { { photo_id = "1", settings = { Contrast2012 = 100 } } },
        }, helper.requestContext())

        assert.are.same({ { photo_id = "1", key = "Contrast2012", requested = 100, stored = 90 } }, reply.data.adjusted)
        assert.truthy(reply.problem:find("Contrast2012 90 on photo 1 (written 100)", 1, true), reply.problem)
        assert.is_nil(reply.failed)
        assert.is_nil(reply.unknown)
        local settle
        for index, name in ipairs(phases) do
            if name == "settle" then settle = durations[index] end
        end
        assert.are.equal(1000, settle)
    end)

    it("batch_hdr_off_names_removed_curves: names the curves removed from the photo turned off only", function()
        local off = helper.fakePhoto({
            id = "1",
            path = "/1.arw",
            fileFormat = "RAW",
            applyClears = { "ExtendedToneCurvePV2012" },
            developSettings = { HDREditMode = 1, ExtendedToneCurvePV2012 = { 0, 0, 255, 255 } },
        })
        local exposed = helper.fakePhoto({
            id = "2",
            path = "/2.arw",
            fileFormat = "RAW",
            applyClears = { "ExtendedToneCurvePV2012" },
            developSettings = { HDREditMode = 1, ExtendedToneCurvePV2012 = { 0, 0, 255, 255 } },
        })
        local _, Handler = setup({ photos = { off, exposed } })

        local reply = Handler.setDevelopSettingsBatch({
            photos = {
                { photo_id = "1", settings = { HDREditMode = 0 } },
                { photo_id = "2", settings = { SDRBrightness = 10 } },
            },
        }, helper.requestContext())

        assert.are.same({
            { photo_id = "1", settings = { HDREditMode = 0 } },
            { photo_id = "2", settings = { SDRBrightness = 10 } },
        }, reply.data.results)
        assert.are.same({ { photo_id = "1", keys = { "ExtendedToneCurvePV2012" } } }, reply.data.removed)
        assert.are.same(
            { "Lightroom removed ExtendedToneCurvePV2012 from photo 1 on the switch of HDREditMode to 0" },
            reply.warnings
        )
    end)

    it("batch_tint_write_stores_custom_label: labels only the photo whose write names Tint", function()
        local function rawPhoto(id)
            return helper.fakePhoto({
                id = id,
                path = "/" .. id .. ".cr2",
                fileFormat = "RAW",
                developSettings = { WhiteBalance = "As Shot", Temperature = 4950, Tint = 12 },
            })
        end
        local tinted, exposed = rawPhoto("1"), rawPhoto("2")
        local _, Handler = setup({ photos = { tinted, exposed } })

        local reply = Handler.setDevelopSettingsBatch({
            photos = {
                { photo_id = "1", settings = { Tint = 9 } },
                { photo_id = "2", settings = { Exposure2012 = 0.5 } },
            },
        }, helper.requestContext())

        assert.are.same({
            { photo_id = "1", settings = { WhiteBalance = "Custom", Tint = 9 } },
            { photo_id = "2", settings = { Exposure2012 = 0.5 } },
        }, reply.data.results)
        assert.are.same({ "apply" }, tinted:getRawMetadata("__writes"))
        assert.are.same({ WhiteBalance = "Custom", Tint = 9 }, tinted:getRawMetadata("__appliedSettings"))
        assert.are.equal("As Shot", exposed:getDevelopSettings().WhiteBalance)
    end)

    it("never writes a photo the server refused, answering it with the server's reason", function()
        local one = helper.fakePhoto({ id = "1", path = "/1.jpg" })
        local two = helper.fakePhoto({ id = "2", path = "/2.jpg" })
        local _, Handler = setup({ photos = { one, two } })

        local reply = Handler.setDevelopSettingsBatch({
            photos = {
                { photo_id = "1", refused = "Refused before writing: GlowStyle needs Glow above 0" },
                { photo_id = "2", settings = { Exposure2012 = 0.5 } },
            },
        }, helper.requestContext())

        assert.is_nil(one:getRawMetadata("__appliedSettings"))
        assert.are.same(
            { { photo_id = "1", reason = "Refused before writing: GlowStyle needs Glow above 0" } },
            reply.failed
        )
        assert.are.same({ { photo_id = "2", settings = { Exposure2012 = 0.5 } } }, reply.data.results)
    end)

    it("starts a photo only while the time left covers its gate wait, the read-back and the reply", function()
        local clock = { now = 0 }
        local photos = {}
        for id = 1, 3 do
            local photo = helper.fakePhoto({ id = tostring(id), path = "/" .. id .. ".jpg" })
            local apply = photo.applyDevelopSettings
            photo.applyDevelopSettings = function(self, settings)
                clock.now = clock.now + 13
                return apply(self, settings)
            end
            photos[id] = photo
        end
        local _, Handler = setup({ photos = photos, date = { currentTime = function() return clock.now end } })

        local reply = Handler.setDevelopSettingsBatch({
            photos = {
                { photo_id = "1", settings = { Exposure2012 = 0.1 } },
                { photo_id = "2", settings = { Exposure2012 = 0.2 } },
                { photo_id = "3", settings = { Exposure2012 = 0.3 } },
            },
        }, helper.requestContext(45))

        assert.are.same({ "1", "2" }, { reply.data.results[1].photo_id, reply.data.results[2].photo_id })
        assert.are.same({ "3" }, reply.remaining)
    end)

    it("keeps the other photos' read-back when one photo's read raises, answering that one unknown", function()
        local photos = {}
        for id = 1, 3 do
            photos[id] = helper.fakePhoto({ id = tostring(id), path = "/" .. id .. ".jpg" })
        end
        local _, Handler = setup({ photos = photos })
        local get = photos[2].getDevelopSettings
        local reads = 0
        photos[2].getDevelopSettings = function(self)
            reads = reads + 1
            if reads > 1 then error("catalog read failed", 0) end
            return get(self)
        end

        local reply = Handler.setDevelopSettingsBatch({
            photos = {
                { photo_id = "1", settings = { Exposure2012 = 0.1 } },
                { photo_id = "2", settings = { Exposure2012 = 0.2 } },
                { photo_id = "3", settings = { Exposure2012 = 0.3 } },
            },
        }, helper.requestContext())

        assert.are.same({ "1", "3" }, { reply.data.results[1].photo_id, reply.data.results[2].photo_id })
        assert.are.equal("2", reply.unknown[1].photo_id)
        assert.matches("the read%-back failed: catalog read failed", reply.unknown[1].reason)
    end)
    it(
        "lens_profile_scales_warn_without_a_profile: keeps both writes and warns only for the photo with no profile",
        function()
            local resolved = helper.fakePhoto({
                id = "1",
                path = "/1.cr3",
                fileFormat = "RAW",
                developSettings = {
                    LensProfileEnable = 1,
                    LensProfileName = "Adobe (Canon RF 100-400mm F5.6-8 IS USM)",
                },
            })
            local unresolved = helper.fakePhoto({
                id = "2",
                path = "/2.arw",
                fileFormat = "RAW",
                developSettings = { LensProfileEnable = 1, LensProfileSetup = "Auto" },
            })
            local _, Handler = setup({ photos = { resolved, unresolved } })

            local reply = Handler.setDevelopSettingsBatch({
                photos = {
                    { photo_id = "1", settings = { LensProfileDistortionScale = 50 } },
                    { photo_id = "2", settings = { LensProfileDistortionScale = 200 } },
                },
            }, helper.requestContext())

            assert.are.same({ LensProfileDistortionScale = 50 }, resolved:getRawMetadata("__appliedSettings"))
            assert.are.same({ LensProfileDistortionScale = 200 }, unresolved:getRawMetadata("__appliedSettings"))
            assert.are.same({
                { photo_id = "1", settings = { LensProfileDistortionScale = 50 } },
                { photo_id = "2", settings = { LensProfileDistortionScale = 200 } },
            }, reply.data.results)
            assert.is_nil(reply.unknown)
            assert.is_nil(reply.failed)
            assert.are.equal(1, #reply.warnings)
            assert.matches("photo 2", reply.warnings[1])
            assert.matches("LensProfileDistortionScale", reply.warnings[1])
            assert.matches("no effect until a lens profile resolves", reply.warnings[1])
        end
    )
end)

describe("HandlerDevelop.setDevelopSettings", function()
    for _, case in ipairs({
        { relative = "crop", change = "crop", refuses = true },
        { relative = "crop", change = "mirror", refuses = true },
        { relative = "crop", change = "warp" },
        { change = "orientation", refuses = true },
        { relative = "photo", change = "size", refuses = true },
        { relative = "photo", change = "crop" },
        { relative = "photo", change = "warp" },
    }) do
        local mode = case.relative or "default"
        it("checks the " .. mode .. " crop basis inside the write gate after a change of " .. case.change, function()
            local meta = {
                id = "1",
                orientation = "AB",
                dimensions = { width = 1500, height = 1000 },
                developSettings = { CropLeft = 0.2, CropRight = 0.8 },
            }
            local photo = helper.fakePhoto(meta)
            local catalog, Handler = setup({ photos = { photo } })
            package.loaded["develop/HandlerCrop"] = nil
            local context = helper.requestContext()
            local plan = require("develop/HandlerCrop").plan({
                photo_id = "1",
                relative_to = case.relative,
                rectangle = { left = 0, top = 0, right = 0.4, bottom = 1 },
                angle = 0,
            }, helper.requestContext())
            local gate = catalog.withWriteAccessDo
            catalog.withWriteAccessDo = function(...)
                if case.change == "crop" then
                    meta.developSettings.CropLeft = 0.3
                elseif case.change == "mirror" then
                    meta.orientation = "BA"
                elseif case.change == "orientation" then
                    meta.orientation = "BC"
                    meta.dimensions = { width = 1000, height = 1500 }
                elseif case.change == "size" then
                    meta.dimensions = { width = 3000, height = 2000 }
                else
                    meta.developSettings.PerspectiveVertical = 12
                end
                return gate(...)
            end
            local function write()
                return Handler.setDevelopSettings({
                    photo_id = "1",
                    settings = plan.settings,
                    crop_basis = plan.crop_basis,
                }, context)
            end

            if case.refuses then
                assert.are.equal(
                    "the photo's crop or orientation changed while the call waited for the catalog; read the position from a fresh preview",
                    helper.failedOf(write)
                )
                assert.is_nil(photo:getRawMetadata("__appliedHistoryName"))
            else
                write()
                assert.are.equal("Set Develop Settings", photo:getRawMetadata("__appliedHistoryName"))
                if case.change == "warp" then
                    assert.are.equal(1, #context.warnings)
                    assert.matches("PerspectiveVertical 12", context.warnings[1], 1, true)
                else
                    assert.are.same(
                        { CropLeft = 0, CropTop = 0, CropRight = 0.4, CropBottom = 1, CropAngle = 0 },
                        photo:getRawMetadata("__appliedSettings")
                    )
                end
            end
        end)
    end

    it("names the history step", function()
        local photo = helper.fakePhoto({ id = "1" })
        local _, Handler = setup({ photos = { photo } })

        Handler.setDevelopSettings({ photo_id = "1", settings = { Exposure2012 = 0.5 } })

        assert.are.equal("Set Develop Settings", photo:getRawMetadata("__appliedHistoryName"))
        assert.is_nil(photo:getRawMetadata("__appliedFlattenAutoNow"))
    end)

    for _, case in ipairs({
        {
            what = "the catalog stays busy for the write",
            arrange = function(photo)
                return {
                    writeAccessAborts = function(title) return title == "Set Develop Settings" end,
                    reason = function() return helper.catalogBusy("Set Develop Settings") end,
                },
                    photo
            end,
        },
        {
            what = "the write raises after the baseline read in its gate",
            arrange = function(photo)
                photo.applyDevelopSettings = function() error("write interrupted", 0) end
                return { reason = function() return "write interrupted" end }, photo
            end,
        },
    }) do
        it("set_error_envelope: answers a call error with no effect when " .. case.what, function()
            local Reply = require "shared/Reply"
            local arranged, photo =
                case.arrange(helper.fakePhoto({ id = "1", path = "/a.jpg", developSettings = { Exposure2012 = 0 } }))
            local _, Handler = setup({ photos = { photo }, writeAccessAborts = arranged.writeAccessAborts })
            local context = helper.requestContext()

            local ok, value =
                pcall(Handler.setDevelopSettings, { photo_id = "1", settings = { Exposure2012 = 0.5 } }, context)
            local answer = Reply.outcome(ok, value, context)

            assert.is_false(ok)
            assert.is_nil(answer.result)
            assert.are.same({ error = arranged.reason(), effect = "none" }, answer)
        end)
    end

    it("resolves the photo OUTSIDE the write-access gate", function()
        local p = helper.fakePhoto({ id = "1", path = "/a.jpg" })
        local catalog, Handler = setup({ photos = { p } })

        Handler.setDevelopSettings({ photo_id = "1", settings = { Exposure2012 = 0.5 } })

        assert.is_false(catalog.getQueriedInsideWriteAccess())
    end)

    it("applies settings to the photo", function()
        local p = helper.fakePhoto({ id = "1", path = "/a.jpg" })
        local _, Handler = setup({ photos = { p } })

        local r = Handler.setDevelopSettings({
            photo_id = "1",
            settings = { Exposure2012 = 0.75, Contrast2012 = 15 },
        })

        assert.is_nil(r.problem)
        assert.are.same({ Exposure2012 = 0.75, Contrast2012 = 15 }, p.getRawMetadata(p, "__appliedSettings"))
    end)

    it("temperature_write_stores_custom_label: writes the label with the values in one write", function()
        local p = helper.fakePhoto({
            id = "1",
            path = "/a.cr2",
            fileFormat = "RAW",
            developSettings = { WhiteBalance = "As Shot", Temperature = 4950, Tint = 12 },
        })
        local _, Handler = setup({ photos = { p } })
        local requested = { Temperature = 5200, Tint = 9 }

        local r = Handler.setDevelopSettings({ photo_id = "1", settings = requested })

        local labelled = { WhiteBalance = "Custom", Temperature = 5200, Tint = 9 }
        assert.are.same({ photo_id = "1", settings = labelled }, r.data)
        assert.is_nil(r.problem)
        assert.is_nil(r.warnings)
        assert.is_nil(r.unknown)
        assert.are.same({ "apply" }, p:getRawMetadata("__writes"))
        assert.are.same(labelled, p:getRawMetadata("__appliedSettings"))
        assert.are.same(labelled, p:getDevelopSettings())
        assert.are.same({ Temperature = 5200, Tint = 9 }, requested)
    end)

    it("hdr_keys_are_written_and_read_back: stores HDREditMode, HDRMaxValue and every SDR key alone", function()
        local untouched = {
            Exposure2012 = 0.3,
            WhiteBalance = "As Shot",
            ExtendedToneCurvePV2012 = { 0, 0, 255, 255 },
        }
        local requested = {
            HDREditMode = 1,
            HDRMaxValue = 4.5,
            SDRBrightness = 40,
            SDRContrast = 30,
            SDRClarity = 20,
            SDRHighlights = -50,
            SDRShadows = 30,
            SDRWhites = -20,
            SDRBlend = 50,
        }
        local before = {
            HDREditMode = 0,
            HDRMaxValue = 2.3,
            SDRBrightness = 0,
            SDRContrast = 0,
            SDRClarity = 0,
            SDRHighlights = 0,
            SDRShadows = 0,
            SDRWhites = 0,
            SDRBlend = 0,
        }
        for key, value in pairs(untouched) do
            before[key] = value
        end
        local p = helper.fakePhoto({ id = "1", path = "/a.arw", fileFormat = "RAW", developSettings = before })
        local _, Handler = setup({ photos = { p } })

        local r = Handler.setDevelopSettings({ photo_id = "1", settings = requested }, helper.requestContext())

        assert.are.same({ photo_id = "1", settings = requested }, r.data)
        assert.is_nil(r.problem)
        assert.is_nil(r.warnings)
        assert.is_nil(r.unknown)
        assert.are.same(requested, p:getRawMetadata("__appliedSettings"))
        local expected = {}
        for key, value in pairs(untouched) do
            expected[key] = value
        end
        for key, value in pairs(requested) do
            expected[key] = value
        end
        assert.are.same(expected, p:getDevelopSettings())
    end)

    it("hdr_values_are_compared_exactly: a stored HDRMaxValue other than the request is adjusted", function()
        local p = helper.fakePhoto({
            id = "1",
            path = "/a.arw",
            fileFormat = "RAW",
            applyAlso = { HDRMaxValue = 2.35 },
            developSettings = { HDRMaxValue = 2.3 },
        })
        local _, Handler = setup({ photos = { p } })

        local r =
            Handler.setDevelopSettings({ photo_id = "1", settings = { HDRMaxValue = 2.345 } }, helper.requestContext())

        assert.are.same({ { photo_id = "1", key = "HDRMaxValue", requested = 2.345, stored = 2.35 } }, r.data.adjusted)
        assert.truthy(r.problem)
    end)

    it("hdr_off_names_removed_curves: names the extended curve keys Lightroom removed", function()
        local identity = { 0, 0, 255, 255 }
        local curves = {
            "ExtendedToneCurvePV2012",
            "ExtendedToneCurvePV2012Blue",
            "ExtendedToneCurvePV2012Green",
            "ExtendedToneCurvePV2012Red",
        }
        local before = { HDREditMode = 1, HDRMaxValue = 2.3 }
        for _, key in ipairs(curves) do
            before[key] = identity
        end
        local p = helper.fakePhoto({
            id = "1",
            path = "/a.arw",
            fileFormat = "RAW",
            applyClears = curves,
            developSettings = before,
        })
        local _, Handler = setup({ photos = { p } })

        local r =
            Handler.setDevelopSettings({ photo_id = "1", settings = { HDREditMode = 0 } }, helper.requestContext())

        assert.are.same({ HDREditMode = 0 }, r.data.settings)
        assert.are.same({ { photo_id = "1", keys = curves } }, r.data.removed)
        assert.are.same({
            "Lightroom removed " .. table.concat(curves, ", ") .. " from photo 1 on the switch of HDREditMode to 0",
        }, r.warnings)
        assert.is_nil(r.problem)
        assert.is_nil(r.unknown)
    end)

    it("hdr_off_names_nothing_without_curves: a photo without extended curves gets no removed list", function()
        local p = helper.fakePhoto({
            id = "1",
            path = "/a.arw",
            fileFormat = "RAW",
            developSettings = { HDREditMode = 1, HDRMaxValue = 2.3 },
        })
        local _, Handler = setup({ photos = { p } })

        local r =
            Handler.setDevelopSettings({ photo_id = "1", settings = { HDREditMode = 0 } }, helper.requestContext())

        assert.are.same({ photo_id = "1", settings = { HDREditMode = 0 } }, r.data)
        assert.is_nil(r.warnings)
    end)

    it("applies HSL settings to the photo", function()
        local p = helper.fakePhoto({ id = "2", path = "/a.jpg" })
        local _, Handler = setup({ photos = { p } })

        local r = Handler.setDevelopSettings({
            photo_id = "2",
            settings = {
                HueAdjustmentRed = -5,
                SaturationAdjustmentOrange = -20,
                LuminanceAdjustmentYellow = 12,
            },
        })

        assert.is_nil(r.problem)
        assert.are.same({
            HueAdjustmentRed = -5,
            SaturationAdjustmentOrange = -20,
            LuminanceAdjustmentYellow = 12,
        }, p.getRawMetadata(p, "__appliedSettings"))
    end)

    it("applies RGB composite and per-channel point curves", function()
        local p = helper.fakePhoto({ id = "1", path = "/a.jpg" })
        local _, Handler = setup({ photos = { p } })
        local composite = { 0, 0, 64, 48, 192, 210, 255, 255 }
        local red = { 0, 4, 128, 132, 255, 250 }

        local r = Handler.setDevelopSettings({
            photo_id = "1",
            settings = {
                ToneCurveName2012 = "Custom",
                ToneCurvePV2012 = composite,
                ToneCurvePV2012Red = red,
            },
        })

        assert.is_nil(r.problem)
        local applied = p.getRawMetadata(p, "__appliedSettings")
        assert.are.same(composite, applied.ToneCurvePV2012)
        assert.are.same(red, applied.ToneCurvePV2012Red)
    end)

    it("writes each point curve without an Extended field the photo does not hold", function()
        local p = helper.fakePhoto({ id = "1", path = "/a.jpg" })
        local _, Handler = setup({ photos = { p } })
        local composite = { 0, 0, 64, 48, 192, 210, 255, 255 }
        local blue = { 0, 4, 128, 132, 255, 250 }

        local r = Handler.setDevelopSettings({
            photo_id = "1",
            settings = { ToneCurvePV2012 = composite, ToneCurvePV2012Blue = blue },
        })

        assert.is_nil(r.problem)
        assert.are.same({
            ToneCurvePV2012 = composite,
            ToneCurvePV2012Blue = blue,
        }, p.getRawMetadata(p, "__appliedSettings"))
        assert.are.same(composite, r.data.settings.ToneCurvePV2012)
    end)

    it("writes a point curve with its Extended companion on a photo that holds the Extended field", function()
        local identity = { 0, 0, 255, 255 }
        local p = helper.fakePhoto({
            id = "1",
            path = "/a.jpg",
            developSettings = { ToneCurvePV2012Blue = identity, ExtendedToneCurvePV2012Blue = identity },
        })
        local _, Handler = setup({ photos = { p } })
        local composite = { 0, 0, 64, 48, 192, 210, 255, 255 }
        local blue = { 0, 4, 128, 132, 255, 250 }

        local r = Handler.setDevelopSettings({
            photo_id = "1",
            settings = { ToneCurvePV2012 = composite, ToneCurvePV2012Blue = blue },
        })

        assert.is_nil(r.problem)
        assert.are.same({
            ToneCurvePV2012 = composite,
            ToneCurvePV2012Blue = blue,
            ExtendedToneCurvePV2012Blue = blue,
        }, p.getRawMetadata(p, "__appliedSettings"))
        assert.are.same(blue, r.data.settings.ToneCurvePV2012Blue)
    end)

    for _, case in ipairs({
        { what = "a write that turns HDR on, on an SDR photo", held = {}, mode = 1, companion = true },
        {
            what = "a write that turns HDR on, on a photo that reads HDREditMode 0",
            held = { HDREditMode = 0 },
            mode = 1,
            companion = true,
        },
        {
            what = "a write of HDREditMode 1 on a photo that already reads it and holds no Extended curve yet",
            held = { HDREditMode = 1 },
            mode = 1,
            companion = true,
        },
        {
            what = "a curve alone on a photo that reads HDREditMode 1 and holds no Extended curve yet",
            held = { HDREditMode = 1 },
            companion = true,
        },
        {
            what = "a curve alone on a photo whose HDREditMode reads unavailable",
            held = { HDREditMode = -999999 },
            companion = true,
        },
        {
            what = "a write that turns HDR off, on a photo that reads HDREditMode 1",
            held = { HDREditMode = 1 },
            mode = 0,
            companion = false,
        },
    }) do
        it((case.companion and "writes" or "does not write") .. " the Extended companion for " .. case.what, function()
            local p = helper.fakePhoto({ id = "1", path = "/a.jpg", developSettings = case.held })
            local _, Handler = setup({ photos = { p } })
            local curve = { 0, 0, 64, 40, 192, 215, 255, 255 }

            local r = Handler.setDevelopSettings({
                photo_id = "1",
                settings = { HDREditMode = case.mode, ToneCurvePV2012 = curve },
            })

            assert.is_nil(r.problem)
            assert.are.same({
                HDREditMode = case.mode,
                ToneCurvePV2012 = curve,
                ExtendedToneCurvePV2012 = case.companion and curve or nil,
            }, p.getRawMetadata(p, "__appliedSettings"))
        end)
    end

    it("writes the Extended companion a photo gains before the setter's write gate", function()
        local identity = { 0, 0, 255, 255 }
        local p = helper.fakePhoto({ id = "1", path = "/a.jpg", developSettings = { ToneCurvePV2012 = identity } })
        local catalog, Handler = setup({ photos = { p } })
        local gate = catalog.withWriteAccessDo
        catalog.withWriteAccessDo = function(self, title, fn, ...)
            if title == "Set Develop Settings" then p:getDevelopSettings().ExtendedToneCurvePV2012 = identity end
            return gate(self, title, fn, ...)
        end
        local curve = { 0, 0, 64, 48, 192, 210, 255, 255 }

        local r = Handler.setDevelopSettings({ photo_id = "1", settings = { ToneCurvePV2012 = curve } })

        assert.is_nil(r.problem)
        assert.are.same(
            { ToneCurvePV2012 = curve, ExtendedToneCurvePV2012 = curve },
            p.getRawMetadata(p, "__appliedSettings")
        )
    end)

    it(
        "reads back a point curve from its Extended field first, so a curve Lightroom left in place is not reported done",
        function()
            local held = LONG_CURVE
            local p = helper.fakePhoto({
                id = "1",
                path = "/a.jpg",
                developSettings = { ToneCurvePV2012 = { 0, 0, 255, 255 }, ExtendedToneCurvePV2012 = held },
            })
            local apply = p.applyDevelopSettings
            p.applyDevelopSettings = function(self, settings, ...)
                local plain = {}
                for key, value in pairs(settings) do
                    if not key:find("^Extended") then plain[key] = value end
                end
                return apply(self, plain, ...)
            end
            local _, Handler = setup({ photos = { p } })

            local r = Handler.setDevelopSettings({
                photo_id = "1",
                settings = { ToneCurvePV2012 = { 0, 0, 128, 140, 255, 255 } },
            })

            assert.truthy(r.problem, "expected a read-back problem")
            assert.are.same(held, r.data.settings.ToneCurvePV2012)
        end
    )

    it(
        "lens_profile_scales_read_back: stores both scales on a photo with a resolved profile, with no warning",
        function()
            local p = helper.fakePhoto({
                id = "1",
                path = "/a.cr3",
                fileFormat = "RAW",
                developSettings = {
                    LensProfileEnable = 1,
                    LensProfileName = "Adobe (Canon RF 100-400mm F5.6-8 IS USM)",
                    LensProfileDistortionScale = 100,
                    LensProfileVignettingScale = 100,
                },
            })
            local _, Handler = setup({ photos = { p } })
            local scales = { LensProfileDistortionScale = 0, LensProfileVignettingScale = 200 }

            local r = Handler.setDevelopSettings({ photo_id = "1", settings = scales })

            assert.are.same(scales, p:getRawMetadata("__appliedSettings"))
            assert.are.same({ photo_id = "1", settings = scales }, r.data)
            assert.is_nil(r.problem)
            assert.is_nil(r.warnings)
            assert.is_nil(r.unknown)
        end
    )

    it("answers not_found when the photo is missing", function()
        local _, Handler = setup({ photos = {} })
        assert.are.equal(
            "missing",
            helper.notFoundOf(
                function() Handler.setDevelopSettings({ photo_id = "missing", settings = { Exposure2012 = 1 } }) end
            )
        )
    end)
end)

-- Develop module fake for applyDenoise: one active photo, an Enhance panel per photo.
-- Photo spec: id, denoise (current amount, or nil for none), enabled (false = Denoise
-- unavailable), panel (override the panel state, e.g. a stale one).
local function denoiseSetup(opts)
    local photos, panels, outside, unselectable, settingsOf = {}, {}, {}, {}, {}
    local clock = { now = 0 }
    local pendingSaves = {}
    local reads, pendingReset = {}, nil
    local active, calls
    local function landReset(photo)
        local settings = settingsOf[photo]
        if opts.resetStores then
            for key, value in pairs(opts.resetStores) do
                settings[key] = value
            end
            return
        end
        if opts.reset == "voided" then return end
        if opts.reset == "derived" then
            settings.UprightCenterNormX, settings.UprightPreview = 0.4813, true
            local masks = {}
            for index, entry in ipairs(settings.MaskGroupBasedCorrections or {}) do
                masks[index] = deepCopy(entry)
                masks[index].CorrectionMasks[1].MaskDigest = "recomputed"
            end
            settings.MaskGroupBasedCorrections = masks
            return
        end
        for key in pairs(settings) do
            settings[key] = nil
        end
    end
    local function storeDenoise(photo, amount)
        settingsOf[photo].FilterList = { Filters = { { Name = "Enhance", CompressedSettings = "d" .. amount } } }
    end
    local function saveDenoise(photo, amount)
        if opts.notSaved then return end
        if opts.savedAfter then
            pendingSaves[#pendingSaves + 1] = { photo = photo, amount = amount, at = clock.now + opts.savedAfter }
            return
        end
        storeDenoise(photo, amount)
    end
    for _, spec in ipairs(opts.photos) do
        local settings = {}
        for key, value in pairs(spec.settings or {}) do
            settings[key] = deepCopy(value)
        end
        local p = helper.fakePhoto({
            id = spec.id,
            path = "/" .. spec.id .. ".rw2",
            fileFormat = spec.fileFormat,
            developSettings = settings,
        })
        settingsOf[p] = settings
        p.getDevelopSettings = function()
            reads[#reads + 1] = { kind = "read", id = spec.id, at = clock.now }
            if opts.onRead then
                local switched = opts.onRead(spec.id, photos)
                if switched then active = switched end
            end
            if opts.nilAfterReset and calls.resetAt and calls.resetAt[spec.id] then return nil end
            if opts.nilRead and opts.nilRead[spec.id] then return nil end
            return deepCopy(settings)
        end
        if spec.denoise then
            settings.FilterList = { Filters = { { Name = "Enhance", CompressedSettings = "d" .. spec.denoise } } }
        end
        photos[#photos + 1] = p
        panels[p] = spec.panel
            or {
                denoiseEnabled = spec.enabled ~= false,
                denoiseState = spec.denoise ~= nil,
                denoiseAmount = spec.denoise or 50,
            }
        outside[p] = spec.outsideSource
        unselectable[p] = spec.unselectable
    end
    active = not opts.nothingSelected and photos[1] or nil
    local module = "library"
    local sources = { "folder" }
    local dropNextSelection = false
    local autoSelectPending = false
    calls = {
        selections = {},
        enhance = {},
        amounts = {},
        switched = 0,
        modules = {},
        sources = {},
        selectNone = 0,
    }
    local Handler
    local pendingAuto, pendingAutoWhiteBalance
    local controller = {
        resetAllDevelopAdjustments = function()
            if opts.resetError then error(opts.resetError) end
            calls.resets = calls.resets or {}
            calls.resets[#calls.resets + 1] = active.localIdentifier
            calls.resetAt = calls.resetAt or {}
            calls.resetAt[active.localIdentifier] = clock.now
            reads[#reads + 1] = { kind = "reset", id = active.localIdentifier, at = clock.now }
            pendingReset = { photo = active, at = clock.now + 2 }
            if opts.onReset then opts.onReset(clock) end
        end,
        getEnhancePanelState = function()
            if module ~= "develop" or opts.panelUnavailable == true then return nil end
            if active and (opts.panelUnavailable or {})[active.localIdentifier] then return nil end
            if not active then return { denoiseEnabled = false } end
            if opts.revertPanelError and #calls.amounts > 1 then error(opts.revertPanelError, 0) end
            -- Lightroom returns a fresh copy of the panel state on every call.
            local copy = {}
            for k, v in pairs(panels[active]) do
                copy[k] = v
            end
            return copy
        end,
        setEnhance = function(name, on, amount)
            if opts.enhanceError then error(opts.enhanceError) end
            calls.enhance[#calls.enhance + 1] = { id = active.localIdentifier, name = name, on = on, amount = amount }
            if opts.onEnhance then opts.onEnhance(Handler, clock) end
            if opts.enhanceIgnored then return end
            panels[active].denoiseState, panels[active].denoiseAmount = on and not opts.enhanceShowsOff, amount
            saveDenoise(active, amount)
        end,
        changeDenoiseAmount = function(amount)
            calls.amounts[#calls.amounts + 1] = { id = active.localIdentifier, amount = amount }
            local reverting = #calls.amounts > 1
            if not (reverting and opts.revertIgnored) then
                panels[active].denoiseAmount = amount
                if reverting and opts.revertShowsOff then panels[active].denoiseState = false end
                saveDenoise(active, amount)
            end
            if opts.switchAfterAmount then active = photos[2] end
            if reverting and opts.revertError then error(opts.revertError, 0) end
        end,
    }
    controller.setAutoTone = function()
        if opts.autoError then error(opts.autoError) end
        if opts.onAuto then opts.onAuto(Handler, clock) end
        if opts.autoDelay then
            pendingAuto = { photo = active, at = clock.now + opts.autoDelay }
        elseif not opts.autoUnchanged then
            settingsOf[active].Exposure2012 = 1.25
        end
        calls.autoTone = (calls.autoTone or 0) + 1
    end
    local function landAutoWhiteBalance(photo)
        for key, value in pairs(opts.autoWhiteBalance or { Temperature = 5200, Tint = 12 }) do
            settingsOf[photo][key] = value
        end
    end
    controller.setAutoWhiteBalance = function()
        if opts.autoWhiteBalanceDelay then
            pendingAutoWhiteBalance = { photo = active, at = clock.now + opts.autoWhiteBalanceDelay }
        elseif not opts.autoUnchanged then
            landAutoWhiteBalance(active)
        end
        calls.autoWhiteBalance = (calls.autoWhiteBalance or 0) + 1
    end
    for _, name in ipairs(opts.without or {}) do
        controller[name] = nil
    end
    local view = {
        getCurrentModuleName = function() return module end,
        switchToModule = function(name)
            if opts.stuckInModule and module == opts.stuckInModule then return end
            module = name
            calls.switched = calls.switched + 1
            calls.modules[#calls.modules + 1] = name
        end,
    }
    local tasks = {
        pcall = pcall,
        sleep = function(seconds)
            clock.now = clock.now + seconds
            if pendingReset and clock.now >= pendingReset.at then
                landReset(pendingReset.photo)
                pendingReset = nil
            end
            for index = #pendingSaves, 1, -1 do
                if clock.now >= pendingSaves[index].at then
                    storeDenoise(pendingSaves[index].photo, pendingSaves[index].amount)
                    table.remove(pendingSaves, index)
                end
            end
            if pendingAuto and clock.now >= pendingAuto.at then
                settingsOf[pendingAuto.photo].Exposure2012 = 1.25
                pendingAuto = nil
            end
            if pendingAutoWhiteBalance and clock.now >= pendingAutoWhiteBalance.at then
                landAutoWhiteBalance(pendingAutoWhiteBalance.photo)
                pendingAutoWhiteBalance = nil
            end
            if autoSelectPending then
                autoSelectPending = false
                active = photos[1]
            end
            if opts.onSleep then
                local photo = opts.onSleep(seconds, photos)
                if photo then active = photo end
            end
        end,
    }
    local selection = {
        selectNone = function()
            active = nil
            calls.selectNone = calls.selectNone + 1
        end,
    }
    local catalog
    catalog, Handler = setup({
        photos = photos,
        developController = controller,
        applicationView = view,
        tasks = tasks,
        date = { currentTime = function() return clock.now end },
        selection = selection,
    })
    local recordSelection = catalog.setSelectedPhotos
    catalog.setSelectedPhotos = function(self, photo, selected)
        recordSelection(self, photo, selected)
        if dropNextSelection then
            dropNextSelection = false
            return
        end
        if outside[photo] and sources[1] ~= catalog.kAllPhotos then return end
        if unselectable[photo] then return end
        active = photo
        calls.selections[#calls.selections + 1] = photo.localIdentifier
    end
    catalog.getTargetPhoto = function() return active end
    catalog.kAllPhotos = "all photographs"
    catalog.getActiveSources = function() return sources end
    catalog.setActiveSources = function(_, newSources)
        sources = newSources
        calls.sources[#calls.sources + 1] = newSources[1]
        dropNextSelection = opts.dropSelectionAfterSourceSwitch or false
        autoSelectPending = opts.autoSelectAfterSourceSwitch or false
    end
    calls.reads = reads
    return Handler, calls, photos, clock
end

local function statuses(reply)
    local found = {}
    for _, result in ipairs(reply.data and reply.data.results or {}) do
        found[#found + 1] = result.photo_id .. ":" .. result.status
    end
    return found
end

local function reasonsOf(items)
    local found = {}
    for _, item in ipairs(items or {}) do
        found[#found + 1] = item.photo_id .. ":" .. item.reason
    end
    return found
end

describe("HandlerDevelop.resetDevelopAdjustments", function()
    local EDITED = { Exposure2012 = 0.5 }
    local LANDING_SECONDS = 2.1
    local GRADIENT = { { CorrectionID = "G1", CorrectionMasks = { { What = "Mask/Gradient", MaskDigest = "a" } } } }
    local PREPARED = {
        CropLeft = 0.124764,
        CropAngle = 5,
        PerspectiveUpright = 1,
        UprightCenterNormX = 0.5,
        Contrast2012 = 20,
        Exposure2012 = 0.5,
        MaskGroupBasedCorrections = GRADIENT,
    }

    local function readsAfterReset(calls, id)
        local after, resetAt = {}, nil
        for _, event in ipairs(calls.reads) do
            if event.id == id and event.kind == "reset" then resetAt = event.at end
            if event.id == id and event.kind == "read" and resetAt then after[#after + 1] = event.at - resetAt end
        end
        return after
    end

    for _, case in ipairs({
        { "tone, crop, Upright and a mask", PREPARED },
        { "only an HSL slider", { SaturationAdjustmentBlue = -40 } },
        { "only masks", { MaskGroupBasedCorrections = GRADIENT } },
        { "only spots", { RetouchAreas = { { SpotType = "heal" } } } },
        { "only the camera profile", { CameraProfile = "Adobe Standard" } },
        {
            "only the profile Look",
            { Look = { Name = "Adobe Vivid", Amount = 1, UUID = "EA1DE074F188405965EEA2D7A5D3E3E9" } },
        },
        {
            "only an Enhance filter",
            { FilterList = { Filters = { { Name = "Enhance", CompressedSettings = "d50" } } } },
        },
    }) do
        it("answers reset once one read, after Lightroom lands a reset, shows a change to " .. case[1], function()
            local Handler, calls = denoiseSetup({ photos = { { id = "1", settings = case[2] } } })
            local reply = Handler.resetDevelopAdjustments({ photo_ids = { "1" } })
            assert.are.same({ "1:reset" }, statuses(reply))
            local after = readsAfterReset(calls, "1")
            assert.are.equal(1, #after)
            assert.is_true(after[1] > LANDING_SECONDS + 0.5, tostring(after[1]))
        end)
    end

    for _, case in ipairs({
        { "Lightroom never lands the reset", "voided", PREPARED },
        { "Lightroom changes only the Upright and mask data it derives", "derived", PREPARED },
        { "the photo has no edit a reset changes", nil, {} },
    }) do
        it("answers unknown, naming the reset as written, when " .. case[1], function()
            local Handler, calls = denoiseSetup({ photos = { { id = "1", settings = case[3] } }, reset = case[2] })
            local reply = Handler.resetDevelopAdjustments({ photo_ids = { "1" } })
            assert.is_nil(reply.data)
            assert.is_nil(reply.failed)
            assert.are.equal("1", reply.unknown[1].photo_id)
            for _, text in ipairs({
                "no edit",
                "the photo may have had nothing to reset",
                "read the photo before retrying",
                "written before this stopped: resetAllDevelopAdjustments",
            }) do
                assert.truthy(reply.unknown[1].reason:find(text, 1, true), reply.unknown[1].reason)
            end
            assert.are.equal(1, #readsAfterReset(calls, "1"))
        end)
    end

    for _, case in ipairs({ { -999999, 0 }, { 0, -999999 }, { -999999, -999999 } }) do
        it("requires an independent edit when resetting Exposure from " .. case[1] .. " to " .. case[2], function()
            for _, changed in ipairs({ false, true }) do
                local Handler = denoiseSetup({
                    photos = { { id = "1", settings = { Exposure2012 = case[1], Contrast2012 = 5 } } },
                    resetStores = { Exposure2012 = case[2], Contrast2012 = changed and 0 or 5 },
                })
                local reply = Handler.resetDevelopAdjustments({ photo_ids = { "1" } })
                if changed then
                    assert.are.same({ "1:reset" }, statuses(reply))
                else
                    assert.is_nil(reply.data)
                    assert.matches("Exposure2012", reply.unknown[1].reason)
                end
            end
        end)
    end

    for _, suffix in ipairs({ "", "Red", "Green", "Blue" }) do
        local key = "ExtendedToneCurvePV2012" .. suffix
        it("counts only a changed Extended-only curve on reset of " .. key, function()
            for _, changed in ipairs({ false, true }) do
                local Handler = denoiseSetup({
                    photos = { { id = "1", settings = { [key] = { 0, 0, 127, 92, 255, 255 } } } },
                    resetStores = { [key] = changed and { 0, 0, 255, 255 } or { 0, 0, 127, 92, 255, 255 } },
                })
                local reply = Handler.resetDevelopAdjustments({ photo_ids = { "1" } })
                if changed then
                    assert.are.same({ "1:reset" }, statuses(reply))
                else
                    assert.is_nil(reply.data)
                    assert.are.equal("1", reply.unknown[1].photo_id)
                end
            end
        end)
    end

    it("reset_ignores_as_shot_materialisation: answers unknown when only Temperature and Tint appeared", function()
        local Handler = denoiseSetup({
            photos = { { id = "1", settings = { WhiteBalance = "As Shot" } } },
            resetStores = { Temperature = 5750, Tint = 12 },
        })

        local reply = Handler.resetDevelopAdjustments({ photo_ids = { "1" } })

        assert.are.same({}, statuses(reply))
        assert.are.equal("1", reply.unknown[1].photo_id)
    end)

    it("materialised_value_from_develop_key_entry: counts any other key that appears as a change", function()
        local ResetHandler = denoiseSetup({
            photos = { { id = "1", settings = { WhiteBalance = "As Shot" } } },
            resetStores = { Sharpness = 40 },
        })
        assert.are.same({ "1:reset" }, statuses(ResetHandler.resetDevelopAdjustments({ photo_ids = { "1" } })))

        local source = helper.fakePhoto({
            id = "10",
            path = "/10.cr2",
            fileFormat = "RAW",
            developSettings = { Exposure2012 = 1 },
        })
        local target = helper.fakePhoto({
            id = "11",
            path = "/11.cr2",
            fileFormat = "RAW",
            developSettings = { WhiteBalance = "As Shot" },
            applyAlso = { Sharpness = 40 },
        })
        local _, CopyHandler = setup({ photos = { source, target } })

        local r = CopyHandler.copyDevelopSettings({
            source_photo_id = "10",
            photo_ids = { "11" },
            settings = { "Exposure2012" },
        })

        assert.truthy(r.unknown[1].reason:find("Sharpness (was absent, now 40)", 1, true), r.unknown[1].reason)
    end)

    it("answers unknown when Lightroom returns no saved settings after the reset", function()
        local Handler =
            denoiseSetup({ photos = { { id = "1", settings = PREPARED } }, reset = "voided", nilAfterReset = true })
        local reply = Handler.resetDevelopAdjustments({ photo_ids = { "1" } })
        assert.is_nil(reply.data)
        assert.are.equal("1", reply.unknown[1].photo_id)
        assert.truthy(
            reply.unknown[1].reason:find("written before this stopped: resetAllDevelopAdjustments", 1, true),
            reply.unknown[1].reason
        )
    end)

    it("resets each photo once, whether named by id or path, and lists unknown inputs as not_found", function()
        local Handler, calls =
            denoiseSetup({ photos = { { id = "1", settings = EDITED }, { id = "2", settings = EDITED } } })
        local reply = Handler.resetDevelopAdjustments({ photo_ids = { "1", "404", "1", "/2.rw2", "2" } })
        assert.are.same({ "1", "2" }, calls.resets)
        assert.are.same({ "1:reset", "2:reset" }, statuses(reply))
        assert.are.same({ "404" }, reply.not_found)
        assert.is_nil(reply.failed)
        assert.is_nil(reply.remaining)
        assert.are.equal("library", calls.modules[#calls.modules])
        assert.are.equal("1", calls.selections[#calls.selections])
    end)

    it("lists the unprocessed inputs as remaining when the request's budget runs out", function()
        local Handler, calls = denoiseSetup({
            photos = {
                { id = "1", settings = EDITED },
                { id = "2", settings = EDITED },
                { id = "3", settings = EDITED },
            },
            onReset = function(clock) clock.now = clock.now + 100 end,
        })
        local reply = Handler.resetDevelopAdjustments({ photo_ids = { "1", 2, "3" } }, helper.requestContext(150))
        assert.are.same({ "1" }, calls.resets)
        assert.are.same({ "1:reset" }, statuses(reply))
        assert.are.same({ 2, "3" }, reply.remaining)
    end)

    it("lists every input as remaining when the budget is spent before the first photo", function()
        local Handler, calls =
            denoiseSetup({ photos = { { id = "1", settings = EDITED }, { id = "2", settings = EDITED } } })
        local reply = Handler.resetDevelopAdjustments({ photo_ids = { "1", "2" } }, helper.requestContext(30))
        assert.is_nil(reply.data)
        assert.are.same({ "1", "2" }, reply.remaining)
        assert.is_nil(calls.resets)
        assert.are.equal(0, calls.switched)
    end)

    it("reports an error from the reset itself as an unknown outcome and restores the view", function()
        local Handler, calls =
            denoiseSetup({ photos = { { id = "1", settings = EDITED } }, resetError = "reset refused" })
        local reply = Handler.resetDevelopAdjustments({ photo_ids = { "1" } })
        assert.is_nil(reply.data)
        assert.are.equal("1", reply.unknown[1].photo_id)
        assert.matches("reset refused", reply.unknown[1].reason)
        assert.are.equal("library", calls.modules[#calls.modules])
    end)

    it("reports a photo Develop cannot select as failed and carries on", function()
        local Handler, calls = denoiseSetup({
            photos = {
                { id = "1", settings = EDITED },
                { id = "2", unselectable = true, settings = EDITED },
                { id = "3", settings = EDITED },
            },
        })
        local reply = Handler.resetDevelopAdjustments({ photo_ids = { "2", "3" } })
        assert.are.same({ "3" }, calls.resets)
        assert.are.same({ "3:reset" }, statuses(reply))
        assert.are.same({ "2:Could not open photo 2 in Develop" }, reasonsOf(reply.failed))
    end)

    it("reports progress that never decreases", function()
        local reports = {}
        local Handler = denoiseSetup({
            photos = {
                { id = "1", settings = EDITED },
                { id = "2", settings = EDITED },
                { id = "3", settings = EDITED },
            },
        })
        Handler.resetDevelopAdjustments(
            { photo_ids = { "1", "2", "3", "404" } },
            helper.requestContext(
                nil,
                { report = function(_, done, total) reports[#reports + 1] = { done, total } end }
            )
        )
        assert.are.same({ { 0, 3 }, { 1, 3 }, { 2, 3 }, { 3, 3 } }, reports)
    end)

    it("warns when it cannot put the user's module back", function()
        local Handler = denoiseSetup({ photos = { { id = "1", settings = EDITED } }, stuckInModule = "develop" })
        local context = helper.requestContext(nil, { title = "reset_develop_adjustments" })
        local reply = Handler.resetDevelopAdjustments({ photo_ids = { "1" } }, context)
        assert.are.same({ "1:reset" }, statuses(reply))
        assert.are.same(
            { "reset_develop_adjustments could not restore the view: the library module was not reopened" },
            context.warnings
        )
    end)

    it("lists all inputs as remaining when canceled before opening Develop", function()
        local Handler, calls = denoiseSetup({ photos = { { id = "1", settings = EDITED } } })
        local reply = Handler.resetDevelopAdjustments(
            { photo_ids = { "1" } },
            helper.requestContext(nil, { isCanceled = function() return true end })
        )
        assert.are.same({ "1" }, reply.remaining)
        assert.is_nil(calls.resets)
        assert.are.equal(0, calls.switched)
    end)
end)

describe("HandlerDevelop.applyDenoise", function()
    it("fails a photo whose saved settings Lightroom does not return, before any Denoise, and goes on", function()
        local Handler, calls = denoiseSetup({ photos = { { id = "1" }, { id = "2" } }, nilRead = { ["2"] = true } })

        local r = Handler.applyDenoise({ photo_ids = { "1", "2" }, amount = 45 }, helper.requestContext())

        assert.are.same({ "1:applied" }, statuses(r))
        assert.are.same({ "2:Lightroom returned no saved settings for photo 2" }, reasonsOf(r.failed))
        assert.are.same({ { id = "1", name = "denoise", on = true, amount = 45 } }, calls.enhance)
    end)

    it("cancel keeps completed denoise and restores the module and selection", function()
        local Handler, calls = denoiseSetup({ photos = { { id = "1" }, { id = "2" }, { id = "3" } } })
        local context = helper.requestContext(nil, { isCanceled = function() return #calls.enhance >= 1 end })

        local r = Handler.applyDenoise({ photo_ids = { "1", "2", "3" }, amount = 45 }, context)

        assert.are.same({ "1:applied" }, statuses(r))
        assert.are.same({ "2", "3" }, r.remaining)
        assert.are.same({ { id = "1", name = "denoise", on = true, amount = 45 } }, calls.enhance)
        assert.are.same({ "develop", "library" }, calls.modules)
    end)

    it("switches to Develop and applies Denoise one active photo at a time", function()
        local Handler, calls = denoiseSetup({ photos = { { id = "1" }, { id = "2" } } })
        local context = helper.requestContext()

        local r = Handler.applyDenoise({ photo_ids = { "1", "2" }, amount = 45 }, context)

        assert.are.same({ "1:applied", "2:applied" }, statuses(r))
        assert.truthy(context.warnings[1]:find("Activity Center", 1, true))
        assert.are.same({ "develop", "library" }, calls.modules)
        assert.are.same({
            { id = "1", name = "denoise", on = true, amount = 45 },
            { id = "2", name = "denoise", on = true, amount = 45 },
        }, calls.enhance)
        assert.is_nil(r.remaining)
    end)

    it("rejects a second call while one is running and accepts calls afterwards", function()
        local nested
        local Handler, calls = denoiseSetup({
            photos = { { id = "1" }, { id = "2" } },
            onEnhance = function(handler)
                if nested == nil then
                    nested = helper.failedOf(function() handler.applyDenoise({ photo_ids = { "2" }, amount = 70 }) end)
                end
            end,
        })

        local r = Handler.applyDenoise({ photo_ids = { "1" }, amount = 30 })

        assert.are.same({ "1:applied" }, statuses(r))
        assert.truthy(nested:find("already running", 1, true))
        assert.are.same({ { id = "1", name = "denoise", on = true, amount = 30 } }, calls.enhance)
        assert.are.same({ "2:applied" }, statuses(Handler.applyDenoise({ photo_ids = { "2" }, amount = 70 })))
    end)

    for _, case in ipairs({
        { panel = "never shows", opts = { enhanceIgnored = true } },
        { panel = "shows with Denoise off", opts = { enhanceShowsOff = true } },
    }) do
        it("reports an apply the panel " .. case.panel .. " as an unknown outcome", function()
            case.opts.photos = { { id = "1" } }
            local Handler = denoiseSetup(case.opts)

            local r = Handler.applyDenoise({ photo_ids = { "1" }, amount = 30 })

            assert.is_nil(r.data)
            assert.truthy(r.unknown[1].reason:find("did not show the new amount", 1, true))
        end)
    end

    it(
        "answers unknown for a change Lightroom shows but never saves, naming the amount writes even once the panel"
            .. " shows the previous amount again",
        function()
            local Handler, calls =
                denoiseSetup({ photos = { { id = "1" }, { id = "2", denoise = 40 } }, notSaved = true })

            local r = Handler.applyDenoise({ photo_ids = { "1", "2" }, amount = 60 })

            assert.is_nil(r.data)
            assert.is_nil(r.failed)
            assert.are.equal("1", r.unknown[1].photo_id)
            assert.truthy(r.unknown[1].reason:find("Denoise state", 1, true))
            assert.are.equal("2", r.unknown[2].photo_id)
            for _, text in ipairs({
                "the panel shows the previous amount 40 again",
                "Denoise state",
                "written before this stopped: changeDenoiseAmount",
            }) do
                assert.truthy(r.unknown[2].reason:find(text, 1, true), r.unknown[2].reason)
            end
            assert.are.same({ { id = "2", amount = 60 }, { id = "2", amount = 40 } }, calls.amounts)
        end
    )

    it("reports a Denoise change whose save lands after the timeout as unknown, not failed", function()
        local Handler = denoiseSetup({ photos = { { id = "2", denoise = 40 } }, savedAfter = 6 })

        local r = Handler.applyDenoise({ photo_ids = { "2" }, amount = 60 })

        assert.is_nil(r.failed)
        assert.are.equal("2", r.unknown[1].photo_id)
        assert.truthy(r.unknown[1].reason:find("Denoise state", 1, true))
    end)

    for _, case in ipairs({
        {
            when = "names a failed revert when the panel does not show the previous amount",
            opts = { revertIgnored = true, revertError = "panel busy" },
            named = { "panel busy" },
        },
        {
            when = "omits the revert error when the panel shows the previous amount",
            opts = { revertError = "panel busy" },
            confirmed = true,
        },
        {
            when = "names both errors when the revert and the panel read raise",
            opts = { revertError = "rollback amount rejected", revertPanelError = "panel read unavailable" },
            named = { "rollback amount rejected", "panel read unavailable" },
        },
        {
            when = "names the panel error after a successful revert command",
            opts = { revertPanelError = "panel read unavailable" },
            named = { "panel read unavailable" },
        },
    }) do
        it("denoise_rollback_keeps_its_error: " .. case.when, function()
            local opts = { photos = { { id = "2", denoise = 40 } }, notSaved = true }
            for key, value in pairs(case.opts) do
                opts[key] = value
            end
            local Handler = denoiseSetup(opts)

            local r = Handler.applyDenoise({ photo_ids = { "2" }, amount = 60 })

            assert.is_nil(r.failed)
            assert.are.equal("2", r.unknown[1].photo_id)
            local reason = r.unknown[1].reason
            assert.truthy(reason:find("did not confirm saving the Denoise change", 1, true), reason)
            assert.truthy(reason:find("written before this stopped: changeDenoiseAmount", 1, true), reason)
            for _, text in ipairs(case.named or { "panel busy" }) do
                assert.are.equal(case.named ~= nil, reason:find(text, 1, true) ~= nil, reason)
            end
            assert.are.equal(
                case.confirmed == true,
                reason:find("the previous amount 40 again", 1, true) ~= nil,
                reason
            )
        end)
    end

    it("stops when the request's budget runs out and lists the inputs it did not reach", function()
        local Handler = denoiseSetup({
            photos = { { id = "1" }, { id = "2" }, { id = "3" }, { id = "4" } },
            onEnhance = function(_, clock) clock.now = clock.now + 100 end,
        })

        local r =
            Handler.applyDenoise({ photo_ids = { "1", "2", "3", "4", "404" }, amount = 30 }, helper.requestContext(300))

        assert.are.same({ "1:applied", "2:applied", "3:applied" }, statuses(r))
        assert.are.same({ "4" }, r.remaining)
        assert.are.same({ "404" }, r.not_found)
    end)

    it("selects a photo outside the current source through All Photographs, then restores the view", function()
        local Handler, calls = denoiseSetup({
            photos = { { id = "1" }, { id = "2", outsideSource = true }, { id = "3", outsideSource = true } },
            dropSelectionAfterSourceSwitch = true,
        })

        local r = Handler.applyDenoise({ photo_ids = { "2", "3" }, amount = 30 })

        assert.are.same({ "2:applied", "3:applied" }, statuses(r))
        assert.are.same({ "all photographs", "folder" }, calls.sources)
        assert.are.same({ "2", "3", "1" }, calls.selections)
        assert.are.same({ "develop", "library" }, calls.modules)
    end)

    it("clears the selection again when nothing was selected", function()
        local Handler, calls = denoiseSetup({ photos = { { id = "1" } }, nothingSelected = true })

        assert.are.same({ "1:applied" }, statuses(Handler.applyDenoise({ photo_ids = { "1" }, amount = 30 })))
        assert.are.equal(1, calls.selectNone)
    end)

    it("clears the selection again after Lightroom auto-selects a photo in the restored source", function()
        local Handler, calls = denoiseSetup({
            photos = { { id = "1" }, { id = "2", outsideSource = true } },
            nothingSelected = true,
            autoSelectAfterSourceSwitch = true,
        })

        assert.are.same({ "2:applied" }, statuses(Handler.applyDenoise({ photo_ids = { "2" }, amount = 30 })))
        assert.are.same({ "all photographs", "folder" }, calls.sources)
        assert.are.equal(2, calls.selectNone)
    end)

    it(
        "fails each photo without effect, restores the view and releases the run when the panel is unavailable",
        function()
            local Handler, calls = denoiseSetup({ photos = { { id = "1" } }, panelUnavailable = true })

            local reply = Handler.applyDenoise({ photo_ids = { "1" }, amount = 30 })

            assert.is_nil(reply.data)
            assert.are.same({ { photo_id = "1", reason = "Develop panel state unavailable" } }, reply.failed)
            assert.are.same({ "develop", "library" }, calls.modules)
            assert.are.same(
                { { photo_id = "1", reason = "Develop panel state unavailable" } },
                Handler.applyDenoise({ photo_ids = { "1" }, amount = 30 }).failed
            )
        end
    )

    it("denoise_opens_each_target_first: one photo's missing panel leaves the next photo applied", function()
        local Handler = denoiseSetup({
            photos = { { id = "1" }, { id = "2" }, { id = "3" } },
            panelUnavailable = { ["2"] = true },
        })

        local reply = Handler.applyDenoise({ photo_ids = { "2", "3" }, amount = 30 })

        assert.are.same({ "3:applied" }, statuses(reply))
        assert.are.equal("2", reply.failed[1].photo_id)
        assert.are.equal(1, #reply.failed)
    end)

    it("refuses on a Lightroom without the Enhance panel calls before touching Develop", function()
        local Handler, calls = denoiseSetup({ photos = { { id = "1" } }, without = { "changeDenoiseAmount" } })

        local err = helper.failedOf(function() Handler.applyDenoise({ photo_ids = { "1" }, amount = 30 }) end)

        assert.truthy(err:find("needs LrDevelopController.changeDenoiseAmount", 1, true))
        assert.are.equal(0, calls.switched)
    end)

    it("puts the user's selection back unless restore_selection is false", function()
        local Handler, calls = denoiseSetup({ photos = { { id = "1" }, { id = "2" } } })
        Handler.applyDenoise({ photo_ids = { "2" }, amount = 30 })
        assert.are.same({ "2", "1" }, calls.selections)

        local Handler2, calls2 = denoiseSetup({ photos = { { id = "1" }, { id = "2" } } })
        Handler2.applyDenoise({ photo_ids = { "2" }, amount = 30, restore_selection = false })
        assert.are.same({ "2" }, calls2.selections)
    end)

    it("leaves photos at the amount alone and changes a different amount", function()
        local Handler, calls = denoiseSetup({ photos = { { id = "1", denoise = 30 }, { id = "2", denoise = 50 } } })

        local r = Handler.applyDenoise({ photo_ids = { "1", "2" }, amount = 30 })

        assert.are.same({ "1:unchanged", "2:amount_changed" }, statuses(r))
        assert.are.equal(50, r.data.results[2].previous_amount)
        assert.are.same({ { id = "2", amount = 30 } }, calls.amounts)
        assert.are.same({}, calls.enhance)
    end)

    it("refuses, sending nothing, while the panel disagrees with the photo's saved Enhance filter", function()
        local stale = { denoiseEnabled = true, denoiseState = true, denoiseAmount = 30 }
        local Handler, calls = denoiseSetup({ photos = { { id = "1", panel = stale } } })

        local r = Handler.applyDenoise({ photo_ids = { "1" }, amount = 30 })

        assert.are.same({ "1:Lightroom's Enhance panel did not settle on photo 1 within 12 s" }, reasonsOf(r.failed))
        assert.are.same({}, calls.enhance)
    end)

    it("refuses photos Denoise does not support and lists missing photos as not_found", function()
        local Handler, calls = denoiseSetup({ photos = { { id = "1", enabled = false } } })

        local r = Handler.applyDenoise({ photo_ids = { "1", "404" }, amount = 40 })

        assert.are.same({ "1:Denoise is not available for this photo" }, reasonsOf(r.failed))
        assert.are.same({ "404" }, r.not_found)
        assert.are.same({}, calls.enhance)
    end)

    it("reports a Develop error per photo as an unknown outcome and carries on", function()
        local Handler = denoiseSetup({ photos = { { id = "1" }, { id = "2" } }, enhanceError = "panel busy" })

        local r = Handler.applyDenoise({ photo_ids = { "1", "2" }, amount = 45 })

        assert.are.equal(2, #r.unknown)
        assert.truthy(r.unknown[1].reason:find("panel busy", 1, true))
    end)
end)

local function processVersionSetup(opts)
    opts = opts or {}
    local photos = {
        helper.fakePhoto({ id = "1", path = "/1.raw", developSettings = opts.settings1 }),
        helper.fakePhoto({ id = "2", path = "/2.raw", developSettings = opts.settings2 }),
    }
    local active, selected, module, sources = photos[1], { photos[1] }, "library", { "folder" }
    local versions, calls, now = { [photos[1]] = opts.version1 or "Version 5", [photos[2]] = "Version 6" }, {}, 0
    local catalog, Handler = setup({
        photos = photos,
        applicationView = {
            getCurrentModuleName = function() return module end,
            switchToModule = function(name) module = name end,
        },
        developController = {
            getProcessVersion = function()
                local version = versions[active]
                if opts.switchAfterVersionRead then active = photos[2] end
                return version
            end,
            setProcessVersion = function(version)
                calls[#calls + 1] = active.localIdentifier
                if not opts.ignored then versions[active] = version end
                if opts.switchAfterWrite then active = photos[2] end
                now = now + (opts.cost or 0)
            end,
        },
        date = { currentTime = function() return now end },
        tasks = {
            pcall = pcall,
            sleep = function(seconds)
                now = now + seconds
                if opts.switchAfterWrite then active = photos[1] end
            end,
        },
    })
    catalog.getTargetPhoto = function() return active end
    catalog.getTargetPhotos = function() return selected end
    catalog.getActiveSources = function() return sources end
    catalog.setActiveSources = function(_, value) sources = value end
    catalog.setSelectedPhotos = function(_, photo, selection)
        active, selected = photo, selection
    end
    return Handler, calls, function() return module, active.localIdentifier, sources[1] end
end

describe("HandlerDevelop's controller writes", function()
    local function switchOnRead(id, photos)
        if id == "1" then return photos[2] end
    end

    for _, case in ipairs({
        {
            refused = "setEnhance",
            caughtBefore = "the result was read back",
            run = function()
                local Handler, calls = denoiseSetup({ photos = { { id = "1" }, { id = "2" } }, onRead = switchOnRead })
                return Handler.applyDenoise({ photo_ids = { "1" }, amount = 30 }), calls.enhance
            end,
        },
        {
            refused = "changeDenoiseAmount",
            caughtBefore = "the result was read back",
            run = function()
                local Handler, calls = denoiseSetup({
                    photos = { { id = "1", denoise = 40 }, { id = "2", denoise = 40 } },
                    onRead = switchOnRead,
                })
                return Handler.applyDenoise({ photo_ids = { "1" }, amount = 60 }), calls.amounts
            end,
        },
        {
            refused = "setProcessVersion",
            run = function()
                local Handler, calls = processVersionSetup({ switchAfterVersionRead = true })
                return Handler.setProcessVersion({ photo_ids = { "1" }, version = "Version 6" }), calls
            end,
        },
        {
            refused = "resetAllDevelopAdjustments",
            run = function()
                local edited = { Exposure2012 = 0.5 }
                local Handler, calls = denoiseSetup({
                    photos = { { id = "1", settings = edited }, { id = "2", settings = edited } },
                    onRead = switchOnRead,
                })
                return Handler.resetDevelopAdjustments({ photo_ids = { "1" } }), calls.resets or {}
            end,
        },
    }) do
        it(
            "controller_writes_share_one_refusal: "
                .. case.refused
                .. " is refused and nothing is written once another photo is active",
            function()
                local reply, written = case.run()

                assert.are.same({}, written)
                assert.is_nil(reply.data)
                assert.is_nil(reply.unknown)
                assert.are.same(
                    { "1:another photo became active before " .. (case.caughtBefore or case.refused) },
                    reasonsOf(reply.failed)
                )
            end
        )
    end

    for _, case in ipairs({
        {
            during = "its photo opens",
            switchesAt = function(seconds) return seconds == 0.5 end,
            reason = "Another photo became active in Develop while opening photo 1",
        },
        {
            during = "the panel is polled",
            switchesAt = function(seconds, opened) return opened and seconds ~= 0.5 end,
            reason = "another photo became active before the result was read back",
        },
    }) do
        it("denoise_panel_is_read_from_its_own_photo: writes nothing after a switch while " .. case.during, function()
            local opened, switched = false, false
            local Handler, calls = denoiseSetup({
                photos = {
                    { id = "1", denoise = 40, panel = { denoiseEnabled = false } },
                    { id = "2", denoise = 60 },
                },
                onSleep = function(seconds, photos)
                    local switch = not switched and case.switchesAt(seconds, opened)
                    opened = opened or seconds == 0.5
                    if switch then
                        switched = true
                        return photos[2]
                    end
                end,
            })

            local reply = Handler.applyDenoise({ photo_ids = { "1" }, amount = 60 })

            assert.is_true(switched)
            assert.is_nil(reply.data)
            assert.is_nil(reply.unknown)
            assert.are.same({ "1:" .. case.reason }, reasonsOf(reply.failed))
            assert.are.same({}, calls.amounts)
            assert.are.same({}, calls.enhance)
        end)
    end

    it("leaves an unsaved Denoise change alone, without calling it reverted, once another photo is active", function()
        local Handler, calls
        Handler, calls = denoiseSetup({
            photos = { { id = "1", denoise = 40 }, { id = "2", denoise = 40 } },
            notSaved = true,
            onSleep = function(_, photos)
                if #calls.amounts > 0 then return photos[2] end
            end,
        })

        local reply = Handler.applyDenoise({ photo_ids = { "1" }, amount = 60 })

        assert.are.same({ { id = "1", amount = 60 } }, calls.amounts)
        local reason = reply.unknown[1].reason
        assert.are.equal("1", reply.unknown[1].photo_id)
        for _, text in ipairs({
            "did not confirm saving the Denoise change",
            "read this photo's Denoise state",
            "written before this stopped: changeDenoiseAmount",
        }) do
            assert.truthy(reason:find(text, 1, true), reason)
        end
        assert.is_nil(reason:find("previous amount", 1, true), reason)
        assert.is_nil(reason:find("reading the panel", 1, true), reason)
    end)

    it("denoise_switch_during_confirmation_starts_no_recovery: not even once its own photo is active again", function()
        local Handler, calls
        Handler, calls = denoiseSetup({
            photos = { { id = "1", denoise = 40 }, { id = "2", denoise = 40 } },
            notSaved = true,
            switchAfterAmount = true,
            onSleep = function(_, photos)
                if #calls.amounts > 0 then return photos[1] end
            end,
        })

        local reply = Handler.applyDenoise({ photo_ids = { "1" }, amount = 60 })

        assert.are.same({ { id = "1", amount = 60 } }, calls.amounts)
        assert.is_nil(reply.data)
        assert.is_nil(reply.failed)
        local reason = reply.unknown[1].reason
        assert.truthy(reason:find("another photo became active", 1, true), reason)
        assert.truthy(reason:find("written before this stopped: changeDenoiseAmount", 1, true), reason)
    end)

    it("reports the previous amount a revert shows even while the panel shows Denoise off", function()
        local Handler, calls =
            denoiseSetup({ photos = { { id = "1", denoise = 40 } }, notSaved = true, revertShowsOff = true })

        local reply = Handler.applyDenoise({ photo_ids = { "1" }, amount = 60 })

        assert.are.same({ { id = "1", amount = 60 }, { id = "1", amount = 40 } }, calls.amounts)
        local reason = reply.unknown[1].reason
        assert.truthy(reason:find("previous amount 40", 1, true), reason)
    end)

    it("does not confirm a process version after a switch, even once its own photo is active again", function()
        local Handler, calls = processVersionSetup({ switchAfterWrite = true })

        local reply = Handler.setProcessVersion({ photo_ids = { "1" }, version = "Version 6" })

        assert.are.same({ "1" }, calls)
        assert.is_nil(reply.data)
        assert.is_nil(reply.failed)
        local reason = reply.unknown[1].reason
        assert.truthy(reason:find("another photo became active", 1, true), reason)
        assert.truthy(reason:find("written before this stopped: setProcessVersion", 1, true), reason)
    end)
end)

describe("HandlerDevelop.applyDenoise on a Lightroom without the Denoise functions", function()
    it("refuses, naming the missing function as outside the SDK", function()
        local Handler = denoiseSetup({ photos = { { id = "1" } }, without = { "getEnhancePanelState" } })

        assert.are.equal(
            "apply_denoise needs LrDevelopController.getEnhancePanelState, a function this Lightroom does not offer",
            helper.failedOf(function() Handler.applyDenoise({ photo_ids = { "1" }, amount = 30 }) end)
        )
    end)
end)

describe("HandlerDevelop.setProcessVersion", function()
    it("reports previous and actual versions and leaves unchanged photos alone", function()
        local Handler, calls, view = processVersionSetup()
        local reply =
            Handler.setProcessVersion({ photo_ids = { "1", "2", "/1.raw", "missing" }, version = "Version 6" })
        assert.are.same({ "1" }, calls)
        assert.are.same({ "1:changed", "2:unchanged" }, statuses(reply))
        assert.are.equal("Version 5", reply.data.results[1].previous_version)
        assert.are.equal("Version 6", reply.data.results[1].new_version)
        assert.are.same({ "missing" }, reply.not_found)
        assert.is_nil(reply.failed)
        local module, active, source = view()
        assert.are.equal("library", module)
        assert.are.equal("1", active)
        assert.are.equal("folder", source)
    end)

    it("refuses masked-photo downgrades as failed before any setter call", function()
        local Handler, calls, view =
            processVersionSetup({ settings2 = { MaskGroupBasedCorrections = { { CorrectionMasks = {} } } } })
        local reply = Handler.setProcessVersion({ photo_ids = { "2" }, version = "Version 5" })
        assert.is_nil(reply.data)
        assert.are.equal("2", reply.failed[1].photo_id)
        assert.truthy(reply.failed[1].reason:find("downgrades are refused", 1, true))
        assert.are.equal(0, #calls)
        assert.are.equal("library", view())
    end)

    it("still upgrades masked photos and downgrades photos without masks", function()
        local Handler, calls = processVersionSetup({ settings1 = { MaskGroupBasedCorrections = { {} } } })
        assert.are.same(
            { "1:changed" },
            statuses(Handler.setProcessVersion({ photo_ids = { "1" }, version = "Version 6" }))
        )
        assert.are.same(
            { "2:changed" },
            statuses(Handler.setProcessVersion({ photo_ids = { "2" }, version = "Version 4" }))
        )
        assert.are.same({ "1", "2" }, calls)
    end)

    it("continues an unmasked batch after refusing a masked downgrade", function()
        local Handler, calls = processVersionSetup({ settings2 = { MaskGroupBasedCorrections = { {} } } })
        local reply = Handler.setProcessVersion({ photo_ids = { "2", "1" }, version = "Version 4" })
        assert.are.equal(1, #reply.failed)
        assert.are.same({ "1:changed" }, statuses(reply))
        assert.are.same({ "1" }, calls)
    end)

    it("retains completed changes and lists remaining inputs when the request's budget runs out", function()
        local Handler = processVersionSetup({ cost = 100 })
        local reply =
            Handler.setProcessVersion({ photo_ids = { "1", "2" }, version = "Version 6" }, helper.requestContext(120))
        assert.are.same({ "1:changed" }, statuses(reply))
        assert.are.same({ "2" }, reply.remaining)
    end)

    it("cancellation lists all unvisited inputs as remaining", function()
        local Handler, calls = processVersionSetup()
        local reply = Handler.setProcessVersion(
            { photo_ids = { "1", "2" }, version = "Version 6" },
            helper.requestContext(nil, { isCanceled = function() return true end })
        )
        assert.are.same({ "1", "2" }, reply.remaining)
        assert.are.equal(0, #calls)
    end)

    it(
        "reports an unconfirmed change as an unknown outcome naming the version read back, and restores the view",
        function()
            local Handler, _, view = processVersionSetup({ ignored = true })
            local reply = Handler.setProcessVersion({ photo_ids = { "1" }, version = "Version 6" })
            assert.is_nil(reply.data)
            assert.are.equal("1", reply.unknown[1].photo_id)
            assert.truthy(reply.unknown[1].reason:find("did not confirm", 1, true))
            assert.truthy(reply.unknown[1].reason:find("Version 5", 1, true))
            assert.are.equal("library", view())
        end
    )
end)

describe("HandlerDevelop.setProcessVersion over the contract's process versions", function()
    local contract
    before_each(function()
        contract = require "Contract"
        package.loaded.Contract = setmetatable({
            PROCESS_VERSIONS = {
                "Version 1",
                "Version 2",
                "Version 3",
                "Version 4",
                "Version 5",
                "Version 6",
                "Version 7",
            },
        }, { __index = contract })
    end)
    after_each(function() package.loaded.Contract = contract end)

    it("leaves a photo already on a version the contract adds unchanged", function()
        local Handler, calls = processVersionSetup({ version1 = "Version 7" })
        local reply = Handler.setProcessVersion({ photo_ids = { "1" }, version = "Version 7" })
        assert.is_nil(reply.failed and reply.failed[1].reason)
        assert.are.same({ "1:unchanged" }, statuses(reply))
        assert.are.equal(0, #calls)
    end)

    it("ranks a version the contract adds above the ones before it", function()
        local Handler, calls = processVersionSetup({
            version1 = "Version 7",
            settings1 = { MaskGroupBasedCorrections = { { CorrectionMasks = {} } } },
        })
        local reply = Handler.setProcessVersion({ photo_ids = { "1" }, version = "Version 6" })
        assert.matches("downgrades are refused", reply.failed[1].reason, 1, true)
        assert.are.equal(0, #calls)
    end)
end)

describe("HandlerDevelop.applyAutoAdjustments", function()
    it("applies requested operations and restores the module and selected photo", function()
        local Handler, calls = denoiseSetup({ photos = { { id = "1" }, { id = "2" } } })
        local reply = Handler.applyAutoAdjustments({ photo_ids = { "2", "1" }, tone = true, white_balance = true })
        assert.are.same({ "2:applied", "1:applied" }, statuses(reply))
        assert.are.equal(2, calls.autoTone)
        assert.are.equal(2, calls.autoWhiteBalance)
        assert.are.same({ "develop", "library" }, calls.modules)
        assert.are.equal("1", calls.selections[#calls.selections])
    end)

    it("logs_the_auto_phases: opening each photo, each settle wait and the view restore", function()
        local phases = helper.capturePhases(finally)
        local Handler = denoiseSetup({ photos = { { id = "1" } } })

        Handler.applyAutoAdjustments({ photo_ids = { "1" }, tone = true, white_balance = true })

        assert.are.same({
            "photo_open (photo 1)",
            "settle (Auto Tone)",
            "settle (Auto White Balance)",
            "view_restore",
        }, phases)
    end)

    it("ends the Auto settle once the changed values have held for a second", function()
        local phases, durations = helper.capturePhases(finally)
        local Handler = denoiseSetup({ photos = { { id = "1" } } })

        local reply = Handler.applyAutoAdjustments({ photo_ids = { "1" }, tone = true })

        assert.are.same({ "1:applied" }, statuses(reply))
        assert.are.equal("settle (Auto Tone)", phases[2])
        assert.is_true(durations[2] >= 1000 and durations[2] < 1200, tostring(durations[2]))
    end)

    it("restarts the Auto settle's hold when the values change again within the deadline", function()
        local phases, durations = helper.capturePhases(finally)
        local Handler, _, photos = denoiseSetup({ photos = { { id = "1" } } })
        local read, reads = photos[1].getDevelopSettings, 0
        photos[1].getDevelopSettings = function(self)
            local settings = read(self)
            reads = reads + 1
            if settings.Exposure2012 == 1.25 and reads < 8 then settings.Exposure2012 = 0.5 end
            return settings
        end

        local reply = Handler.applyAutoAdjustments({ photo_ids = { "1" }, tone = true })

        assert.are.same({ "1:applied" }, statuses(reply))
        assert.are.equal(1.25, photos[1]:getDevelopSettings().Exposure2012)
        assert.are.equal("settle (Auto Tone)", phases[2])
        assert.is_true(durations[2] >= 1500 and durations[2] < 1900, tostring(durations[2]))
    end)

    for _, tone in ipairs({ false, true }) do
        it("waits for unavailable WB before sending Auto, tone=" .. tostring(tone), function()
            local Handler, calls, photos, clock = denoiseSetup({ photos = { { id = "1" } } })
            local read, since = photos[1].getDevelopSettings, nil
            photos[1].getDevelopSettings = function(self)
                local saved = read(self)
                since = since or clock.now
                saved.IncrementalTint = -999999
                return saved
            end
            local reply = Handler.applyAutoAdjustments({ photo_ids = { "1" }, tone = tone, white_balance = true })
            assert.is_nil(calls.autoWhiteBalance)
            assert.matches("IncrementalTint is unavailable", (tone and reply.unknown or reply.failed)[1].reason)
            if tone then assert.matches("setAutoTone", reply.unknown[1].reason) end
            assert.is_true(clock.now - since > 1.3)
        end)
    end

    it("lets an increment settle in Develop before invoking Auto White Balance", function()
        local Handler, calls, photos, clock = denoiseSetup({ photos = { { id = "1" } } })
        local read, since = photos[1].getDevelopSettings, nil
        photos[1].getDevelopSettings = function(self)
            local saved = read(self)
            since = since or clock.now
            saved.IncrementalTint = clock.now - since < 1.3 and -999999 or 0
            return saved
        end
        local reply = Handler.applyAutoAdjustments({ photo_ids = { "1" }, white_balance = true })
        assert.are.same({ "1:applied" }, statuses(reply))
        assert.truthy(calls.autoWhiteBalance)
    end)

    it("confirms Auto Tone while unrelated increments are unavailable", function()
        local Handler, _, photos = denoiseSetup({ photos = { { id = "1" } } })
        local read = photos[1].getDevelopSettings
        photos[1].getDevelopSettings = function(self)
            local saved = read(self)
            saved.IncrementalTemperature, saved.IncrementalTint = -999999, -999999
            return saved
        end
        local reply = Handler.applyAutoAdjustments({ photo_ids = { "1" }, tone = true })
        assert.are.same({ "1:applied" }, statuses(reply))
    end)

    it("never confirms Auto Tone from an intermediate value held for the entire wait", function()
        local Handler, calls, photos = denoiseSetup({ photos = { { id = "1" } } })
        local read = photos[1].getDevelopSettings
        photos[1].getDevelopSettings = function(self)
            if calls.autoTone then return { Exposure2012 = -999999 } end
            return read(self)
        end

        local reply = Handler.applyAutoAdjustments({ photo_ids = { "1" }, tone = true })

        assert.are.same({
            "1:Exposure2012 is unavailable for photo 1; written before this stopped: setAutoTone",
        }, reasonsOf(reply.unknown))
        assert.is_nil(reply.data)
    end)

    it("waits for a fresh one-second hold after a mid-Auto reading", function()
        local _, durations = helper.capturePhases(finally)
        local Handler, calls, photos, clock = denoiseSetup({ photos = { { id = "1" } } })
        local read = photos[1].getDevelopSettings
        local started
        photos[1].getDevelopSettings = function(self)
            if calls.autoTone then
                started = started or clock.now
                if clock.now - started < 1.3 then return { Exposure2012 = -999999 } end
            end
            return read(self)
        end

        local reply = Handler.applyAutoAdjustments({ photo_ids = { "1" }, tone = true })

        assert.are.same({ "1:applied" }, statuses(reply))
        assert.is_true(durations[2] >= 2300, tostring(durations[2]))
    end)

    it("does not apply white balance when only tone is requested", function()
        local Handler, calls = denoiseSetup({ photos = { { id = "1" } } })
        assert.are.same({ "1:applied" }, statuses(Handler.applyAutoAdjustments({ photo_ids = { "1" }, tone = true })))
        assert.is_nil(calls.autoWhiteBalance)
    end)

    it("does not apply tone when only white balance is requested", function()
        local Handler, calls = denoiseSetup({ photos = { { id = "1" } } })
        assert.are.same(
            { "1:applied" },
            statuses(Handler.applyAutoAdjustments({ photo_ids = { "1" }, white_balance = true }))
        )
        assert.is_nil(calls.autoTone)
    end)

    it("auto_settles_by_elapsed_time: a slow saved read still settles within the wait", function()
        local Handler, _, photos, clock = denoiseSetup({ photos = { { id = "1" } } })
        local read = photos[1].getDevelopSettings
        photos[1].getDevelopSettings = function(self)
            clock.now = clock.now + 0.4
            return read(self)
        end

        local reply = Handler.applyAutoAdjustments({ photo_ids = { "1" }, tone = true })

        assert.are.same({ "1:applied" }, statuses(reply))
    end)

    it("waits for a delayed Auto result before selecting another photo", function()
        local Handler = denoiseSetup({ photos = { { id = "1" }, { id = "2" } }, autoDelay = 3 })
        local reply = Handler.applyAutoAdjustments({ photo_ids = { "1", "2" }, tone = true })
        assert.are.same({ "1:applied", "2:applied" }, statuses(reply))
    end)

    for _, delay in ipairs({ "autoDelay", "autoWhiteBalanceDelay" }) do
        it("settles both operations before moving on with " .. delay, function()
            local opts = { photos = { { id = "1" }, { id = "2" } } }
            opts[delay] = 3
            local Handler, _, photos = denoiseSetup(opts)
            local reply = Handler.applyAutoAdjustments({ photo_ids = { "1", "2" }, tone = true, white_balance = true })
            assert.are.same({ "1:applied", "2:applied" }, statuses(reply))
            for _, photo in ipairs(photos) do
                local settings = photo:getDevelopSettings()
                assert.are.equal(1.25, settings.Exposure2012)
                assert.are.equal(5200, settings.Temperature)
            end
        end)
    end

    for _, case in ipairs({
        { args = { tone = true }, names = "Auto Tone" },
        { args = { white_balance = true }, names = "Auto White Balance" },
    }) do
        it(
            "answers unknown when " .. case.names .. " shows no change within the wait, and lists missing photos",
            function()
                local Handler = denoiseSetup({ photos = { { id = "1" } }, autoUnchanged = true })
                local args = { photo_ids = { "1", "404", "1" } }
                for key, value in pairs(case.args) do
                    args[key] = value
                end
                local reply = Handler.applyAutoAdjustments(args)
                assert.are.same({}, statuses(reply))
                assert.are.equal("1", reply.unknown[1].photo_id)
                local reason = case.args.tone
                        and "Auto Tone was requested but Lightroom made no change within 8 s: the tone may already" .. " equal its Auto result, or the write may still land; read this photo's settings to judge" .. " before writing to it; written before this stopped: setAutoTone"
                    or "Auto White Balance was requested but no slider changed within 8 s. The values may already"
                        .. " match Auto or the write may still land. Read this photo's settings before writing to it;"
                        .. " written before this stopped: setAutoWhiteBalance"
                assert.are.equal(reason, reply.unknown[1].reason)
                assert.are.same({ "404" }, reply.not_found)
            end
        )
    end

    it("runs Auto White Balance even when the raw Auto marker sits beside As Shot values", function()
        local Handler, calls, photos = denoiseSetup({
            autoWhiteBalance = { Temperature = 7500, Tint = 22 },
            photos = {
                {
                    id = "1",
                    fileFormat = "RAW",
                    settings = { WhiteBalance = "Auto", AutoWhiteVersion = 134348800, Temperature = 5700, Tint = 15 },
                },
                { id = "2", fileFormat = "RAW", settings = { WhiteBalance = "Auto", Temperature = 5650 } },
                { id = "3", fileFormat = "RAW", settings = { WhiteBalance = "Custom", Temperature = 5950 } },
            },
        })

        local reply = Handler.applyAutoAdjustments({ photo_ids = { "1", "2", "3" }, white_balance = true })

        assert.are.equal(3, calls.autoWhiteBalance)
        assert.are.same({ "1:applied", "2:applied", "3:applied" }, statuses(reply))
        assert.are.equal("applied", reply.data.results[1].white_balance)
        assert.are.equal("applied", reply.data.results[2].white_balance)
        local saved = photos[1]:getDevelopSettings()
        assert.are.same({ 7500, 22 }, { saved.Temperature, saved.Tint })
    end)

    it("confirms changed increments on a JPEG that already carries the Auto label", function()
        local Handler, calls = denoiseSetup({
            autoWhiteBalance = { IncrementalTemperature = -25, IncrementalTint = 17 },
            photos = {
                {
                    id = "1",
                    fileFormat = "JPG",
                    settings = {
                        WhiteBalance = "Auto",
                        AutoWhiteVersion = 134348800,
                        IncrementalTemperature = 20,
                        IncrementalTint = 5,
                    },
                },
            },
        })
        local reply = Handler.applyAutoAdjustments({ photo_ids = { "1" }, white_balance = true })
        assert.are.equal(1, calls.autoWhiteBalance)
        assert.are.same({ "1:applied" }, statuses(reply))
        assert.are.equal("applied", reply.data.results[1].white_balance)
    end)

    it("does not confirm Auto White Balance when only the label and marker change", function()
        local Handler, calls = denoiseSetup({
            autoWhiteBalance = { WhiteBalance = "Auto", AutoWhiteVersion = 134348800 },
            photos = {
                {
                    id = "1",
                    fileFormat = "RAW",
                    settings = { WhiteBalance = "As Shot", Temperature = 5700, Tint = 15 },
                },
            },
        })
        local reply = Handler.applyAutoAdjustments({ photo_ids = { "1" }, white_balance = true })
        assert.are.equal(1, calls.autoWhiteBalance)
        assert.are.same({}, statuses(reply))
        assert.matches("no slider changed.*setAutoWhiteBalance", reply.unknown[1].reason)
    end)

    it("applies both requested operations even with an Auto marker", function()
        local Handler, calls = denoiseSetup({
            photos = {
                { id = "1", fileFormat = "RAW", settings = { WhiteBalance = "Auto", AutoWhiteVersion = 134348800 } },
            },
        })

        local reply = Handler.applyAutoAdjustments({ photo_ids = { "1" }, tone = true, white_balance = true })

        assert.are.same({ "1:applied" }, statuses(reply))
        assert.are.same(
            { photo_id = "1", status = "applied", tone = "applied", white_balance = "applied" },
            reply.data.results[1]
        )
        assert.are.equal(1, calls.autoTone)
        assert.are.equal(1, calls.autoWhiteBalance)
    end)

    it("lists the unreached inputs as remaining when the request's budget runs out after the first photo", function()
        local Handler = denoiseSetup({
            photos = { { id = "1" }, { id = "2" }, { id = "3" } },
            onAuto = function(_, clock) clock.now = clock.now + 100 end,
        })
        local reply =
            Handler.applyAutoAdjustments({ photo_ids = { "1", "2", "3" }, tone = true }, helper.requestContext(150))
        assert.are.same({ "1:applied" }, statuses(reply))
        assert.are.same({ "2", "3" }, reply.remaining)
    end)

    it("stops at the next photo when the request is cancelled", function()
        local context
        local Handler, calls = denoiseSetup({
            photos = { { id = "1" }, { id = "2" }, { id = "3" } },
            onAuto = function() context.cancelled = true end,
        })
        context = helper.requestContext()
        local reply = Handler.applyAutoAdjustments({ photo_ids = { "1", "2", "3" }, tone = true }, context)
        assert.are.same({ "1:applied" }, statuses(reply))
        assert.are.same({ "2", "3" }, reply.remaining)
        assert.are.equal(1, calls.autoTone)
    end)

    it(
        "auto_white_balance_refuses_after_photo_switch: keeps Auto Tone's write and never balances the other photo",
        function()
            local clock, toneAt, readAt
            local Handler, calls, photos
            Handler, calls, photos, clock = denoiseSetup({
                photos = { { id = "1" }, { id = "2" } },
                onAuto = function() toneAt = clock.now end,
                onRead = function(id, all)
                    if id ~= "1" or not toneAt or clock.now == toneAt then return end
                    local settled = readAt == clock.now
                    readAt = clock.now
                    if settled then return all[2] end
                end,
            })

            local reply = Handler.applyAutoAdjustments({ photo_ids = { "1" }, tone = true, white_balance = true })

            assert.is_nil(calls.autoWhiteBalance)
            assert.is_nil(photos[2]:getDevelopSettings().Temperature)
            assert.is_nil(reply.failed)
            assert.are.same({
                "1:another photo became active before setAutoWhiteBalance;"
                    .. " written before this stopped: setAutoTone",
            }, reasonsOf(reply.unknown))
        end
    )

    it("stops Auto on a photo switch while it settles, even once its own photo is active again", function()
        local Handler, calls
        local away = false
        Handler, calls = denoiseSetup({
            photos = { { id = "1" }, { id = "2" } },
            onSleep = function(_, photos)
                if not calls.autoTone then return end
                if away then return photos[1] end
                away = true
                return photos[2]
            end,
        })

        local reply = Handler.applyAutoAdjustments({ photo_ids = { "1" }, tone = true })

        assert.is_nil(reply.data)
        assert.is_nil(reply.failed)
        local reason = reply.unknown[1].reason
        assert.truthy(reason:find("another photo became active", 1, true), reason)
        assert.truthy(reason:find("written before this stopped: setAutoTone", 1, true), reason)
    end)

    it("rejects overlap through the shared Develop session lock", function()
        local nested
        local Handler = denoiseSetup({
            photos = { { id = "1" } },
            onAuto = function(handler)
                nested = helper.failedOf(
                    function() handler.applyAutoAdjustments({ photo_ids = { "1" }, tone = true }) end
                )
            end,
        })
        assert.are.same({ "1:applied" }, statuses(Handler.applyAutoAdjustments({ photo_ids = { "1" }, tone = true })))
        assert.truthy(nested:find("is already running", 1, true))
    end)

    it("reports an SDK failure as an unknown outcome and restores the view, releasing the lock", function()
        local Handler, calls = denoiseSetup({ photos = { { id = "1" } }, autoError = "Auto failed" })
        local reply = Handler.applyAutoAdjustments({ photo_ids = { "1" }, tone = true })
        assert.are.equal("1", reply.unknown[1].photo_id)
        assert.truthy(reply.unknown[1].reason:find("Auto failed", 1, true))
        assert.are.same({ "develop", "library" }, calls.modules)
        assert.are.same(
            { "1:applied" },
            statuses(Handler.applyAutoAdjustments({ photo_ids = { "1" }, white_balance = true }))
        )
    end)
end)

describe("HandlerDevelop batch dry runs", function()
    it("previews changed values, unchanged targets and missing ids without writes", function()
        local source = helper.fakePhoto({ id = "1001", developSettings = { Exposure2012 = 0.5, Contrast2012 = 10 } })
        local target = helper.fakePhoto({ id = "1002", developSettings = { Exposure2012 = 0, Contrast2012 = 10 } })
        local identical = helper.fakePhoto({ id = "1003", developSettings = { Exposure2012 = 0.5 } })
        local catalog, Handler = setup({ photos = { source, target, identical } })
        catalog.withWriteAccessDo = function() error("dry run wrote") end
        target.applyDevelopSettings = function() error("dry run applied") end
        local r = Handler.copyDevelopSettings({
            source_photo_id = "1001",
            photo_ids = { "1002", "1003", "missing" },
            settings = { "Exposure2012" },
            dry_run = true,
        }).data
        assert.are.same(
            { { key = "Exposure2012", before = 0, after = 0.5, before_present = true, after_present = true } },
            r.details[1].changes
        )
        assert.are.same({}, r.details[2].changes)
        assert.are.same({ Exposure2012 = 1 }, r.setting_totals)
        assert.are.same({ "missing" }, r.missing)
        assert.are.equal(2, r.targets)
        assert.are.equal(1, r.changed_targets)
        assert.is_false(catalog.getQueriedInsideReadAccess())
    end)

    it("previews preset keys only and never applies or recomputes AI masks", function()
        local target = helper.fakePhoto({ id = "1002", developSettings = { Exposure2012 = 0, Contrast2012 = 10 } })
        local preset = fakePreset("Subject", { settings = AI_MASK_SETTINGS })
        local catalog, Handler = setup({ photos = { target }, folders = { fakeFolder("User", { preset }) } })
        catalog.withWriteAccessDo = function() error("dry run wrote") end
        target.applyDevelopPreset = function() error("dry run applied") end
        target.updateAISettings = function() error("dry run recomputed") end
        local r =
            Handler.applyDevelopPreset({ photo_ids = { "1002", "missing" }, preset_name = "Subject", dry_run = true })
        assert.are.equal(1, r.setting_totals.Exposure2012)
        assert.is_nil(r.setting_totals.Contrast2012)
        assert.are.same({ "missing" }, r.missing)
    end)

    it("omits equal preset scalars and curves", function()
        local settings = { Exposure2012 = 0.5, ToneCurvePV2012 = { 0, 0, 255, 255 } }
        local target = helper.fakePhoto({ id = "1002", developSettings = settings })
        local preset = fakePreset("Equal", { settings = settings })
        local _, Handler = setup({ photos = { target }, folders = { fakeFolder("User", { preset }) } })
        local r = Handler.applyDevelopPreset({ photo_ids = { "1002" }, preset_name = "Equal", dry_run = true })
        assert.are.same({}, r.details[1].changes)
        assert.are.same({}, r.setting_totals)
        assert.are.equal(0, r.changed_targets)
    end)

    it("limits preset diffs to readable declared keys and reports unknown effects", function()
        local preset = fakePreset("Heavy", {
            settings = {
                GrainAmount = 92,
                GrainFrequency = 40,
                GrainSize = 39,
                Glow = 0,
                Version = "18.7",
            },
        })
        local first = helper.fakePhoto({
            id = "1002",
            developSettings = {
                GrainAmount = 0,
                GrainFrequency = 50,
                GrainSize = 25,
            },
        })
        local second = helper.fakePhoto({
            id = "1003",
            developSettings = {
                GrainAmount = 92,
                GrainFrequency = 40,
                GrainSize = 39,
                Glow = 0,
            },
        })
        local catalog, Handler = setup({ photos = { first, second }, folders = { fakeFolder("Grain", { preset }) } })
        catalog.withWriteAccessDo = function() error("preset preview wrote") end
        first.applyDevelopPreset = function() error("preset preview applied") end
        first.updateAISettings = function() error("preset preview recomputed") end
        local r = Handler.applyDevelopPreset({ photo_ids = { "1002", "1003" }, preset_name = "Heavy", dry_run = true })
        assert.are.equal("readable_declared_preset_settings", r.preview_scope)
        assert.are.same({ Glow = 1, Version = 2 }, r.unknown_current_totals)
        assert.are.same({ GrainAmount = 1, GrainFrequency = 1, GrainSize = 1 }, r.setting_totals)
        assert.are.equal(3, #r.details[1].changes)
        assert.are.same({}, r.details[2].changes)
        assert.are.equal(1, r.changed_targets)
        assert.are.same({ "SDK-generated values, including GrainSeed", "Preset bookkeeping" }, r.unknown_effects)
        assert.is_nil(r.setting_totals.GrainSeed)
        assert.is_nil(r.setting_totals.Preset)
    end)

    it("keeps unknown preset values separate from unchanged values on all targets", function()
        local preset = fakePreset("Unknown", { settings = { Glow = 0 } })
        local target = helper.fakePhoto({ id = "1002" })
        local _, Handler = setup({ photos = { target }, folders = { fakeFolder("User", { preset }) } })
        local r = Handler.applyDevelopPreset({ photo_ids = { "1002" }, preset_name = "Unknown", dry_run = true })
        assert.are.same({}, r.details[1].changes)
        assert.are.same({ Glow = 1 }, r.unknown_current_totals)
        assert.are.equal(0, r.changed_targets)
    end)

    it("still previews copied settings whose current value is absent", function()
        local source = helper.fakePhoto({ id = "1001", developSettings = { Exposure2012 = 0.5 } })
        local target = helper.fakePhoto({ id = "1002" })
        local _, Handler = setup({ photos = { source, target } })
        local r = Handler.copyDevelopSettings({ source_photo_id = "1001", photo_ids = { "1002" }, dry_run = true }).data
        assert.are.equal(1, r.setting_totals.Exposure2012)
        assert.is_false(r.details[1].changes[1].before_present)
        assert.is_nil(r.preview_scope)
        assert.is_nil(r.unknown_current_totals)
        assert.is_nil(r.unknown_effects)
    end)

    it("lists the process version a full copy carries when source and target differ", function()
        local source =
            helper.fakePhoto({ id = "1001", developSettings = { ProcessVersion = "15.4", Exposure2012 = 0.5 } })
        local target =
            helper.fakePhoto({ id = "1002", developSettings = { ProcessVersion = "11.0", Exposure2012 = 0.5 } })
        local _, Handler = setup({ photos = { source, target } })

        local r = Handler.copyDevelopSettings({ source_photo_id = "1001", photo_ids = { "1002" }, dry_run = true }).data

        assert.are.same({ ProcessVersion = 1 }, r.setting_totals)
        assert.are.same(
            { key = "ProcessVersion", before_present = true, after_present = true, before = "11.0", after = "15.4" },
            r.details[1].changes[1]
        )
    end)

    it("does not recompute or write copied AI masks", function()
        local source = helper.fakePhoto({ id = "1001", developSettings = AI_MASK_SETTINGS })
        local target = helper.fakePhoto({ id = "1002" })
        local catalog, Handler = setup({ photos = { source, target } })
        catalog.withWriteAccessDo = function() error("dry run wrote") end
        target.updateAISettings = function() error("dry run recomputed") end
        local r = Handler.copyDevelopSettings({ source_photo_id = "1001", photo_ids = { "1002" }, dry_run = true }).data
        assert.are.equal(1, r.setting_totals.MaskGroupBasedCorrections)
    end)

    for _, case in ipairs({
        { "ignores the entry reference point Lightroom owns", 0, 0, {} },
        { "still counts a changed mask adjustment beside it", 0.25, 1, { MaskGroupBasedCorrections = 1 } },
    }) do
        it("in copy and preset previews " .. case[1], function()
            local function entries(x, y, exposure)
                return {
                    {
                        What = "Correction",
                        CorrectionActive = true,
                        CorrectionReferenceX = x,
                        CorrectionReferenceY = y,
                        LocalExposure2012 = exposure,
                        CorrectionMasks = { { What = "Mask/Gradient", MaskID = "m" } },
                    },
                }
            end
            local source = helper.fakePhoto({
                id = "1001",
                developSettings = { MaskGroupBasedCorrections = entries(0.456098, 0.654297, 0) },
            })
            local target = helper.fakePhoto({
                id = "1002",
                developSettings = { MaskGroupBasedCorrections = entries(0.5, 0.5, case[2]) },
            })
            local preset = fakePreset("Referenced", {
                settings = { MaskGroupBasedCorrections = entries(0.456098, 0.654297, 0) },
            })
            local _, Handler = setup({ photos = { source, target }, folders = { fakeFolder("User", { preset }) } })
            local copied =
                Handler.copyDevelopSettings({ source_photo_id = "1001", photo_ids = { "1002" }, dry_run = true }).data
            local applied =
                Handler.applyDevelopPreset({ photo_ids = { "1002" }, preset_name = "Referenced", dry_run = true })
            for _, preview in ipairs({ copied, applied }) do
                assert.are.equal(case[3], preview.changed_targets)
                assert.are.same(case[4], preview.setting_totals)
            end
        end)
    end

    it("previews the mask replacement and removal a full copy writes, per target", function()
        local masked = { MaskGroupBasedCorrections = { { CorrectionMasks = { { What = "Mask/Gradient" } } } } }
        local cases = {
            { name = "a source without masks removes a target's", source = {}, target = masked, before = 1, after = 0 },
            { name = "a source's masks replace a target without", source = masked, target = {}, before = 0, after = 1 },
            { name = "neither side has masks", source = {}, target = {} },
        }
        for _, case in ipairs(cases) do
            local source = helper.fakePhoto({ id = "1001", developSettings = case.source })
            local target = helper.fakePhoto({ id = "1002", developSettings = case.target })
            local _, Handler = setup({ photos = { source, target } })

            local r =
                Handler.copyDevelopSettings({ source_photo_id = "1001", photo_ids = { "1002" }, dry_run = true }).data

            local change = r.details[1].changes[1]
            if case.before then
                assert.are.equal(1, r.setting_totals.MaskGroupBasedCorrections, case.name)
                assert.are.equal("MaskGroupBasedCorrections", change.key, case.name)
                assert.are.same({ type = "table", entries = case.before }, change.before, case.name)
                assert.are.same({ type = "table", entries = case.after }, change.after, case.name)
            else
                assert.is_nil(change, case.name)
                assert.are.equal(0, r.changed_targets, case.name)
            end
        end
    end)

    it("refuses an unknown preset in both modes", function()
        local source = helper.fakePhoto({ id = "1001" })
        local _, Handler = setup({ photos = { source } })
        for _, dryRun in ipairs({ false, true }) do
            assert.are.equal(
                "Preset not found",
                helper.failedOf(
                    function()
                        Handler.applyDevelopPreset({ photo_ids = { "1001" }, preset_name = "Unknown", dry_run = dryRun })
                    end
                )
            )
        end
    end)

    it("bounds missing paths while retaining every missing input index", function()
        local source = helper.fakePhoto({ id = "1001", developSettings = { Exposure2012 = 0.5 } })
        local _, Handler = setup({ photos = { source } })
        local ids = {}
        for i = 1, 200 do
            ids[i] = "/missing/" .. string.rep("a", 200) .. tostring(i) .. ".jpg"
        end
        local r = Handler.copyDevelopSettings({ source_photo_id = "1001", photo_ids = ids, dry_run = true }).data
        assert.is_true(#require("shared/JSON"):encode(r) <= 20000)
        assert.are.equal(200, r.missing_count)
        assert.are.equal(200, #r.missing_indices)
        assert.is_true(r.missing_truncated)
        assert.are.equal(18, #r.missing)
        for i, id in ipairs(r.missing) do
            assert.are.equal(ids[i], id)
        end
        for i, index in ipairs(r.missing_indices) do
            assert.are.equal(i, index)
        end
    end)

    it("copy_dry_run_bounds_profiles_left: names the targets its lists cannot fit in remaining", function()
        local settings = {}
        for i = 1, 200 do
            settings["DevelopSettingNumber" .. i] = i
        end
        local source = helper.fakePhoto({ id = "1001", fileFormat = "RAW", developSettings = settings })
        local photos, ids = { source }, {}
        for i = 1, 1000 do
            ids[i] = tostring(100000 + i)
            if i % 2 == 0 then photos[#photos + 1] = helper.fakePhoto({ id = ids[i], developSettings = {} }) end
        end
        local _, Handler = setup({ photos = photos })

        local r = Handler.copyDevelopSettings({ source_photo_id = "1001", photo_ids = ids, dry_run = true })

        assert.is_true(#require("shared/JSON"):encode(r.data) <= 20000)
        assert.are.equal(500, r.data.missing_count)
        assert.is_true(r.data.targets > 5)
        assert.are.equal(r.data.targets, #r.data.profiles_left)
        assert.are.equal(r.data.targets, r.data.changed_targets)
        assert.are.equal(r.data.targets, r.data.setting_totals.DevelopSettingNumber1)
        assert.are.equal(500, r.data.targets + #r.remaining)
        assert.are.equal(r.data.profiles_left[r.data.targets].photo_id, ids[2 * r.data.targets])
        assert.are.equal(ids[2 * r.data.targets + 2], r.remaining[1])
    end)

    it("bounds 200-target detail and totals every target", function()
        local settings = { Exposure2012 = 0.5, ToneCurvePV2012 = { 0, 0, 255, 255 } }
        local source = helper.fakePhoto({ id = "1001", developSettings = settings })
        local photos, ids = { source }, {}
        for i = 1, 200 do
            ids[i] = tostring(i)
            photos[#photos + 1] = helper.fakePhoto({ id = ids[i], developSettings = { Exposure2012 = 0 } })
        end
        local _, Handler = setup({ photos = photos })
        local r = Handler.copyDevelopSettings({ source_photo_id = "1001", photo_ids = ids, dry_run = true }).data
        assert.is_true(#require("shared/JSON"):encode(r) <= 20000)
        assert.are.equal(5, #r.details)
        assert.is_true(r.detail_truncated)
        assert.are.equal(200, r.setting_totals.Exposure2012)
        assert.are.equal(200, r.setting_totals.ToneCurvePV2012)
        assert.are.same({ type = "table", entries = 4 }, r.details[1].changes[2].after)
    end)

    it("summarizes a string over 128 characters by length and prefix and keeps one of 128", function()
        local long, edge = string.rep("a", 129), string.rep("b", 128)
        local source = helper.fakePhoto({
            id = "1001",
            developSettings = { DevelopSettingLong = long, DevelopSettingEdge = edge },
        })
        local _, Handler = setup({ photos = { source, helper.fakePhoto({ id = "2", developSettings = {} }) } })

        local r = Handler.copyDevelopSettings({ source_photo_id = "1001", photo_ids = { "2" }, dry_run = true }).data

        local after = {}
        for _, change in ipairs(r.details[1].changes) do
            after[change.key] = change.after
        end
        assert.are.same({ type = "string", length = 129, prefix = string.rep("a", 128) }, after.DevelopSettingLong)
        assert.are.equal(edge, after.DevelopSettingEdge)
    end)

    it("counts a string's characters, not its bytes, and cuts its prefix on a whole character", function()
        local character = "\227\129\130"
        local long, short = string.rep(character, 129), string.rep(character, 100)
        local source = helper.fakePhoto({
            id = "1001",
            developSettings = { DevelopSettingLong = long, DevelopSettingShort = short },
        })
        local _, Handler = setup({ photos = { source, helper.fakePhoto({ id = "2", developSettings = {} }) } })

        local r = Handler.copyDevelopSettings({ source_photo_id = "1001", photo_ids = { "2" }, dry_run = true }).data

        local after = {}
        for _, change in ipairs(r.details[1].changes) do
            after[change.key] = change.after
        end
        assert.are.same(
            { type = "string", length = 129, prefix = string.rep(character, 128) },
            after.DevelopSettingLong
        )
        assert.are.equal(short, after.DevelopSettingShort)
    end)

    describe("detail budget over four equal targets", function()
        local keys = {}
        for _, key in ipairs(require("Contract").DEVELOP_KEYS) do
            if #keys < 32 and key.style and key.precision and not key.writtenWith then keys[#keys + 1] = key.name end
        end
        local function photos(first)
            local list, ids, look = {}, {}, {}
            for _, name in ipairs(keys) do
                look[name] = 1
            end
            if first then list[1] = helper.fakePhoto({ id = first, developSettings = look }) end
            for id = 1001, 1004 do
                local zero = {}
                for _, name in ipairs(keys) do
                    zero[name] = 0
                end
                ids[#ids + 1] = tostring(id)
                list[#list + 1] = helper.fakePhoto({ id = tostring(id), developSettings = zero })
            end
            return list, ids, look
        end
        local previews = {
            preset = function()
                local list, ids, look = photos()
                local _, Handler = setup({
                    photos = list,
                    folders = { fakeFolder("User", { fakePreset("Budget", { settings = look }) }) },
                })
                return Handler.applyDevelopPreset({ photo_ids = ids, preset_name = "Budget", dry_run = true })
            end,
            copy = function()
                local list, ids = photos("1000")
                local _, Handler = setup({ photos = list })
                return Handler.copyDevelopSettings({
                    source_photo_id = "1000",
                    photo_ids = ids,
                    settings = keys,
                    dry_run = true,
                }).data
            end,
        }
        for _, case in ipairs({ { last = 1, size = 3000, kept = 4 }, { last = 10, size = 3001, kept = 3 } }) do
            it("sums the encoded details without brackets or commas: " .. case.kept .. " kept", function()
                local JSON = require "shared/JSON"
                local look, zero, chosen, list, ids = {}, {}, {}, {}, {}
                for index = 1, 31 do
                    chosen[index] = keys[index]
                    look[keys[index]] = index <= 29 and -100 or index == 31 and case.last or 1
                    zero[keys[index]] = 0
                end
                list[1] = helper.fakePhoto({ id = "100", developSettings = look })
                for id = 101, 104 do
                    ids[#ids + 1] = tostring(id)
                    list[#list + 1] = helper.fakePhoto({ id = tostring(id), developSettings = deepCopy(zero) })
                end
                local _, Handler = setup({ photos = list })

                local r = Handler.copyDevelopSettings({
                    source_photo_id = "100",
                    photo_ids = ids,
                    settings = chosen,
                    dry_run = true,
                }).data

                assert.are.equal(case.kept, #r.details)
                for _, detail in ipairs(r.details) do
                    assert.are.equal(case.size, #JSON:encode(detail))
                end
                assert.are.equal(case.kept < 4, r.detail_truncated == true)
            end)
        end
        it("sums the encoded missing paths without brackets or commas", function()
            local paths = {}
            for index = 1, 201 do
                paths[index] = string.format("/missing/%05d.jpg", index)
            end
            local list = { helper.fakePhoto({ id = "100", developSettings = { Contrast2012 = 10 } }) }
            list[2] = helper.fakePhoto({ id = "101", developSettings = { Contrast2012 = 0 } })
            local _, Handler = setup({ photos = list })
            local function preview(count)
                local ids = { "101" }
                for index = 1, count do
                    ids[#ids + 1] = paths[index]
                end
                return Handler.copyDevelopSettings({
                    source_photo_id = "100",
                    photo_ids = ids,
                    settings = { "Contrast2012" },
                    dry_run = true,
                }).data
            end

            local fits, over = preview(200), preview(201)

            assert.are.equal(20, #require("shared/JSON"):encode(paths[1]))

            assert.are.equal(200, #fits.missing)
            assert.is_falsy(fits.missing_truncated)
            assert.are.equal(200, #over.missing)
            assert.is_true(over.missing_truncated)
            assert.are.equal(201, over.missing_count)
        end)
        for name, preview in pairs(previews) do
            it(name .. " keeps the details that fit 12,000 bytes and totals all four targets", function()
                local JSON = require "shared/JSON"
                local r = preview()
                assert.are.equal(32, #keys)
                assert.are.equal(3, #r.details)
                for _, detail in ipairs(r.details) do
                    local size = #JSON:encode(detail)
                    assert.is_true(size > 3000 and size <= 4000, tostring(size))
                end
                assert.is_true(r.detail_truncated)
                assert.are.same({ "1001", "1002", "1003" }, { r.details[1].id, r.details[2].id, r.details[3].id })
                assert.are.equal(4, r.targets)
                assert.are.equal(4, r.changed_targets)
                for _, key in ipairs(keys) do
                    assert.are.equal(4, r.setting_totals[key], key)
                end
                assert.is_true(#JSON:encode(r) <= 20000)
            end)
        end
    end)
end)

local function storingPhoto(id, stored, normalise, fileFormat)
    local photo = helper.fakePhoto({ id = id, path = "/" .. id, fileFormat = fileFormat, developSettings = stored })
    photo.applyDevelopSettings = function(_, settings)
        if normalise and normalise.throws and not normalise.storesFirst then error(normalise.throws, 0) end
        for key, value in pairs(settings) do
            if normalise and normalise[key] ~= nil then value = normalise[key] end
            if normalise and (normalise.drops == key or type(normalise.drops) == "table" and normalise.drops[key]) then
                value = nil
            end
            if key:find("^Extended") then value = nil end
            stored[key] = value
        end
        if normalise and normalise.throws then error(normalise.throws) end
    end
    return photo
end

describe("develop writes read back after Lightroom normalises them", function()
    local function sleeps()
        local slept = {}
        return { sleep = function(seconds) slept[#slept + 1] = seconds end, pcall = pcall }, slept
    end

    it("answers done with the stored values when Lightroom kept what was written, after waiting for it", function()
        local tasks, slept = sleeps()
        local _, Handler = setup({ photos = { storingPhoto("1", {}) }, tasks = tasks })

        local r = Handler.setDevelopSettings({ photo_id = "1", settings = { Exposure2012 = 0.33, Contrast2012 = 10 } })

        assert.are.same({ photo_id = "1", settings = { Exposure2012 = 0.33, Contrast2012 = 10 } }, r.data)
        assert.is_nil(r.problem)
        assert.is_nil(r.unknown)
        assert.are.same({ 1 }, slept)
    end)

    it("reports a value Lightroom stored differently as adjusted, which makes the outcome partial", function()
        local _, Handler = setup({ photos = { storingPhoto("1", {}, { Contrast2012 = 0 }) }, tasks = sleeps() })

        local r = Handler.setDevelopSettings({ photo_id = "1", settings = { Contrast2012 = 100, Exposure2012 = 1 } })

        assert.are.same({ { photo_id = "1", key = "Contrast2012", requested = 100, stored = 0 } }, r.data.adjusted)
        assert.truthy(r.problem:find("Contrast2012", 1, true))
    end)

    it("names a table value Lightroom stored differently by its contents", function()
        local _, Handler =
            setup({ photos = { storingPhoto("1", {}, { ToneCurvePV2012 = { 0, 0, 255, 255 } }) }, tasks = sleeps() })

        local r = Handler.setDevelopSettings({
            photo_id = "1",
            settings = { ToneCurvePV2012 = { 0, 0, 128, 140, 255, 255 } },
        })

        assert.truthy(
            r.problem:find("ToneCurvePV2012 [0,0,255,255] on photo 1 (written [0,0,128,140,255,255])", 1, true),
            r.problem
        )
    end)

    it("reports a key the photo held before and Lightroom does not show after the write as unknown", function()
        local _, Handler = setup({
            photos = { storingPhoto("1", { Contrast2012 = 10 }, { drops = "Contrast2012" }) },
            tasks = sleeps(),
        })

        local r = Handler.setDevelopSettings({ photo_id = "1", settings = { Contrast2012 = 20 } })

        assert.are.equal("1", r.unknown[1].photo_id)
        assert.truthy(r.unknown[1].reason:find("Contrast2012", 1, true))
        assert.is_nil(r.data.not_stored)
    end)

    local PAIR_DROPPED = { Temperature = true, Tint = true }

    it("answers done and names the keys a photo stores neither before nor after the write", function()
        local drops = { drops = { Clarity2012 = true, Texture = true } }
        local _, Handler = setup({ photos = { storingPhoto("1", { Exposure2012 = 0 }, drops) }, tasks = sleeps() })

        local r = Handler.setDevelopSettings({
            photo_id = "1",
            settings = { Texture = 5, Clarity2012 = 10, Exposure2012 = 0.5 },
        })

        assert.is_nil(r.unknown)
        assert.is_nil(r.problem)
        assert.are.same({ { photo_id = "1", keys = { "Clarity2012", "Texture" } } }, r.data.not_stored)
        assert.are.same({ "Lightroom stores no Clarity2012, Texture for photo 1" }, r.warnings)
        assert.are.same({ Exposure2012 = 0.5 }, r.data.settings)
    end)

    it("reports the label it wrote with Temperature as adjusted when Lightroom keeps another", function()
        local photo = storingPhoto(
            "1",
            { WhiteBalance = "As Shot", Temperature = 4950, Tint = 12 },
            { WhiteBalance = "As Shot" },
            "RAW"
        )
        local _, Handler = setup({ photos = { photo }, tasks = sleeps() })

        local r = Handler.setDevelopSettings({ photo_id = "1", settings = { Temperature = 5200 } })

        assert.are.same(
            { { photo_id = "1", key = "WhiteBalance", requested = "Custom", stored = "As Shot" } },
            r.data.adjusted
        )
        assert.is_true(namesKey(r.problem, "WhiteBalance"), r.problem)
    end)

    it("full_copy_names_values_not_stored: a full copy between two JPEGs names the pair the target drops", function()
        local source = storingPhoto("10", { Exposure2012 = 1, Temperature = 5200, Tint = 8 }, nil, "JPG")
        local target = storingPhoto("11", { Exposure2012 = 0 }, { drops = PAIR_DROPPED }, "JPG")
        local _, Handler = setup({ photos = { source, target }, tasks = sleeps() })

        local r = Handler.copyDevelopSettings({ source_photo_id = "10", photo_ids = { "11" } })

        assert.are.equal(1, r.data.copied)
        assert.is_nil(r.unknown)
        assert.are.same({ { photo_id = "11", keys = { "Temperature", "Tint" } } }, r.data.not_stored)
        assert.are.same({ "Lightroom stores no Temperature, Tint for photo 11" }, r.warnings)
    end)

    it("answers unknown for a copy target that throws after Lightroom stored part of the settings", function()
        local source = storingPhoto("10", { Exposure2012 = 1, Contrast2012 = 20 })
        local broken = storingPhoto(
            "12",
            { Exposure2012 = 0, Contrast2012 = 0 },
            { throws = "cannot finish this photo", storesFirst = true }
        )
        local _, Handler = setup({ photos = { source, broken }, tasks = sleeps() })

        local r = Handler.copyDevelopSettings({
            source_photo_id = "10",
            photo_ids = { "12" },
            settings = { "Exposure2012", "Contrast2012" },
        })

        assert.is_nil(r.failed)
        assert.are.equal("12", r.unknown[1].photo_id)
        assert.truthy(r.unknown[1].reason:find("cannot finish this photo", 1, true))
    end)

    for _, case in ipairs({
        { name = "its requested pair landed under As Shot", normalise = { WhiteBalance = "As Shot" } },
        { name = "only the label it wrote with the pair landed", normalise = { drops = PAIR_DROPPED } },
    }) do
        it("answers unknown for a copy target that throws after " .. case.name, function()
            local source = storingPhoto("10", { WhiteBalance = "As Shot", Temperature = 4300, Tint = 8 }, nil, "RAW")
            local normalise = { throws = "cannot finish this photo", storesFirst = true }
            for key, value in pairs(case.normalise) do
                normalise[key] = value
            end
            local broken = storingPhoto("12", { WhiteBalance = "As Shot" }, normalise, "RAW")
            local _, Handler = setup({ photos = { source, broken }, tasks = sleeps() })

            local r = Handler.copyDevelopSettings({
                source_photo_id = "10",
                photo_ids = { "12" },
                settings = { "Temperature", "Tint" },
            })

            assert.is_nil(r.failed)
            assert.are.equal("12", r.unknown[1].photo_id)
            assert.truthy(r.unknown[1].reason:find("cannot finish this photo", 1, true))
        end)
    end

    it("reads a preset's keys back on every photo it was applied to", function()
        local preset = fakePreset("Bright", { settings = { Exposure2012 = 0.5 } })
        local photo = storingPhoto("1", {}, { Exposure2012 = 0.4 })
        photo.applyDevelopPreset = function() photo:applyDevelopSettings({ Exposure2012 = 0.5 }) end
        local _, Handler = setup({ photos = { photo }, folders = { fakeFolder("User", { preset }) }, tasks = sleeps() })

        local r = Handler.applyDevelopPreset({ photo_ids = { "1" }, preset_name = "Bright" })

        assert.are.same({ { photo_id = "1", key = "Exposure2012", requested = 0.5, stored = 0.4 } }, r.data.adjusted)
    end)
end)

describe("copy replies carry data only for the copies their read-back confirmed", function()
    local JSON = require "shared/JSON"
    local Reply = require "shared/Reply"

    local function source() return storingPhoto("10", { Exposure2012 = 1, Contrast2012 = 20 }) end

    local function wire(photos, args, opts)
        opts = opts or {}
        local _, Handler = setup({
            photos = photos,
            writeAccessAborts = opts.aborts,
            tasks = { sleep = function() end, pcall = pcall },
        })
        local asked = 0
        local context = helper.requestContext(nil, opts.stopAfter and {
            stopping = function()
                asked = asked + 1
                return asked > opts.stopAfter
            end,
        } or nil)
        local ok, value = pcall(Handler.copyDevelopSettings, args, context)
        local reply = Reply.outcome(ok, value, context)
        return JSON:decode(JSON:encode(reply))
    end

    local named = { "Exposure2012", "Contrast2012" }
    local cases = {
        ["all refused"] = function()
            return wire(
                { source(), storingPhoto("11", { Exposure2012 = 0 }) },
                { source_photo_id = "10", photo_ids = { "11" }, settings = named },
                { aborts = function(name) return name == "Copy Develop Settings" end }
            )
        end,
        ["mixed"] = function()
            local reply = wire({
                source(),
                storingPhoto("11", { Exposure2012 = 0 }),
                storingPhoto("12", { Exposure2012 = 0 }, { throws = "cannot write this photo" }),
            }, { source_photo_id = "10", photo_ids = { "11", "12" }, settings = named })
            local r = reply.result
            assert.are.equal(1, r.data.copied)
            assert.are.equal("12", r.failed[1].photo_id)
            assert.truthy(r.failed[1].reason:find("cannot write this photo", 1, true))
            assert.is_nil(r.unknown)
            assert.is_nil(r.data.adjusted)
            return reply
        end,
        ["unknown read-back"] = function()
            return wire({
                source(),
                storingPhoto("11", { Exposure2012 = 0, Contrast2012 = 0 }, { drops = { Contrast2012 = true } }),
            }, { source_photo_id = "10", photo_ids = { "11" }, settings = named })
        end,
        ["unknown and adjusted on one target"] = function()
            return wire({
                source(),
                storingPhoto(
                    "11",
                    { Exposure2012 = 0, Contrast2012 = 0 },
                    { drops = { Contrast2012 = true }, Exposure2012 = 0.95 }
                ),
            }, { source_photo_id = "10", photo_ids = { "11" }, settings = named })
        end,
        ["all not found"] = function()
            return wire(
                { source() },
                { source_photo_id = "10", photo_ids = { "404", "/missing.jpg" }, settings = named }
            )
        end,
        ["budget exhausted"] = function()
            return wire(
                { source(), storingPhoto("11", { Exposure2012 = 0 }) },
                { source_photo_id = "10", photo_ids = { "11" }, settings = named },
                { stopAfter = 0 }
            )
        end,
        ["confirmed and remaining"] = function()
            return wire(
                { source(), storingPhoto("11", { Exposure2012 = 0 }), storingPhoto("12", { Exposure2012 = 0 }) },
                { source_photo_id = "10", photo_ids = { "11", "12" }, settings = named },
                { stopAfter = 1 }
            )
        end,
    }

    local file = assert(io.open("server/tests/fixtures/copy-replies.json", "r"))
    local fixture = JSON:decode(file:read("*a"))
    file:close()

    for _, expected in ipairs(fixture) do
        it(
            "answers the shared fixture's " .. expected.case .. " reply",
            function() assert.are.same(expected.reply, cases[expected.case]()) end
        )
    end

    it("names every adjusted value in the error when no copy was confirmed", function()
        local photos, ids = { source() }, {}
        for index = 11, 21 do
            photos[#photos + 1] = storingPhoto(
                tostring(index),
                { Exposure2012 = 0, Contrast2012 = 0 },
                { drops = { Contrast2012 = true }, Exposure2012 = 0.95 }
            )
            ids[#ids + 1] = tostring(index)
        end

        local reply = wire(photos, { source_photo_id = "10", photo_ids = ids, settings = named })

        assert.is_nil(reply.result.data)
        assert.truthy(
            reply.result.problem:find("Exposure2012 0.95 on photo 21 (written 1)", 1, true),
            reply.result.problem
        )
        assert.is_nil(reply.result.problem:find("more in adjusted", 1, true))
    end)

    it("copy_problem_without_data: names a setting the source lacks when no target is confirmed", function()
        local target = storingPhoto("11", { Exposure2012 = 0 })
        local write, read = target.applyDevelopSettings, target.getDevelopSettings
        local written = false
        target.applyDevelopSettings = function(...)
            written = true
            return write(...)
        end
        target.getDevelopSettings = function(...)
            if written then return nil end
            return read(...)
        end

        local reply = wire(
            { source(), target },
            { source_photo_id = "10", photo_ids = { "11" }, settings = { "Exposure2012", "Texture" } }
        )

        assert.is_nil(reply.result.data)
        assert.are.equal(1, #reply.result.unknown)
        assert.are.equal("11", reply.result.unknown[1].photo_id)
        assert.truthy(
            reply.result.unknown[1].reason:find("the read-back failed", 1, true),
            reply.result.unknown[1].reason
        )
        assert.truthy(reply.result.problem:find("the source has no Texture", 1, true), reply.result.problem)
    end)

    it("covers every case of the shared fixture", function()
        local names = {}
        for _, expected in ipairs(fixture) do
            names[#names + 1] = expected.case
        end
        table.sort(names)
        assert.are.same({
            "all not found",
            "all refused",
            "budget exhausted",
            "confirmed and remaining",
            "mixed",
            "unknown and adjusted on one target",
            "unknown read-back",
        }, names)
    end)
end)

describe("a copy target the catalog stayed busy for before anything was written", function()
    it("is failed, in a named and in a full copy", function()
        for _, settings in ipairs({ { "Exposure2012" }, false }) do
            local source = helper.fakePhoto({ id = "10", path = "/s.jpg", developSettings = { Exposure2012 = 1 } })
            local target = helper.fakePhoto({ id = "11", path = "/t.jpg", developSettings = { Exposure2012 = 0 } })
            local _, Handler = setup({
                photos = { source, target },
                writeAccessAborts = function(name) return name == "Copy Develop Settings" end,
            })
            local label = settings and "named copy" or "full copy"

            local r = Handler.copyDevelopSettings({
                source_photo_id = "10",
                photo_ids = { "11" },
                settings = settings or nil,
            })

            assert.are.same(
                { { photo_id = "11", reason = helper.catalogBusy("Copy Develop Settings") } },
                r.failed,
                label
            )
            assert.is_nil(r.unknown, label)
            assert.is_nil(r.data, label)
        end
    end)
end)

describe("develop settings batches stop within their budget", function()
    local function stoppingAfter(count)
        local asked = 0
        return helper.requestContext(nil, {
            stopping = function()
                asked = asked + 1
                return asked > count
            end,
        })
    end

    it("copies to the targets that fit and lists the rest as remaining", function()
        local photos = {
            helper.fakePhoto({ id = "10", path = "/s.jpg", developSettings = { Exposure2012 = 1 } }),
            helper.fakePhoto({ id = "11", path = "/a.jpg", developSettings = {} }),
            helper.fakePhoto({ id = "12", path = "/b.jpg", developSettings = {} }),
        }
        local _, Handler = setup({ photos = photos })

        local r = Handler.copyDevelopSettings(
            { source_photo_id = "10", photo_ids = { "11", "12" }, settings = { "Exposure2012" } },
            stoppingAfter(1)
        )

        assert.are.equal(1, r.data.copied)
        assert.are.same({ "12" }, r.remaining)
    end)

    it(
        "starts an item only with time for its work, one catalog wait per gate it can open and the AI compute",
        function()
            local function copy(names)
                return function(Handler, context)
                    return Handler.copyDevelopSettings(
                        { source_photo_id = "10", photo_ids = { "11" }, settings = names },
                        context
                    )
                end
            end
            local function preset(name)
                return function(Handler, context)
                    return Handler.applyDevelopPreset({ photo_ids = { "11" }, preset_name = name }, context)
                end
            end
            local function match(Handler, context)
                return Handler.matchPhotoStyle({ reference_photo_id = "10", photo_ids = { "11" } }, context)
            end
            local cases = {
                { name = "named copy", reserve = 20, source = { Exposure2012 = 1 }, run = copy({ "Exposure2012" }) },
                { name = "full copy", reserve = 40, source = { Exposure2012 = 1 }, run = copy(nil) },
                { name = "full copy with AI masks", reserve = 80, source = AI_MASK_SETTINGS, run = copy(nil) },
                { name = "preset", reserve = 20, source = {}, run = preset("Plain") },
                { name = "preset with AI masks", reserve = 60, source = {}, run = preset("Subject") },
                { name = "style match", reserve = 30, source = { Exposure2012 = 1 }, run = match },
            }
            package.loaded["develop/HandlerSnapshots"] = { createVerified = function() return { name = "s" } end }
            for _, case in ipairs(cases) do
                for _, budget in ipairs({ case.reserve - 0.5, case.reserve + 0.5 }) do
                    local target =
                        helper.fakePhoto({ id = "11", path = "/t.jpg", aiUpdate = "ok", developSettings = {} })
                    local _, Handler = setup({
                        photos = {
                            helper.fakePhoto({ id = "10", path = "/s.jpg", developSettings = case.source }),
                            target,
                        },
                        folders = {
                            fakeFolder("User", {
                                fakePreset("Plain", { settings = { Exposure2012 = 1 } }),
                                fakePreset("Subject", { settings = AI_MASK_SETTINGS }),
                            }),
                        },
                    })

                    local r = case.run(Handler, helper.requestContext(budget))

                    local label = case.name .. " with " .. budget .. " s left"
                    if budget < case.reserve then
                        assert.are.same({ "11" }, r.remaining, label)
                        assert.is_nil(target:getRawMetadata("__appliedSettings"), label)
                        assert.is_nil(target:getRawMetadata("__appliedPreset"), label)
                        assert.is_nil(target:getRawMetadata("__aiUpdateCalls"), label)
                    else
                        assert.is_nil(r.remaining, label)
                    end
                end
            end
            package.loaded["develop/HandlerSnapshots"] = nil
        end
    )

    it("remaining_targets_are_never_read: by a style match, a named copy or a full copy", function()
        local runs = {
            match = function(Handler, context)
                return Handler.matchPhotoStyle({ reference_photo_id = "10", photo_ids = { "11", "12" } }, context)
            end,
            ["named copy"] = function(Handler, context)
                return Handler.copyDevelopSettings(
                    { source_photo_id = "10", photo_ids = { "11", "12" }, settings = { "Exposure2012" } },
                    context
                )
            end,
            ["full copy"] = function(Handler, context)
                return Handler.copyDevelopSettings({ source_photo_id = "10", photo_ids = { "11", "12" } }, context)
            end,
        }
        package.loaded["develop/HandlerSnapshots"] = { createVerified = function() return { name = "s" } end }
        for name, run in pairs(runs) do
            local reference = helper.fakePhoto({ id = "10", path = "/r.jpg", developSettings = { Exposure2012 = 1 } })
            local reads = { ["11"] = 0, ["12"] = 0 }
            local targets = {}
            for _, id in ipairs({ "11", "12" }) do
                local photo =
                    helper.fakePhoto({ id = id, path = "/" .. id .. ".jpg", developSettings = { Exposure2012 = 0 } })
                local get = photo.getDevelopSettings
                photo.getDevelopSettings = function(...)
                    reads[id] = reads[id] + 1
                    return get(...)
                end
                targets[#targets + 1] = photo
            end
            local _, Handler = setup({ photos = { reference, targets[1], targets[2] } })

            local r = run(Handler, stoppingAfter(1))

            assert.are.same({ "12" }, r.remaining, name)
            assert.are.equal(0, reads["12"], name)
        end
        package.loaded["develop/HandlerSnapshots"] = nil
    end)

    it("computes each photo's AI masks before applying the preset to the next photo", function()
        local preset = fakePreset("Subject", { settings = AI_MASK_SETTINGS })
        local order = {}
        local photos = {}
        for _, id in ipairs({ "1", "2" }) do
            local photo = helper.fakePhoto({ id = id, path = "/" .. id .. ".jpg", aiUpdate = "ok" })
            local apply, update = photo.applyDevelopPreset, photo.updateAISettings
            photo.applyDevelopPreset = function(...)
                order[#order + 1] = "apply " .. id
                return apply(...)
            end
            photo.updateAISettings = function(...)
                order[#order + 1] = "compute " .. id
                return update(...)
            end
            photos[#photos + 1] = photo
        end
        local _, Handler = setup({ photos = photos, folders = { fakeFolder("User", { preset }) } })

        Handler.applyDevelopPreset({ photo_ids = { "1", "2" }, preset_name = "Subject" })

        assert.are.same({ "apply 1", "compute 1", "apply 2", "compute 2" }, order)
    end)

    it("applies a preset to the photos that fit and lists the rest as remaining", function()
        local preset = fakePreset("Bright", { settings = { Exposure2012 = 0.5 } })
        local photos =
            { helper.fakePhoto({ id = "1", path = "/a.jpg" }), helper.fakePhoto({ id = "2", path = "/b.jpg" }) }
        local _, Handler = setup({ photos = photos, folders = { fakeFolder("User", { preset }) } })

        local r = Handler.applyDevelopPreset({ photo_ids = { "1", "2" }, preset_name = "Bright" }, stoppingAfter(1))

        assert.are.equal(1, r.data.applied)
        assert.are.same({ "2" }, r.remaining)
    end)
end)

describe("a full copy writes masks only through the guarded mask write", function()
    it("copies each target whole through the guarded write, or not at all when the guarded write refuses", function()
        local masks = { { What = "Correction", CorrectionID = "C1", CorrectionMasks = {} } }
        local source = helper.fakePhoto({
            id = "10",
            path = "/s.jpg",
            developSettings = {
                Exposure2012 = 1,
                MaskGroupBasedCorrections = masks,
            },
        })
        local accepted = helper.fakePhoto({ id = "11", path = "/a.jpg", developSettings = { Exposure2012 = 0 } })
        local refused = helper.fakePhoto({ id = "12", path = "/b.jpg", developSettings = { Exposure2012 = 0 } })
        local guarded = {}
        local Reply = require "shared/Reply"
        local _, Handler = setup({
            photos = { source, accepted, refused },
            guardedMaskWrite = {
                apply = function(context, _, photo, spec)
                    guarded[#guarded + 1] = tostring(photo.localIdentifier)
                    if photo == refused then Reply.refuse("Mask writes are not certified for process version 11.0") end
                    context.ledger:record(spec.description)
                    photo:getDevelopSettings().MaskGroupBasedCorrections = spec.build({})
                    return { entries = photo:getDevelopSettings().MaskGroupBasedCorrections }
                end,
            },
        })

        local r = Handler.copyDevelopSettings({ source_photo_id = "10", photo_ids = { "11", "12" } })

        assert.are.same({ "11", "12" }, guarded)
        assert.is_nil(accepted:getRawMetadata("__appliedSettings").MaskGroupBasedCorrections)
        assert.are.equal(1, accepted:getDevelopSettings().Exposure2012)
        assert.are.same(masks, accepted:getDevelopSettings().MaskGroupBasedCorrections)
        assert.are.equal(0, refused:getDevelopSettings().Exposure2012)
        assert.are.equal("12", r.failed[1].photo_id)
        assert.truthy(r.failed[1].reason:find("not certified for process version 11.0", 1, true), r.failed[1].reason)
        assert.are.equal(1, r.data.copied)
    end)

    it("fails a target whose refused and restored mask write left only Temperature and Tint", function()
        local source = helper.fakePhoto({
            id = "10",
            path = "/s.cr2",
            fileFormat = "RAW",
            developSettings = {
                WhiteBalance = "As Shot",
                Temperature = 5200,
                Tint = 8,
                MaskGroupBasedCorrections = { { What = "Correction", CorrectionID = "C1", CorrectionMasks = {} } },
            },
        })
        local stored = { WhiteBalance = "As Shot" }
        local target = helper.fakePhoto({ id = "11", path = "/t.cr2", fileFormat = "RAW", developSettings = stored })
        local Reply = require "shared/Reply"
        local _, Handler = setup({
            photos = { source, target },
            guardedMaskWrite = {
                apply = function(context, _, _, spec)
                    local mark = context.ledger:mark()
                    context.ledger:record(spec.description)
                    stored.Temperature, stored.Tint = 5750, 12
                    context.ledger:undone(mark)
                    Reply.refuse("the photo's previous masks were restored")
                end,
            },
        })

        local r = Handler.copyDevelopSettings({ source_photo_id = "10", photo_ids = { "11" } })

        assert.is_nil(r.unknown)
        assert.are.equal("11", r.failed[1].photo_id)
        assert.truthy(r.failed[1].reason:find("previous masks were restored", 1, true), r.failed[1].reason)
    end)

    it("answers unknown, without the rest, for a target whose guarded mask write raised a plain error", function()
        local masks = { { What = "Correction", CorrectionID = "C1", CorrectionMasks = {} } }
        local source = helper.fakePhoto({
            id = "10",
            path = "/s.jpg",
            developSettings = {
                Exposure2012 = 1,
                MaskGroupBasedCorrections = masks,
            },
        })
        local stored =
            { Exposure2012 = 0, MaskGroupBasedCorrections = { { What = "Correction", CorrectionID = "OLD" } } }
        local target = helper.fakePhoto({ id = "11", path = "/t.jpg", developSettings = stored })
        local _, Handler = setup({
            photos = { source, target },
            tasks = { sleep = function() end, pcall = pcall },
            guardedMaskWrite = {
                apply = function(context, _, _, spec)
                    context.ledger:record(spec.description)
                    stored.MaskGroupBasedCorrections = spec.build({})
                    error(
                        "Lightroom did not keep the mask data that was written, and the previous masks could not be"
                            .. " confirmed restored",
                        0
                    )
                end,
            },
        })

        local r = Handler.copyDevelopSettings({ source_photo_id = "10", photo_ids = { "11" } })

        assert.is_nil(r.failed)
        assert.are.equal("11", r.unknown[1].photo_id)
        assert.truthy(r.unknown[1].reason:find("the masks could not be copied", 1, true), r.unknown[1].reason)
        assert.are.equal(0, stored.Exposure2012)
    end)

    it(
        "answers unknown, not failed, for a target whose masks were replaced before the rest of the copy raised or met a busy catalog",
        function()
            local cases = {
                { name = "rest raised", reason = "cannot write the rest", restRaises = true },
                { name = "rest gate busy", reason = helper.catalogBusy("Copy Develop Settings"), busy = true },
            }
            for _, case in ipairs(cases) do
                local masks = { { What = "Correction", CorrectionID = "C1", CorrectionMasks = {} } }
                local source = helper.fakePhoto({
                    id = "10",
                    path = "/s.jpg",
                    developSettings = {
                        Exposure2012 = 1,
                        MaskGroupBasedCorrections = masks,
                    },
                })
                local stored =
                    { Exposure2012 = 0, MaskGroupBasedCorrections = { { What = "Correction", CorrectionID = "OLD" } } }
                local target = helper.fakePhoto({ id = "11", path = "/t.jpg", developSettings = stored })
                if case.restRaises then target.applyDevelopSettings = function() error("cannot write the rest") end end
                local _, Handler = setup({
                    photos = { source, target },
                    tasks = { sleep = function() end, pcall = pcall },
                    writeAccessAborts = case.busy and function(name) return name == "Copy Develop Settings" end or nil,
                    guardedMaskWrite = {
                        apply = function(context, _, _, spec)
                            local previous = stored.MaskGroupBasedCorrections
                            context.ledger:record(spec.description)
                            stored.MaskGroupBasedCorrections = spec.build({})
                            return { previous = previous }
                        end,
                    },
                })

                local r = Handler.copyDevelopSettings({ source_photo_id = "10", photo_ids = { "11" } })

                assert.are.same(masks, stored.MaskGroupBasedCorrections, case.name)
                assert.are.equal(0, stored.Exposure2012, case.name)
                assert.is_nil(r.failed, case.name)
                assert.are.equal("11", r.unknown[1].photo_id, case.name)
                assert.truthy(
                    r.unknown[1].reason:find("; written before this stopped: Copy Develop Settings", 1, true),
                    r.unknown[1].reason
                )
                assert.truthy(r.unknown[1].reason:find(case.reason, 1, true), r.unknown[1].reason)
            end
        end
    )
end)

describe("apply_develop_preset refuses a preset whose settings cannot be read", function()
    it(
        "refuses before writing, for a dry run and for the apply, when the settings are missing or too deeply nested",
        function()
            local deep = {}
            local level = deep
            for _ = 1, 40 do
                level.next = {}
                level = level.next
            end
            for _, settings in ipairs({ "unreadable", deep }) do
                local preset = fakePreset("Odd")
                preset.getSetting = function()
                    if settings == "unreadable" then return nil end
                    return settings
                end
                local photo = helper.fakePhoto({ id = "1", path = "/a.jpg" })
                local catalog, Handler = setup({ photos = { photo }, folders = { fakeFolder("User", { preset }) } })

                for _, dryRun in ipairs({ true, false }) do
                    local err = helper.failedOf(
                        function()
                            Handler.applyDevelopPreset({ photo_ids = { "1" }, preset_name = "Odd", dry_run = dryRun })
                        end
                    )
                    assert.truthy(err:find("Preset settings", 1, true))
                end
                assert.are.equal(0, catalog:getWriteAccessCount())
            end
        end
    )
end)

describe("a full copy replaces the target's masks and admits them under the process version it writes", function()
    local Reply = require "shared/Reply"
    local Store = require "fake_mask_store"

    local function recordingAdmission(log, refusal)
        local admissions = 0
        return {
            status = function() return {} end,
            requireAdmitted = function(_, processVersion)
                admissions = admissions + 1
                log[#log + 1] = "admit " .. tostring(processVersion)
                if refusal and admissions > 1 then Reply.refuse(refusal) end
            end,
        }
    end

    local function source(masks)
        return helper.fakePhoto({
            id = "10",
            path = "/s.jpg",
            developSettings = { Exposure2012 = 1, ProcessVersion = "15.4", MaskGroupBasedCorrections = masks },
        })
    end

    local function sourceMask() return { Store.correction("S", { Store.linearComponent() }) } end

    local function target(processVersion, entries, log, opts)
        opts = opts or {}
        local photo = helper.fakePhoto({ id = "11", path = "/11.jpg" })
        local store = Store.attach(photo, {
            entries = entries,
            processVersion = processVersion,
            settings = { Exposure2012 = 0 },
            writtenEmptyKept = true,
            transformWrite = opts.transformWrite,
        })
        if opts.unnamed then
            store.entries[1].CorrectionID, store.entries[1].CorrectionSyncID = nil, nil
        end
        local apply = photo.applyDevelopSettings
        photo.applyDevelopSettings = function(self, written, ...)
            local keys = {}
            for key in pairs(written) do
                keys[#keys + 1] = key
            end
            table.sort(keys)
            log[#log + 1] = "write " .. table.concat(keys, ",")
            if opts.restThrows and written.Exposure2012 ~= nil then error(opts.restThrows) end
            return apply(self, written, ...)
        end
        return photo, store
    end

    local function oldMasks()
        return {
            Store.correction("A", { Store.linearComponent({ MaskID = "A1" }) }, { CorrectionID = "A" }),
            Store.correction("B", { Store.linearComponent({ MaskID = "B1" }) }, { CorrectionID = "B" }),
        }
    end

    local function copy(photos, opts)
        opts = opts or {}
        local _, Handler = setup({ photos = photos, realGuard = true, maskWriteAdmission = opts.admission })
        return Handler.copyDevelopSettings({ source_photo_id = "10", photo_ids = { "11" } })
    end

    it("removes the target's masks through the guarded write when the source has none, and says how many", function()
        for _, sourceMasks in ipairs({ false, {} }) do
            local log = {}
            local masked = target("15.4", oldMasks(), log)

            local r = copy({ source(sourceMasks or nil), masked })

            assert.are.same({}, masked:getDevelopSettings().MaskGroupBasedCorrections)
            assert.are.equal(1, masked:getDevelopSettings().Exposure2012)
            assert.are.same({ { photo_id = "11", count = 2 } }, r.data.masks_removed)
            assert.are.same({ "write MaskGroupBasedCorrections", "write Exposure2012,ProcessVersion" }, log)
        end
    end)

    it("does not touch the masks of a maskless target when the source has none", function()
        local log = {}
        local plain = target("15.4", {}, log)

        local r = copy({ source(nil), plain })

        assert.are.equal(1, r.data.copied)
        assert.is_nil(r.data.masks_removed)
        assert.are.same({ "write Exposure2012,ProcessVersion" }, log)
    end)

    it("writes the source's process version first and admits the masks under it", function()
        local log = {}
        local older, store = target("11.0", oldMasks(), log)

        local r = copy({ source(sourceMask()), older }, { admission = recordingAdmission(log) })

        assert.are.equal(1, r.data.copied)
        assert.are.equal("S", store.entries[1].CorrectionName)
        assert.are.equal(1, #store.entries)
        assert.are.equal("15.4", older:getDevelopSettings().ProcessVersion)
        assert.are.same({
            "admit 15.4",
            "admit 15.4",
            "write ProcessVersion",
            "admit 15.4",
            "write MaskGroupBasedCorrections",
            "write Exposure2012,ProcessVersion",
        }, log)
    end)

    it(
        "fails a target with nothing written when it holds a mask Lightroom has not named, before the process version",
        function()
            local log = {}
            local older, store = target("11.0", oldMasks(), log, { unnamed = true })

            local r = copy({ source(sourceMask()), older }, { admission = recordingAdmission(log) })

            assert.are.equal("11", r.failed[1].photo_id)
            assert.truthy(r.failed[1].reason:find("has no id yet", 1, true), r.failed[1].reason)
            assert.are.same({ "admit 15.4", "admit 15.4" }, log)
            assert.are.equal(0, store.attempts)
            assert.are.equal("11.0", older:getDevelopSettings().ProcessVersion)
        end
    )

    it("fails a target with nothing written when the planned process version is not admitted", function()
        local log = {}
        local older, store = target("11.0", oldMasks(), log)

        local r = copy(
            { source(sourceMask()), older },
            { admission = recordingAdmission(log, "The photo's process version (15.4) was not exercised") }
        )

        assert.are.equal("11", r.failed[1].photo_id)
        assert.are.same({ "admit 15.4", "admit 15.4" }, log)
        assert.are.equal(0, store.attempts)
        assert.are.equal("11.0", older:getDevelopSettings().ProcessVersion)
    end)

    it("answers unknown and names the process version when the masks are refused after it was written", function()
        local log = {}
        local older, store = target("11.0", oldMasks(), log, {
            transformWrite = function(stored, writeNumber)
                if writeNumber == 1 then stored[1].LocalExposure2012 = 0.75 end
                return stored
            end,
        })

        local r = copy({ source(sourceMask()), older })

        assert.is_nil(r.failed)
        assert.are.equal("11", r.unknown[1].photo_id)
        assert.truthy(
            r.unknown[1].reason:find("written before this stopped: Set Process Version 15.4", 1, true),
            r.unknown[1].reason
        )
        assert.are.same({ "A", "B" }, { store.entries[1].CorrectionID, store.entries[2].CorrectionID })
        assert.truthy(r.unknown[1].reason:find("did not keep the mask data", 1, true), r.unknown[1].reason)
    end)

    it("answers unknown and names what was written when the rest raises after the process version and masks", function()
        local log = {}
        local older = target("11.0", oldMasks(), log, { restThrows = "cannot write the rest" })

        local r = copy({ source(sourceMask()), older })

        assert.is_nil(r.failed)
        assert.are.equal("11", r.unknown[1].photo_id)
        assert.truthy(
            r.unknown[1].reason:find("written before this stopped: Set Process Version 15.4", 1, true),
            r.unknown[1].reason
        )
        assert.truthy(r.unknown[1].reason:find("cannot write the rest", 1, true), r.unknown[1].reason)
    end)
end)

describe("a full copy refuses, before its first write to a target, what the guarded mask write would refuse", function()
    local Reply = require "shared/Reply"
    local Store = require "fake_mask_store"

    local function colorRange(points)
        return Store.correction("R", {
            {
                What = "Mask/RangeMask",
                MaskActive = true,
                CorrectionRangeMask = { Type = 1, ColorAmount = 0.5, PointModels = points },
            },
        })
    end

    local function copyOnto(sourceMasks, targetEntries, opts)
        opts = opts or {}
        local source = helper.fakePhoto({
            id = "10",
            path = "/s.jpg",
            developSettings = {
                Exposure2012 = 1,
                ProcessVersion = "15.4",
                MaskGroupBasedCorrections = sourceMasks,
            },
        })
        local target = helper.fakePhoto({ id = "11", path = "/t.jpg" })
        local store =
            Store.attach(target, { entries = targetEntries, processVersion = "11.0", settings = { Exposure2012 = 0 } })
        if opts.unnamed then
            store.entries[1].CorrectionID, store.entries[1].CorrectionSyncID = nil, nil
        end
        local _, Handler = setup({ photos = { source, target }, realGuard = true, maskWriteAdmission = opts.admission })
        return Handler.copyDevelopSettings({ source_photo_id = "10", photo_ids = { "11" } }), store, target
    end

    local function onlyFailure(r)
        assert.is_nil(r.unknown)
        assert.are.equal(1, #r.failed)
        assert.are.equal("11", r.failed[1].photo_id)
        return r.failed[1].reason
    end

    it(
        "refuses a source colour range Lightroom sampled twice, leaving the target's process version unwritten",
        function()
            local r, store, target = copyOnto({ colorRange({ "0.1 0.4 0.5 0.2 0.3 0", "0.6 0.5 0.4 0.7 0.8 0" }) }, {})

            assert.truthy(onlyFailure(r):find("exactly one PointModels entry", 1, true))
            assert.are.equal(0, store.attempts)
            assert.are.equal("11.0", target:getDevelopSettings().ProcessVersion)
        end
    )

    it("refuses a target holding a mask Lightroom has not named yet, leaving its process version unwritten", function()
        local r, store, target = copyOnto(
            { Store.correction("S", { Store.linearComponent() }) },
            { Store.correction("A", { Store.linearComponent() }) },
            { unnamed = true }
        )

        assert.truthy(onlyFailure(r):find('mask 1 ("A") has no id yet', 1, true))
        assert.are.equal(0, store.attempts)
        assert.are.equal("11.0", target:getDevelopSettings().ProcessVersion)
    end)

    it(
        "answers the admission refusal before the id refusal when a maskless source meets an unnamed masked target",
        function()
            local r, store = copyOnto({}, { Store.correction("A", { Store.linearComponent() }) }, {
                unnamed = true,
                admission = {
                    status = function() return {} end,
                    requireAdmitted = function(_, processVersion)
                        Reply.refuse("process version " .. tostring(processVersion) .. " is not admitted")
                    end,
                },
            })

            assert.truthy(onlyFailure(r):find("process version 15.4 is not admitted", 1, true))
            assert.are.equal(0, store.attempts)
        end
    )
end)

describe("a write that turns a lens profile on resolves it before it is judged", function()
    local PROFILE = "Adobe (zoom lens)"

    local function unrenderedPhoto(meta, resolves, lightroom)
        lightroom = lightroom or {}
        meta.fileFormat = "RAW"
        if lightroom.ai then
            meta.aiUpdate, meta.__aiSettings = "ok", {}
        end
        meta.developSettings = meta.developSettings
            or {
                LensProfileEnable = 0,
                LensProfileSetup = "LensDefaults",
                LensProfileDistortionScale = 100,
                LensProfileVignettingScale = 100,
            }
        local photo = helper.fakePhoto(meta)
        local writes, thumbnails = {}, { count = 0, startedAt = {}, doneAt = {}, refreshes = 0 }
        local apply = photo.applyDevelopSettings
        photo.applyDevelopSettings = function(self, settings, ...)
            local wasOn = self:getDevelopSettings().LensProfileEnable == 1
            writes[#writes + 1] = deepCopy(settings)
            thumbnails.startedAt[#writes] = helper.clock
            if #writes == 1 and lightroom.firstWriteSeconds then
                helper.clock = helper.clock + lightroom.firstWriteSeconds
            end
            apply(self, settings, ...)
            local stored = self:getDevelopSettings()
            if settings.LensProfileEnable == 1 and not wasOn then
                for _, key in ipairs({ "LensProfileDistortionScale", "LensProfileVignettingScale" }) do
                    if stored[key] ~= nil then stored[key] = 100 end
                end
            end
            thumbnails.doneAt[#writes] = helper.clock
        end
        local presetApplied = false
        local function render()
            local stored = photo:getDevelopSettings()
            if resolves and stored.LensProfileEnable == 1 then
                if presetApplied then
                    presetApplied = false
                    stored.LensProfileSetup = "LensDefaults"
                    stored.LensProfileDistortionScale, stored.LensProfileVignettingScale = 100, 100
                end
                stored.LensProfileName = PROFILE
                if stored.LensProfileDistortionScale ~= 100 or stored.LensProfileVignettingScale ~= 100 then
                    stored.LensProfileSetup = "Custom"
                end
            end
        end
        local applyPreset = photo.applyDevelopPreset
        photo.applyDevelopPreset = function(self, preset, ...)
            applyPreset(self, preset, ...)
            local stored = self:getDevelopSettings()
            if preset:getSetting().LensProfileEnable == 1 then
                presetApplied = true
                for _, key in ipairs({
                    "LensProfileSetup",
                    "LensProfileDistortionScale",
                    "LensProfileVignettingScale",
                    "LensProfileName",
                    "LensProfileFilename",
                    "LensProfileDigest",
                    "LensProfileIsEmbedded",
                }) do
                    stored[key] = nil
                end
            end
        end
        if lightroom.ai then
            local compute = photo.updateAISettings
            photo.updateAISettings = function(...)
                compute(...)
                render()
            end
        end
        local live = false
        local set = { image = "image-" .. meta.id }
        set.hasLivePreviewData = function() return live end
        set.makeRequest = function()
            thumbnails.refreshes = thumbnails.refreshes + 1
            return {
                getState = function()
                    if not lightroom.refreshRenders then return "processing" end
                    live = false
                    render()
                    return "done"
                end,
                cancelRequest = function() end,
            }
        end
        photo.requestJpegThumbnail = function(_, _, _, callback)
            thumbnails.count = thumbnails.count + 1
            local delivery = (lightroom.deliveries or {})[thumbnails.count] or "fresh"
            local request = { requestSet = set }
            if delivery == "fresh" then
                live = false
                render()
                request.preview = { validated = true, quality = "final" }
                callback("jpeg")
            elseif delivery == "kept" then
                live = true
                request.preview = { isLivePreview = true }
                callback("stale")
            elseif delivery == "error" then
                callback(nil, "broken")
            end
            return request
        end
        return photo, writes, thumbnails
    end

    it(
        "lens_enable_with_scale_resolves_then_doses: enables, renders, then writes the scale and answers done",
        function()
            local photo, writes, thumbnails = unrenderedPhoto({ id = "1" }, true)
            local _, Handler = setup({ photos = { photo } })

            local reply = Handler.setDevelopSettings(
                { photo_id = "1", settings = { LensProfileEnable = 1, LensProfileDistortionScale = 150 } },
                helper.requestContext()
            )

            assert.is_nil(reply.problem)
            assert.is_nil(reply.unknown)
            assert.is_nil(reply.warnings)
            assert.are.same({ LensProfileEnable = 1, LensProfileDistortionScale = 150 }, reply.data.settings)
            assert.are.same({ { LensProfileEnable = 1 }, { LensProfileDistortionScale = 150 } }, writes)
            local stored = photo:getDevelopSettings()
            assert.are.equal(PROFILE, stored.LensProfileName)
            assert.are.equal("Custom", stored.LensProfileSetup)
            assert.are.equal(150, stored.LensProfileDistortionScale)
            assert.are.equal(2, thumbnails.count)
        end
    )

    it(
        "lens_held_scale_waits_for_normalising: writes the held scale a second after the turn-on's gate returns",
        function()
            local photo, writes, rendering = unrenderedPhoto({ id = "1" }, true, { firstWriteSeconds = 1.2 })
            local _, Handler = setup({ photos = { photo } })

            Handler.setDevelopSettings(
                { photo_id = "1", settings = { LensProfileEnable = 1, LensProfileDistortionScale = 150 } },
                helper.requestContext()
            )

            assert.are.equal(2, #writes)
            assert.is_true(rendering.startedAt[2] - rendering.doneAt[1] >= 1)
        end
    )

    it("lens_enable_alone_resolves: leaves the profile resolved when the call answers", function()
        local photo, writes, thumbnails = unrenderedPhoto({ id = "1" }, true)
        local _, Handler = setup({ photos = { photo } })

        local reply = Handler.setDevelopSettings(
            { photo_id = "1", settings = { LensProfileEnable = 1 } },
            helper.requestContext()
        )

        assert.is_nil(reply.problem)
        assert.is_nil(reply.warnings)
        assert.are.same({ { LensProfileEnable = 1 } }, writes)
        assert.are.equal(PROFILE, photo:getDevelopSettings().LensProfileName)
        assert.are.equal(1, thumbnails.count)
    end)

    it(
        "lens_scale_on_an_unresolved_profile_renders: a scale on an enabled, unresolved profile answers without the warning",
        function()
            local photo, writes = unrenderedPhoto({
                id = "1",
                developSettings = {
                    LensProfileEnable = 1,
                    LensProfileSetup = "LensDefaults",
                    LensProfileDistortionScale = 100,
                },
            }, true)
            local _, Handler = setup({ photos = { photo } })

            local reply = Handler.setDevelopSettings(
                { photo_id = "1", settings = { LensProfileDistortionScale = 150 } },
                helper.requestContext()
            )

            assert.is_nil(reply.problem)
            assert.is_nil(reply.warnings)
            assert.are.same({ { LensProfileDistortionScale = 150 } }, writes)
            assert.are.equal("Custom", photo:getDevelopSettings().LensProfileSetup)
        end
    )

    it(
        "lens_unresolved_after_render_warns: keeps the scale and names that a render did not resolve the profile",
        function()
            local photo, writes, thumbnails = unrenderedPhoto({ id = "1" }, false)
            local _, Handler = setup({ photos = { photo } })

            local reply = Handler.setDevelopSettings(
                { photo_id = "1", settings = { LensProfileEnable = 1, LensProfileDistortionScale = 150 } },
                helper.requestContext()
            )

            assert.is_nil(reply.problem)
            assert.are.same({ LensProfileEnable = 1, LensProfileDistortionScale = 150 }, reply.data.settings)
            assert.are.same({ { LensProfileEnable = 1 }, { LensProfileDistortionScale = 150 } }, writes)
            assert.are.equal(2, thumbnails.count)
            assert.are.equal(1, #reply.warnings)
            assert.matches("LensProfileDistortionScale on photo 1", reply.warnings[1])
            assert.matches("even after Lightroom rendered it", reply.warnings[1])
        end
    )

    local OPEN_AFTER_WRITE = "Lightroom resolved the lens profile of photo 1 but did not confirm a render after"
        .. " LensProfileDistortionScale was written, so LensProfileSetup can still change at its next render:"
        .. " the photo was open in Develop, so its render after the write could not be confirmed"

    local function shownInDevelop(photo, opts)
        local module = opts.module or "develop"
        local catalog, Handler = setup({
            photos = { photo },
            applicationView = {
                getCurrentModuleName = function() return module end,
                switchToModule = function() end,
            },
            tasks = {
                pcall = pcall,
                sleep = function()
                    module = "develop"
                    if opts.developRenders then opts.developRenders(photo:getDevelopSettings()) end
                end,
            },
        })
        catalog.getTargetPhoto = function() return photo end
        return Handler, catalog
    end

    local function resolvesName(stored)
        if stored.LensProfileEnable == 1 then stored.LensProfileName = PROFILE end
    end

    for _, case in ipairs({
        {
            "answers without a warning once Develop's render turns LensProfileSetup Custom",
            function(stored)
                resolvesName(stored)
                if stored.LensProfileDistortionScale ~= 100 then stored.LensProfileSetup = "Custom" end
            end,
            nil,
        },
        {
            "warns while LensProfileSetup is not Custom after the held write",
            resolvesName,
            { OPEN_AFTER_WRITE },
        },
    }) do
        it("lens_open_in_develop_requests_no_thumbnail: " .. case[1], function()
            local photo, writes, thumbnails = unrenderedPhoto({ id = "1" }, true)
            local Handler = shownInDevelop(photo, { developRenders = case[2] })

            local reply = Handler.setDevelopSettings(
                { photo_id = "1", settings = { LensProfileEnable = 1, LensProfileDistortionScale = 150 } },
                helper.requestContext()
            )

            assert.are.equal(0, thumbnails.count)
            assert.are.equal(PROFILE, photo:getDevelopSettings().LensProfileName)
            assert.is_nil(reply.problem)
            assert.are.same(case[3], reply.warnings)
            assert.are.same({ { LensProfileEnable = 1 }, { LensProfileDistortionScale = 150 } }, writes)
        end)
    end

    it(
        "lens_opened_in_develop_before_the_held_write_warns: a photo opened in Develop after its first render confirms no render after the scale",
        function()
            local photo, writes, thumbnails = unrenderedPhoto({ id = "1" }, true)
            local Handler = shownInDevelop(photo, { module = "library" })

            local reply = Handler.setDevelopSettings(
                { photo_id = "1", settings = { LensProfileEnable = 1, LensProfileDistortionScale = 150 } },
                helper.requestContext()
            )

            assert.are.equal(1, thumbnails.count)
            assert.is_nil(reply.problem)
            assert.are.same({ LensProfileEnable = 1, LensProfileDistortionScale = 150 }, reply.data.settings)
            assert.are.same({ { LensProfileEnable = 1 }, { LensProfileDistortionScale = 150 } }, writes)
            assert.are.equal("LensDefaults", photo:getDevelopSettings().LensProfileSetup)
            assert.are.same({ OPEN_AFTER_WRITE }, reply.warnings)
        end
    )

    it(
        "lens_unresolved_in_develop_warns: names a turn-on that resolved no profile while the photo was open in Develop",
        function()
            local photo, writes, thumbnails = unrenderedPhoto({ id = "1" }, false)
            local Handler = shownInDevelop(photo, {})

            local reply = Handler.setDevelopSettings(
                { photo_id = "1", settings = { LensProfileEnable = 1 } },
                helper.requestContext()
            )

            assert.are.equal(0, thumbnails.count)
            assert.is_nil(reply.problem)
            assert.are.same({ { LensProfileEnable = 1 } }, writes)
            assert.are.same({
                "LensProfileEnable on photo 1 corrects nothing until a lens profile resolves:"
                    .. " Lightroom resolved no lens profile for it while it was open in Develop",
            }, reply.warnings)
        end
    )

    it(
        "lens_no_time_to_render: a turn-on left no time to render requests no thumbnail and answers what it wrote",
        function()
            local photo, writes, thumbnails = unrenderedPhoto({ id = "1" }, true, { firstWriteSeconds = 28.5 })
            local _, Handler = setup({ photos = { photo } })

            local reply = Handler.setDevelopSettings(
                { photo_id = "1", settings = { LensProfileEnable = 1 } },
                helper.requestContext(30)
            )

            assert.are.equal(0, thumbnails.count)
            assert.are.same({ { LensProfileEnable = 1 } }, writes)
            assert.is_nil(reply.warnings)
            assert.are.same({
                {
                    photo_id = "1",
                    reason = "written; not read back within the time budget; written before this stopped: Set Develop Settings",
                },
            }, reply.unknown)
        end
    )

    it(
        "lens_no_time_to_render: a held scale on the photo open in Develop starts no saved-settings poll inside the reserve and is still written",
        function()
            local photo, writes, thumbnails = unrenderedPhoto({ id = "1" }, false, { firstWriteSeconds = 28.5 })
            local Handler, catalog = shownInDevelop(photo, {})
            local readsAfterWrite = {}
            local read = photo.getDevelopSettings
            photo.getDevelopSettings = function(self)
                if #writes > 0 and catalog:isInsideReadAccess() then
                    readsAfterWrite[#readsAfterWrite + 1] = helper.clock
                    helper.clock = helper.clock + 1.6
                end
                return read(self)
            end

            local answered, reply = pcall(
                Handler.setDevelopSettings,
                { photo_id = "1", settings = { LensProfileEnable = 1, LensProfileDistortionScale = 150 } },
                helper.requestContext(30)
            )

            assert.are.equal(0, thumbnails.count)
            assert.are.same({}, readsAfterWrite)
            assert.is_true(answered, reply)
            assert.are.same({ { LensProfileEnable = 1 }, { LensProfileDistortionScale = 150 } }, writes)
            assert.are.equal(150, read(photo).LensProfileDistortionScale)
            assert.is_nil(reply.warnings)
            assert.are.same({
                {
                    photo_id = "1",
                    reason = "written; not read back within the time budget; written before this stopped: Set Develop Settings",
                },
            }, reply.unknown)
        end
    )

    it("lens_named_copy_resolves_then_doses: a named copy of the enable and a scale answers copied", function()
        local source = helper.fakePhoto({
            id = "10",
            fileFormat = "RAW",
            developSettings = {
                LensProfileEnable = 1,
                LensProfileSetup = "Custom",
                LensProfileName = PROFILE,
                LensProfileDistortionScale = 150,
            },
        })
        local target, writes = unrenderedPhoto({ id = "11" }, true)
        local _, Handler = setup({ photos = { source, target } })

        local reply = Handler.copyDevelopSettings({
            source_photo_id = "10",
            photo_ids = { "11" },
            settings = { "LensProfileEnable", "LensProfileDistortionScale" },
        }, helper.requestContext())

        assert.is_nil(reply.problem)
        assert.is_nil(reply.unknown)
        assert.are.equal(1, reply.data.copied)
        assert.are.same({ { LensProfileEnable = 1 }, { LensProfileDistortionScale = 150 } }, writes)
        assert.are.equal("Custom", target:getDevelopSettings().LensProfileSetup)
        assert.are.equal(150, target:getDevelopSettings().LensProfileDistortionScale)
    end)

    local ENABLE_AND_SCALE = { LensProfileEnable = 1, LensProfileDistortionScale = 150 }

    local function setOne(Handler, settings)
        return Handler.setDevelopSettings({ photo_id = "1", settings = deepCopy(settings) }, helper.requestContext())
    end

    it("lens_kept_copy_is_refreshed: a thumbnail Lightroom kept from Develop is refreshed into a render", function()
        local photo, writes, thumbnails = unrenderedPhoto(
            { id = "1" },
            true,
            { deliveries = { "kept" }, refreshRenders = true }
        )
        local _, Handler = setup({ photos = { photo } })

        local reply = setOne(Handler, { LensProfileEnable = 1 })

        assert.is_nil(reply.problem)
        assert.is_nil(reply.warnings)
        assert.are.same({ { LensProfileEnable = 1 } }, writes)
        assert.are.equal(1, thumbnails.refreshes)
        assert.are.equal(PROFILE, photo:getDevelopSettings().LensProfileName)
    end)

    for _, case in ipairs({
        {
            "a kept copy Lightroom does not refresh",
            "kept",
            "Lightroom's thumbnail of the photo was the copy it kept from Develop, which can predate the photo's"
                .. " latest edits, and the call's time ran out before a fresh one arrived",
        },
        { "a thumbnail that fails", "error", "Preview failed: broken" },
        { "a thumbnail that never arrives", "never", "Preview not ready before the request's time ran out" },
    }) do
        it("lens_unconfirmed_render_named: names " .. case[1] .. " instead of calling it a render", function()
            local photo, writes = unrenderedPhoto({ id = "1" }, true, { deliveries = { case[2], case[2] } })
            local _, Handler = setup({ photos = { photo } })

            local reply = setOne(Handler, ENABLE_AND_SCALE)

            assert.is_nil(reply.problem)
            assert.are.same({ { LensProfileEnable = 1 }, { LensProfileDistortionScale = 150 } }, writes)
            assert.are.same({
                "LensProfileDistortionScale on photo 1 has no effect until a lens profile resolves:"
                    .. " Lightroom resolved no lens profile for it, and its render was not confirmed: "
                    .. case[3],
            }, reply.warnings)
        end)
    end

    it(
        "lens_second_render_unconfirmed_warns: names a held scale whose render failed after the profile resolved",
        function()
            local photo, writes = unrenderedPhoto({ id = "1" }, true, { deliveries = { "fresh", "error" } })
            local _, Handler = setup({ photos = { photo } })

            local reply = setOne(Handler, ENABLE_AND_SCALE)

            assert.is_nil(reply.problem)
            assert.are.same(ENABLE_AND_SCALE, reply.data.settings)
            assert.are.same({ { LensProfileEnable = 1 }, { LensProfileDistortionScale = 150 } }, writes)
            assert.are.equal(PROFILE, photo:getDevelopSettings().LensProfileName)
            assert.are.same({
                "Lightroom resolved the lens profile of photo 1 but did not confirm a render after"
                    .. " LensProfileDistortionScale was written, so LensProfileSetup can still change at its next render:"
                    .. " Preview failed: broken",
            }, reply.warnings)
        end
    )

    local UNRESOLVED_ENABLE = "LensProfileEnable on photo %s corrects nothing until a lens profile resolves:"
        .. " Lightroom resolved no lens profile for it, even after Lightroom rendered it"

    for _, case in ipairs({
        { "set_develop_settings", function(Handler) return setOne(Handler, { LensProfileEnable = 1 }) end },
        {
            "set_develop_settings_batch",
            function(Handler)
                return Handler.setDevelopSettingsBatch(
                    { photos = { { photo_id = "1", settings = { LensProfileEnable = 1 } } } },
                    helper.requestContext()
                )
            end,
        },
    }) do
        it("lens_enable_alone_unresolved_warns: " .. case[1] .. " names a turn-on that resolved no profile", function()
            local photo = unrenderedPhoto({ id = "1" }, false)
            local _, Handler = setup({ photos = { photo } })

            local reply = case[2](Handler)

            assert.is_nil(reply.problem)
            assert.are.same({ string.format(UNRESOLVED_ENABLE, "1") }, reply.warnings)
        end)
    end

    local function resolvedSource(settings)
        local developSettings = { LensProfileEnable = 1, LensProfileSetup = "Custom", LensProfileName = PROFILE }
        for key, value in pairs(settings) do
            developSettings[key] = value
        end
        return helper.fakePhoto({ id = "10", fileFormat = "RAW", developSettings = developSettings })
    end

    for _, case in ipairs({
        {
            { "LensProfileEnable", "LensProfileDistortionScale" },
            "LensProfileDistortionScale on photo 11 has no effect until a lens profile resolves:"
                .. " Lightroom resolved no lens profile for it, even after Lightroom rendered it",
        },
        { { "LensProfileEnable" }, string.format(UNRESOLVED_ENABLE, "11") },
    }) do
        it("lens_copy_unresolved_warns: a copy of " .. table.concat(case[1], " and ") .. " names the target", function()
            local source = resolvedSource({ LensProfileDistortionScale = 150 })
            local target = unrenderedPhoto({ id = "11" }, false)
            local _, Handler = setup({ photos = { source, target } })

            local reply = Handler.copyDevelopSettings(
                { source_photo_id = "10", photo_ids = { "11" }, settings = case[1] },
                helper.requestContext()
            )

            assert.is_nil(reply.problem)
            assert.is_nil(reply.unknown)
            assert.are.equal(1, reply.data.copied)
            assert.are.same({ case[2] }, reply.warnings)
        end)
    end

    local ENABLED_UNRESOLVED = {
        LensProfileEnable = 1,
        LensProfileSetup = "LensDefaults",
        LensProfileDistortionScale = 100,
        LensProfileVignettingScale = 100,
    }

    for _, key in ipairs({ "LensProfileDistortionScale", "LensProfileVignettingScale" }) do
        it("lens_scale_copy_resolves_the_target: a copy of " .. key .. " alone answers copied", function()
            local source = resolvedSource({ [key] = 150 })
            local target, writes = unrenderedPhoto({ id = "11", developSettings = deepCopy(ENABLED_UNRESOLVED) }, true)
            local _, Handler = setup({ photos = { source, target } })

            local reply = Handler.copyDevelopSettings(
                { source_photo_id = "10", photo_ids = { "11" }, settings = { key } },
                helper.requestContext()
            )

            assert.is_nil(reply.problem)
            assert.is_nil(reply.unknown)
            assert.is_nil(reply.warnings)
            assert.are.equal(1, reply.data.copied)
            assert.are.same({ { [key] = 150 } }, writes)
            assert.are.equal(PROFILE, target:getDevelopSettings().LensProfileName)
            assert.are.equal("Custom", target:getDevelopSettings().LensProfileSetup)
        end)
    end

    it(
        "lens_scale_turned_off_does_not_warn: a scale written with LensProfileEnable 0 is no dose to warn about",
        function()
            local photo, writes, thumbnails = unrenderedPhoto({ id = "1" }, true)
            local _, Handler = setup({ photos = { photo } })

            local reply = setOne(Handler, { LensProfileEnable = 0, LensProfileDistortionScale = 150 })

            assert.is_nil(reply.problem)
            assert.is_nil(reply.warnings)
            assert.are.same({ { LensProfileEnable = 0, LensProfileDistortionScale = 150 } }, writes)
            assert.are.equal(0, thumbnails.count)
        end
    )

    it(
        "lens_full_copy_from_an_off_source_does_not_warn: the source's own off profile travels without a warning",
        function()
            local source = helper.fakePhoto({
                id = "10",
                fileFormat = "RAW",
                developSettings = {
                    LensProfileEnable = 0,
                    LensProfileSetup = "LensDefaults",
                    LensProfileDistortionScale = 100,
                    LensProfileVignettingScale = 100,
                    Exposure2012 = 0.5,
                },
            })
            local target, _, thumbnails = unrenderedPhoto({ id = "11" }, true)
            local _, Handler = setup({ photos = { source, target } })

            local reply =
                Handler.copyDevelopSettings({ source_photo_id = "10", photo_ids = { "11" } }, helper.requestContext())

            assert.is_nil(reply.problem)
            assert.is_nil(reply.unknown)
            assert.is_nil(reply.warnings)
            assert.are.equal(1, reply.data.copied)
            assert.are.equal(0, thumbnails.count)
        end
    )

    it("lens_scale_copy_checks_a_resolved_target: a lens identity the copy did not cause stays a change", function()
        local source = resolvedSource({ LensProfileDistortionScale = 150 })
        local resolvedTarget = deepCopy(ENABLED_UNRESOLVED)
        resolvedTarget.LensProfileName = PROFILE
        local target = unrenderedPhoto({ id = "11", developSettings = resolvedTarget }, true)
        local write = target.applyDevelopSettings
        target.applyDevelopSettings = function(self, settings, ...)
            write(self, settings, ...)
            self:getDevelopSettings().LensProfileName = "Another lens"
        end
        local _, Handler = setup({ photos = { source, target } })

        local reply = Handler.copyDevelopSettings(
            { source_photo_id = "10", photo_ids = { "11" }, settings = { "LensProfileDistortionScale" } },
            helper.requestContext()
        )

        local unknown = reply.unknown or { { reason = "the target was not unknown" } }
        assert.are.equal(1, #unknown)
        assert.matches("settings the copy did not write changed: LensProfileName", unknown[1].reason, 1, true)
    end)

    local function unrenderedOff(resolves)
        return unrenderedPhoto(
            { id = "1", developSettings = { LensProfileEnable = 0, LensProfileSetup = "LensDefaults" } },
            resolves
        )
    end

    local function lensPreset(photo, settings)
        local preset = fakePreset("Lens dose", { settings = settings })
        return setup({ photos = { photo }, folders = { fakeFolder("User", { preset }) } })
    end

    local function presetOnRoute(route, photo, settings, budgetSeconds)
        local catalog, Handler = lensPreset(photo, settings)
        local context = helper.requestContext(budgetSeconds)
        if route == "apply" then
            return Handler.applyDevelopPreset({ photo_ids = { "1" }, preset_name = "Lens dose" }, context), context
        end
        local apply = Handler.temporaryDevelopment(context, catalog, { preset = { preset_name = "Lens dose" } }, "7")
        apply(photo, {}, 0)
        return { warnings = #context.warnings > 0 and context.warnings or nil }, context
    end

    for _, route in ipairs({ "apply", "temporary copy" }) do
        it(
            "lens_preset_resolves_then_doses: a preset that turns the profile on with a scale keeps the scale on "
                .. route,
            function()
                local photo, writes, thumbnails = unrenderedOff(true)

                local reply = presetOnRoute(route, photo, { LensProfileEnable = 1, LensProfileDistortionScale = 150 })

                assert.is_nil(reply.problem)
                assert.is_nil(reply.unknown)
                assert.is_nil(reply.warnings)
                if route == "apply" then
                    assert.are.equal(1, reply.data.applied)
                    assert.is_nil(reply.data.not_stored)
                end
                assert.are.same({ { LensProfileDistortionScale = 150 } }, writes)
                local stored = photo:getDevelopSettings()
                assert.are.equal(PROFILE, stored.LensProfileName)
                assert.are.equal(150, stored.LensProfileDistortionScale)
                assert.are.equal("Custom", stored.LensProfileSetup)
                assert.are.equal(2, thumbnails.count)
            end
        )
    end

    local RESOLVED = {
        LensProfileEnable = 1,
        LensProfileSetup = "LensDefaults",
        LensProfileName = PROFILE,
        LensProfileDistortionScale = 100,
        LensProfileVignettingScale = 100,
    }

    local SUBJECT_MASKS = { { CorrectionMasks = { { What = "Mask/Image", MaskSubType = 1 } } } }

    for _, route in ipairs({ "apply", "temporary copy" }) do
        for _, masks in ipairs({ "no mask", "a Subject mask" }) do
            it(
                "lens_preset_over_a_resolved_profile: a preset with "
                    .. masks
                    .. " that turns the profile on keeps its scale on "
                    .. route,
                function()
                    local ai = masks ~= "no mask"
                    local photo, writes, thumbnails = unrenderedPhoto(
                        { id = "1", developSettings = deepCopy(RESOLVED) },
                        true,
                        { ai = ai }
                    )
                    local settings = { LensProfileEnable = 1, LensProfileDistortionScale = 150 }
                    if ai then settings.MaskGroupBasedCorrections = deepCopy(SUBJECT_MASKS) end

                    local reply, context = presetOnRoute(route, photo, settings)

                    assert.is_nil(reply.problem)
                    assert.is_nil(reply.unknown)
                    assert.is_nil(reply.warnings)
                    assert.are.same({}, context.warnings)
                    if route == "apply" then
                        assert.are.equal(1, reply.data.applied)
                        assert.are.equal(ai and 1 or 0, reply.data.ai_updated)
                        assert.is_nil(reply.data.not_stored)
                    end
                    assert.are.same({ { LensProfileDistortionScale = 150 } }, writes)
                    local stored = photo:getDevelopSettings()
                    assert.are.equal(PROFILE, stored.LensProfileName)
                    assert.are.equal(150, stored.LensProfileDistortionScale)
                    assert.are.equal("Custom", stored.LensProfileSetup)
                    assert.are.equal(2, thumbnails.count)
                end
            )
        end
    end

    for _, route in ipairs({ "apply", "temporary copy" }) do
        it(
            "lens_preset_unconfirmed_render_keeps_the_compute_warning: the AI compute reports the Setup it switched"
                .. " after the held scale's render was not confirmed on "
                .. route,
            function()
                local photo, writes, thumbnails = unrenderedPhoto(
                    { id = "1", developSettings = deepCopy(RESOLVED) },
                    true,
                    { ai = true, deliveries = { "fresh", "error" } }
                )
                local settings = { LensProfileEnable = 1, LensProfileDistortionScale = 150 }
                settings.MaskGroupBasedCorrections = deepCopy(SUBJECT_MASKS)

                local reply, context = presetOnRoute(route, photo, settings)

                assert.is_nil(reply.problem)
                assert.is_nil(reply.unknown)
                assert.are.same({
                    "Photo 1: Update AI Settings also changed LensProfileSetup (was LensDefaults, now Custom)"
                        .. " on the photo, which is not rolled back",
                }, context.warnings)
                assert.are.same({ { LensProfileDistortionScale = 150 } }, writes)
                assert.are.equal(2, thumbnails.count)
                local stored = photo:getDevelopSettings()
                assert.are.equal(150, stored.LensProfileDistortionScale)
                assert.are.equal("Custom", stored.LensProfileSetup)
            end
        )
    end

    for _, route in ipairs({ { "apply", "1" }, { "temporary copy", "7" } }) do
        for _, case in ipairs({
            { "an enabled unresolved profile that resolves", ENABLED_UNRESOLVED, true, 1 },
            { "an enabled profile that never resolves", ENABLED_UNRESOLVED, false, 1 },
            { "a resolved profile", RESOLVED, true, 0 },
        }) do
            it(
                "lens_preset_scale_alone: a preset that only sets a scale over " .. case[1] .. " on " .. route[1],
                function()
                    local photo, writes, thumbnails =
                        unrenderedPhoto({ id = "1", developSettings = deepCopy(case[2]) }, case[3])

                    local reply = presetOnRoute(route[1], photo, { LensProfileDistortionScale = 150 })

                    assert.is_nil(reply.problem)
                    assert.is_nil(reply.unknown)
                    if case[3] then
                        assert.is_nil(reply.warnings)
                    else
                        assert.are.same({
                            "LensProfileDistortionScale on photo "
                                .. route[2]
                                .. " has no effect until a lens profile resolves:"
                                .. " Lightroom resolved no lens profile for it, even after Lightroom rendered it",
                        }, reply.warnings)
                    end
                    assert.are.same({}, writes)
                    assert.are.equal(case[4], thumbnails.count)
                    local stored = photo:getDevelopSettings()
                    assert.are.equal(150, stored.LensProfileDistortionScale)
                    assert.are.equal(case[3] and PROFILE or nil, stored.LensProfileName)
                end
            )
        end
    end

    for _, route in ipairs({
        { "apply", {} },
        { "set", { { LensProfileEnable = 1, LensProfileDistortionScale = 100 } } },
    }) do
        it(
            "lens_full_correction_is_not_held: a scale of 100 turned on with the profile is written once on "
                .. route[1],
            function()
                local photo, writes, thumbnails = unrenderedPhoto({ id = "1" }, true)
                local settings = { LensProfileEnable = 1, LensProfileDistortionScale = 100 }

                local reply
                if route[1] == "apply" then
                    reply = presetOnRoute("apply", photo, settings)
                    assert.are.equal(1, reply.data.applied)
                else
                    local _, Handler = setup({ photos = { photo } })
                    reply = Handler.setDevelopSettings({ photo_id = "1", settings = settings }, helper.requestContext())
                end

                assert.is_nil(reply.problem)
                assert.is_nil(reply.unknown)
                assert.is_nil(reply.warnings)
                assert.are.same(route[2], writes)
                assert.are.equal(1, thumbnails.count)
                local stored = photo:getDevelopSettings()
                assert.are.equal(PROFILE, stored.LensProfileName)
                assert.are.equal(100, stored.LensProfileDistortionScale)
                assert.are.equal("LensDefaults", stored.LensProfileSetup)
            end
        )
    end

    it("lens_preset_unresolved_warns: a temporary copy's preset names the source photo in the lens warning", function()
        local photo = unrenderedOff(false)

        local reply =
            presetOnRoute("temporary copy", photo, { LensProfileEnable = 1, LensProfileDistortionScale = 150 })

        assert.are.same({
            "LensProfileDistortionScale on photo 7 has no effect until a lens profile resolves:"
                .. " Lightroom resolved no lens profile for it, even after Lightroom rendered it",
        }, reply.warnings)
    end)

    it("lens_preset_reserves_the_resolution: a lens preset starts no photo the time budget cannot resolve", function()
        local photo, _, thumbnails = unrenderedOff(true)

        local reply = presetOnRoute("apply", photo, { LensProfileEnable = 1, LensProfileDistortionScale = 150 }, 30)

        assert.is_nil(reply.data)
        assert.are.same({ "1" }, reply.remaining)
        assert.are.equal(0, photo:getDevelopSettings().LensProfileEnable)
        assert.are.equal(0, thumbnails.count)
    end)
end)
