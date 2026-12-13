local helper = require "spec_helper"

local DEFAULT_HUE = { LowerNone = 0, LowerFull = 0.33, UpperFull = 0.67, UpperNone = 1 }
local LIVE_SWATCH = {
    SrcHue = 4,
    SrcSat = 0.5,
    SrcLum = 0.3,
    HueShift = 0,
    SatScale = 0,
    LumScale = 0,
    RangeAmount = 0.5,
    Variance = 0,
    HueRange = DEFAULT_HUE,
    SatRange = { LowerNone = 0, LowerFull = 0.32, UpperFull = 0.68, UpperNone = 1 },
    LumRange = { LowerNone = 0, LowerFull = 0.4, UpperFull = 0.76, UpperNone = 1 },
}
local STORED_FIRST = {
    SrcHue = 1.2,
    SrcSat = 0.504321,
    SrcLum = 0.5,
    HueShift = 0.1,
    SatScale = 0,
    LumScale = 0,
    RangeAmount = 0.5,
    Variance = 0.3,
    HueRange = DEFAULT_HUE,
    SatRange = { LowerNone = 0, LowerFull = 0.32, UpperFull = 0.68, UpperNone = 1 },
    LumRange = { LowerNone = 0, LowerFull = 0.4, UpperFull = 0.9, UpperNone = 1 },
}
local STORED_SECOND = {
    SrcHue = 3,
    SrcSat = 0.6,
    SrcLum = 0.4,
    HueShift = 0,
    SatScale = -0.5,
    LumScale = 0,
    RangeAmount = 0.5,
    Variance = 0,
    HueRange = DEFAULT_HUE,
    SatRange = { LowerNone = 0, LowerFull = 0.42, UpperFull = 0.78, UpperNone = 1 },
    LumRange = { LowerNone = 0, LowerFull = 0.5, UpperFull = 0.86, UpperNone = 1 },
}
local MASKS = {
    {
        What = "Correction",
        CorrectionID = "mask-a",
        LocalPointColors = { "3.000000, 0.500000, 0.500000, 0.000000, 0.000000, 0.000000, 0.500000" },
        LocalColorVariance = { "0.000000" },
    },
}

local function clone(value)
    if type(value) ~= "table" then return value end
    local copy = {}
    for key, item in pairs(value) do
        copy[key] = clone(item)
    end
    return copy
end

