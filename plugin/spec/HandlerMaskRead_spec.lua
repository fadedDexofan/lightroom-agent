local helper = require "spec_helper"
local Store = require "fake_mask_store"

local SWATCH = "1.000000, 0.900000, 0.400000, 0.100000, -0.200000, 0.300000, 0.600000, 0.000000, 0.200000,"
    .. " 0.800000, 1.000000, 0.050000, 0.250000, 0.750000, 0.950000, 0.005357, 0.555357, 0.915357, 1.000000"

local function setup(entries)
    local Handler, stores, calls, catalog = Store.guardedHandler(
        "masks/HandlerMaskRead",
        { "masks/MaskCurves", "masks/MaskPointColors", "masks/HandlerMasks" },
        {
            photos = {
                {
                    id = "1",
                    entries = entries
                        or {
                            Store.correction("A", { Store.linearComponent({ MaskID = "C1T1" }) }, {
                                CorrectionID = "mask-a",
                                LocalExposure2012 = 0.125,
                                LocalContrast2012 = 0.1,
                                LocalColorGradeMidtoneHue = 62,
                                BlueCurve = { "0,10", "255,240" },
                                LocalPointColors = { SWATCH },
                                LocalColorVariance = { "0.250000" },
                            }),
                            Store.correction("B", { Store.linearComponent({ MaskID = "C2T1" }) }, {
                                CorrectionID = "mask-b",
                                MainCurve = { "0,20", "128,140", "255,255" },
                            }),
                        },
                },
            },
            maskWrites = { refuse = "Mask geometry writes are not certified." },
            developController = {},
        }
    )
    return Handler, { store = stores["1"], modules = calls.modules, catalog = catalog }
end

