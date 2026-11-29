local helper = require "spec_helper"

local FakeExportPresets = {}

-- Trimmed from a real Hard Drive preset (destination anonymised).
FakeExportPresets.BLUESKY = [[
s = {
	id = "98B51E14-B94C-45A7-894A-341998926014",
	internalName = "BlueSky",
	title = "BlueSky",
	type = "Export",
	value = {
		collisionHandling = "ask",
		exportServiceProvider = "com.adobe.ag.export.file",
		exportServiceProviderTitle = "Hard Drive",
		export_colorSpace = "sRGB",
		export_destinationPathPrefix = "/Users/someone/Desktop",
		export_destinationType = "desktop",
		export_postProcessing = "doNothing",
		export_useSubfolder = false,
		format = "JPEG",
		jpeg_quality = 0.80121527777778,
		markedPresets = {
		},
		outputSharpeningOn = true,
		removeLocationMetadata = true,
		renamingTokensOn = true,
		size_doConstrain = true,
		size_megapixels = 1,
		size_resizeType = "megapixels",
		tokens = "Bsky - {{com.adobe.title}} {{image_originalName}}",
		useWatermark = false,
	},
	version = 0,
}
]]

local CHOOSE_LATER = [[
s = {
	id = "C0FFEE00-0000-0000-0000-000000000001",
	title = "For Editing",
	type = "Export",
	value = {
		export_destinationType = "chooseLater",
		export_postProcessing = "openInOtherApp",
		format = "TIFF",
		size_doConstrain = false,
	},
	version = 0,
}
]]

FakeExportPresets.SPECIFIC_FOLDER = [[
s = {
	title = "To Prints",
	type = "Export",
	value = {
		exportServiceProvider = "com.adobe.ag.export.file",
		export_destinationPathPrefix = "/prints",
		export_destinationType = "specificFolder",
		export_useSubfolder = true,
		export_destinationPathSuffix = "Batch",
		format = "JPEG",
		jpeg_quality = 1.0,
	},
	version = 0,
}
]]

-- A third-party service preset with a LOC title.
local DXO = [[
s = {
	internalName = "DxO PureRAW 6",
	title = LOC "$$$/DxOPureRaw/ExportPreset/ProcessWith=Process instantly with DxO PureRAW 6",
	type = "Export",
	value = {
		exportServiceProvider = "com.dxo-labs.PureRAWv6.lightroom",
		exportServiceProviderTitle = "DxO PureRAW 6",
		["com.dxo-labs.PureRAWv6.lightroom_exportAppType"] = "exportInstantly",
		export_destinationType = "tempFolder",
		format = "ORIGINAL",
	},
	version = 0,
}
]]

FakeExportPresets.ROOT = "/appdata/Adobe/Lightroom/Export Presets"

function FakeExportPresets.defaultFiles()
    return {
        [FakeExportPresets.ROOT .. "/User Presets/BlueSky.lrtemplate"] = FakeExportPresets.BLUESKY,
        [FakeExportPresets.ROOT .. "/User Presets/For Editing.lrtemplate"] = CHOOSE_LATER,
        [FakeExportPresets.ROOT .. "/User Presets/To Prints.lrtemplate"] = FakeExportPresets.SPECIFIC_FOLDER,
        [FakeExportPresets.ROOT .. "/User Presets/notes.txt"] = "not a preset",
        [FakeExportPresets.ROOT .. "/DxO PureRAW 6/DxOPureRAWv6_proc_inst.lrtemplate"] = DXO,
        [FakeExportPresets.ROOT .. "/Broken/Broken.lrtemplate"] = "s = {",
    }
end

local function parent(path) return (path:match("^(.*)/[^/]*$")) end
local function leaf(path) return (path:match("([^/]*)$")) end

-- An in-memory file tree served through LrFileUtils / LrPathUtils.
function FakeExportPresets.fakeFs(files)
    local dirs = {}
    for path in pairs(files) do
        local dir = parent(path)
        while dir and dir ~= "" do
            dirs[dir] = true
            dir = parent(dir)
        end
    end
    local function children(dir, wantDirs)
        local list = {}
        local seen = {}
        local source = wantDirs and dirs or files
        for path in pairs(source) do
            if parent(path) == dir and not seen[path] then
                seen[path] = true
                table.insert(list, path)
            end
        end
        table.sort(list)
        local i = 0
        return function()
            i = i + 1
            return list[i]
        end
    end
    local LrFileUtils = {
        exists = function(path)
            if files[path] then return "file" end
            if dirs[path] then return "directory" end
            return false
        end,
        readFile = function(path) return files[path] end,
        directoryEntries = function(dir) return children(dir, true) end,
        files = function(dir) return children(dir, false) end,
        createAllDirectories = function(path) dirs[path] = true end,
    }
    local LrPathUtils = {
        getStandardFilePath = function(name)
            assert(name == "appData")
            return "/appdata"
        end,
        child = function(dir, name) return dir .. "/" .. name end,
        standardizePath = function(path) return path end,
        parent = parent,
        leafName = leaf,
        extension = function(path) return path:match("%.([^./]*)$") or "" end,
        removeExtension = function(path) return (path:gsub("%.[^./]*$", "")) end,
    }
    return LrFileUtils, LrPathUtils
end

function FakeExportPresets.setup(opts)
    opts = opts or {}
    local files = opts.files or FakeExportPresets.defaultFiles()
    local LrFileUtils, LrPathUtils = FakeExportPresets.fakeFs(files)
    local catalog = helper.fakeCatalog({ photos = opts.photos or {}, folders = opts.folders })
    catalog.getPath = function() return "/cat/Main.lrcat" end
    local exportSessionCalls = {}
    helper.installImport({
        LrApplication = { activeCatalog = function() return catalog end },
        LrLogger = helper.defaultLrLogger(),
        LrFileUtils = LrFileUtils,
        LrPathUtils = LrPathUtils,
        LrExportSession = function(args)
            table.insert(exportSessionCalls, args)
            return {
                doExportOnCurrentTask = function() end,
                renditions = function()
                    local next = helper.fakeRenditions(args)
                    return function()
                        local index, rendition = next()
                        if rendition then files[rendition.destinationPath] = "rendered" end
                        return index, rendition
                    end
                end,
            }
        end,
    })
    package.loaded.ExportPresets = nil
    package.loaded.HandlerExport = nil
    return require "ExportPresets", require "HandlerExport", exportSessionCalls
end

return FakeExportPresets
