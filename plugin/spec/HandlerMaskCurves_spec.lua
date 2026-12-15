local helper = require "spec_helper"
local Store = require "fake_mask_store"

local LINE = { 0, 0, 255, 255 }

local function masks()
    return {
        Store.correction("A", { Store.linearComponent({ MaskID = "C1T1" }) }, {
            CorrectionID = "mask-a",
            LocalExposure2012 = 0.125,
            ExtendedBlueCurve = { "0,0", "100,140", "255,255" },
            BlueCurve = { "0,0", "100,140", "255,255" },
        }),
        Store.correction("B", { Store.linearComponent({ MaskID = "C2T1" }) }, {
            CorrectionID = "mask-b",
            MainCurve = { "0,0", "100,120", "255,255" },
        }),
    }
end

local function setup()
    local Handler, stores, calls = Store.guardedHandler(
        "masks/HandlerMaskCurves",
        { "masks/MaskCurves", "masks/HandlerMaskRead" },
        {
            photos = { { id = "1", entries = masks() } },
            maskWrites = { refuse = "Mask geometry writes are not certified." },
            developController = {},
        }
    )
    return Handler, stores["1"], calls.modules
end

describe("unreadable stored mask curves", function()
    local function unreadableMain()
        local Handler, store = setup()
        store.entries[1].ExtendedMainCurve = { "0,0", "bad,150", "255,255" }
        return Handler, store
    end

    it("keeps fractional extended points on read and as the previous curve on write", function()
        local Handler, store = setup()
        store.entries[1].ExtendedMainCurve = { "0,0", "128.5,150", "255,255.25" }
        store.entries[1].MainCurve = { "0,0", "128,150", "255,255" }
        local context = helper.requestContext()
        local read = require("masks/HandlerMaskRead").getMask({ photo_ids = { "1" }, mask_id = "mask-a" }, context)
        local points = { 0, 0, 128.5, 150, 255, 255.25 }
        local written =
            Handler.setMaskCurves({ photo_ids = { "1" }, mask_id = "mask-a", curves = { main = LINE } }, context)
        assert.are.same({ { channel = "main", from = points, to = LINE } }, written.changed)
        assert.are.same(points, read.curves.main)
        assert.is_nil(read.unreadable)
        assert.are.same({}, context.warnings)
    end)

    for _, case in ipairs({
        { name = "overflow", points = { "0,0", "255," .. string.rep("9", 310) } },
        { name = "non-finite input", points = { "NaN,0", "255,255" } },
        { name = "single point", points = { "0,0" } },
        { name = "extra coordinate", points = { "0,0", "1,2,3" } },
        { name = "non-string point", points = { "0,0", 1 } },
    }) do
        it("reports an unreadable curve for " .. case.name, function()
            local _, store = setup()
            store.entries[1].RedCurve = case.points
            local r = require("masks/HandlerMaskRead").getMask({ photo_ids = { "1" }, mask_id = "mask-a" })
            assert.are.equal(require("shared/JSON").null, r.curves.red)
            assert.are.same({ "curves.red" }, r.unreadable)
        end)
    end

    it("reports unreadable extended and plain channels without substituting another curve", function()
        local _, store = unreadableMain()
        store.entries[1].MainCurve = { "0,0", "128,150", "255,255" }
        store.entries[1].RedCurve = { "0,0", "bad" }
        local context = helper.requestContext()
        local r = require("masks/HandlerMaskRead").getMask({ photo_ids = { "1" }, mask_id = "mask-a" }, context)
        local JSON = require "shared/JSON"
        assert.are.equal(JSON.null, r.curves.main)
        assert.are.equal(JSON.null, r.curves.red)
        assert.are.same(LINE, r.curves.green)
        assert.are.same({ 0, 0, 100, 140, 255, 255 }, r.curves.blue)
        assert.are.same({ "curves.main", "curves.red" }, r.unreadable)
        assert.are.same({ "Mask mask-a has unreadable stored values for curves.main, curves.red" }, context.warnings)
    end)

    it("writes and confirms linear over an unreadable extended channel", function()
        local Handler, store = unreadableMain()
        local r = Handler.setMaskCurves({ photo_ids = { "1" }, mask_id = "mask-a", curves = { main = LINE } })
        assert.are.equal(1, store.attempts)
        assert.is_nil(store.entries[1].ExtendedMainCurve)
        assert.is_nil(store.entries[1].MainCurve)
        assert.are.same({ main = LINE }, r.curves)
        assert.are.same({}, r.unchanged)
        assert.are.same({ { channel = "main", from = require("shared/JSON").null, to = LINE } }, r.changed)
    end)

    it("warns once per requested unreadable channel", function()
        local Handler, store = unreadableMain()
        store.entries[1].RedCurve = { "0,0", "bad" }
        store.entries[1].GreenCurve = { "0,0", "bad" }
        local context = helper.requestContext()
        local r = Handler.setMaskCurves(
            { photo_ids = { "1" }, mask_id = "mask-a", curves = { main = LINE, red = LINE } },
            context
        )
        local null = require("shared/JSON").null
        assert.are.same(
            { { channel = "main", from = null, to = LINE }, { channel = "red", from = null, to = LINE } },
            r.changed
        )
        assert.are.same({
            "Mask mask-a held an unreadable main curve. Its previous value (from) is null.",
            "Mask mask-a held an unreadable red curve. Its previous value (from) is null.",
        }, context.warnings)
    end)
end)

