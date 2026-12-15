local helper = require "spec_helper"
local Store = require "fake_mask_store"

local LIGHTROOM_SWATCH = "3.000000, 0.500000, 0.500000, 0.000000, 0.000000, 0.000000, 0.500000, 0.000000, 0.333333,"
    .. " 0.666667, 1.000000, 0.000000, 0.320000, 0.680000, 1.000000, 0.005357, 0.555357, 0.915357, 1.000000"
local SECOND_SWATCH = "1.000000, 0.900000, 0.400000, 0.100000, 0.000000, 0.000000, 0.500000, 0.000000, 0.200000,"
    .. " 0.800000, 1.000000, 0.000000, 0.200000, 0.800000, 1.000000, 0.000000, 0.200000, 0.800000, 1.000000"

local function savedSetup()
    local Handler, stores, calls = Store.guardedHandler(
        "masks/HandlerMaskPointColors",
        { "masks/HandlerMaskRead", "masks/MaskPointColors" },
        {
            photos = {
                {
                    id = "1",
                    entries = {
                        Store.correction("A", { Store.linearComponent({ MaskID = "C1T1" }) }, {
                            CorrectionID = "mask-a",
                            LocalPointColors = { LIGHTROOM_SWATCH, SECOND_SWATCH },
                            LocalColorVariance = { "0.000000", "0.250000" },
                        }),
                        Store.correction(
                            "B",
                            { Store.linearComponent({ MaskID = "C2T1" }) },
                            { CorrectionID = "mask-b" }
                        ),
                    },
                },
            },
            maskWrites = { refuse = "Mask geometry writes are not certified." },
            developController = {},
        }
    )
    return Handler, stores["1"], calls.modules
end

describe("unreadable Point Color lists", function()
    for _, case in ipairs({
        {
            action = "add",
            key = "LocalPointColors",
            value = "bad",
            swatch = { SrcHue = 4, SrcSat = 0.5, SrcLum = 0.5 },
        },
        { action = "update", key = "LocalColorVariance", value = "bad", index = 1, swatch = { HueShift = 0.25 } },
        { action = "delete", key = "LocalColorVariance", value = { "0.25" }, index = 1 },
        { action = "clear", key = "LocalPointColors", value = false },
    }) do
        it("refuses " .. case.action .. " before writing over malformed " .. case.key, function()
            local Handler, store = savedSetup()
            store.entries[1][case.key] = case.value
            local refusal = helper.failedOf(
                function()
                    Handler.editMaskPointColors({
                        photo_ids = { "1" },
                        mask_id = "mask-a",
                        action = case.action,
                        index = case.index,
                        swatch = case.swatch,
                    })
                end
            )
            assert.matches("unreadable Point Color", refusal, 1, true)
            assert.are.equal(0, store.attempts)
            assert.are.same(case.value, store.entries[1][case.key])
        end)
    end
end)

