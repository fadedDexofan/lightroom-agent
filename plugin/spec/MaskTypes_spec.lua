require "spec_helper"
local Store = require "fake_mask_store"

local MaskTypes = require "masks/MaskTypes"

local function withFields(component, fields)
    for _, key in ipairs({ "MaskBlendMode", "MaskValue", "MaskInverted", "Flipped" }) do
        component[key] = fields[key]
    end
    return component
end

local COMPONENT_OF_KIND = {
    linear = Store.linearComponent,
    radial = Store.radialComponent,
    brush = Store.brushComponent,
    range = function()
        return { What = "Mask/RangeMask", MaskActive = true, CorrectionRangeMask = { Type = 2, Version = 3 } }
    end,
    ai = function() return { What = "Mask/Image", MaskActive = true, MaskSubType = 1, MaskVersion = 1 } end,
}

local PANEL_OF_STORED = {
    { stored = { MaskBlendMode = 0, MaskValue = 1, MaskInverted = false }, operation = "add", inverted = false },
    { stored = { MaskBlendMode = 0, MaskValue = 1, MaskInverted = true }, operation = "add", inverted = true },
    { stored = { MaskBlendMode = 1, MaskValue = 0, MaskInverted = false }, operation = "subtract", inverted = false },
    { stored = { MaskBlendMode = 1, MaskValue = 0, MaskInverted = true }, operation = "intersect", inverted = true },
    { stored = { MaskValue = 1 }, operation = "add", inverted = false },
    { stored = { MaskBlendMode = 1, MaskValue = 0 }, operation = "subtract", inverted = false },
    { stored = { MaskBlendMode = 0, MaskValue = 0.4, MaskInverted = false }, operation = "add", inverted = false },
}

local PANEL_OF_RADIAL_FLIPPED = {
    { stored = { MaskBlendMode = 0, MaskValue = 1, Flipped = true }, operation = "add", inverted = false },
    { stored = { MaskBlendMode = 0, MaskValue = 1, Flipped = false }, operation = "add", inverted = true },
    { stored = { MaskBlendMode = 1, MaskValue = 0, Flipped = true }, operation = "subtract", inverted = false },
    { stored = { MaskBlendMode = 1, MaskValue = 0, Flipped = false }, operation = "intersect", inverted = true },
    {
        stored = { MaskBlendMode = 1, MaskValue = 0, MaskInverted = false, Flipped = false },
        operation = "subtract",
        inverted = false,
    },
}

describe("MaskTypes", function()
    it("keeps each type's label and stored selectors and nothing else", function()
        assert.are.same({ label = "Sky", stored = { MaskSubType = 2 } }, MaskTypes.SPECS.sky)
        assert.are.same(
            { label = "Background", stored = { MaskSubType = 0, MaskSubCategoryID = 22 } },
            MaskTypes.SPECS.background
        )
    end)

    it("builds a component from the type's selectors in the operation's form", function()
        assert.are.same({
            What = "Mask/Image",
            MaskVersion = 1,
            MaskName = "Background 1",
            MaskActive = true,
            MaskSubType = 0,
            MaskSubCategoryID = 22,
            MaskBlendMode = 1,
            MaskValue = 0,
            MaskInverted = true,
        }, MaskTypes.component("background", "intersect"))
        assert.are.same({
            What = "Mask/Image",
            MaskVersion = 1,
            MaskName = "Subject 1",
            MaskActive = true,
            MaskSubType = 1,
            MaskBlendMode = 0,
            MaskValue = 1,
            MaskInverted = false,
        }, MaskTypes.component("subject", "add"))
    end)

    it(
        "every_component_kind_encodes_and_decodes_its_operation_as_lightroom_labels_it: reads the panel's badge and Invert check and writes Lightroom's own fields",
        function()
            for kind, componentOf in pairs(COMPONENT_OF_KIND) do
                for _, row in ipairs(PANEL_OF_STORED) do
                    local component = withFields(componentOf(), row.stored)
                    assert.are.same({ kind = kind, operation = row.operation, inverted = row.inverted }, {
                        kind = kind,
                        operation = MaskTypes.operationOf(component),
                        inverted = MaskTypes.invertedOf(component),
                    })
                end
            end
            for _, row in ipairs(PANEL_OF_RADIAL_FLIPPED) do
                local component = withFields(Store.radialComponent(), row.stored)
                assert.are.same(
                    { operation = row.operation, inverted = row.inverted },
                    { operation = MaskTypes.operationOf(component), inverted = MaskTypes.invertedOf(component) }
                )
            end
            for kind, componentOf in pairs(COMPONENT_OF_KIND) do
                if kind ~= "radial" then
                    local component = withFields(componentOf(), { MaskBlendMode = 1, MaskValue = 0, Flipped = false })
                    assert.are.same({ kind = kind, operation = "subtract", inverted = false }, {
                        kind = kind,
                        operation = MaskTypes.operationOf(component),
                        inverted = MaskTypes.invertedOf(component),
                    })
                end
            end
            for kind, componentOf in pairs(COMPONENT_OF_KIND) do
                for _, case in ipairs({
                    { "add", false, { MaskBlendMode = 0, MaskValue = 1, MaskInverted = false } },
                    { "add", true, { MaskBlendMode = 0, MaskValue = 1, MaskInverted = true } },
                    { "subtract", nil, { MaskBlendMode = 1, MaskValue = 0, MaskInverted = false } },
                    { "intersect", nil, { MaskBlendMode = 1, MaskValue = 0, MaskInverted = true } },
                }) do
                    local component = MaskTypes.encode(componentOf(), case[1], case[2])
                    assert.are.same({ kind = kind, fields = case[3] }, {
                        kind = kind,
                        fields = {
                            MaskBlendMode = component.MaskBlendMode,
                            MaskValue = component.MaskValue,
                            MaskInverted = component.MaskInverted,
                        },
                    })
                end
            end
        end
    )
end)
