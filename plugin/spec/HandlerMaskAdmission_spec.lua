local helper = require "spec_helper"

local Store = require "fake_mask_store"

local HOME = "/Users/tester"
local CERTIFICATION_FILE = HOME .. "/.config/lightroom-agent/mask-certification.json"
local PERSONAL_CATALOG = HOME .. "/Pictures/Lightroom/Lightroom Catalog.lrcat"
local RUNNING_BUILD = "16.0.0 build 1234567"
local CERTIFIED = '{"lightroom":{"version":"16.0","build":"'
    .. RUNNING_BUILD
    .. '"},'
    .. '"process_versions":["15.4"],"certified_at":"2026-11-12T10:00:00Z","checks":["linear create"]}'

local SPOT_CERTIFIED = '{"lightroom":{"version":"16.0","build":"'
    .. RUNNING_BUILD
    .. '"},'
    .. '"process_versions":["15.4"],"spots":{"process_versions":["15.4"]},'
    .. '"certified_at":"2026-11-12T10:00:00Z","checks":["linear create"]}'

local function setup(opts)
    opts = opts or {}
    local photo = helper.fakePhoto({ localIdentifier = 7, fileFormat = opts.fileFormat })
    local state = Store.attach(photo, opts)
    local catalog = helper.fakeCatalog({ photos = { photo } })
    catalog.getPath = function() return PERSONAL_CATALOG end
    Store.trackGates(state, catalog)
    local files = opts.files or {}
    helper.installImport({
        LrApplicationView = {},
        LrDevelopController = {},
        LrSelection = {},
        LrApplication = {
            activeCatalog = function() return catalog end,
            versionTable = function() return { major = 16, minor = 0, revision = 0, build = 1234567 } end,
        },
        LrFileUtils = {
            exists = function(path) return files[path] ~= nil and "file" or false end,
            readFile = function(path) return files[path] end,
        },
        LrPathUtils = {
            child = function(parent, name) return parent .. "/" .. name end,
            parent = function(path) return path:match("^(.*)/[^/]*$") end,
            leafName = helper.leafName,
            removeExtension = helper.removeExtension,
            getStandardFilePath = function() return HOME end,
        },
        LrTasks = { pcall = pcall, sleep = function() end },
        LrLogger = helper.defaultLrLogger(),
    })
    for _, name in ipairs({
        "masks/HandlerMaskAdmission",
        "masks/GuardedMaskWrite",
        "develop/GuardedSettingsWrite",
        "catalog/CatalogIdentity",
        "masks/MaskWriteAdmission",
        "shared/RunningLightroom",
        "bridge/PluginFiles",
        "catalog/PhotoLookup",
        "spots/SpotFormats",
        "shared/Log",
    }) do
        package.loaded[name] = nil
    end
    return require "masks/HandlerMaskAdmission", state
end

describe("HandlerMaskAdmission.get", function()
    it("reports an uncertified Lightroom without reading any photo", function()
        local Handler, state = setup()

        local result = Handler.get({})

        assert.is_false(result.admitted)
        assert.are.same({
            version = "16.0",
            build = RUNNING_BUILD,
            version_table = { major = 16, minor = 0, revision = 0, build = 1234567 },
        }, result.running)
        assert.are.equal(CERTIFICATION_FILE, result.certification_file)
        assert.is_truthy(result.reason:find("certify-mask-writes.mjs", 1, true))
        assert.is_nil(result.photo)
        assert.are.equal(0, state.reads)
    end)

    for _, case in ipairs({
        {
            held = "masks of the pinned format",
            entry = Store.correction("A", { Store.linearComponent() }),
            problems = {},
        },
        {
            held = "a mask outside the pinned format, listing it",
            entry = Store.correction("Odd", { { What = "Mask/Mystery", MaskActive = true } }),
            problems = { "existing mask 1.CorrectionMasks[1]: unknown mask type Mask/Mystery" },
        },
        {
            held = "a mask Lightroom has not named yet, listing it",
            entry = Store.correction("New", { Store.linearComponent() }),
            unnamed = true,
            problems = { "existing mask 1: missing CorrectionID" },
        },
    }) do
        it("admits a photo of a certified build with a certified process version holding " .. case.held, function()
            local Handler, state = setup({ files = { [CERTIFICATION_FILE] = CERTIFIED }, entries = { case.entry } })
            if case.unnamed then
                state.entries[1].CorrectionID, state.entries[1].CorrectionSyncID = nil, nil
            end

            local result = Handler.get({ photo_ids = { "7" } })
            local spots = result.photo.spots
            result.photo.spots = nil

            assert.is_true(result.admitted)
            assert.is_false(spots.admitted)
            assert.is_truthy(spots.reason:find("no passed spot steps", 1, true))
            assert.are.same({
                photo_id = "7",
                process_version = "15.4",
                mask_count = 1,
                schema_problems = case.problems,
                admitted = true,
            }, result.photo)
        end)
    end

    local function notTested(operation, format)
        return {
            eligible = false,
            reason = "A "
                .. operation
                .. " spot on a photo of format "
                .. format
                .. " was not tested; create_spot writes a Heal on camera raw, DNG and JPEG photos and a Remove,"
                .. " generative or not, on camera raw and DNG photos",
        }
    end

    for _, case in ipairs({
        {
            format = "RAW",
            operations = {
                heal = { eligible = true },
                remove = { eligible = true },
                generative_remove = { eligible = true },
            },
        },
        {
            format = "JPG",
            operations = {
                heal = { eligible = true },
                remove = notTested("remove", "JPG"),
                generative_remove = notTested("generative remove", "JPG"),
            },
        },
        {
            format = "DNG",
            dng_admission = "whole_format",
            operations = {
                heal = { eligible = true },
                remove = { eligible = true },
                generative_remove = { eligible = true },
            },
        },
        {
            format = "TIFF",
            operations = {
                heal = notTested("heal", "TIFF"),
                remove = notTested("remove", "TIFF"),
                generative_remove = notTested("generative remove", "TIFF"),
            },
        },
    }) do
        it("reports each spot operation's format eligibility as create_spot judges it: " .. case.format, function()
            local Handler = setup({ files = { [CERTIFICATION_FILE] = SPOT_CERTIFIED }, fileFormat = case.format })

            local spots = Handler.get({ photo_ids = { "7" } }).photo.spots

            assert.are.same({
                admitted = true,
                file_format = case.format,
                dng_admission = case.dng_admission,
                operations = case.operations,
            }, spots)
        end)
    end

    it("keeps spots.admitted the certification answer whatever the format allows", function()
        local Handler = setup({ files = { [CERTIFICATION_FILE] = CERTIFIED }, fileFormat = "RAW" })

        local spots = Handler.get({ photo_ids = { "7" } }).photo.spots

        assert.is_false(spots.admitted)
        assert.is_truthy(spots.reason:find("no passed spot steps", 1, true))
        assert.are.same({ eligible = true }, spots.operations.remove)
    end)

    it("does not admit a photo whose process version the certification did not exercise", function()
        local Handler = setup({ files = { [CERTIFICATION_FILE] = CERTIFIED }, processVersion = "11.0" })

        local photo = Handler.get({ photo_ids = { "7" } }).photo

        assert.is_false(photo.admitted)
        assert.is_truthy(photo.reason:find("process version (11.0)", 1, true))
    end)

    it("answers an unknown photo as not found", function()
        local Handler = setup()

        assert.are.equal("99", helper.notFoundOf(function() Handler.get({ photo_ids = { "99" } }) end))
    end)
end)
