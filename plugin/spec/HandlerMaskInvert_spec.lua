local helper = require "spec_helper"
local Store = require "fake_mask_store"

local DIGEST = Store.DIGEST
local GUID = "^%x%x%x%x%x%x%x%x%-%x%x%x%x%-%x%x%x%x%-%x%x%x%x%-%x%x%x%x%x%x%x%x%x%x%x%x$"

local function subject(overrides)
    local component = {
        What = "Mask/Image",
        MaskActive = true,
        MaskInverted = false,
        MaskBlendMode = 0,
        MaskValue = 1,
        MaskVersion = 1,
        MaskSubType = 1,
        MaskName = "Subject 1",
        MaskDigest = DIGEST,
        InputDigest = DIGEST,
        LocalInputDigest = DIGEST,
        ModelVersion = 318769633,
        FullMaskSize = "4608,1920",
    }
    for key, value in pairs(overrides or {}) do
        component[key] = value
    end
    return component
end

local function graded()
    return Store.correction("Graded", {
        Store.linearComponent({ MaskID = "GS1", MaskSyncID = "SYNC-GS1" }),
        subject({ MaskID = "GS2", MaskSyncID = "SYNC-GS2" }),
    }, {
        CorrectionID = "mask-gs",
        CorrectionSyncID = "CSYNC-GS",
        CorrectionAmount = 0.8,
        LocalExposure2012 = 0.25,
        LocalContrast2012 = 0.1,
        MainCurve = { "0,0", "128,150", "255,255" },
        LocalPointColors = {
            "3.000000, 0.500000, 0.500000, 0.250000, 0.000000, 0.000000, 0.500000, 0.000000, 0.333333, 0.666667,"
                .. " 1.000000, 0.000000, 0.320000, 0.680000, 1.000000, 0.005357, 0.555357, 0.915357, 1.000000",
        },
        LocalColorVariance = { "0.300000" },
    })
end

local function other()
    return Store.correction(
        "Other",
        { Store.linearComponent({ MaskID = "O1", MaskSyncID = "SYNC-O1" }) },
        { CorrectionID = "mask-o" }
    )
end

local function radialAlone()
    return Store.correction(
        "Radial",
        { Store.radialComponent({ MaskID = "R1", MaskSyncID = "SYNC-R1", Flipped = true }) },
        { CorrectionID = "mask-r", LocalExposure2012 = 0.5 }
    )
end

local function gradientMinusRadial()
    return Store.correction("Two", {
        Store.linearComponent({ MaskID = "T1", MaskSyncID = "SYNC-T1" }),
        Store.radialComponent({
            MaskID = "T2",
            MaskSyncID = "SYNC-T2",
            MaskBlendMode = 1,
            MaskValue = 0,
            Flipped = true,
        }),
    }, { CorrectionID = "mask-t", LocalExposure2012 = -0.25 })
end

local function recordedCase(shape)
    local JSON = dofile("plugin/LightroomAgent.lrplugin/shared/JSON.lua")
    local file = assert(io.open("plugin/spec/fixtures/mask-inversions.json", "r"))
    local recorded = JSON:decode(file:read("*a"))
    file:close()
    for _, case in ipairs(recorded) do
        if case.shape == shape then return case end
    end
    error("no recorded shape " .. shape)
end

local function recordedColourRange()
    return Store.correction("Recorded", recordedCase("colour range").source, { CorrectionID = "mask-rec" })
end

local function setup(opts)
    opts = opts or {}
    local Handler, stores, calls, _, photos = Store.guardedHandler(
        "masks/HandlerMaskInvert",
        { "masks/MaskTypes", "masks/MaskAddressing" },
        {
            photos = { { id = "1", entries = opts.entries, transformWrite = opts.transformWrite } },
            maskWrites = opts.maskWrites,
        }
    )
    local computes = 0
    photos[1].updateAISettings = function() computes = computes + 1 end
    return Handler, stores["1"], calls, function() return computes end
end

local function invert(Handler, maskId, mode)
    return Handler.invertMask({ photo_ids = { "1" }, mask_id = maskId, mode = mode }, helper.requestContext())
end

