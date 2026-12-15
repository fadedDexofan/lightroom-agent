local helper = require "spec_helper"

describe("HandlerTreatment", function()
    local Handler, catalog, photos, settings, state, calls

    local function setup(opts)
        opts = opts or {}
        photos, settings = {}, {}
        for i = 1, 3 do
            photos[i] = helper.fakePhoto({ id = tostring(i), path = "/" .. i .. ".arw", fileName = i .. ".arw" })
            settings[photos[i]] = {
                ConvertToGrayscale = false,
                CameraProfile = "Adobe Standard",
                Look = { Name = "Adobe Color", UUID = "B952C231111CD8E0ECCF14B86BAA7077" },
            }
            photos[i].getDevelopSettings = function(photo) return settings[photo] end
            photos[i].quickDevelopSetTreatment = function(_, treatment)
                calls.treatments[#calls.treatments + 1] = treatment
                if opts.ignore or (opts.dropsFirst and #calls.treatments == 1) then return end
                for _, selected in ipairs(state.selected) do
                    local grey = treatment == "grayscale"
                    settings[selected].ConvertToGrayscale = grey
                    for key in pairs(grey and opts.colour or opts.gray or {}) do
                        settings[selected][key] = nil
                    end
                    if settings[selected].Look then
                        settings[selected].Look = { Name = grey and "Adobe Monochrome" or "Adobe Color" }
                    end
                end
            end
        end
        settings[photos[2]] = { ConvertToGrayscale = false, CameraProfile = "Embedded" }
        for _, photo in ipairs(photos) do
            for key, value in pairs(opts.colour or opts.gray or {}) do
                settings[photo][key] = value
            end
            if opts.gray then settings[photo].ConvertToGrayscale = true end
        end
        state = { active = photos[3], selected = { photos[3], photos[1] }, sources = { "collection" } }
        calls = { treatments = {}, selections = {} }
        catalog = helper.fakeCatalog({ photos = photos })
        catalog.kAllPhotos = "all"
        catalog.getTargetPhoto = function() return state.active end
        catalog.getTargetPhotos = function() return state.selected end
        catalog.getActiveSources = function() return state.sources end
        catalog.setActiveSources = function(_, sources) state.sources = sources end
        catalog.setSelectedPhotos = function(_, active, selected)
            calls.selections[#calls.selections + 1] = selected
            if opts.unselectable and active == photos[1] then return end
            state.active, state.selected = active, selected
        end
        helper.installImport({
            LrApplication = { activeCatalog = function() return catalog end },
            LrApplicationView = {
                getCurrentModuleName = function() return opts.onCommit and "develop" or "library" end,
                switchToModule = function() end,
            },
            LrDevelopController = { stopTracking = function() opts.onCommit() end },
            LrProgressScope = function()
                return {
                    setCancelable = function() end,
                    setPortionComplete = function() end,
                    setCaption = function() end,
                    done = function() end,
                    isCanceled = function() return false end,
                }
            end,
            LrSelection = {
                selectNone = function()
                    state.active, state.selected = nil, {}
                end,
            },
            LrTasks = { pcall = pcall, sleep = function() end },
        })
        package.loaded["develop/DevelopSession"] = nil
        package.loaded["develop/DevelopBatch"] = nil
        package.loaded["develop/HandlerTreatment"] = nil
        Handler = require "develop/HandlerTreatment"
    end

    local function assertRestored()
        assert.are.equal(photos[3], state.active)
        assert.are.same({ photos[3], photos[1] }, state.selected)
        assert.are.same({ "collection" }, state.sources)
    end

    it("set_profile writes Adobe Monochrome and confirms Lightroom's black and white treatment in one step", function()
        local photo = helper.fakePhoto({
            id = "1",
            fileFormat = "RAW",
            cameraModel = "Canon EOS R7",
            developSettings = {
                Look = { Name = "Adobe Color", UUID = "B952C231111CD8E0ECCF14B86BAA7077" },
                CameraProfile = "Adobe Standard",
                ConvertToGrayscale = false,
                Vibrance = 0,
                Saturation = 0,
                HueAdjustmentRed = 0,
                SaturationAdjustmentGreen = 0,
                LuminanceAdjustmentBlue = 0,
            },
            applyClears = {
                "Vibrance",
                "Saturation",
                "HueAdjustmentRed",
                "SaturationAdjustmentGreen",
                "LuminanceAdjustmentBlue",
            },
            applyAlso = { GrayMixerRed = 0, GrayMixerBlue = 0 },
        })
        local rawCatalog = helper.fakeCatalog({ photos = { photo } })
        helper.installImport({
            LrApplication = { activeCatalog = function() return rawCatalog end },
            LrTasks = { pcall = pcall, sleep = function() end },
        })
        package.loaded["develop/HandlerDevelop"] = nil
        local mono = {
            CameraProfile = "Adobe Standard",
            ConvertToGrayscale = true,
            Look = {
                Name = "Adobe Monochrome",
                UUID = "0CFE8F8AB5F63B2A73CE0B0077D20817",
                Amount = 1,
                SupportsAmount = false,
                SupportsMonochrome = false,
                SupportsOutputReferred = false,
                Copyright = "© 2018 Adobe Systems, Inc.",
                Group = { ["x-default"] = "Profiles" },
                Parameters = {
                    Version = "10.3",
                    ProcessVersion = "10.0",
                    Clarity2012 = 8,
                    ConvertToGrayscale = true,
                    CameraProfile = "Adobe Standard",
                    LookTable = "73ED6C18DDE909DD7EA2D771F5AC282D",
                    ToneCurvePV2012 = { 0, 0, 64, 56, 128, 128, 192, 197, 255, 255 },
                    ToneCurvePV2012Red = { 0, 0, 255, 255 },
                    ToneCurvePV2012Green = { 0, 0, 255, 255 },
                    ToneCurvePV2012Blue = { 0, 0, 255, 255 },
                },
            },
            Table_73ED6C18DDE909DD7EA2D771F5AC282D = "fixture-look-table",
        }
        local candidate = {
            kind = "look",
            group = "Adobe Raw",
            name = "Adobe Monochrome",
            uuid = "0CFE8F8AB5F63B2A73CE0B0077D20817",
            base = "Adobe Standard",
            raw = true,
            monochrome = true,
            settings = require("shared/JsonValue").of(mono),
        }
        local context = helper.requestContext()
        local reply = require("develop/HandlerDevelop").setProfile({
            photo_ids = { "1" },
            candidates = { candidate },
            bases = { { kind = "dcp", camera = "Canon EOS R7", name = "Adobe Standard" } },
        }, context)

        local removed =
            { "HueAdjustmentRed", "LuminanceAdjustmentBlue", "Saturation", "SaturationAdjustmentGreen", "Vibrance" }
        assert.are.same({
            photo_id = "1",
            profile = "Adobe Monochrome",
            amount = 100,
            treatment = "black_and_white",
            removed = removed,
        }, helper.onePhoto(reply))
        assert.are.same({
            "Lightroom removed " .. table.concat(removed, ", ") .. " from photo 1 on the switch to black and white",
        }, context.warnings)
        assert.are.same({ "apply" }, photo:getRawMetadata("__writes"))
        assert.are.same(mono, photo:getRawMetadata("__appliedSettings"))
    end)

    it("converts each photo alone through Lightroom and reports the flag and the profile before and after", function()
        setup()
        local result = Handler.set({ photo_ids = { "1", "/2.arw" }, treatment = "black_and_white" })
        assert.are.same({
            results = {
                {
                    photo_id = "1",
                    treatment = "black_and_white",
                    convert_to_grayscale = true,
                    profile = { before = "Adobe Color", after = "Adobe Monochrome" },
                },
                {
                    photo_id = "2",
                    treatment = "black_and_white",
                    convert_to_grayscale = true,
                    profile = { before = "Embedded", after = "Embedded" },
                },
            },
        }, result.data)
        assert.are.same({ "grayscale", "grayscale" }, calls.treatments)
        assert.are.same({ photos[1] }, calls.selections[1])
        assert.is_false(settings[photos[3]].ConvertToGrayscale)
        assertRestored()
    end)

    it("names the colour keys the conversion to black and white removed, one warning for the photos alike", function()
        setup({ colour = { Vibrance = 0, Saturation = 0, HueAdjustmentBlue = -10, SaturationAdjustmentRed = 20 } })
        local context = helper.requestContext()
        local result = Handler.set({ photo_ids = { "1", "/2.arw" }, treatment = "black_and_white" }, context)
        local removed = { "HueAdjustmentBlue", "Saturation", "SaturationAdjustmentRed", "Vibrance" }
        assert.are.same({ removed, removed }, { result.data.results[1].removed, result.data.results[2].removed })
        assert.is_nil(result.unknown)
        assert.are.same({
            "Lightroom removed " .. table.concat(removed, ", ") .. " from photos 1, 2 on the switch to black and white",
        }, context.warnings)
    end)

    it("names the Gray Mixer keys the conversion to color removed", function()
        setup({ gray = { GrayMixerRed = 10, GrayMixerBlue = -20 } })
        local context = helper.requestContext()
        local result = Handler.set({ photo_ids = { "1" }, treatment = "color" }, context)
        local removed = { "GrayMixerBlue", "GrayMixerRed" }
        assert.are.same(removed, result.data.results[1].removed)
        assert.is_false(result.data.results[1].convert_to_grayscale)
        assert.are.same(
            { "Lightroom removed GrayMixerBlue, GrayMixerRed from photo 1 on the switch to color" },
            context.warnings
        )
    end)

    it("switches back to color", function()
        setup()
        Handler.set({ photo_ids = { "1" }, treatment = "black_and_white" })
        local result = Handler.set({ photo_ids = { "1" }, treatment = "color" })
        assert.are.same({
            photo_id = "1",
            treatment = "color",
            convert_to_grayscale = false,
            profile = { before = "Adobe Monochrome", after = "Adobe Color" },
        }, result.data.results[1])
        assert.are.same({ "grayscale", "color" }, calls.treatments)
    end)

    it("sends a dispatch Lightroom dropped once more and answers by the read", function()
        setup({ dropsFirst = true })
        local result = Handler.set({ photo_ids = { "1" }, treatment = "black_and_white" })
        assert.is_nil(result.unknown)
        assert.is_true(result.data.results[1].convert_to_grayscale)
        assert.are.same({ "grayscale", "grayscale" }, calls.treatments)
        assertRestored()
    end)

    it("reports a photo Lightroom did not convert after the second dispatch as unknown, naming the dispatch", function()
        setup({ ignore = true })
        local result = Handler.set({ photo_ids = { "1" }, treatment = "black_and_white" })
        assert.is_nil(result.data)
        assert.are.equal("1", result.unknown[1].photo_id)
        assert.are.equal(
            "Lightroom did not change the treatment after two dispatches; ConvertToGrayscale reads false;"
                .. " written before this stopped: quickDevelopSetTreatment",
            result.unknown[1].reason
        )
        assert.are.same({ "grayscale", "grayscale" }, calls.treatments)
        assertRestored()
    end)

    it("refuses a photo it cannot select alone without converting anything", function()
        setup({ unselectable = true })
        local result = Handler.set({ photo_ids = { "1", "2" }, treatment = "black_and_white" })
        assert.are.same({ photo_id = "1", reason = "Could not select photo 1 alone" }, result.failed[1])
        assert.are.equal("2", result.data.results[1].photo_id)
        assert.are.same({ "grayscale" }, calls.treatments)
        assert.is_false(settings[photos[1]].ConvertToGrayscale)
    end)

    it("treatment_refuses_changed_selection: converts nothing when another photo is selected before it", function()
        setup({
            onCommit = function()
                state.active, state.selected = photos[3], { photos[3] }
            end,
        })
        local result = Handler.set({ photo_ids = { "1" }, treatment = "black_and_white" })
        assert.are.same({}, calls.treatments)
        assert.is_false(settings[photos[3]].ConvertToGrayscale)
        assert.is_nil(result.unknown)
        assert.are.same({
            {
                photo_id = "1",
                reason = "photo 1 was no longer the only one selected before quickDevelopSetTreatment",
            },
        }, result.failed)
        assertRestored()
    end)

    it("second_treatment_refuses_changed_selection: names the first dispatch and converts no other photo", function()
        local commits = 0
        setup({
            dropsFirst = true,
            onCommit = function()
                commits = commits + 1
                if commits == 2 then
                    state.active, state.selected = photos[3], { photos[3] }
                end
            end,
        })
        local result = Handler.set({ photo_ids = { "1" }, treatment = "black_and_white" })
        assert.are.same({ "grayscale" }, calls.treatments)
        assert.is_false(settings[photos[3]].ConvertToGrayscale)
        assert.is_nil(result.failed)
        assert.are.same({
            {
                photo_id = "1",
                reason = "photo 1 was no longer the only one selected before quickDevelopSetTreatment;"
                    .. " written before this stopped: quickDevelopSetTreatment",
            },
        }, result.unknown)
        assertRestored()
    end)

    it("answers unknown inputs as not_found without touching the selection", function()
        setup()
        local result = Handler.set({ photo_ids = { "999" }, treatment = "color" })
        assert.is_nil(result.data)
        assert.are.same({ "999" }, result.not_found)
        assert.are.same({}, calls.selections)
    end)
end)
