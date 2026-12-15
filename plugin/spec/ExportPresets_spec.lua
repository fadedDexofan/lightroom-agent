local helper = require "spec_helper"
local Fake = require "fake_export_presets"

local BLUESKY, SPECIFIC_FOLDER = Fake.BLUESKY, Fake.SPECIFIC_FOLDER
local ROOT = Fake.ROOT
local CATALOG_ROOT = "/cat/Lightroom Settings/Export Presets"
local defaultFiles, fakeFs, setup = Fake.defaultFiles, Fake.fakeFs, Fake.setup

local function byName(presets, name)
    for _, preset in ipairs(presets) do
        if preset.name == name then return preset end
    end
    return nil
end

describe("ExportPresets.list", function()
    it("lists every .lrtemplate with a summary of its settings", function()
        local _, Handler = setup()
        local r = Handler.listExportPresets({})

        assert.are.equal(5, r.count)
        local bluesky = byName(r.presets, "BlueSky")
        assert.are.equal("User Presets", bluesky.folder)
        assert.are.equal("user", bluesky.scope)
        assert.are.equal(ROOT .. "/User Presets/BlueSky.lrtemplate", bluesky.file)
        assert.are.equal("98B51E14-B94C-45A7-894A-341998926014", bluesky.id)
        assert.is_true(bluesky.usable)
        assert.are.equal("JPEG", bluesky.format)
        assert.are.equal(80, bluesky.quality)
        assert.are.same({ type = "megapixels", megapixels = 1 }, bluesky.size)
        assert.are.equal("Bsky - {{com.adobe.title}} {{image_originalName}}", bluesky.file_naming)
        assert.are.equal("desktop", bluesky.destination_type)
        assert.is_true(bluesky.has_fixed_destination)
        assert.is_nil(bluesky.value)
        assert.are.same({
            export_colorSpace = "sRGB",
            outputSharpeningOn = true,
            removeLocationMetadata = true,
            renamingTokensOn = true,
            tokens = "Bsky - {{com.adobe.title}} {{image_originalName}}",
        }, bluesky.settings)
        assert.is_nil(bluesky.settings_left_out)
        assert.is_nil(byName(r.presets, "To Prints").settings)
    end)

    for _, case in ipairs({
        { name = "another export service", value = 'exportServiceProvider = "com.example.upload"' },
        { name = "a setting that would hang the export", value = "jpeg_quality = 90" },
    }) do
        it("lists no settings for a preset unusable because of " .. case.name, function()
            local value = case.value .. ', outputSharpeningOn = true, extensionCase = "Title"'
            local files = {
                [ROOT .. "/F/Unusable.lrtemplate"] = 's = { title = "Unusable", type = "Export", value = { '
                    .. value
                    .. " } }",
            }
            local Presets = setup({ files = files })
            local listed = Presets.list()[1]
            assert.is_false(listed.usable)
            assert.is_nil(listed.settings)
            assert.is_nil(listed.settings_left_out)
        end)
    end

    it("treats a preset without a service as Hard Drive", function()
        local _, Handler = setup()
        local editing = byName(Handler.listExportPresets({}).presets, "For Editing")
        assert.is_true(editing.usable)
        assert.is_false(editing.has_fixed_destination)
    end)

    it("marks other export services unusable and resolves LOC titles", function()
        local _, Handler = setup()
        local dxo = byName(Handler.listExportPresets({}).presets, "Process instantly with DxO PureRAW 6")
        assert.is_false(dxo.usable)
        assert.are.equal("exports through DxO PureRAW 6, not Hard Drive", dxo.unusable_reason)
        assert.are.equal("DxO PureRAW 6", dxo.internal_name)
    end)

    it("lists an unreadable preset under its file name with the reason", function()
        local _, Handler = setup()
        local broken = byName(Handler.listExportPresets({}).presets, "Broken")
        assert.is_false(broken.usable)
        assert.truthy(broken.unusable_reason:find("could not read preset", 1, true))
    end)

    it("reports a specific folder with its subfolder", function()
        local _, Handler = setup()
        local prints = byName(Handler.listExportPresets({}).presets, "To Prints")
        assert.are.equal("/prints/Batch", prints.destination_folder)
    end)

    it("leaves out a subfolder that is off or empty", function()
        local Presets = setup()
        assert.are.equal("/prints", Presets.specificFolderPath("/prints", false, "Batch"))
        assert.are.equal("/prints", Presets.specificFolderPath("/prints", true, ""))
        assert.are.equal("/prints", Presets.specificFolderPath("/prints", true, nil))
    end)

    it("filters by folder", function()
        local _, Handler = setup()
        local r = Handler.listExportPresets({ folder = "User Presets" })
        assert.are.equal(3, r.count)
        assert.are.equal(0, Handler.listExportPresets({ folder = "Nope" }).count)
    end)

    it("includes presets stored with the catalog, after user presets", function()
        local files = defaultFiles()
        files[CATALOG_ROOT .. "/User Presets/Catalog Only.lrtemplate"] =
            SPECIFIC_FOLDER:gsub("To Prints", "Catalog Only")
        local _, Handler = setup({ files = files })
        local presets = Handler.listExportPresets({}).presets
        assert.are.equal("catalog", presets[#presets].scope)
        assert.are.equal("Catalog Only", presets[#presets].name)
    end)

    it("does not let a preset file reach globals", function()
        local files = { [ROOT .. "/User Presets/Evil.lrtemplate"] = "os.exit(1) s = {}" }
        local _, Handler = setup({ files = files })
        local evil = Handler.listExportPresets({}).presets[1]
        assert.is_false(evil.usable)
        assert.truthy(evil.unusable_reason:find("could not read preset", 1, true))
    end)

    it("returns nothing when no preset folder exists", function()
        local _, Handler = setup({ files = {} })
        assert.are.equal(0, Handler.listExportPresets({}).count)
    end)
end)

describe("ExportPresets.resolve", function()
    it("matches title, file name, id, then case-insensitively", function()
        local Presets = setup()
        assert.are.equal("BlueSky", Presets.resolve("BlueSky").name)
        assert.are.equal("BlueSky", Presets.resolve("98B51E14-B94C-45A7-894A-341998926014").name)
        assert.are.equal(
            "Process instantly with DxO PureRAW 6",
            select(2, pcall(Presets.resolve, "DxOPureRAWv6_proc_inst")):match("'(.-)'")
        )
        assert.are.equal("BlueSky", Presets.resolve("bluesky").name)
    end)

    it("returns LR_-prefixed settings", function()
        local Presets = setup()
        local preset = Presets.resolve("BlueSky")
        assert.are.equal("JPEG", preset.settings.LR_format)
        assert.are.equal("megapixels", preset.settings.LR_size_resizeType)
        assert.are.equal("ask", preset.settings.LR_collisionHandling)
        assert.is_nil(preset.settings.format)
    end)

    it("explains an unknown name", function()
        local Presets = setup()
        assert.has_error(
            function() Presets.resolve("Nope") end,
            "Export preset not found: 'Nope' (use list_export_presets)"
        )
        assert.has_error(
            function() Presets.resolve("BlueSky", "Other") end,
            "Export preset not found: 'BlueSky' in folder 'Other' (use list_export_presets)"
        )
    end)

    it("refuses an ambiguous name unless a folder is given", function()
        local files = defaultFiles()
        files[ROOT .. "/Other/BlueSky.lrtemplate"] = BLUESKY
        local Presets = setup({ files = files })
        assert.has_error(
            function() Presets.resolve("BlueSky") end,
            "Export preset 'BlueSky' is ambiguous; pass export_preset_folder "
                .. "(found in user:Other, user:User Presets)"
        )
        assert.are.equal("Other", Presets.resolve("BlueSky", "Other").folder)
    end)

    it("selects a copy in another scope by its file path", function()
        local files = defaultFiles()
        local catalogFile = "/cat/Lightroom Settings/Export Presets/User Presets/BlueSky.lrtemplate"
        files[catalogFile] = BLUESKY
        local Presets = setup({ files = files })
        for _, folder in ipairs({ false, "User Presets" }) do
            assert.has_error(
                function() Presets.resolve("BlueSky", folder or nil) end,
                "Export preset 'BlueSky' is ambiguous; pass its file path from list_export_presets "
                    .. "(found in user:User Presets, catalog:User Presets)"
            )
        end
        assert.are.equal("catalog", Presets.resolve(catalogFile).scope)
        assert.are.equal("user", Presets.resolve(ROOT .. "/User Presets/BlueSky.lrtemplate").scope)
    end)

    it("matches a file name with its extension", function()
        local Presets = setup()
        assert.are.equal("BlueSky", Presets.resolve("BlueSky.lrtemplate").name)
    end)

    it("folds non-ASCII case and Unicode form", function()
        local files = defaultFiles()
        files[ROOT .. "/User Presets/Lodz.lrtemplate"] =
            's = { title = "\197\129\195\147D\197\185", type = "Export", value = {} }'
        files[ROOT .. "/User Presets/Cafe.lrtemplate"] = 's = { title = "Cafe\204\129", type = "Export", value = {} }'
        package.loaded["export/ExportPresets"] = nil
        local LrFileUtils, LrPathUtils = fakeFs(files)
        helper.installImport({
            LrApplication = {
                activeCatalog = function()
                    return { getPath = function() return "/cat/Main.lrcat" end }
                end,
            },
            LrFileUtils = LrFileUtils,
            LrPathUtils = LrPathUtils,
            LrStringUtils = {
                lower = function(text)
                    return (
                        text:gsub("\197\129", "\197\130")
                            :gsub("\195\147", "\195\179")
                            :gsub("\197\185", "\197\186")
                            :lower()
                    )
                end,
            },
        })
        local Presets = require "export/ExportPresets"
        assert.are.equal("\197\129\195\147D\197\185", Presets.resolve("\197\130\195\179d\197\186").name)
        assert.are.equal("Cafe\204\129", Presets.resolve("caf\195\169").name)
    end)

    it("refuses a preset whose settings would hang the export", function()
        local cases = {
            { 'jpeg_quality = "high"', "invalid setting: jpeg_quality must be a number" },
            { "jpeg_quality = 90", "invalid setting: jpeg_quality must be between 0 and 1" },
            { 'size_maxWidth = "x"', "invalid setting: size_maxWidth must be a number" },
            { "format = 5", "invalid setting: format must be a string" },
            { 'size_doConstrain = "yes"', "invalid setting: size_doConstrain must be true or false" },
            { 'enableHDRDisplay = "yes"', "invalid setting: enableHDRDisplay must be true or false" },
            { "maximumCompatibility = 1", "invalid setting: maximumCompatibility must be true or false" },
            { 'export_bitDepth = "16"', "invalid setting: export_bitDepth must be a number" },
            {
                'size_doConstrain = true, size_resizeType = "percentage"',
                "invalid setting: size_percentage must be above 0",
            },
            {
                'size_doConstrain = true, size_resizeType = "megapixels", size_megapixels = 0',
                "invalid setting: size_megapixels must be above 0",
            },
        }
        for _, case in ipairs(cases) do
            local files = {
                [ROOT .. "/F/Bad.lrtemplate"] = 's = { title = "Bad", type = "Export", value = { ' .. case[1] .. " } }",
            }
            local Presets = setup({ files = files })
            local listed = Presets.list()[1]
            assert.is_false(listed.usable)
            assert.are.equal(case[2], listed.unusable_reason)
            assert.has_error(function() Presets.resolve("Bad") end, "Export preset 'Bad' cannot be used: " .. case[2])
        end
    end)

    it("refuses a preset for another export service", function()
        local Presets = setup()
        assert.has_error(
            function() Presets.resolve("DxO PureRAW 6") end,
            "Export preset 'Process instantly with DxO PureRAW 6' cannot be used: "
                .. "exports through DxO PureRAW 6, not Hard Drive"
        )
    end)
end)

describe("HandlerExport.exportPhotos with export_preset", function()
    local function photo() return helper.fakePhoto({ id = "1", path = "/a.jpg" }) end

    it("exports with the preset's settings into the given destination", function()
        local _, Handler, calls = setup({ photos = { photo() } })

        local r = Handler.exportPhotos({ photo_ids = { "1" }, destination = "/out", export_preset = "BlueSky" })

        local s = calls[1].exportSettings
        assert.are.equal("JPEG", s.LR_format)
        assert.are.equal(0.80121527777778, s.LR_jpeg_quality)
        assert.are.equal("megapixels", s.LR_size_resizeType)
        assert.are.equal(1, s.LR_size_megapixels)
        assert.is_true(s.LR_outputSharpeningOn)
        assert.is_true(s.LR_removeLocationMetadata)
        assert.are.equal("Bsky - {{com.adobe.title}} {{image_originalName}}", s.LR_tokens)
        assert.are.equal("specificFolder", s.LR_export_destinationType)
        assert.are.equal("/out", s.LR_export_destinationPathPrefix)
        assert.is_false(s.LR_export_useSubfolder)
        assert.are.equal("/out", r.data.destination)
        assert.are.same({
            name = "BlueSky",
            folder = "User Presets",
            scope = "user",
            file = ROOT .. "/User Presets/BlueSky.lrtemplate",
        }, r.data.preset)
    end)

    it("never lets the preset prompt or open another application", function()
        local _, Handler, calls = setup({ photos = { photo() } })

        Handler.exportPhotos({ photo_ids = { "1" }, destination = "/out", export_preset = "BlueSky" })
        assert.are.equal("rename", calls[1].exportSettings.LR_collisionHandling)

        Handler.exportPhotos({
            photo_ids = { "1" },
            destination = "/out",
            export_preset = "For Editing",
            on_existing = "skip",
        })
        assert.are.equal("skip", calls[2].exportSettings.LR_collisionHandling)
        assert.are.equal("doNothing", calls[2].exportSettings.LR_export_postProcessing)
    end)

    it("overrides only the settings passed explicitly", function()
        local _, Handler, calls = setup({ photos = { photo() } })

        Handler.exportPhotos({
            photo_ids = { "1" },
            destination = "/out",
            export_preset = "BlueSky",
            format = "png",
            quality = 50,
            width = 2000,
        })

        local s = calls[1].exportSettings
        assert.are.equal("PNG", s.LR_format)
        assert.are.equal(0.5, s.LR_jpeg_quality)
        assert.are.equal("wh", s.LR_size_resizeType)
        assert.are.equal(2000, s.LR_size_maxWidth)
        assert.are.equal("sRGB", s.LR_export_colorSpace)
        assert.is_true(s.LR_outputSharpeningOn)
    end)

    describe("sizes", function()
        local function exportWith(value, args, dimensions)
            local files = {
                [ROOT .. "/F/Size.lrtemplate"] = 's = { title = "Size", type = "Export", value = { ' .. value .. " } }",
            }
            local p = helper.fakePhoto({ id = "1", path = "/a.jpg", croppedDimensions = dimensions })
            local _, Handler, calls = setup({ files = files, photos = { p } })
            local request = { photo_ids = { "1" }, destination = "/out", export_preset = "Size" }
            for key, v in pairs(args or {}) do
                request[key] = v
            end
            local r = Handler.exportPhotos(request)
            return calls[1] and calls[1].exportSettings, r, calls
        end
        local function settingsOf(value, args, dimensions)
            local _, _, calls = exportWith(value, args, dimensions)
            return calls[1].exportSettings
        end

        it("limits the given edge in pixels and never enlarges", function()
            local s = settingsOf(
                'size_doConstrain = true, size_resizeType = "longEdge", size_maxWidth = 5, size_maxHeight = 5, '
                    .. 'size_units = "inch", size_doNotEnlarge = false',
                { height = 400 }
            )
            assert.are.equal("wh", s.LR_size_resizeType)
            assert.are.equal("pixels", s.LR_size_units)
            assert.are.equal(400, s.LR_size_maxHeight)
            assert.are.equal(65000, s.LR_size_maxWidth)
            assert.is_true(s.LR_size_doNotEnlarge)
        end)

        it("keeps the other edge only of a width and height preset in pixels", function()
            local wh = 'size_doConstrain = true, size_resizeType = "wh", size_maxWidth = 300, size_maxHeight = 600, '
            assert.are.equal(300, settingsOf(wh .. 'size_units = "pixels"', { height = 400 }).LR_size_maxWidth)
            assert.are.equal(600, settingsOf(wh .. 'size_units = "pixels"', { width = 200 }).LR_size_maxHeight)
            assert.are.equal(65000, settingsOf(wh .. 'size_units = "cm"', { height = 400 }).LR_size_maxWidth)
        end)

        it("turns a percentage into a long edge for the photo", function()
            local s = settingsOf(
                'size_doConstrain = true, size_resizeType = "percentage", size_percentage = 25',
                nil,
                { width = 1000, height = 800 }
            )
            assert.are.equal("longEdge", s.LR_size_resizeType)
            assert.are.equal(250, s.LR_size_maxWidth)
            assert.are.equal(250, s.LR_size_maxHeight)
            assert.are.equal("pixels", s.LR_size_units)
        end)

        it("turns fractional megapixels into a long edge for the photo", function()
            local s = settingsOf(
                'size_doConstrain = true, size_resizeType = "megapixels", size_megapixels = 0.25',
                nil,
                { width = 1000, height = 1000 }
            )
            assert.are.equal("longEdge", s.LR_size_resizeType)
            assert.are.equal(500, s.LR_size_maxWidth)
        end)

        it("leaves whole megapixels and an unconstrained percentage to Lightroom", function()
            local whole = settingsOf(
                'size_doConstrain = true, size_resizeType = "megapixels", size_megapixels = 2',
                nil,
                { width = 1000, height = 1000 }
            )
            assert.are.equal("megapixels", whole.LR_size_resizeType)
            local off = settingsOf(
                'size_doConstrain = false, size_resizeType = "percentage", size_percentage = 25',
                nil,
                { width = 1000, height = 1000 }
            )
            assert.are.equal("percentage", off.LR_size_resizeType)
        end)

        it("reports a photo without dimensions and does not export it", function()
            local _, r, calls =
                exportWith('size_doConstrain = true, size_resizeType = "percentage", size_percentage = 25')
            assert.are.equal(0, #calls)
            assert.is_nil(r.data)
            assert.are.equal("Lightroom reported no dimensions for this photo", r.failed[1].reason)
        end)
    end)

    describe("numbering across photos", function()
        local function exportThree(value)
            local files = {
                [ROOT .. "/F/Seq.lrtemplate"] = 's = { title = "Seq", type = "Export", value = { ' .. value .. " } }",
            }
            local photos = {
                helper.fakePhoto({ id = "1", path = "/1.jpg" }),
                helper.fakePhoto({ id = "2", path = "/2.jpg" }),
                helper.fakePhoto({ id = "3", path = "/3.jpg" }),
            }
            local _, Handler, calls = setup({ files = files, photos = photos })
            local reply =
                Handler.exportPhotos({ photo_ids = { "1", "2", "3" }, destination = "/out", export_preset = "Seq" })
            return calls[1].exportSettings, reply.data.files
        end

        for _, case in ipairs({
            {
                preset = "initialSequenceNumber = 5, ",
                start = 5,
                paths = { "/out/05.jpg", "/out/06.jpg", "/out/07.jpg" },
            },
            { preset = "", start = 1, paths = { "/out/01.jpg", "/out/02.jpg", "/out/03.jpg" } },
        }) do
            it("numbers the exported files starting at " .. case.start, function()
                local settings, files =
                    exportThree(case.preset .. 'renamingTokensOn = true, tokens = "{{naming_sequenceNumber_2Digits}}"')
                assert.are.equal(case.start, settings.LR_initialSequenceNumber)
                assert.are.same(case.paths, { files[1].path, files[2].path, files[3].path })
            end)
        end

        it("writes the total the sessions cannot know", function()
            local settings =
                exportThree('tokens = "x_{{naming_sequenceNumber_3Digits}}_{{naming_sequenceTotal_2Digits}}"')
            assert.are.equal("x_{{naming_sequenceNumber_3Digits}}_03", settings.LR_tokens)
        end)
    end)

    it("turns off a file size limit when quality is passed", function()
        local files = {
            [ROOT .. "/F/Limit.lrtemplate"] = 's = { title = "Limit", type = "Export", value = { jpeg_useLimitSize = true, jpeg_limitSize = 20 } }',
        }
        local _, Handler, calls = setup({ files = files, photos = { photo() } })
        Handler.exportPhotos({ photo_ids = { "1" }, destination = "/out", export_preset = "Limit" })
        Handler.exportPhotos({ photo_ids = { "1" }, destination = "/out", export_preset = "Limit", quality = 50 })
        assert.is_true(calls[1].exportSettings.LR_jpeg_useLimitSize)
        assert.is_false(calls[2].exportSettings.LR_jpeg_useLimitSize)
    end)

    it("does not apply the tool's defaults over the preset", function()
        local _, Handler, calls = setup({ photos = { photo() } })

        Handler.exportPhotos({ photo_ids = { "1" }, destination = "/out", export_preset = "For Editing" })

        local s = calls[1].exportSettings
        assert.are.equal("TIFF", s.LR_format)
        assert.is_nil(s.LR_jpeg_quality)
        assert.is_nil(s.LR_tiff_compressionMethod)
        assert.is_nil(s.LR_export_colorSpace)
    end)

    it("creates a preset's missing folder when no destination is given", function()
        local _, Handler, calls = setup({ photos = { photo() } })
        local LrFileUtils = import "LrFileUtils"
        assert.is_false(LrFileUtils.exists("/prints/Batch"))

        Handler.exportPhotos({ photo_ids = { "1" }, export_preset = "To Prints" })

        assert.are.equal("directory", LrFileUtils.exists("/prints/Batch"))
        assert.are.equal(1, #calls)
    end)

    it("refuses a preset folder path that is a file", function()
        local files = defaultFiles()
        files["/prints/Batch"] = "not a folder"
        local _, Handler, calls = setup({ files = files, photos = { photo() } })

        assert.are.equal(
            "destination is not a directory: /prints/Batch",
            helper.failedOf(function() Handler.exportPhotos({ photo_ids = { "1" }, export_preset = "To Prints" }) end)
        )
        assert.are.equal(0, #calls)
    end)

    it("creates no folder for a preset without a specific folder", function()
        local _, Handler = setup({ photos = { photo() } })

        Handler.exportPhotos({ photo_ids = { "1" }, export_preset = "BlueSky" })

        assert.is_false((import "LrFileUtils").exists("/Users/someone/Desktop"))
    end)

    it("uses the preset's fixed destination when none is given", function()
        local _, Handler, calls = setup({ photos = { photo() } })

        local r = Handler.exportPhotos({ photo_ids = { "1" }, export_preset = "To Prints" })

        local s = calls[1].exportSettings
        assert.are.equal("specificFolder", s.LR_export_destinationType)
        assert.are.equal("/prints", s.LR_export_destinationPathPrefix)
        assert.is_true(s.LR_export_useSubfolder)
        assert.are.equal("Batch", s.LR_export_destinationPathSuffix)
        assert.are.equal("/prints/Batch", r.data.destination)

        r = Handler.exportPhotos({ photo_ids = { "1" }, export_preset = "BlueSky" })
        assert.are.equal("desktop", calls[2].exportSettings.LR_export_destinationType)
        assert.are.equal("desktop", r.data.destination)
    end)

    describe("overwriting into an original's folder", function()
        local function presetFile(destination)
            local files = defaultFiles()
            files[ROOT .. "/User Presets/Next To Original.lrtemplate"] = [[
s = {
	title = "Next To Original",
	type = "Export",
	value = {
		exportServiceProvider = "com.adobe.ag.export.file",
		format = "JPEG",
		]] .. destination .. [[
	},
	version = 0,
}
]]
            return files
        end
        local function inFolder() return helper.fakePhoto({ id = "1", path = "/prints/Batch/a.jpg" }) end

        local function catalogFolders() return { helper.fakeFolder("/prints/Batch") } end

        it("refuses a source-folder preset, and one whose specific folder is a catalog folder", function()
            for _, case in ipairs({
                { files = presetFile('export_destinationType = "sourceFolder",'), preset = "Next To Original" },
                { files = defaultFiles(), preset = "To Prints" },
            }) do
                local _, Handler, calls =
                    setup({ files = case.files, photos = { inFolder() }, folders = catalogFolders() })
                local reply = Handler.exportPhotos({
                    photo_ids = { "1" },
                    export_preset = case.preset,
                    on_existing = "overwrite",
                    overwrite_checks = { ["1"] = { destination = "/prints/Batch" } },
                    checked_catalog_folders = { "/prints/Batch" },
                })
                local refusal = reply.failed[1].reason
                assert.truthy(refusal:find("/prints/Batch, a folder of this catalog", 1, true))
                assert.are.equal(0, #calls)
            end
        end)

        it("allows a source-folder preset that writes into a subfolder outside the catalog", function()
            local files = presetFile(
                'export_destinationType = "sourceFolder", export_useSubfolder = true,'
                    .. ' export_destinationPathSuffix = "Exports",'
            )
            local _, Handler, calls = setup({ files = files, photos = { inFolder() }, folders = catalogFolders() })
            Handler.exportPhotos({
                photo_ids = { "1" },
                export_preset = "Next To Original",
                on_existing = "overwrite",
                overwrite_checks = { ["1"] = { destination = "/prints/Batch/Exports" } },
                checked_catalog_folders = { "/prints/Batch" },
            })
            assert.are.equal(1, #calls)
        end)
    end)

    it("turns off a preset's Add to This Catalog so the export never imports its files", function()
        local files = defaultFiles()
        files[ROOT .. "/User Presets/Reimport.lrtemplate"] = [[
s = {
	title = "Reimport",
	type = "Export",
	value = {
		exportServiceProvider = "com.adobe.ag.export.file",
		export_destinationType = "specificFolder",
		export_destinationPathPrefix = "/out",
		format = "JPEG",
		reimportExportedPhoto = true,
		reimport_stackWithOriginal = true,
	},
	version = 0,
}
]]
        local _, Handler, calls = setup({ files = files, photos = { photo() } })

        Handler.exportPhotos({ photo_ids = { "1" }, export_preset = "Reimport" })

        assert.is_false(calls[1].exportSettings.LR_reimportExportedPhoto)
    end)

    it("requires a destination for a choose-later preset", function()
        local _, Handler, calls = setup({ photos = { photo() } })
        assert.are.equal(
            "Export preset 'For Editing' has no fixed destination (chooseLater); pass destination",
            helper.failedOf(function() Handler.exportPhotos({ photo_ids = { "1" }, export_preset = "For Editing" }) end)
        )
        assert.are.equal(0, #calls)
    end)

    it("refuses an unusable preset before exporting anything", function()
        local _, Handler, calls = setup({ photos = { photo() } })
        helper.failedOf(
            function()
                Handler.exportPhotos({ photo_ids = { "1" }, destination = "/out", export_preset = "DxO PureRAW 6" })
            end
        )
        assert.are.equal(0, #calls)
    end)

    it("listed_values_round_trip: exports as the preset alone does when its listed settings are passed back", function()
        local _, Handler, calls = setup({ photos = { photo() } })
        local request = { photo_ids = { "1" }, destination = "/out", export_preset = "BlueSky" }
        Handler.exportPhotos(request)
        request.settings = byName(Handler.listExportPresets({}).presets, "BlueSky").settings
        assert.is_table(request.settings)
        Handler.exportPhotos(request)
        assert.are.same(calls[1].exportSettings, calls[2].exportSettings)
    end)

    it("listed_hdr_keys_round_trip: an SDR AVIF preset's listed bit depth and compatibility pass back", function()
        local files = defaultFiles()
        files[ROOT .. "/User Presets/Plain AVIF.lrtemplate"] = [[
s = {
	title = "Plain AVIF",
	type = "Export",
	value = {
		exportServiceProvider = "com.adobe.ag.export.file",
		format = "AVIF",
		export_colorSpace = "sRGB",
		export_bitDepth = 8,
		maximumCompatibility = true,
	},
	version = 0,
}
]]
        local _, Handler, calls = setup({ files = files, photos = { photo() } })
        local request = { photo_ids = { "1" }, destination = "/out", export_preset = "Plain AVIF" }
        Handler.exportPhotos(request)
        local listed = byName(Handler.listExportPresets({}).presets, "Plain AVIF")
        assert.are.same(
            { export_colorSpace = "sRGB", export_bitDepth = 8, maximumCompatibility = true },
            listed.settings
        )
        assert.is_nil(listed.settings_left_out)
        request.settings = listed.settings
        Handler.exportPhotos(request)
        assert.are.equal(2, #calls)
        assert.are.same(calls[1].exportSettings, calls[2].exportSettings)

        request.settings = { maximumCompatibility = false }
        assert.truthy(
            helper.failedOf(function() Handler.exportPhotos(request) end):find("maximumCompatibility", 1, true)
        )
        request.settings = { export_bitDepth = 10 }
        assert.truthy(helper.failedOf(function() Handler.exportPhotos(request) end):find("export_bitDepth", 1, true))
        assert.are.equal(2, #calls)
    end)

    it(
        "value_outside_domain_left_out_of_listing: names a stored value it does not offer, and still exports it",
        function()
            local files = defaultFiles()
            files[ROOT .. "/User Presets/BlueSky.lrtemplate"] =
                BLUESKY:gsub("removeLocationMetadata = true", 'removeLocationMetadata = "yes"')
                    :gsub('export_colorSpace = "sRGB"', 'export_colorSpace = "Rec2020"')
            files[ROOT .. "/User Presets/Canvas.lrtemplate"] =
                's = { title = "Canvas", type = "Export", value = { outputSharpeningMedia = "canvas" } }'
            files[ROOT .. "/User Presets/Five.lrtemplate"] =
                's = { title = "Five", type = "Export", value = { outputSharpeningMedia = 5 } }'
            local _, Handler, calls = setup({ files = files, photos = { photo() } })
            local presets = Handler.listExportPresets({}).presets
            local function reasonsOf(name)
                local reasons = {}
                for _, left in ipairs(byName(presets, name).settings_left_out) do
                    assert.is_string(left.reason)
                    reasons[left.setting] = left.reason
                end
                return reasons
            end

            local listed = byName(presets, "BlueSky")
            assert.is_true(listed.usable)
            assert.are.same({
                outputSharpeningOn = true,
                renamingTokensOn = true,
                tokens = "Bsky - {{com.adobe.title}} {{image_originalName}}",
            }, listed.settings)
            local reasons = reasonsOf("BlueSky")
            assert.are.equal(2, #listed.settings_left_out)
            assert.truthy(reasons.export_colorSpace:find("DisplayP3", 1, true))
            assert.is_string(reasons.removeLocationMetadata)
            local outsideList, wrongType =
                reasonsOf("Canvas").outputSharpeningMedia, reasonsOf("Five").outputSharpeningMedia
            assert.truthy(outsideList:find("glossy", 1, true))
            assert.is_string(wrongType)
            assert.are_not.equal(outsideList, wrongType)

            Handler.exportPhotos({ photo_ids = { "1" }, destination = "/out", export_preset = "BlueSky" })
            assert.are.equal("yes", calls[1].exportSettings.LR_removeLocationMetadata)
            assert.are.equal("Rec2020", calls[1].exportSettings.LR_export_colorSpace)
        end
    )

    it("does not leak one export's overrides into the next", function()
        local _, Handler, calls = setup({ photos = { photo() } })
        Handler.exportPhotos({ photo_ids = { "1" }, destination = "/out", export_preset = "BlueSky", quality = 10 })
        Handler.exportPhotos({ photo_ids = { "1" }, destination = "/out", export_preset = "BlueSky" })
        assert.are.equal(0.80121527777778, calls[2].exportSettings.LR_jpeg_quality)
    end)
end)

describe("ExportPresets preset parser", function()
    local function presets(source) return (setup({ files = { [ROOT .. "/User Presets/P.lrtemplate"] = source } })) end

    local function readError(source)
        local entry = presets(source).list()[1]
        assert.is_false(entry.usable)
        return entry.unusable_reason:match("^could not read preset: (.*)$")
    end

    it("reads the literal forms Lightroom writes", function()
        local preset = presets([==[
-- a comment
s = {
	title = LOC("$$$/Some/Key=Shown title"),
	type = "Export",
	value = {
		["quoted key"] = 'single \'quoted\'',
		escaped = "tab\tnewline\n\65\\",
		long = [[
line]],
		negative = -2,
		float = 0.80121527777778,
		exponent = 1e3,
		hex = 0x10,
		yes = true, no = false, gone = nil;
		bare = compressionMethod_none,
		--[[ block
		comment ]]
		list = { "a", "b", { nested = 1 }, },
	},
}
]==]).resolve("Shown title")
        assert.are.equal("Shown title", preset.name)
        assert.are.same({
            ["LR_quoted key"] = "single 'quoted'",
            LR_escaped = "tab\tnewline\nA\\",
            LR_long = "line",
            LR_negative = -2,
            LR_float = 0.80121527777778,
            LR_exponent = 1000,
            LR_hex = 16,
            LR_yes = true,
            LR_no = false,
            LR_list = { "a", "b", { nested = 1 } },
        }, preset.settings)
    end)

    it("reads a line continuation in a file with Windows line ends", function()
        for _, ending in ipairs({ "\n", "\r\n", "\r" }) do
            local preset =
                presets('s = { title = "P", type = "Export", value = { note = "a\\' .. ending .. 'b" } }').resolve("P")
            assert.are.equal("a\nb", preset.settings.LR_note)
        end
    end)

    it("reports where a file stops being a preset", function()
        assert.are.equal("expected ',' or '}' at line 3", readError("s = {\n  a = 1\n  b = 2\n}"))
        assert.truthy(readError("s = { a = os.exit(1) }"):find("expected ',' or '}'", 1, true))
        assert.are.equal("unexpected text after the preset at line 1", readError("s = {} os.exit(1)"))
        assert.are.equal("expected 's = {' at line 1", readError("return { }"))
        assert.are.equal("unfinished string at line 1", readError('s = { a = "unfinished }'))
    end)

    it(
        "refuses tables nested deeper than any preset",
        function()
            assert.truthy(
                readError("s = " .. string.rep("{", 40) .. string.rep("}", 40)):find("nested too deeply", 1, true)
            )
        end
    )
end)