local function setup(opts)
    opts = opts or {}
    local clock = { now = 0 }
    local store = {
        settings = {
            ProcessVersion = "15.4",
            PointColors = clone(opts.swatches),
            MaskGroupBasedCorrections = clone(MASKS),
        },
        writes = {},
        reads = {},
    }
    local photo = helper.fakePhoto({ id = "1", path = "/1.jpg" })
    local writtenAt, echo
    photo.getDevelopSettings = function()
        store.reads[#store.reads + 1] = clock.now
        local settings = clone(store.settings)
        if writtenAt and clock.now - writtenAt < 1.5 then settings.PointColors = clone(echo) end
        return settings
    end
    photo.applyDevelopSettings = function(_, settings)
        store.writes[#store.writes + 1] = clone(settings)
        for key, value in pairs(settings) do
            store.settings[key] = clone(value)
        end
        writtenAt, echo = clock.now, clone(settings.PointColors)
        if opts.settle then store.settings.PointColors = opts.settle(clone(settings.PointColors)) end
    end
    local catalog = helper.fakeCatalog({ photos = { photo } })
    helper.installImport({
        LrApplication = { activeCatalog = function() return catalog end },
        LrTasks = { pcall = pcall, sleep = function(seconds) clock.now = clock.now + seconds end },
    })
    for _, name in ipairs({ "develop/HandlerPointColors", "develop/GuardedSettingsWrite", "develop/PointColor" }) do
        package.loaded[name] = nil
    end
    return require "develop/HandlerPointColors", store
end

local function edit(Handler, args)
    args.photo_ids = { "1" }
    return Handler.editPointColors(args)
end

describe("PointColor.srgbEncoded", function()
    it("encodes the linear limit and the nearest byte levels on either side", function()
        local encode = require("develop/PointColor").srgbEncoded
        local file = assert(io.open("server/tests/fixtures/srgb-transfer.json", "r"))
        local vectors = require("shared/JSON"):decode(file:read("*a"))
        file:close()

        assert.near(0.040449936, encode(0.0031308), 1e-12)
        for _, vector in ipairs(vectors) do
            assert.near(vector.green, 255 * encode(vector.linear), 1e-10)
        end
    end)
end)

describe("HandlerPointColors.editPointColors", function()
    it("adds the live pass's swatch with Lightroom's defaults rounded to hundredths", function()
        local Handler, store = setup()

        local r = edit(Handler, { action = "add", swatch = { SrcHue = 4, SrcSat = 0.5, SrcLum = 0.3 } })

        assert.are.same({ { PointColors = { LIVE_SWATCH } } }, store.writes)
        assert.are.same({ LIVE_SWATCH }, store.settings.PointColors)
        assert.are.equal("add", r.action)
        assert.are.equal(1, r.index)
        assert.is_true(r.changed)
        local listed = clone(LIVE_SWATCH)
        listed.index = 1
        assert.are.same({ listed }, r.swatches)
    end)

    it("rounds every written field of an added swatch to hundredths", function()
        local Handler, store = setup()

        edit(Handler, {
            action = "add",
            swatch = {
                SrcHue = 2.004,
                SrcSat = 0.506,
                SrcLum = 0.5,
                SatScale = -0.333,
                SatRange = { LowerNone = 0.1234, LowerFull = 0.3333, UpperFull = 0.6666, UpperNone = 0.9876 },
            },
        })

        local added = store.settings.PointColors[1]
        assert.are.equal(2, added.SrcHue)
        assert.are.equal(0.51, added.SrcSat)
        assert.are.equal(-0.33, added.SatScale)
        assert.are.same({ LowerNone = 0.12, LowerFull = 0.33, UpperFull = 0.67, UpperNone = 0.99 }, added.SatRange)
    end)

    it("updates one swatch, rounding only the fields it writes, and keeps the others verbatim", function()
        local Handler, store = setup({ swatches = { STORED_FIRST, STORED_SECOND } })

        local r = edit(Handler, { action = "update", index = 2, swatch = { SatScale = 0.257, HueShift = -0.1 } })

        local expected = clone(STORED_SECOND)
        expected.SatScale, expected.HueShift = 0.26, -0.1
        assert.are.same({ STORED_FIRST, expected }, store.writes[1].PointColors)
        assert.are.same({ STORED_FIRST, expected }, store.settings.PointColors)
        assert.are.equal(0.504321, store.writes[1].PointColors[1].SrcSat)
        assert.are.equal(2, r.index)
        assert.is_true(r.changed)
    end)

    it("keeps a supplied field equal to the stored value verbatim instead of rounding it", function()
        local Handler, store = setup({ swatches = { STORED_FIRST, STORED_SECOND } })

        local r = edit(Handler, { action = "update", index = 1, swatch = { SrcSat = 0.504321, SatScale = 0.2 } })

        local expected = clone(STORED_FIRST)
        expected.SatScale = 0.2
        assert.are.same({ expected, STORED_SECOND }, store.writes[1].PointColors)
        assert.is_true(r.changed)
    end)

    it("centres the default range on the rounded source and skips an identical update", function()
        local Handler, store = setup()
        local fields = { SrcHue = 1, SrcSat = 0.235, SrcLum = 0.5 }
        edit(Handler, { action = "add", swatch = fields })
        local updated = edit(Handler, { action = "update", index = 1, swatch = fields })

        local added = store.writes[1].PointColors[1]
        assert.are.same({ 0.24, false, 1 }, { added.SrcSat, updated.changed, #store.writes })
        assert.are.same({ LowerNone = 0, LowerFull = 0.06, UpperFull = 0.42, UpperNone = 0.97 }, added.SatRange)
    end)

    for _, case in ipairs({
        { start = -0.13, supplied = -0.125, expected = -0.13, writes = 0 },
        { start = 0, supplied = -0.125, expected = -0.13, writes = 1 },
        { start = 0, supplied = 0.125, expected = 0.13, writes = 1 },
        { start = 0, supplied = -0.145, expected = -0.15, writes = 1 },
        { start = 0, supplied = 0.145, expected = 0.15, writes = 1 },
        { start = -0.15, supplied = -0.145, expected = -0.15, writes = 0 },
        { start = 0, supplied = 0.024999999999999998, expected = 0.02, writes = 1 },
    }) do
        it(string.format("rounds %.17g from %g at the decimal half step", case.supplied, case.start), function()
            local swatch = clone(STORED_FIRST)
            swatch.HueShift, swatch.SatScale = case.start, case.start
            local Handler, store = setup({ swatches = { swatch } })

            edit(Handler, {
                action = "update",
                index = 1,
                swatch = { HueShift = case.supplied, SatScale = case.supplied },
            })

            local value = store.settings.PointColors[1]
            assert.are.same(
                { case.expected, case.expected, case.writes },
                { value.HueShift, value.SatScale, #store.writes }
            )
        end)
    end

    it("compares a source half step at six decimal places before rounding a write", function()
        local Handler, store = setup({ swatches = { STORED_FIRST } })
        local result = edit(Handler, { action = "update", index = 1, swatch = { SrcSat = 0.5043205 } })

        assert.is_false(result.changed)
        assert.are.same({}, store.writes)
    end)

    it("writes nothing for an update that supplies only the stored values", function()
        local Handler, store = setup({ swatches = { STORED_FIRST } })

        local r = edit(Handler, {
            action = "update",
            index = 1,
            swatch = { SrcSat = 0.504321, LumRange = clone(STORED_FIRST.LumRange) },
        })

        assert.is_false(r.changed)
        assert.are.same({}, store.writes)
    end)

    it("accepts edges that are ordered once rounded to hundredths", function()
        local Handler, store = setup()

        edit(Handler, {
            action = "add",
            swatch = {
                SrcHue = 4,
                SrcSat = 0.5,
                SrcLum = 0.3,
                HueRange = { LowerNone = 0.334, LowerFull = 0.331, UpperFull = 0.7, UpperNone = 1 },
            },
        })

        assert.are.same(
            { LowerNone = 0.33, LowerFull = 0.33, UpperFull = 0.7, UpperNone = 1 },
            store.writes[1].PointColors[1].HueRange
        )
    end)

    it("deletes one swatch, moving the later ones up and writing the earlier ones verbatim", function()
        local Handler, store = setup({ swatches = { STORED_FIRST, STORED_SECOND, LIVE_SWATCH } })

        local r = edit(Handler, { action = "delete", index = 2 })

        assert.are.same({ STORED_FIRST, LIVE_SWATCH }, store.writes[1].PointColors)
        assert.are.equal(0.504321, store.writes[1].PointColors[1].SrcSat)
        assert.are.equal(2, #r.swatches)
        assert.are.equal(2, r.index)
    end)

    it("clears every swatch by writing an empty list", function()
        local Handler, store = setup({ swatches = { STORED_FIRST, STORED_SECOND } })

        local r = edit(Handler, { action = "clear" })

        assert.are.same({ { PointColors = {} } }, store.writes)
        assert.are.same({}, r.swatches)
        assert.is_true(r.changed)
    end)

    it("leaves a photo without swatches unchanged on clear, and an update to the stored values", function()
        local Handler, store = setup()
        assert.is_false(edit(Handler, { action = "clear" }).changed)
        assert.are.same({}, store.writes)

        Handler, store = setup({ swatches = { STORED_SECOND } })
        local r = edit(Handler, { action = "update", index = 1, swatch = { SatScale = -0.501 } })

        assert.is_false(r.changed)
        assert.are.same({}, store.writes)
    end)

    it("refuses a swatch whose rounded full band is narrower than 0.01, before any write", function()
        local Handler, store = setup()

        local err = helper.failedOf(
            function()
                edit(Handler, {
                    action = "add",
                    swatch = {
                        SrcHue = 4,
                        SrcSat = 0.5,
                        SrcLum = 0.3,
                        SatRange = { LowerNone = 0.3, LowerFull = 0.5, UpperFull = 0.502, UpperNone = 0.7 },
                    },
                })
            end
        )

        assert.matches("swatch 1's SatRange full%-strength band 0.5 to 0.5 is narrower than 0.01", err)
        assert.matches("Lightroom drops that swatch", err)
        assert.are.same({}, store.writes)
    end)

    it("refuses a SrcSat outside its saturation band, before any write", function()
        local Handler, store = setup()

        local err = helper.failedOf(
            function()
                edit(Handler, {
                    action = "add",
                    swatch = {
                        SrcHue = 4,
                        SrcSat = 0.9,
                        SrcLum = 0.3,
                        SatRange = { LowerNone = 0, LowerFull = 0.1, UpperFull = 0.3, UpperNone = 0.5 },
                    },
                })
            end
        )

        assert.matches("SrcSat 0.9 lies outside its SatRange full%-strength band 0.1 to 0.3", err)
        assert.are.same({}, store.writes)
    end)

    it("refuses an update that moves the luminance band away from the encoded SrcLum", function()
        local Handler, store = setup({ swatches = { LIVE_SWATCH } })

        local err = helper.failedOf(
            function()
                edit(Handler, {
                    action = "update",
                    index = 1,
                    swatch = { LumRange = { LowerNone = 0, LowerFull = 0.1, UpperFull = 0.3, UpperNone = 0.5 } },
                })
            end
        )

        assert.matches("sRGB%-encoded SrcLum", err)
        assert.are.same({}, store.writes)
    end)

    it("refuses unordered edges with the global wording", function()
        local Handler = setup()

        local err = helper.failedOf(
            function()
                edit(Handler, {
                    action = "add",
                    swatch = {
                        SrcHue = 4,
                        SrcSat = 0.5,
                        SrcLum = 0.3,
                        HueRange = { LowerNone = 0.5, LowerFull = 0.2, UpperFull = 0.7, UpperNone = 1 },
                    },
                })
            end
        )

        assert.matches("HueRange edges are not ordered", err)
        assert.matches("Lightroom drops that swatch$", err)
    end)

    it("refuses a repeated source, a ninth swatch and a missing index", function()
        local Handler = setup({ swatches = { LIVE_SWATCH } })
        assert.matches(
            "already has a swatch with that source color at index 1",
            helper.failedOf(
                function() edit(Handler, { action = "add", swatch = { SrcHue = 4.001, SrcSat = 0.5, SrcLum = 0.3 } }) end
            )
        )

        local eight = {}
        for index = 1, 8 do
            local swatch = clone(LIVE_SWATCH)
            swatch.SrcHue = index / 2
            eight[index] = swatch
        end
        Handler = setup({ swatches = eight })
        assert.matches(
            "already holds 8 global Point Color swatches, the tool's current limit",
            helper.failedOf(
                function() edit(Handler, { action = "add", swatch = { SrcHue = 5.5, SrcSat = 0.5, SrcLum = 0.3 } }) end
            )
        )

        Handler = setup({ swatches = { LIVE_SWATCH } })
        assert.matches(
            "No global Point Color swatch at index 2 %(the photo has 1%)",
            helper.failedOf(function() edit(Handler, { action = "delete", index = 2 }) end)
        )
    end)

    it("compares no earlier than 2.5 s after the write and answers unknown for a swatch Lightroom changed", function()
        local Handler, store = setup({
            swatches = { STORED_FIRST },
            settle = function() return { clone(STORED_FIRST) } end,
        })

        local err = helper.unknownOf(
            function() edit(Handler, { action = "update", index = 1, swatch = { SatScale = 0.2 } }) end
        )

        assert.matches("swatch 1: SatScale wrote 0.2, stored 0", err)
        assert.are.equal(1, #store.writes)
        assert.is_true(store.reads[#store.reads] >= 2.5)
    end)

    it("answers unknown naming a swatch that was written but not stored", function()
        local Handler = setup({
            swatches = { STORED_FIRST },
            settle = function(written) return { written[1] } end,
        })

        local err = helper.unknownOf(
            function() edit(Handler, { action = "add", swatch = { SrcHue = 4, SrcSat = 0.5, SrcLum = 0.3 } }) end
        )

        assert.matches("swatch 2 was written but not stored", err)
    end)

    it("answers unknown when Lightroom settles an untouched swatch's source to another six-decimal value", function()
        local Handler = setup({
            swatches = { STORED_FIRST, STORED_SECOND },
            settle = function(written)
                written[1].SrcSat = 0.50432
                return written
            end,
        })

        local err = helper.unknownOf(
            function() edit(Handler, { action = "update", index = 2, swatch = { SatScale = 0.2 } }) end
        )

        assert.matches("swatch 1: SrcSat wrote 0.504321, stored 0.50432", err)
        assert.is_nil(err:find("swatch 2", 1, true))
    end)

    it("names a range Lightroom dropped by its written edges", function()
        local Handler = setup({
            swatches = { STORED_FIRST },
            settle = function(written)
                written[1].SatRange = nil
                return written
            end,
        })

        local err = helper.unknownOf(
            function() edit(Handler, { action = "update", index = 1, swatch = { SatScale = 0.2 } }) end
        )

        assert.matches("swatch 1: SatRange wrote {.*}, stored nil$", err)
        for _, edge in ipairs({ '"LowerNone":0', '"LowerFull":0.32', '"UpperFull":0.68', '"UpperNone":1' }) do
            assert.is_truthy(err:find(edge, 1, true))
        end
    end)

    it("writes only PointColors, leaving the masks' local swatches unchanged", function()
        local Handler, store = setup({ swatches = { STORED_FIRST } })

        edit(Handler, { action = "add", swatch = { SrcHue = 4, SrcSat = 0.5, SrcLum = 0.3 } })
        edit(Handler, { action = "update", index = 2, swatch = { LumScale = 0.2 } })
        edit(Handler, { action = "delete", index = 1 })
        edit(Handler, { action = "clear" })

        assert.are.equal(4, #store.writes)
        for _, written in ipairs(store.writes) do
            local keys = {}
            for key in pairs(written) do
                keys[#keys + 1] = key
            end
            assert.are.same({ "PointColors" }, keys)
        end
        assert.are.same(MASKS, store.settings.MaskGroupBasedCorrections)
    end)
end)