describe("HandlerMaskCurves.setMaskCurves", function()
    it("writes the requested channels of the mask named by its id as plain point fields, without Develop", function()
        local Handler, store, modules = setup()
        local otherMask = Store.clone(store.entries[2])

        local r = Handler.setMaskCurves({
            photo_ids = { "1" },
            mask_id = "mask-a",
            curves = { main = { 0, 0, 64, 48, 192, 210, 255, 255 }, blue = { 0, 10, 255, 240 } },
        })

        assert.are.equal("mask-a", r.mask_id)
        assert.are.same({ 0, 0, 64, 48, 192, 210, 255, 255 }, r.curves.main)
        assert.are.same({ 0, 10, 255, 240 }, r.curves.blue)
        assert.are.same({
            { channel = "main", from = LINE, to = { 0, 0, 64, 48, 192, 210, 255, 255 } },
            { channel = "blue", from = { 0, 0, 100, 140, 255, 255 }, to = { 0, 10, 255, 240 } },
        }, r.changed)
        assert.are.same({}, r.unchanged)
        local entry = store.entries[1]
        assert.are.same({ "0,0", "64,48", "192,210", "255,255" }, entry.MainCurve)
        assert.are.same({ "0,10", "255,240" }, entry.BlueCurve)
        assert.is_nil(entry.ExtendedBlueCurve)
        assert.are.equal(0.125, entry.LocalExposure2012)
        assert.are.same(otherMask, store.entries[2])
        assert.are.same({}, modules)
    end)

    it("removes a channel's field when it is set back to linear, which reads as linear", function()
        local Handler, store = setup()

        local r = Handler.setMaskCurves({ photo_ids = { "1" }, mask_id = "mask-b", curves = { main = LINE } })

        assert.is_nil(store.entries[2].MainCurve)
        assert.are.same(LINE, r.curves.main)
        assert.are.same({ { channel = "main", from = { 0, 0, 100, 120, 255, 255 }, to = LINE } }, r.changed)
    end)

    it("lists a channel already at the value as unchanged and writes nothing when all are", function()
        local Handler, store = setup()

        local r = Handler.setMaskCurves({
            photo_ids = { "1" },
            mask_id = "mask-a",
            curves = { main = LINE, blue = { 0, 0, 100, 140, 255, 255 } },
        })

        assert.are.same({}, r.changed)
        assert.are.same({ "main", "blue" }, r.unchanged)
        assert.are.equal(0, store.attempts)
    end)

    it("names an unknown photo", function()
        local Handler = setup()

        assert.are.equal(
            "99",
            helper.notFoundOf(
                function() Handler.setMaskCurves({ photo_ids = { "99" }, mask_id = "mask-a", curves = { main = LINE } }) end
            )
        )
    end)
end)

describe("HandlerMaskCurves.setMaskCurves on a hidden mask", function()
    it("warns that the write showed it again", function()
        local Handler, store = setup()
        store.entries[2].CorrectionActive = false
        local context = helper.requestContext()

        Handler.setMaskCurves(
            { photo_ids = { "1" }, mask_id = "mask-b", curves = { red = { 0, 10, 255, 245 } } },
            context
        )

        assert.are.same({
            "mask mask-b was hidden (CorrectionActive false); this write showed it again, as Lightroom's own"
                .. " sliders do",
        }, context.warnings)
    end)
end)
