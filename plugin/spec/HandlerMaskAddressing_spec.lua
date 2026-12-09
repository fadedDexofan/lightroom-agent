local helper = require "spec_helper"
local Store = require "fake_mask_store"

local correction = Store.correction

local NOT_YET_SAVED = "; a mask made in Develop in the last few seconds may not be saved yet"

local function savedMasks()
    return {
        correction("Sky", {
            Store.linearComponent({ MaskID = "C1T1" }),
            Store.brushComponent({ MaskID = "C1T2" }),
        }, { CorrectionID = "C1" }),
        correction("Ground", { Store.radialComponent({ MaskID = "C2T1" }) }, { CorrectionID = "C2" }),
    }
end

local function setup(handlerName, modules)
    return Store.guardedHandler(handlerName, modules, { photos = { { id = "1", entries = savedMasks() } } })
end

local function point(x, y) return { x = x, y = y } end

local function linearGradient(overrides)
    local args = { photo_ids = { "1" }, shape = "linear", start = point(0.5, 0.2), ["end"] = point(0.5, 0.6) }
    for key, value in pairs(overrides) do
        args[key] = value
    end
    return args
end

local function brushStrokes(overrides)
    local args = { photo_ids = { "1" }, strokes = { { points = { point(0.2, 0.3), point(0.3, 0.3) } } } }
    for key, value in pairs(overrides) do
        args[key] = value
    end
    return args
end

local RANGE_MODULES = { "develop/ImageFrame", "masks/RangeMaskGeometry" }
local GRADIENT_MODULES = { "masks/GradientGeometry" }
local BRUSH_MODULES = { "masks/BrushStrokes", "develop/ImageFrame" }