describe("HandlerMaskPointColors.editMaskPointColors add in the saved settings", function()
    local DEFAULT_AT_HUE_4 = "4.000000, 0.500000, 0.500000, 0.000000, 0.000000, 0.000000, 0.500000, 0.000000, 0.333333,"
        .. " 0.666667, 1.000000, 0.000000, 0.320000, 0.680000, 1.000000, 0.005357, 0.555357, 0.915357, 1.000000"

    it("appends a swatch with the ranges Lightroom gives its source colour, without Develop", function()
        local Handler, store, modules = savedSetup()
        local otherMask = Store.clone(store.entries[2])

        local r = Handler.editMaskPointColors({
            photo_ids = { "1" },
            mask_id = "mask-a",
            action = "add",
            swatch = { SrcHue = 4, SrcSat = 0.5, SrcLum = 0.5 },
        })

        assert.is_true(r.changed)
        assert.are.equal(3, r.index)
        assert.are.same({ LIGHTROOM_SWATCH, SECOND_SWATCH, DEFAULT_AT_HUE_4 }, store.entries[1].LocalPointColors)
        assert.are.same({ "0.000000", "0.250000", "0.000000" }, store.entries[1].LocalColorVariance)
        assert.are.equal(3, #r.swatches)
        assert.are.same(
            { LowerNone = 0.005357, LowerFull = 0.555357, UpperFull = 0.915357, UpperNone = 1 },
            r.swatches[3].LumRange
        )
        assert.are.same(otherMask, store.entries[2])
        assert.are.same({}, modules)
        assert.are.equal(1, store.attempts)
    end)

    it(
        "stores the source as Lightroom's own add does, rounded to two decimals, with the ranges of the rounded values",
        function()
            local Handler, store = savedSetup()

            Handler.editMaskPointColors({
                photo_ids = { "1" },
                mask_id = "mask-b",
                action = "add",
                swatch = { SrcHue = 3.021347, SrcSat = 0.537218, SrcLum = 0.512694, LumScale = -0.8 },
            })

            assert.are.same({
                "3.020000, 0.540000, 0.510000, 0.000000, 0.000000, -0.800000, 0.500000, 0.000000, 0.333333,"
                    .. " 0.666667, 1.000000, 0.000000, 0.360000, 0.720000, 1.000000, 0.011905, 0.561905, 0.921905, 1.000000",
            }, store.entries[2].LocalPointColors)
        end
    )

    it("keeps the fields the request gives, rounds its source and fills only the ranges it omits", function()
        local Handler, store = savedSetup()

        Handler.editMaskPointColors({
            photo_ids = { "1" },
            mask_id = "mask-b",
            action = "add",
            swatch = {
                SrcHue = 1.5,
                SrcSat = 0.1,
                SrcLum = 0.002,
                HueShift = -0.2,
                RangeAmount = 0.8,
                Variance = 0.3,
                HueRange = { LowerNone = 0.1, LowerFull = 0.2, UpperFull = 0.6, UpperNone = 0.9 },
            },
        })

        assert.are.same({
            "1.500000, 0.100000, 0.000000, -0.200000, 0.000000, 0.000000, 0.800000, 0.100000, 0.200000,"
                .. " 0.600000, 0.900000, 0.000000, 0.000000, 0.280000, 0.830000, 0.000000, 0.000000, 0.180000, 0.730000",
        }, store.entries[2].LocalPointColors)
        assert.are.same({ "0.300000" }, store.entries[2].LocalColorVariance)
    end)

    it("accepts a saturation source outside a narrow ordered band", function()
        local Handler, store = savedSetup()

        local r = Handler.editMaskPointColors({
            photo_ids = { "1" },
            mask_id = "mask-b",
            action = "add",
            swatch = {
                SrcHue = 2,
                SrcSat = 0.9,
                SrcLum = 0.5,
                SatRange = { LowerNone = 0, LowerFull = 0.5, UpperFull = 0.502, UpperNone = 1 },
            },
        })

        assert.is_true(r.changed)
        assert.are.same({ LowerNone = 0, LowerFull = 0.5, UpperFull = 0.502, UpperNone = 1 }, r.swatches[1].SatRange)
        assert.are.equal(0.9, r.swatches[1].SrcSat)
        assert.are.same({
            "2.000000, 0.900000, 0.500000, 0.000000, 0.000000, 0.000000, 0.500000, 0.000000, 0.333333,"
                .. " 0.666667, 1.000000, 0.000000, 0.500000, 0.502000, 1.000000, 0.005357, 0.555357, 0.915357, 1.000000",
        }, store.entries[2].LocalPointColors)
    end)

    for _, case in ipairs({
        {
            what = "a ninth swatch",
            count = 8,
            swatch = { SrcHue = 5, SrcSat = 0.5, SrcLum = 0.5 },
            message = "Mask mask-a already holds 8 Point Color swatches, the most Lightroom allows",
        },
        {
            what = "a source colour the mask already holds",
            count = 2,
            swatch = { SrcHue = 3, SrcSat = 0.5, SrcLum = 0.5 },
            message = "Mask mask-a already has a swatch with that source color at index 1; nothing was added",
        },
        {
            what = "a source colour that equals a held one only at the six stored decimals",
            count = 2,
            held = LIGHTROOM_SWATCH:gsub("0%.500000", "0.350000", 1),
            swatch = { SrcHue = 3, SrcSat = 0.35, SrcLum = 0.5 },
            message = "Mask mask-a already has a swatch with that source color at index 1; nothing was added",
        },
    }) do
        it("refuses " .. case.what .. " before any gate", function()
            local Handler, store = savedSetup()
            local colors, variances = {}, {}
            for index = 1, case.count do
                colors[index] = index == 2 and SECOND_SWATCH
                    or (case.held or LIGHTROOM_SWATCH):gsub("^3", tostring(index == 1 and 3 or index + 2))
                variances[index] = "0.000000"
            end
            store.entries[1].LocalPointColors, store.entries[1].LocalColorVariance = colors, variances

            local err = helper.failedOf(
                function()
                    Handler.editMaskPointColors({
                        photo_ids = { "1" },
                        mask_id = "mask-a",
                        action = "add",
                        swatch = case.swatch,
                    })
                end
            )

            assert.truthy(err:find(case.message, 1, true), err)
            assert.are.equal(0, store.attempts)
        end)
    end
end)

describe("HandlerMaskPointColors.editMaskPointColors add under the contract's swatch cap", function()
    local contract
    before_each(function()
        contract = require "Contract"
        package.loaded.Contract = setmetatable({
            POINT_COLOR = {
                ranges = { "HueRange", "SatRange", "LumRange" },
                range_edges = { "LowerNone", "LowerFull", "UpperFull", "UpperNone" },
                max_swatches = 2,
            },
        }, { __index = contract })
    end)
    after_each(function() package.loaded.Contract = contract end)

    it("refuses a swatch past the cap before any gate", function()
        local Handler, store = savedSetup()

        local err = helper.failedOf(
            function()
                Handler.editMaskPointColors({
                    photo_ids = { "1" },
                    mask_id = "mask-a",
                    action = "add",
                    swatch = { SrcHue = 5, SrcSat = 0.5, SrcLum = 0.5 },
                })
            end
        )

        assert.matches("Mask mask-a already holds 2 Point Color swatches", err, 1, true)
        assert.are.equal(0, store.attempts)
    end)
end)

describe("HandlerMaskPointColors.editMaskPointColors add beside a held source colour", function()
    it("adds a swatch with the held swatch's hue at another saturation", function()
        local Handler, store = savedSetup()
        store.entries[1].LocalPointColors = { LIGHTROOM_SWATCH, SECOND_SWATCH }
        store.entries[1].LocalColorVariance = { "0.000000", "0.000000" }

        Handler.editMaskPointColors({
            photo_ids = { "1" },
            mask_id = "mask-a",
            action = "add",
            swatch = { SrcHue = 3, SrcSat = 0.6, SrcLum = 0.5 },
        })

        assert.are.equal(3, #store.entries[1].LocalPointColors)
    end)
end)

describe("HandlerMaskPointColors.editMaskPointColors update", function()
    it("does not replace an unreadable variance with zero when updating another field", function()
        local Handler, store = savedSetup()
        store.entries[1].LocalColorVariance[2] = "bad"
        local outcome, refusal = helper.outcomeOf(
            function(context)
                Handler.editMaskPointColors({
                    photo_ids = { "1" },
                    mask_id = "mask-a",
                    action = "update",
                    index = 2,
                    swatch = { HueShift = 0.25 },
                }, context)
            end
        )
        assert.are.equal("bad", store.entries[1].LocalColorVariance[2])
        assert.are.equal("failed", outcome)
        assert.matches("Lightroom stored an unreadable Point Color swatch at index 2", refusal, 1, true)
        assert.are.equal(0, store.attempts)
    end)

    it("changes only the given fields of the numbered swatch in the saved settings, without Develop", function()
        local Handler, store, modules = savedSetup()
        local otherMask = Store.clone(store.entries[2])

        local r = Handler.editMaskPointColors({
            photo_ids = { "1" },
            mask_id = "mask-a",
            action = "update",
            index = 1,
            swatch = {
                HueShift = 0.25,
                Variance = 0.3,
                SatRange = { LowerNone = 0.1, LowerFull = 0.3, UpperFull = 0.7, UpperNone = 0.9 },
            },
        })

        assert.is_true(r.changed)
        assert.are.equal(1, r.index)
        assert.are.same({
            "3.000000, 0.500000, 0.500000, 0.250000, 0.000000, 0.000000, 0.500000, 0.000000, 0.333333, 0.666667, 1.000000,"
                .. " 0.100000, 0.300000, 0.700000, 0.900000, 0.005357, 0.555357, 0.915357, 1.000000",
            SECOND_SWATCH,
        }, store.entries[1].LocalPointColors)
        assert.are.same({ "0.300000", "0.250000" }, store.entries[1].LocalColorVariance)
        assert.are.equal(0.25, r.swatches[1].HueShift)
        assert.are.equal(0.3, r.swatches[1].Variance)
        assert.are.equal(0.25, r.swatches[2].Variance)
        assert.are.equal(2, r.swatches[2].index)
        assert.are.same(otherMask, store.entries[2])
        assert.are.same({}, modules)
    end)

    it("writes a value as the six decimals Lightroom stores", function()
        local Handler, store = savedSetup()

        local r = Handler.editMaskPointColors({
            photo_ids = { "1" },
            mask_id = "mask-a",
            action = "update",
            index = 2,
            swatch = { LumScale = -0.1234567 },
        })

        assert.truthy(store.entries[1].LocalPointColors[2]:find("-0.123457", 1, true))
        assert.are.equal(-0.123457, r.swatches[2].LumScale)
    end)

    it("writes nothing when the swatch already holds the values", function()
        local Handler, store = savedSetup()

        local r = Handler.editMaskPointColors({
            photo_ids = { "1" },
            mask_id = "mask-a",
            action = "update",
            index = 2,
            swatch = { HueShift = 0.1, SrcSat = 0.9 },
        })

        assert.is_false(r.changed)
        assert.are.equal(0, store.attempts)
    end)

    it("refuses an index past the last swatch naming the count", function()
        local Handler, store = savedSetup()

        local err = helper.failedOf(
            function()
                Handler.editMaskPointColors({
                    photo_ids = { "1" },
                    mask_id = "mask-b",
                    action = "update",
                    index = 1,
                    swatch = { HueShift = 0.1 },
                })
            end
        )

        assert.truthy(err:find("No swatch at index 1 on mask mask-b (the mask has 0)", 1, true), err)
        assert.are.equal(0, store.attempts)
    end)
end)

describe("HandlerMaskPointColors.editMaskPointColors delete and clear", function()
    it("deletes the numbered swatch from both stored arrays in the saved settings, without Develop", function()
        local Handler, store, modules = savedSetup()
        local otherMask = Store.clone(store.entries[2])

        local r = Handler.editMaskPointColors({ photo_ids = { "1" }, mask_id = "mask-a", action = "delete", index = 1 })

        assert.is_true(r.changed)
        assert.are.equal(1, r.index)
        assert.are.same({ SECOND_SWATCH }, store.entries[1].LocalPointColors)
        assert.are.same({ "0.250000" }, store.entries[1].LocalColorVariance)
        assert.are.equal(1, #r.swatches)
        assert.are.equal(1, r.swatches[1].SrcHue)
        assert.are.equal(0.25, r.swatches[1].Variance)
        assert.are.same(otherMask, store.entries[2])
        assert.are.same({}, modules)
        assert.are.equal(1, store.attempts)
    end)

    for _, case in ipairs({
        { what = "deleting the last swatch", args = { action = "delete", index = 1 }, swatches = { LIGHTROOM_SWATCH } },
        { what = "clearing", args = { action = "clear" }, swatches = { LIGHTROOM_SWATCH, SECOND_SWATCH } },
    }) do
        it("removes both stored fields when " .. case.what .. " leaves no swatch", function()
            local Handler, store, modules = savedSetup()
            store.entries[1].LocalPointColors = case.swatches
            store.entries[1].LocalColorVariance = {}
            for index in ipairs(case.swatches) do
                store.entries[1].LocalColorVariance[index] = "0.000000"
            end

            local args = { photo_ids = { "1" }, mask_id = "mask-a" }
            for key, value in pairs(case.args) do
                args[key] = value
            end
            local r = Handler.editMaskPointColors(args)

            assert.is_true(r.changed)
            assert.are.same({}, r.swatches)
            assert.is_nil(store.entries[1].LocalPointColors)
            assert.is_nil(store.entries[1].LocalColorVariance)
            assert.are.same({}, modules)
        end)
    end

    for _, case in ipairs({
        {
            what = "deleting the unreadable swatch",
            args = { action = "delete", index = 1 },
            stored = { SECOND_SWATCH },
            swatches = 1,
        },
        {
            what = "deleting a readable swatch beside it",
            args = { action = "delete", index = 2 },
            stored = { "1.0, 0.5" },
            count = 1,
        },
        { what = "clearing", args = { action = "clear" }, swatches = 0 },
    }) do
        it("answers done after " .. case.what .. " on a mask holding a swatch it cannot read", function()
            local Handler, store = savedSetup()
            store.entries[1].LocalPointColors = { "1.0, 0.5", SECOND_SWATCH }
            local context = helper.requestContext(nil, { title = "edit_mask_point_colors" })

            local args = { photo_ids = { "1" }, mask_id = "mask-a" }
            for key, value in pairs(case.args) do
                args[key] = value
            end
            local r = Handler.editMaskPointColors(args, context)

            assert.is_true(r.changed)
            assert.are.equal(1, store.attempts)
            assert.are.same(case.stored, store.entries[1].LocalPointColors)
            if case.count then
                assert.is_nil(r.swatches)
                assert.are.equal(case.count, r.swatch_count)
                assert.are.same({
                    "mask mask-a still holds a Point Color swatch Lightroom stored unreadably, so the"
                        .. " reply gives the swatch count instead of the swatches",
                }, context.warnings)
            else
                assert.are.equal(case.swatches, #r.swatches)
                assert.is_nil(r.swatch_count)
                assert.are.same({}, context.warnings)
            end
        end)
    end

    it("refuses an index past the last swatch naming the count, writing nothing", function()
        local Handler, store = savedSetup()

        local err = helper.failedOf(
            function()
                Handler.editMaskPointColors({ photo_ids = { "1" }, mask_id = "mask-a", action = "delete", index = 3 })
            end
        )

        assert.truthy(err:find("No swatch at index 3 on mask mask-a (the mask has 2)", 1, true), err)
        assert.are.equal(0, store.attempts)
    end)

    it("clears a mask without swatches as a no-op with no write", function()
        local Handler, store = savedSetup()

        local r = Handler.editMaskPointColors({ photo_ids = { "1" }, mask_id = "mask-b", action = "clear" })

        assert.is_false(r.changed)
        assert.are.same({}, r.swatches)
        assert.are.equal(0, store.attempts)
    end)
end)

describe("HandlerMaskPointColors.editMaskPointColors update on a hidden mask", function()
    it("warns that the write showed it again", function()
        local Handler, store = savedSetup()
        store.entries[1].CorrectionActive = false
        local context = helper.requestContext()

        Handler.editMaskPointColors(
            { photo_ids = { "1" }, mask_id = "mask-a", action = "update", index = 1, swatch = { HueShift = 0.4 } },
            context
        )

        assert.are.same({
            "mask mask-a was hidden (CorrectionActive false); this write showed it again, as Lightroom's own"
                .. " sliders do",
        }, context.warnings)
    end)
end)

describe("HandlerMaskPointColors.editMaskPointColors stored number text", function()
    after_each(function() os.setlocale("C", "numeric") end)

    local function edit(Handler, maskId, action, swatch, index)
        return Handler.editMaskPointColors({
            photo_ids = { "1" },
            mask_id = maskId,
            action = action,
            index = index,
            swatch = swatch,
        })
    end

    local function readSwatches()
        return require("masks/HandlerMaskRead").getMask({
            photo_ids = { "1" },
            mask_id = "mask-a",
            kinds = { "point_colors" },
        }).swatches
    end

    local function assertWithinStoredDecimals(expected, actual)
        for key, value in pairs(expected) do
            if type(value) == "table" then
                assertWithinStoredDecimals(value, actual[key])
            else
                assert.is_true(math.abs(value - actual[key]) < 5e-7, key .. " reads " .. tostring(actual[key]))
            end
        end
    end

    local LIGHTROOM_VALUES = {
        index = 1,
        SrcHue = 3,
        SrcSat = 0.5,
        SrcLum = 0.5,
        HueShift = 0,
        SatScale = 0,
        LumScale = 0,
        RangeAmount = 0.5,
        Variance = 0,
        HueRange = { LowerNone = 0, LowerFull = 0.333333, UpperFull = 0.666667, UpperNone = 1 },
        SatRange = { LowerNone = 0, LowerFull = 0.32, UpperFull = 0.68, UpperNone = 1 },
        LumRange = { LowerNone = 0.005357, LowerFull = 0.555357, UpperFull = 0.915357, UpperNone = 1 },
    }
    local SECOND_VALUES = {
        index = 2,
        SrcHue = 1,
        SrcSat = 0.9,
        SrcLum = 0.4,
        HueShift = 0.1,
        SatScale = 0,
        LumScale = 0,
        RangeAmount = 0.5,
        Variance = 0.25,
        HueRange = { LowerNone = 0, LowerFull = 0.2, UpperFull = 0.8, UpperNone = 1 },
        SatRange = { LowerNone = 0, LowerFull = 0.2, UpperFull = 0.8, UpperNone = 1 },
        LumRange = { LowerNone = 0, LowerFull = 0.2, UpperFull = 0.8, UpperNone = 1 },
    }

    it("reads_swatches_under_comma_locale: reads every value Lightroom stored with a decimal point", function()
        savedSetup()
        assert.truthy(os.setlocale("ru_RU.UTF-8", "numeric"))

        assert.are.same({ LIGHTROOM_VALUES, SECOND_VALUES }, readSwatches())
    end)

    it("writes_swatches_under_comma_locale: stores and reads back an added and an updated swatch", function()
        local Handler, store = savedSetup()
        assert.truthy(os.setlocale("ru_RU.UTF-8", "numeric"))

        edit(Handler, "mask-b", "add", { SrcHue = 3, SrcSat = 0.5, SrcLum = 0.5 })

        assert.are.same({ LIGHTROOM_SWATCH }, store.entries[2].LocalPointColors)
        assert.are.same({ "0.000000" }, store.entries[2].LocalColorVariance)

        local r = edit(Handler, "mask-b", "update", { HueShift = -0.25, Variance = 0.3 }, 1)

        assert.are.same({
            "3.000000, 0.500000, 0.500000, -0.250000, 0.000000, 0.000000, 0.500000, 0.000000, 0.333333, 0.666667,"
                .. " 1.000000, 0.000000, 0.320000, 0.680000, 1.000000, 0.005357, 0.555357, 0.915357, 1.000000",
        }, store.entries[2].LocalPointColors)
        assert.are.same({ "0.300000" }, store.entries[2].LocalColorVariance)
        assert.is_true(r.changed)
        assert.are.equal(-0.25, r.swatches[1].HueShift)
        assert.are.equal(0.3, r.swatches[1].Variance)
        assert.are.equal(0.555357, r.swatches[1].LumRange.LowerFull)
    end)

    it("fills_missing_variance_under_comma_locale: stores the default variance with a decimal point", function()
        local Handler, store = savedSetup()
        store.entries[1].LocalColorVariance = nil
        assert.truthy(os.setlocale("ru_RU.UTF-8", "numeric"))

        edit(Handler, "mask-a", "delete", nil, 1)

        assert.are.same({ "0.000000" }, store.entries[1].LocalColorVariance)
    end)

    it("stored_values_unchanged_under_c_locale: an add and an update decode to the same six decimals", function()
        local Handler = savedSetup()

        edit(Handler, "mask-a", "add", {
            SrcHue = 3.021347,
            SrcSat = 0.537218,
            SrcLum = 0.512694,
            HueShift = -0.1234567,
            Variance = 2 / 3,
        })
        edit(Handler, "mask-a", "update", { SatScale = -1 / 3, Variance = 1 / 3 }, 1)

        local updated = Store.clone(LIGHTROOM_VALUES)
        updated.SatScale, updated.Variance = -0.333333, 0.333333
        local added = {
            index = 3,
            SrcHue = 3.02,
            SrcSat = 0.54,
            SrcLum = 0.51,
            HueShift = -0.123457,
            SatScale = 0,
            LumScale = 0,
            RangeAmount = 0.5,
            Variance = 0.666667,
            HueRange = { LowerNone = 0, LowerFull = 0.333333, UpperFull = 0.666667, UpperNone = 1 },
            SatRange = { LowerNone = 0, LowerFull = 0.36, UpperFull = 0.72, UpperNone = 1 },
            LumRange = { LowerNone = 0.011905, LowerFull = 0.561905, UpperFull = 0.921905, UpperNone = 1 },
        }
        local swatches = readSwatches()
        assert.are.equal(3, #swatches)
        assertWithinStoredDecimals({ updated, SECOND_VALUES, added }, swatches)
    end)

    it("stored_text_rounds_through_decimaltext: rounds a tie away from zero and drops a rounded zero's sign", function()
        local Handler, store = savedSetup()

        edit(Handler, "mask-b", "add", { SrcHue = 3, SrcSat = 0.5, SrcLum = 0.5, Variance = 1 / 128 })
        edit(Handler, "mask-b", "add", { SrcHue = 4, SrcSat = 0.5, SrcLum = 0.5, HueShift = -0.0000001 })

        local hueShift = store.entries[2].LocalPointColors[2]:match("^[^,]+, [^,]+, [^,]+, ([^,]+), ")
        assert.are.same({ "0.007813", "0.000000" }, { store.entries[2].LocalColorVariance[1], hueShift })
    end)
end)