local function componentsWithoutIds(components, filled)
    local copy = Store.clone(components)
    for _, component in ipairs(copy) do
        component.MaskID = nil
        for _, path in ipairs(filled or {}) do
            Store.removePath(component, path)
        end
    end
    return copy
end

describe("HandlerMaskInvert.invertMask as a copy", function()
    it(
        "inverted_copy_holds_the_complement: appends one entry with new ids, the source's adjustments and its computed AI fields, and leaves the source alone",
        function()
            local Handler, store, calls, computes = setup({ entries = { other(), graded() } })
            local before = Store.clone(store.entries)

            local result = invert(Handler, "mask-gs", "copy")

            local entries = store.entries
            assert.are.equal(3, #entries)
            assert.are.same(before[1], entries[1])
            assert.are.same(before[2], entries[2])
            local copy = entries[3]
            assert.truthy(tostring(copy.CorrectionID):match(GUID))
            assert.are_not.equal("mask-gs", copy.CorrectionID)
            assert.are.equal("Graded Inverted", copy.CorrectionName)
            for index, component in ipairs(copy.CorrectionMasks) do
                assert.truthy(tostring(component.MaskID):match(GUID))
                assert.are_not.equal(before[2].CorrectionMasks[index].MaskID, component.MaskID)
            end
            local expected = componentsWithoutIds(before[2].CorrectionMasks)
            expected[1].MaskInverted = true
            expected[2].MaskBlendMode, expected[2].MaskValue = 1, 0
            assert.are.same(expected, componentsWithoutIds(copy.CorrectionMasks))
            for _, key in ipairs({
                "CorrectionAmount",
                "CorrectionActive",
                "LocalExposure2012",
                "LocalContrast2012",
                "MainCurve",
                "LocalPointColors",
                "LocalColorVariance",
            }) do
                assert.are.same(before[2][key], copy[key])
            end
            assert.are.same({
                photo_id = "1",
                mode = "copy",
                source_mask_id = "mask-gs",
                mask_id = copy.CorrectionID,
                mask = {
                    id = copy.CorrectionID,
                    name = "Graded Inverted",
                    tools = {
                        { id = copy.CorrectionMasks[1].MaskID, operation = "add", inverted = true },
                        { id = copy.CorrectionMasks[2].MaskID, operation = "subtract", inverted = false },
                    },
                },
            }, result)
            assert.are.equal(1, #store.writes)
            assert.are.equal(0, computes())
            assert.are.same({}, calls.modules)
            assert.are.equal(0, calls.getAllMasks)
        end
    )

    it("inverted_copy_needs_certification: refuses without admission and writes nothing", function()
        local Handler, store = setup({
            entries = { graded() },
            maskWrites = { refuse = "Constructing mask writes are not certified for this Lightroom" },
        })

        local message = helper.failedOf(function() invert(Handler, "mask-gs", "copy") end)

        assert.truthy(message:find("not certified", 1, true))
        assert.are.equal(0, #store.writes)
    end)
end)

describe("HandlerMaskInvert.invertMask in place", function()
    it(
        "in_place_holds_the_complement: a single radial is inverted in the same entry with its adjustments unchanged",
        function()
            local Handler, store, calls = setup({ entries = { other(), radialAlone() } })
            local before = Store.clone(store.entries)

            local result = invert(Handler, "mask-r", "in_place")

            local expected = Store.clone(before)
            expected[2].CorrectionMasks[1].MaskInverted = true
            expected[2].CorrectionMasks[1].Flipped = false
            assert.are.same(expected, store.entries)
            assert.are.same({
                photo_id = "1",
                mode = "in_place",
                mask_id = "mask-r",
                mask = { id = "mask-r", name = "Radial", tools = { { id = "R1", operation = "add", inverted = true } } },
            }, result)
            assert.are.equal(1, #store.writes)
            assert.are.same({}, calls.modules)
        end
    )

    it(
        "in_place_holds_the_complement: a gradient minus a radial becomes the inverted gradient plus the radial",
        function()
            local Handler, store = setup({ entries = { gradientMinusRadial() } })
            local before = Store.clone(store.entries)

            local result = invert(Handler, "mask-t", "in_place")

            local expected = Store.clone(before)
            expected[1].CorrectionMasks[1].MaskInverted = true
            expected[1].CorrectionMasks[2].MaskBlendMode, expected[1].CorrectionMasks[2].MaskValue = 0, 1
            assert.are.same(expected, store.entries)
            assert.are.same({
                { id = "T1", operation = "add", inverted = true },
                { id = "T2", operation = "add", inverted = false },
            }, result.mask.tools)
        end
    )

    it("in_place_is_a_value_write: inverts without mask-write admission", function()
        local Handler, store = setup({
            entries = { radialAlone() },
            maskWrites = { refuse = "Constructing mask writes are not certified for this Lightroom" },
        })

        invert(Handler, "mask-r", "in_place")

        assert.is_true(store.entries[1].CorrectionMasks[1].MaskInverted)
    end)

    it(
        "in_place_is_confirmed_by_the_read_back: puts the masks back and fails when Lightroom does not keep it",
        function()
            local Handler, store = setup({
                entries = { radialAlone() },
                transformWrite = function(stored, number)
                    if number == 1 then stored[1].CorrectionMasks[1].MaskInverted = false end
                    return stored
                end,
            })
            local before = Store.clone(store.entries)

            local message = helper.failedOf(function() invert(Handler, "mask-r", "in_place") end)

            assert.truthy(message:find("restored", 1, true))
            assert.are.same(before, store.entries)
        end
    )
end)

describe("HandlerMaskInvert.invertMask on a shape Lightroom's inversion was not recorded for", function()
    local function entryWith(components) return Store.correction("Unrecorded", components, { CorrectionID = "mask-u" }) end
    local depth = {
        What = "Mask/RangeMask",
        MaskActive = true,
        MaskInverted = false,
        MaskBlendMode = 0,
        MaskValue = 1,
        CorrectionRangeMask = { Type = -1, Version = 3, DepthRange = "0 0.1 0.5 0.6" },
    }
    for _, case in ipairs({
        {
            what = "three components",
            components = { Store.linearComponent(), Store.linearComponent(), Store.linearComponent() },
            reason = "3 components",
        },
        { what = "an empty mask", components = {}, reason = "no components" },
        { what = "a mask without a component list", components = nil, reason = "no components" },
        {
            what = "an unrecognized blend mode",
            components = { Store.linearComponent({ MaskBlendMode = 2 }) },
            reason = "blend mode 2",
        },
        { what = "a depth range", components = { depth }, reason = "depth range" },
        {
            what = "an AI selection of an unrecorded kind",
            components = { subject({ MaskSubType = 7 }) },
            reason = "AI selection",
        },
        {
            what = "an inactive first component",
            components = { Store.linearComponent({ MaskActive = false }), Store.linearComponent() },
            reason = "first component is inactive",
        },
        {
            what = "a first component that subtracts",
            components = { Store.linearComponent({ MaskBlendMode = 1, MaskValue = 0 }) },
            reason = "first component subtracts",
        },
        {
            what = "an inactive subtract",
            components = {
                Store.linearComponent(),
                Store.radialComponent({ MaskActive = false, MaskBlendMode = 1, MaskValue = 0 }),
            },
            reason = "inactive subtract",
        },
        {
            what = "a partial strength",
            components = { Store.linearComponent(), Store.radialComponent({ MaskValue = 0.4 }) },
            reason = "strength 0.4",
        },
    }) do
        for _, mode in ipairs({ "copy", "in_place" }) do
            it(
                "inversion_refuses_unrecorded_shapes: " .. mode .. " refuses " .. case.what .. " and writes nothing",
                function()
                    local Handler, store = setup({ entries = { entryWith(case.components) } })

                    local message = helper.failedOf(function() invert(Handler, "mask-u", mode) end)

                    assert.truthy(message:find(case.reason, 1, true), message)
                    assert.truthy(message:find("mask-u", 1, true), message)
                    assert.are.equal(0, #store.writes)
                end
            )
        end
    end
end)

describe("HandlerMaskInvert.invertMask arguments", function()
    it("refuses an unknown mask id, naming the photo's masks, and writes nothing", function()
        local Handler, store = setup({ entries = { radialAlone() } })

        local message = helper.failedOf(function() invert(Handler, "mask-x", "in_place") end)

        assert.truthy(message:find("mask-x", 1, true))
        assert.truthy(message:find("mask-r", 1, true))
        assert.are.equal(0, #store.writes)
    end)

    it("accepts a numeric photo id", function()
        local Handler, store = setup({ entries = { radialAlone() } })

        local result =
            Handler.invertMask({ photo_ids = { 1 }, mask_id = "mask-r", mode = "in_place" }, helper.requestContext())

        assert.are.equal("1", result.photo_id)
        assert.is_true(store.entries[1].CorrectionMasks[1].MaskInverted)
    end)

    it("names the photo when it is unknown and writes nothing", function()
        local Handler, store = setup({ entries = { radialAlone() } })

        local missing = helper.notFoundOf(
            function()
                Handler.invertMask({ photo_ids = { "99" }, mask_id = "mask-r", mode = "copy" }, helper.requestContext())
            end
        )

        assert.are.equal("99", missing)
        assert.are.equal(0, #store.writes)
    end)
end)

describe("HandlerMaskInvert.invertMask on every shape Lightroom's inversion was recorded for", function()
    local JSON = dofile("plugin/LightroomAgent.lrplugin/shared/JSON.lua")
    local file = assert(io.open("plugin/spec/fixtures/mask-inversions.json", "r"))
    local recorded = JSON:decode(file:read("*a"))
    file:close()

    for _, case in ipairs(recorded) do
        it("both_routes_store_lightroom_duplicate: " .. case.shape, function()
            for _, mode in ipairs({ "copy", "in_place" }) do
                local source = Store.correction("Recorded", Store.clone(case.source), { CorrectionID = "mask-rec" })
                local Handler, store = setup({ entries = { source } })

                local result = invert(Handler, "mask-rec", mode)

                local written = store.entries[#store.entries]
                assert.are.equal(mode == "copy" and 2 or 1, #store.entries)
                assert.are.equal(result.mask_id, written.CorrectionID)
                assert.are.same(
                    componentsWithoutIds(case.native, case.filled_by_duplicate),
                    componentsWithoutIds(written.CorrectionMasks, case.filled_by_duplicate)
                )
                if mode == "copy" then
                    for index, component in ipairs(written.CorrectionMasks) do
                        local sync = store.entries[1].CorrectionMasks[index].MaskSyncID
                        assert.truthy(sync)
                        assert.are.equal(sync, component.MaskSyncID)
                    end
                end
            end
        end)
    end
end)

describe("HandlerMaskInvert.invertMask with either inversion of each component", function()
    it("either_inversion_is_served: an inverted radial alone is turned back in place", function()
        local Handler, store = setup({
            entries = {
                Store.correction(
                    "Outside",
                    { Store.radialComponent({ MaskID = "V1", MaskInverted = true, Flipped = false }) },
                    { CorrectionID = "mask-v" }
                ),
            },
        })

        invert(Handler, "mask-v", "in_place")

        local component = store.entries[1].CorrectionMasks[1]
        assert.are.same({ false, true }, { component.MaskInverted, component.Flipped })
    end)

    it("either_inversion_is_served: an active inverted add in second position becomes an intersect", function()
        local Handler, store = setup({
            entries = {
                Store.correction("Two", {
                    Store.linearComponent({ MaskID = "W1" }),
                    Store.linearComponent({ MaskID = "W2", MaskInverted = true }),
                }, { CorrectionID = "mask-w" }),
            },
        })

        local result = invert(Handler, "mask-w", "in_place")

        assert.are.same({ 1, 0, true }, Store.combineFieldsOf(store.entries[1].CorrectionMasks[2]))
        assert.are.same({ id = "W2", operation = "intersect", inverted = true }, result.mask.tools[2])
    end)

    it("either_inversion_is_served: an inactive inverted add in second position stays as it is", function()
        local inactive =
            Store.radialComponent({ MaskID = "X2", MaskActive = false, MaskInverted = true, Flipped = false })
        local Handler, store = setup({
            entries = {
                Store.correction(
                    "Two",
                    { Store.linearComponent({ MaskID = "X1" }), inactive },
                    { CorrectionID = "mask-x" }
                ),
            },
        })

        invert(Handler, "mask-x", "in_place")

        assert.is_true(store.entries[1].CorrectionMasks[1].MaskInverted)
        assert.are.same(inactive, store.entries[1].CorrectionMasks[2])
    end)
end)

describe("HandlerMaskInvert.invertMask copy read-back", function()
    it(
        "inverted_copy_accepts_the_range_default: a colour range read back with Invert false it omitted is done",
        function()
            local Handler, store = setup({
                entries = { recordedColourRange() },
                transformWrite = function(stored, number)
                    if number == 1 then
                        for _, entry in ipairs(stored) do
                            entry.CorrectionMasks[1].CorrectionRangeMask.Invert = false
                        end
                    end
                    return stored
                end,
            })

            local result = invert(Handler, "mask-rec", "copy")

            assert.are.equal(2, #store.entries)
            assert.are.equal(store.entries[2].CorrectionID, result.mask_id)
            assert.are.equal(1, #store.writes)
        end
    )

    it(
        "inverted_copy_keeps_an_explicit_range_inversion: a colour range read back with Invert true fails and is put back",
        function()
            local Handler, store = setup({
                entries = { recordedColourRange() },
                transformWrite = function(stored, number)
                    if number == 1 then stored[1].CorrectionMasks[1].CorrectionRangeMask.Invert = true end
                    return stored
                end,
            })
            local before = Store.clone(store.entries)

            local message = helper.failedOf(function() invert(Handler, "mask-rec", "copy") end)

            assert.truthy(message:find("Invert", 1, true), message)
            assert.are.same(before, store.entries)
        end
    )

    it(
        "written_fields_compare_exactly: a copy whose written range Invert false reads back true fails and is put back",
        function()
            local Handler, store = setup({
                entries = {
                    Store.correction("Color Range", {
                        {
                            What = "Mask/RangeMask",
                            MaskID = "7D86E256CB45440A9B9D24AD4D2D787F",
                            MaskSyncID = "B21B751B40924D3DB8C98889C449C61C",
                            MaskActive = true,
                            MaskBlendMode = 0,
                            MaskValue = 1,
                            MaskInverted = false,
                            MaskName = "Color Range",
                            CorrectionRangeMask = {
                                ColorAmount = 0.5,
                                Invert = false,
                                PointModels = { "0.500000 0.550000 0.600000 0.500000 0.500000 0" },
                                SampleType = 0,
                                Type = 1,
                                Version = 3,
                            },
                        },
                    }, { CorrectionID = "mask-cr" }),
                },
                transformWrite = function(stored, number)
                    if number == 1 then stored[#stored].CorrectionMasks[1].CorrectionRangeMask.Invert = true end
                    return stored
                end,
            })
            local before = Store.clone(store.entries)

            local message = helper.failedOf(function() invert(Handler, "mask-cr", "copy") end)

            assert.truthy(message:find("Invert", 1, true), message)
            assert.are.same(before, store.entries)
            assert.are.equal(2, #store.writes)
        end
    )

    for _, case in ipairs({
        {
            what = "the copy's AI tool lost its computed result",
            reason = "MaskDigest",
            entry = graded,
            maskId = "mask-gs",
            change = function(stored)
                local component = stored[#stored].CorrectionMasks[2]
                component.MaskDigest, component.ErrorReason = nil, 1
            end,
        },
        {
            what = "the copy's added radial kept the strength of a subtract",
            immediate = true,
            reason = "MaskValue",
            entry = gradientMinusRadial,
            maskId = "mask-t",
            change = function(stored) stored[#stored].CorrectionMasks[2].MaskValue = 0 end,
        },
        {
            what = "the copy's radial keeps a Flipped that says it is not inverted",
            reason = "Flipped",
            entry = radialAlone,
            maskId = "mask-r",
            change = function(stored) stored[#stored].CorrectionMasks[1].Flipped = true end,
        },
        {
            what = "neither the source nor the copy keeps the shared sync id",
            reason = "MaskSyncID",
            entry = recordedColourRange,
            maskId = "mask-rec",
            change = function(stored)
                stored[1].CorrectionMasks[1].MaskSyncID = nil
                stored[#stored].CorrectionMasks[1].MaskSyncID = nil
            end,
        },
        {
            what = "the source whose sync id was filled read back with another strength",
            reason = "MaskValue",
            entry = recordedColourRange,
            maskId = "mask-rec",
            change = function(stored) stored[1].CorrectionMasks[1].MaskValue = 0 end,
        },
    }) do
        it("inverted_copy_is_confirmed_by_the_read_back: fails and puts the masks back when " .. case.what, function()
            local Handler, store
            local reads = {}
            Handler, store = setup({
                entries = { case.entry() },
                transformWrite = function(stored, number)
                    reads[number] = store.reads
                    if number == 1 then case.change(stored) end
                    return stored
                end,
            })
            local before = Store.clone(store.entries)

            local message = helper.failedOf(function() invert(Handler, case.maskId, "copy") end)

            assert.truthy(message:find(case.reason, 1, true), message)
            if case.immediate then assert.are.equal(1, reads[2] - reads[1]) end
            assert.are.same(before, store.entries)
        end)
    end
end)

describe("HandlerMaskInvert.invertMask with fields Lightroom fills on a write", function()
    local function unnormalised(componentOverrides)
        local overrides = Store.clone(componentOverrides or {})
        overrides.MaskID = "N1"
        return Store.correction("Linear Gradient", { Store.linearComponent(overrides) }, { CorrectionID = "mask-n" })
    end

    local function fill(entry, syncId)
        entry.CorrectionSyncID = entry.CorrectionSyncID or ("CSYNC-" .. tostring(entry.CorrectionID))
        entry.CorrectionReferenceX = entry.CorrectionReferenceX or 0.4
        entry.CorrectionReferenceY = entry.CorrectionReferenceY or 0.3
        entry.LocalCurveRefineSaturation = entry.LocalCurveRefineSaturation or 100
        for _, component in ipairs(entry.CorrectionMasks) do
            component.MaskSyncID = component.MaskSyncID or syncId
        end
    end

    local function fillingAll(extra)
        return function(stored, number)
            if number == 1 then
                for _, entry in ipairs(stored) do
                    fill(entry, "FILLED-SYNC")
                    if extra then extra(entry) end
                end
            end
            return stored
        end
    end

    it("lightroom_filled_fields_confirm_in_place: the inverted entry read back with filled fields is done", function()
        local Handler, store = setup({ entries = { other(), unnormalised() }, transformWrite = fillingAll() })

        local result = invert(Handler, "mask-n", "in_place")

        assert.are.equal("mask-n", result.mask_id)
        assert.is_true(store.entries[2].CorrectionMasks[1].MaskInverted)
        assert.are.equal(100, store.entries[2].LocalCurveRefineSaturation)
        assert.are.equal(1, #store.writes)
    end)

    for _, case in ipairs({
        { what = "a source without a sync id", overrides = {} },
        { what = "a source that holds its sync id", overrides = { MaskSyncID = "SYNC-N1" } },
    }) do
        it("lightroom_filled_fields_confirm_copy: " .. case.what .. " read back with filled fields is done", function()
            local Handler, store = setup({ entries = { unnormalised(case.overrides) }, transformWrite = fillingAll() })

            local result = invert(Handler, "mask-n", "copy")

            assert.are.equal(2, #store.entries)
            assert.are.equal(store.entries[2].CorrectionID, result.mask_id)
            assert.are.equal(100, store.entries[1].LocalCurveRefineSaturation)
            assert.are.equal(1, #store.writes)
        end)
    end

    local function recordedLuminance()
        return Store.correction("Luminance Range", {
            {
                What = "Mask/RangeMask",
                MaskID = "33B452DC-8A2F-42FB-91B8-D7CB093FA6D4",
                MaskSyncID = "29D719983A3040ABA9067C937616FD6C",
                MaskActive = true,
                MaskBlendMode = 0,
                MaskValue = 1,
                MaskInverted = false,
                MaskName = "Luminance Range",
                CorrectionRangeMask = {
                    LumRange = "0.500000 0.600000 1.000000 1.000000",
                    Type = 2,
                    Version = 3,
                    SampleType = 0,
                    Invert = false,
                },
            },
        }, { CorrectionID = "4B8F1D28-024C-43FB-A691-5FC06783CAAB", LocalExposure2012 = -0.25 })
    end

    local function recordedBrush()
        return Store.correction("Brush", {
            {
                What = "Mask/Aggregate",
                MaskID = "11D5A98B-5DA5-4BC4-B35E-9C6AC08E15ED",
                MaskSyncID = "DFA4C419097045ECA60557329E01079D",
                MaskActive = true,
                MaskBlendMode = 0,
                MaskValue = 1,
                MaskInverted = false,
                MaskName = "Brush",
                Masks = {
                    {
                        What = "Mask/Paint",
                        MaskActive = true,
                        MaskInverted = false,
                        MaskBlendMode = 0,
                        MaskValue = 0,
                        Flow = 1,
                        Radius = 0.04,
                        CenterWeight = 0,
                        Dabs = { "d 0.300000 0.850000" },
                    },
                },
            },
        }, { CorrectionID = "23779AC1-0374-4CAF-88B8-2B93B44253CF", LocalExposure2012 = 0.175 })
    end

    for _, case in ipairs({
        {
            what = "a luminance range that gains its sample info (2026-12-08 run)",
            entry = recordedLuminance,
            maskId = "4B8F1D28-024C-43FB-A691-5FC06783CAAB",
            fill = function(entry)
                entry.CorrectionMasks[1].CorrectionRangeMask.LuminanceDepthSampleInfo = "0 0.576172 0.779297"
            end,
        },
        {
            what = "a brush whose stroke gains its id (2026-12-08 run)",
            entry = recordedBrush,
            maskId = "23779AC1-0374-4CAF-88B8-2B93B44253CF",
            fill = function(entry)
                local stroke = entry.CorrectionMasks[1].Masks[1]
                stroke.MaskID = "D56926F4-250D-4059-AEAF-DC4136FB994F"
                stroke.MaskSyncID = "A85D1B43495D40208BD3057CC0A52DBA"
            end,
        },
    }) do
        it("lightroom_filled_fields_confirm_in_place: " .. case.what .. " is done", function()
            local Handler, store = setup({
                entries = { case.entry() },
                transformWrite = function(stored, number)
                    if number == 1 then case.fill(stored[1]) end
                    return stored
                end,
            })

            local result = invert(Handler, case.maskId, "in_place")

            assert.are.equal(case.maskId, result.mask_id)
            assert.are.equal(1, #store.writes)
        end)
    end

    it(
        "lightroom_filled_fields_only: in_place fails and puts the masks back when a computed Subject beside it now reads failed",
        function()
            local Handler, store = setup({
                entries = { other(), graded() },
                transformWrite = function(stored, number)
                    if number == 1 then stored[2].CorrectionMasks[2].ErrorReason = 1 end
                    return stored
                end,
            })
            local before = Store.clone(store.entries)

            local message = helper.failedOf(function() invert(Handler, "mask-o", "in_place") end)

            assert.truthy(message:find("ErrorReason", 1, true), message)
            assert.are.same(before, store.entries)
        end
    )

    for _, case in ipairs({
        {
            what = "a field that is not filled by Lightroom appeared",
            reason = "LocalClarity2012",
            change = function(entry) entry.LocalClarity2012 = 0.3 end,
        },
        {
            what = "a written field changed",
            reason = "ZeroX",
            change = function(entry) entry.CorrectionMasks[1].ZeroX = 0.1 end,
        },
    }) do
        for _, mode in ipairs({ "in_place", "copy" }) do
            it(
                "lightroom_filled_fields_only: " .. mode .. " fails and puts the masks back when " .. case.what,
                function()
                    local Handler, store = setup({
                        entries = { unnormalised() },
                        transformWrite = fillingAll(function(entry)
                            if entry.CorrectionID == "mask-n" then case.change(entry) end
                        end),
                    })
                    local before = Store.clone(store.entries)

                    local message = helper.failedOf(function() invert(Handler, "mask-n", mode) end)

                    assert.truthy(message:find(case.reason, 1, true), message)
                    assert.are.same(before, store.entries)
                end
            )
        end
    end
end)