describe("mask addressing", function()
    for _, case in ipairs({
        {
            tool = "create_range_mask",
            handler = "masks/HandlerRangeMasks",
            modules = RANGE_MODULES,
            call = function(Handler)
                Handler.createRangeMask({
                    photo_ids = { "1" },
                    type = "luminance",
                    luminance = { min = 0.3, max = 0.6, falloff = 0.1 },
                    mask_id = "C9",
                })
            end,
        },
        {
            tool = "create_range_mask copy_sample_from",
            handler = "masks/HandlerRangeMasks",
            modules = RANGE_MODULES,
            call = function(Handler)
                Handler.createRangeMask({
                    photo_ids = { "1" },
                    type = "color",
                    copy_sample_from = { mask_id = "C9", tool_id = "C1T1" },
                })
            end,
        },
        {
            tool = "create_gradient_mask",
            handler = "masks/HandlerGradientMasks",
            modules = GRADIENT_MODULES,
            call = function(Handler) Handler.createGradientMask(linearGradient({ mask_id = "C9" })) end,
        },
        {
            tool = "create_brush_mask",
            handler = "masks/HandlerBrushMasks",
            modules = BRUSH_MODULES,
            call = function(Handler) Handler.createBrushMask(brushStrokes({ mask_id = "C9" })) end,
        },
        {
            tool = "delete_masks",
            handler = "masks/HandlerMaskDelete",
            modules = {},
            call = function(Handler) Handler.deleteMasks({ photo_ids = { "1" }, mask_ids = { "C9" } }) end,
        },
        {
            tool = "set_mask_adjustments",
            handler = "masks/HandlerMaskAdjustments",
            modules = {},
            call = function(Handler)
                Handler.setMaskAdjustments({ photo_ids = { "1" }, mask_id = "C9", adjustments = { local_Exposure = 1 } })
            end,
        },
        {
            tool = "set_mask_curves",
            handler = "masks/HandlerMaskCurves",
            modules = {},
            call = function(Handler)
                Handler.setMaskCurves({
                    photo_ids = { "1" },
                    mask_id = "C9",
                    curves = { main = { 0, 0, 255, 255 } },
                })
            end,
        },
        {
            tool = "edit_mask_point_colors",
            handler = "masks/HandlerMaskPointColors",
            modules = {},
            call = function(Handler)
                Handler.editMaskPointColors({ photo_ids = { "1" }, mask_id = "C9", action = "clear" })
            end,
        },
        {
            tool = "get_mask",
            handler = "masks/HandlerMaskRead",
            modules = {},
            call = function(Handler) Handler.getMask({ photo_ids = { "1" }, mask_id = "C9" }) end,
        },
        {
            tool = "combine_mask",
            handler = "masks/HandlerMaskCombine",
            modules = { "masks/AIMaskCompute" },
            call = function(Handler)
                Handler.combineMask({ photo_ids = { "1" }, mask_id = "C9", operation = "add", type = "subject" })
            end,
        },
    }) do
        it("every_mask_tool_refuses_an_unknown_id_with_one_text: " .. case.tool, function()
            local Handler, stores = setup(case.handler, case.modules)

            local refusal = helper.failedOf(function() case.call(Handler) end)

            assert.are.equal(
                "Mask C9 is not in the saved settings of photo 1 (saved masks: C1, C2)" .. NOT_YET_SAVED,
                refusal
            )
            assert.are.equal(0, stores["1"].attempts)
        end)
    end

    for _, case in ipairs({
        {
            ids = { mask_ids = { "C1", "C8", "C9" } },
            expected = "Masks C8, C9 are not in the saved settings of photo 1 (saved masks: C1, C2)",
        },
        {
            ids = { tool_ids = { "C1T1", "T8", "T9" } },
            expected = "Tools T8, T9 are not in the saved settings of photo 1 (saved tools: C1T1, C1T2, C2T1)",
        },
    }) do
        it("one_refusal_names_every_unknown_id: " .. next(case.ids), function()
            local Handler, stores = setup("masks/HandlerMaskDelete", {})
            local args = { photo_ids = { "1" } }
            for key, value in pairs(case.ids) do
                args[key] = value
            end

            local refusal = helper.failedOf(function() Handler.deleteMasks(args) end)

            assert.are.equal(case.expected .. NOT_YET_SAVED, refusal)
            assert.are.equal(0, stores["1"].attempts)
        end)
    end

    for _, case in ipairs({
        {
            when = "a deleted source mask and its tool",
            args = { copy_sample_from = { mask_id = "C9", tool_id = "C9T1" } },
            expected = "Mask C9 is not in the saved settings of photo 1 (saved masks: C1, C2); Tool C9T1 is not in"
                .. " the saved settings of photo 1 (saved tools: C1T1, C1T2, C2T1)",
        },
        {
            when = "a stale source mask and a stale destination mask on one photo",
            args = { mask_id = "C8", copy_sample_from = { mask_id = "C9", tool_id = "C1T1" } },
            expected = "Masks C9, C8 are not in the saved settings of photo 1 (saved masks: C1, C2)",
        },
        {
            when = "a stale source tool on another photo and a stale destination mask",
            args = { mask_id = "C8", copy_sample_from = { source_photo_id = "2", mask_id = "C1", tool_id = "T9" } },
            expected = "Tool T9 is not in the saved settings of photo 2 (saved tools: C1T1, C1T2, C2T1); Mask C8 is"
                .. " not in the saved settings of photo 1 (saved masks: C1, C2)",
        },
    }) do
        it("copy_sample_from_names_every_unknown_id: " .. case.when, function()
            local Handler, stores = Store.guardedHandler("masks/HandlerRangeMasks", RANGE_MODULES, {
                photos = { { id = "1", entries = savedMasks() }, { id = "2", entries = savedMasks() } },
            })
            local args = { photo_ids = { "1" }, type = "color" }
            for key, value in pairs(case.args) do
                args[key] = value
            end

            local refusal = helper.failedOf(function() Handler.createRangeMask(args) end)

            assert.are.equal(case.expected .. NOT_YET_SAVED, refusal)
            assert.are.equal(0, stores["1"].attempts)
            assert.are.equal(0, stores["2"].attempts)
        end)
    end

    for _, case in ipairs({
        {
            tool = "update_gradient_mask",
            handler = "masks/HandlerGradientMasks",
            modules = GRADIENT_MODULES,
            call = function(Handler) Handler.updateGradientMask({ photo_ids = { "1" }, tool_id = "T9", feather = 5 }) end,
        },
        {
            tool = "add_brush_strokes",
            handler = "masks/HandlerBrushMasks",
            modules = BRUSH_MODULES,
            call = function(Handler) Handler.addBrushStrokes(brushStrokes({ tool_id = "T9" })) end,
        },
        {
            tool = "create_range_mask copy_sample_from",
            handler = "masks/HandlerRangeMasks",
            modules = RANGE_MODULES,
            call = function(Handler)
                Handler.createRangeMask({
                    photo_ids = { "1" },
                    type = "color",
                    copy_sample_from = { mask_id = "C1", tool_id = "T9" },
                })
            end,
        },
    }) do
        it("an_unknown_tool_id_is_refused_with_one_text: " .. case.tool, function()
            local Handler, stores = setup(case.handler, case.modules)

            local refusal = helper.failedOf(function() case.call(Handler) end)

            assert.are.equal(
                "Tool T9 is not in the saved settings of photo 1 (saved tools: C1T1, C1T2, C2T1)" .. NOT_YET_SAVED,
                refusal
            )
            assert.are.equal(0, stores["1"].attempts)
        end)
    end
end)

describe("MaskAddressing finders", function()
    local Addressing = setup("masks/MaskAddressing", {})
    local entries = {
        correction(
            "A",
            { Store.linearComponent({ MaskID = "T1" }), Store.radialComponent({ MaskID = "T2" }) },
            { CorrectionID = "C1" }
        ),
        correction("B", { Store.linearComponent({ MaskID = "T3" }) }, { CorrectionID = "C2" }),
    }

    it("finds a mask by its id", function()
        local index, entry = Addressing.findMask(entries, "C2")

        assert.are.equal(2, index)
        assert.are.equal("B", entry.CorrectionName)
        assert.is_nil(Addressing.findMask(entries, "C9"))
    end)

    it("finds a tool by its id and reports where it is", function()
        local entryIndex, componentIndex, component = Addressing.findTool(entries, "T2")

        assert.are.equal(1, entryIndex)
        assert.are.equal(2, componentIndex)
        assert.are.equal("Mask/CircularGradient", component.What)
        assert.is_nil(Addressing.findTool(entries, "T9"))
    end)

    it("find_tool_needs_a_present_tool_id: an unnamed component matches no tool id", function()
        local unnamed = { correction("A", { Store.linearComponent() }, { CorrectionID = "C1" }) }

        assert.is_nil(Addressing.findTool(unnamed, "nil"))
    end)
end)