describe("HandlerMaskRead.getMask", function()
    it("decodes every kind from the stored fields of the mask without opening Develop", function()
        local Handler, ctx = setup()

        local r = Handler.getMask({ photo_ids = { 1 }, mask_id = "mask-a" })

        assert.are.equal("1", r.photo_id)
        assert.are.equal("mask-a", r.mask_id)
        assert.is_nil(r.unreadable)
        assert.is_nil(r.swatch_count)
        assert.are.equal(0.5, r.adjustments.local_Exposure)
        assert.are.equal(10, r.adjustments.local_Contrast)
        assert.are.equal(62, r.adjustments.local_colorgradeMidtoneHue)
        assert.are.equal(0, r.adjustments.local_Shadows)
        assert.are.equal(50, r.adjustments.local_colorgradeBlending)
        assert.are.same({ 0, 0, 255, 255 }, r.curves.main)
        assert.are.same({ 0, 10, 255, 240 }, r.curves.blue)
        assert.are.same({
            {
                index = 1,
                SrcHue = 1,
                SrcSat = 0.9,
                SrcLum = 0.4,
                HueShift = 0.1,
                SatScale = -0.2,
                LumScale = 0.3,
                RangeAmount = 0.6,
                Variance = 0.25,
                HueRange = { LowerNone = 0, LowerFull = 0.2, UpperFull = 0.8, UpperNone = 1 },
                SatRange = { LowerNone = 0.05, LowerFull = 0.25, UpperFull = 0.75, UpperNone = 0.95 },
                LumRange = { LowerNone = 0.005357, LowerFull = 0.555357, UpperFull = 0.915357, UpperNone = 1 },
            },
        }, r.swatches)
        assert.are.same({}, ctx.modules)
        assert.are.equal(0, ctx.catalog.getWriteAccessCount())
    end)

    for _, case in ipairs({
        { kind = "adjustments", field = "adjustments" },
        { kind = "curves", field = "curves" },
        { kind = "point_colors", field = "swatches" },
    }) do
        it("returns only " .. case.kind .. " when only it is requested", function()
            local Handler = setup()
            local r = Handler.getMask({ photo_ids = { "/1.jpg" }, mask_id = "mask-a", kinds = { case.kind } })
            for _, field in ipairs({ "adjustments", "curves", "swatches" }) do
                assert.are.equal(field == case.field, r[field] ~= nil)
            end
        end)
    end

    it("reads a channel the mask does not store as linear and a mask without swatches as an empty list", function()
        local Handler = setup()
        local r = Handler.getMask({ photo_ids = { "1" }, mask_id = "mask-b", kinds = { "curves", "point_colors" } })
        assert.are.same({ 0, 0, 255, 255 }, r.curves.red)
        assert.are.same({ 0, 20, 128, 140, 255, 255 }, r.curves.main)
        assert.are.same({}, r.swatches)
    end)

    it("lists masks with and without stored curves and reads every absent channel as linear", function()
        local Handler, ctx = setup()
        ctx.store.entries[2].MainCurve = nil
        local context = helper.requestContext()
        local listed = require("masks/HandlerMasks").listMasks({ photo_ids = { "1" } }, context)
        assert.are.same({
            photo_id = "1",
            count = 2,
            masks = {
                {
                    id = "mask-b",
                    name = "B",
                    hidden = false,
                    tools = { { id = "C2T1", type = "gradient", operation = "add", inverted = false } },
                },
                {
                    id = "mask-a",
                    name = "A",
                    hidden = false,
                    tools = { { id = "C1T1", type = "gradient", operation = "add", inverted = false } },
                },
            },
        }, listed)
        local line = { 0, 0, 255, 255 }
        assert.are.same({
            photo_id = "1",
            mask_id = "mask-b",
            curves = { main = line, red = line, green = line, blue = line },
        }, Handler.getMask({ photo_ids = { "1" }, mask_id = "mask-b", kinds = { "curves" } }, context))
        assert.are.same({}, context.warnings)
    end)

    for _, case in ipairs({
        {
            name = "a malformed swatch",
            colors = { SWATCH, "1.0, 0.5" },
            variances = { "0", "0" },
            count = 2,
            field = "swatches[2]",
        },
        { name = "a swatch with an empty field", colors = { SWATCH .. "," }, count = 1, field = "swatches[1]" },
        { name = "a keyed color table", colors = { item = SWATCH }, field = "swatches" },
        {
            name = "a sparse variance list",
            colors = { SWATCH },
            variances = { [2] = "0" },
            count = 1,
            field = "swatches",
        },
        { name = "a non-list of colors", colors = "bad", field = "swatches" },
        { name = "a non-list of variances", colors = { SWATCH }, variances = false, count = 1, field = "swatches" },
        {
            name = "a short variance list",
            colors = { SWATCH, SWATCH },
            variances = { "0" },
            count = 2,
            field = "swatches",
        },
    }) do
        it("reports " .. case.name .. " without losing the other kinds", function()
            local Handler, ctx = setup()
            ctx.store.entries[1].LocalPointColors = case.colors
            ctx.store.entries[1].LocalColorVariance = case.variances
            local context = helper.requestContext()
            local r = Handler.getMask({ photo_ids = { "1" }, mask_id = "mask-a" }, context)

            assert.are.equal(0.5, r.adjustments.local_Exposure)
            assert.are.same({ 0, 10, 255, 240 }, r.curves.blue)
            assert.are.same({ case.field }, r.unreadable)
            assert.is_nil(r.swatches)
            assert.are.equal(case.count or require("shared/JSON").null, r.swatch_count)
            assert.are.same({ "Mask mask-a has unreadable stored values for " .. case.field }, context.warnings)
        end)
    end

    it("defaults variance only when its list is absent", function()
        local Handler, ctx = setup()
        ctx.store.entries[1].LocalColorVariance = nil
        local r = Handler.getMask({ photo_ids = { "1" }, mask_id = "mask-a" })
        assert.are.equal(0, r.swatches[1].Variance)
        assert.is_nil(r.unreadable)
    end)

    for _, invalid in ipairs({ "bad", "NaN", "1e999" }) do
        it("reports only requested unreadable fields for a swatch containing " .. invalid, function()
            local Handler, ctx = setup()
            ctx.store.entries[1].LocalPointColors = { (SWATCH:gsub("0%.900000", invalid)) }
            ctx.store.entries[1].RedCurve = { "0,0", "invalid" }
            local context = helper.requestContext()
            local r = Handler.getMask({ photo_ids = { "1" }, mask_id = "mask-a", kinds = { "point_colors" } }, context)
            assert.are.same({ photo_id = "1", mask_id = "mask-a", swatch_count = 1, unreadable = { "swatches[1]" } }, r)
            assert.are.same({ "Mask mask-a has unreadable stored values for swatches[1]" }, context.warnings)
        end)

        it("reports a swatch variance of " .. invalid .. " alongside an unreadable curve", function()
            local Handler, ctx = setup()
            ctx.store.entries[1].LocalColorVariance = { invalid }
            ctx.store.entries[1].RedCurve = { "0,0", "invalid" }
            local context = helper.requestContext()
            local r = Handler.getMask({ photo_ids = { "1" }, mask_id = "mask-a" }, context)
            assert.is_nil(r.swatches)
            assert.are.equal(1, r.swatch_count)
            assert.are.same({ "curves.red", "swatches[1]" }, r.unreadable)
            assert.are.same(
                { "Mask mask-a has unreadable stored values for curves.red, swatches[1]" },
                context.warnings
            )
        end)
    end

    it("answers an unknown photo with not_found", function()
        local Handler = setup()
        assert.are.equal(
            "404",
            helper.notFoundOf(function() Handler.getMask({ photo_ids = { "404" }, mask_id = "mask-a" }) end)
        )
    end)
end)

describe("a local slider added to the table", function()
    it("is read by get_mask", function()
        helper.withFixtureSlider(function()
            local Handler = setup({
                Store.correction(
                    "A",
                    { Store.linearComponent({ MaskID = "C1T1" }) },
                    { CorrectionID = "mask-a", LocalFixture = 0.07 }
                ),
            })

            local r = Handler.getMask({ photo_ids = { "1" }, mask_id = "mask-a", kinds = { "adjustments" } })

            assert.are.equal(7, r.adjustments.local_Fixture)
        end)
    end)
end)
