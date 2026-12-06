local helper = require "spec_helper"
local Store = require "fake_mask_store"

local linearComponent = Store.linearComponent
local correction = Store.correction

local function setup(opts)
    return Store.guardedHandler("masks/HandlerRangeMasks", { "develop/ImageFrame", "masks/RangeMaskGeometry" }, opts)
end

local function luminanceRequest(overrides)
    local args = {
        photo_ids = { "1" },
        type = "luminance",
        luminance = { min = 0.3, max = 0.6, falloff = 0.1 },
    }
    for key, value in pairs(overrides or {}) do
        args[key] = value
    end
    return args
end

local function colorRequest(overrides)
    local args = {
        photo_ids = { "1" },
        type = "color",
        color = { sample = { x = 0.2, y = 0.8, l = 0.462745, a = 0.4, b = 0.1 }, amount = 0.4 },
    }
    for key, value in pairs(overrides or {}) do
        args[key] = value
    end
    return args
end

local function depthRequest(overrides)
    local args = { photo_ids = { "1" }, type = "depth", depth = { min = 0, max = 0.1, falloff = 0.25 } }
    for key, value in pairs(overrides or {}) do
        args[key] = value
    end
    return args
end

local function existingGradient()
    return {
        correction("Sky", { linearComponent({ MaskID = "C1T1" }) }, { CorrectionID = "C1" }),
    }
end

local function colorEntryWithPoints(pointModels)
    return {
        correction("Foliage", {
            {
                What = "Mask/RangeMask",
                MaskID = "C1T1",
                MaskActive = true,
                MaskInverted = false,
                MaskBlendMode = 0,
                CorrectionRangeMask = {
                    Type = 1,
                    Version = 3,
                    SampleType = 0,
                    ColorAmount = 0.5,
                    PointModels = pointModels,
                },
            },
        }, { CorrectionID = "C1" }),
    }
end

local function lightroomFillsDepthInfo(stored, writeNumber)
    if writeNumber == 1 then
        for _, entry in ipairs(stored) do
            for _, component in ipairs(entry.CorrectionMasks) do
                if component.CorrectionRangeMask then
                    component.CorrectionRangeMask.LuminanceDepthSampleInfo = "0 0.5 0.5"
                end
            end
        end
    end
    return stored
end

describe("HandlerRangeMasks.createRangeMask", function()
    it(
        "writes the requested adjustments into the new mask as Lightroom stores them, in the one guarded write",
        function()
            local previous = {
                correction("Existing", { Store.linearComponent({ MaskID = "C1T1" }) }, { CorrectionID = "C1" }),
            }
            local Handler, stores = setup({ photos = { { id = "1", entries = previous } } })

            Handler.createRangeMask(
                luminanceRequest({ adjustments = { local_Exposure = 1, local_colorgradeMidtoneHue = 61.83 } })
            )

            local written = stores["1"].writes[1]
            assert.are.equal(0.25, written[#written].LocalExposure2012)
            assert.are.equal(62, written[#written].LocalColorGradeMidtoneHue)
            assert.are.equal(1, #stores["1"].writes)
        end
    )

    it("writes a luminance range as a new mask and returns the stored range", function()
        local Handler, stores = setup({ photos = { { id = "1", transformWrite = lightroomFillsDepthInfo } } })

        local result = Handler.createRangeMask(luminanceRequest({ name = "Highlights" }))

        local written = stores["1"].writes[1]
        assert.are.equal(1, #written)
        assert.are.equal("Highlights", written[1].CorrectionName)
        local component = written[1].CorrectionMasks[1]
        assert.are.equal("Mask/RangeMask", component.What)
        assert.are.equal(2, component.CorrectionRangeMask.Type)
        assert.are.equal("0.200000 0.300000 0.600000 0.700000", component.CorrectionRangeMask.LumRange)
        assert.are.equal("1", result.photo_id)
        assert.are.equal(written[1].CorrectionID, result.mask_id)
        assert.are.equal(component.MaskID, result.tool_id)
        assert.are.equal("luminance", result.type)
        assert.are.equal("add", result.mode)
        assert.is_false(result.invert)
        assert.is_true(result.new_mask)
        assert.are.same({ min = 0.3, max = 0.6, lower_falloff = 0.1, upper_falloff = 0.1 }, result.luminance)
        assert.is_nil(result.color)
    end)

    it("writes a color range with exactly one PointModels entry", function()
        local Handler, stores = setup()

        local result = Handler.createRangeMask(colorRequest())

        local range = stores["1"].writes[1][1].CorrectionMasks[1].CorrectionRangeMask
        assert.are.equal(1, range.Type)
        assert.are.equal(0.4, range.ColorAmount)
        assert.are.equal(1, #range.PointModels)
        assert.are.equal("0.462745 0.400000 0.100000 0.200000 0.800000 0", range.PointModels[1])
        assert.are.equal("color", result.type)
        assert.are.same({ x = 0.2, y = 0.8, l = 0.462745, a = 0.4, b = 0.1 }, result.color.samples[1])
        assert.are.equal(0.4, result.color.amount)
    end)

    it("stores the sample position in the unrotated frame of a rotated photo and reports the one asked for", function()
        local Handler, stores = setup({ photos = { { id = "1", orientation = "BC" } } })

        local result = Handler.createRangeMask(colorRequest())

        local range = stores["1"].writes[1][1].CorrectionMasks[1].CorrectionRangeMask
        assert.are.equal("0.462745 0.400000 0.100000 0.800000 0.800000 0", range.PointModels[1])
        assert.are.same({ x = 0.2, y = 0.8, l = 0.462745, a = 0.4, b = 0.1 }, result.color.samples[1])
    end)

    it("warns that Upright moves a color sample's pin away from the preview", function()
        local Handler, stores = setup({ photos = { { id = "1", settings = { PerspectiveUpright = 2 } } } })
        local context = helper.requestContext()

        Handler.createRangeMask(colorRequest(), context)

        assert.are.equal(1, #stores["1"].writes)
        assert.are.equal(1, #context.warnings)
        assert.is_truthy(context.warnings[1]:find("PerspectiveUpright", 1, true))
    end)

    it("does not warn about Upright for a luminance range, which has no position", function()
        local Handler = setup({ photos = { { id = "1", settings = { PerspectiveUpright = 2 } } } })
        local context = helper.requestContext()

        Handler.createRangeMask(luminanceRequest(), context)

        assert.are.equal(0, #context.warnings)
    end)

    it("refuses a photo whose orientation it cannot map, writing nothing", function()
        local Handler, stores = setup({ photos = { { id = "1", orientation = "ZZ" } } })

        local message = helper.failedOf(function() Handler.createRangeMask(colorRequest()) end)

        assert.is_truthy(message:find("cannot map", 1, true))
        assert.are.equal(0, stores["1"].attempts)
    end)

    it(
        "creates a mask beside a color range with two PointModels Lightroom already stored, keeping it unchanged",
        function()
            local entries = colorEntryWithPoints({
                "0.462745 0.462745 0.462745 0.200000 0.200000 0",
                "0.027451 0.027451 0.027451 0.800000 0.800000 0",
            })
            local Handler, stores = setup({ photos = { { id = "1", entries = entries } } })
            local held = Store.clone(stores["1"].entries[1])

            Handler.createRangeMask(luminanceRequest())

            assert.are.equal(2, #stores["1"].entries)
            assert.are.same(held, stores["1"].entries[1])
        end
    )

    it("keeps an existing single-point color range verbatim next to the new mask", function()
        local entries = colorEntryWithPoints({ "0.5 0.5 0.5 0.1 0.1 0" })
        local Handler, stores = setup({ photos = { { id = "1", entries = entries } } })

        local result = Handler.createRangeMask(luminanceRequest())

        local written = stores["1"].writes[1]
        assert.are.equal(2, #written)
        assert.are.equal(1, #written[1].CorrectionMasks[1].CorrectionRangeMask.PointModels)
        assert.are.equal(written[2].CorrectionID, result.mask_id)
    end)

    it("keeps a depth range mask Lightroom authored verbatim next to the new mask", function()
        local entries = {
            correction("Mask 1", {
                {
                    What = "Mask/RangeMask",
                    MaskID = "C1T1",
                    MaskActive = true,
                    MaskInverted = false,
                    MaskBlendMode = 0,
                    CorrectionRangeMask = {
                        Type = -1,
                        Version = 3,
                        SampleType = 0,
                        Invert = false,
                        DepthRange = "0.000000 0.000000 0.100000 0.350000",
                        LuminanceDepthSampleInfo = "0 0.526012 0.506934",
                    },
                },
            }, { CorrectionID = "C1" }),
        }
        local Handler, stores = setup({ photos = { { id = "1", entries = entries } } })

        local result = Handler.createRangeMask(luminanceRequest())

        local written = stores["1"].writes[1]
        assert.are.equal(2, #written)
        assert.are.equal(-1, written[1].CorrectionMasks[1].CorrectionRangeMask.Type)
        assert.are.equal(
            "0.000000 0.000000 0.100000 0.350000",
            written[1].CorrectionMasks[1].CorrectionRangeMask.DepthRange
        )
        assert.are.equal(written[2].CorrectionID, result.mask_id)
    end)

    it("writes a depth range as a new mask and returns the stored range", function()
        local Handler, stores = setup({ photos = { { id = "1", transformWrite = lightroomFillsDepthInfo } } })

        local result = Handler.createRangeMask(depthRequest({ name = "Subject" }))

        local written = stores["1"].writes[1]
        assert.are.equal(1, #written)
        assert.are.equal("Subject", written[1].CorrectionName)
        local range = written[1].CorrectionMasks[1].CorrectionRangeMask
        assert.are.equal(-1, range.Type)
        assert.are.equal("0.000000 0.000000 0.100000 0.350000", range.DepthRange)
        assert.are.equal("depth", result.type)
        assert.are.same({ min = 0, max = 0.1, lower_falloff = 0, upper_falloff = 0.25 }, result.depth)
        assert.is_nil(result.luminance)
        assert.is_nil(result.color)
    end)

    it("refuses a depth range on a photo without a depth map and restores the previous masks", function()
        local Handler, stores = setup({ photos = { { id = "1", entries = existingGradient() } } })

        local message = helper.failedOf(function() Handler.createRangeMask(depthRequest()) end)

        assert.is_truthy(message:find("no depth map on this photo", 1, true))
        assert.is_truthy(message:find("previous masks were restored", 1, true))
        assert.are.equal(2, #stores["1"].writes)
        assert.are.equal(1, #stores["1"].entries)
        assert.are.equal("C1", stores["1"].entries[1].CorrectionID)
    end)

    it("answers a mask id that a later call adding to that mask accepts", function()
        local Handler, stores = setup({ photos = { { id = "1", transformWrite = lightroomFillsDepthInfo } } })

        local created = Handler.createRangeMask(luminanceRequest())
        local added = Handler.createRangeMask(luminanceRequest({ mask_id = created.mask_id, mode = "subtract" }))

        assert.are.equal(created.mask_id, added.mask_id)
        assert.are_not.equal(created.tool_id, added.tool_id)
        assert.are.equal(2, #stores["1"].entries[1].CorrectionMasks)
    end)

    it("adds an intersecting component to an existing mask", function()
        local Handler, stores = setup({ photos = { { id = "1", entries = existingGradient() } } })

        local result = Handler.createRangeMask(luminanceRequest({ mask_id = "C1", mode = "intersect" }))

        local written = stores["1"].writes[1]
        assert.are.equal(1, #written)
        assert.are.equal(2, #written[1].CorrectionMasks)
        assert.are.equal("C1T1", written[1].CorrectionMasks[1].MaskID)
        local component = written[1].CorrectionMasks[2]
        assert.are.equal(1, component.MaskBlendMode)
        assert.is_true(component.MaskInverted)
        assert.is_nil(component.CorrectionRangeMask.Invert)
        assert.are.equal("C1", result.mask_id)
        assert.are.equal(component.MaskID, result.tool_id)
        assert.are.equal("intersect", result.mode)
        assert.is_false(result.invert)
        assert.is_false(result.new_mask)
    end)

    describe("copy_sample_from", function()
        local RED = "0.522527 0.888059 0.758296 0.050000 0.188000 0"

        local function lightroomColorRange(overrides)
            local range = {
                What = "Mask/RangeMask",
                MaskID = "C1T1",
                MaskActive = true,
                MaskInverted = false,
                MaskBlendMode = 0,
                CorrectionRangeMask = {
                    Type = 1,
                    Version = 3,
                    SampleType = 0,
                    ColorAmount = 0.494949,
                    PointModels = { RED },
                },
            }
            for key, value in pairs(overrides or {}) do
                range[key] = value
            end
            return range
        end

        local function sourceEntries(components)
            return { correction("Reds", components or { lightroomColorRange() }, { CorrectionID = "C1" }) }
        end

        local function copyRequest(overrides)
            local args =
                { photo_ids = { "1" }, type = "color", copy_sample_from = { mask_id = "C1", tool_id = "C1T1" } }
            for key, value in pairs(overrides or {}) do
                args[key] = value
            end
            return args
        end

        local function written(stores, photoId) return stores[photoId or "1"].writes[#stores[photoId or "1"].writes] end

        it("copies the stored triple, pin and amount of a Lightroom-authored color range into a new mask", function()
            local Handler, stores = setup({ photos = { { id = "1", entries = sourceEntries() } } })

            local result = Handler.createRangeMask(copyRequest({ name = "Copy" }))

            local entries = written(stores)
            assert.are.equal(2, #entries)
            local range = entries[2].CorrectionMasks[1].CorrectionRangeMask
            assert.are.equal(1, #range.PointModels)
            assert.are.equal(RED, range.PointModels[1])
            assert.are.equal(0.494949, range.ColorAmount)
            assert.are.equal("Copy", entries[2].CorrectionName)
            assert.are.equal(entries[2].CorrectionID, result.mask_id)
            assert.is_true(result.new_mask)
            assert.are.same({ x = 0.05, y = 0.188, l = 0.522527, a = 0.888059, b = 0.758296 }, result.color.samples[1])
            assert.are.same({ photo_id = "1", mask_id = "C1", tool_id = "C1T1" }, result.copied_from)
        end)

        it("keeps the source range as it was", function()
            local Handler, stores = setup({ photos = { { id = "1", entries = sourceEntries() } } })

            Handler.createRangeMask(copyRequest())

            assert.are.same(
                lightroomColorRange().CorrectionRangeMask,
                written(stores)[1].CorrectionMasks[1].CorrectionRangeMask
            )
        end)

        it("lets the caller tweak amount and mode while copying into an existing mask", function()
            local entries = sourceEntries()
            entries[2] = correction("Sky", { linearComponent({ MaskID = "C2T1" }) }, { CorrectionID = "C2" })
            local Handler, stores = setup({ photos = { { id = "1", entries = entries } } })

            local result = Handler.createRangeMask(copyRequest({
                color = { amount = 0.2 },
                mask_id = "C2",
                mode = "intersect",
            }))

            local component = written(stores)[2].CorrectionMasks[2]
            assert.are.equal(RED, component.CorrectionRangeMask.PointModels[1])
            assert.are.equal(0.2, component.CorrectionRangeMask.ColorAmount)
            assert.are.equal(1, component.MaskBlendMode)
            assert.is_true(component.MaskInverted)
            assert.are.equal(component.MaskID, result.tool_id)
            assert.are.equal("intersect", result.mode)
            assert.are.equal(0.2, result.color.amount)
        end)

        it("copies from another photo and keeps the pin at the same displayed position", function()
            local Handler, stores = setup({
                photos = {
                    { id = "1", orientation = "BC" },
                    { id = "2", entries = sourceEntries() },
                },
            })

            local result = Handler.createRangeMask(copyRequest({
                copy_sample_from = { source_photo_id = "2", mask_id = "C1", tool_id = "C1T1" },
            }))

            local range = written(stores, "1")[1].CorrectionMasks[1].CorrectionRangeMask
            assert.are.equal(1, #range.PointModels)
            assert.are.equal("0.522527 0.888059 0.758296 0.188000 0.950000 0", range.PointModels[1])
            assert.are.same({ x = 0.05, y = 0.188, l = 0.522527, a = 0.888059, b = 0.758296 }, result.color.samples[1])
            assert.are.equal("2", result.copied_from.photo_id)
            assert.are.equal(0, #stores["2"].writes)
        end)

        it("names the source photo by its id when copy_sample_from gives its path", function()
            local Handler = setup({ photos = { { id = "1" }, { id = "2", entries = sourceEntries() } } })

            local result = Handler.createRangeMask(copyRequest({
                copy_sample_from = { source_photo_id = "/2.jpg", mask_id = "C1", tool_id = "C1T1" },
            }))

            assert.are.equal("2", result.copied_from.photo_id)
        end)

        it("warns when Upright on the source photo moves the copied pin", function()
            local Handler = setup({
                photos = {
                    { id = "1" },
                    { id = "2", entries = sourceEntries(), settings = { PerspectiveUpright = 2 } },
                },
            })
            local context = helper.requestContext()

            Handler.createRangeMask(
                copyRequest({
                    copy_sample_from = { source_photo_id = "2", mask_id = "C1", tool_id = "C1T1" },
                }),
                context
            )

            assert.are.equal(1, #context.warnings)
            assert.is_truthy(context.warnings[1]:find("PerspectiveUpright", 1, true))
        end)

        it(
            "treats a copy from the target's own range named by path as the same photo, warning about Upright once",
            function()
                local Handler, _, _, catalog = setup({
                    photos = {
                        { id = "1", entries = sourceEntries(), settings = { PerspectiveUpright = 2 } },
                    },
                })
                local target = catalog:getPhotoByLocalId(1)
                local findPhotoByPath = catalog.findPhotoByPath
                catalog.findPhotoByPath = function(self, path, caseSensitive)
                    if path == "/1.jpg" then return setmetatable({}, { __index = target }) end
                    return findPhotoByPath(self, path, caseSensitive)
                end
                local context = helper.requestContext()

                local result = Handler.createRangeMask(
                    copyRequest({
                        copy_sample_from = { source_photo_id = "/1.jpg", mask_id = "C1", tool_id = "C1T1" },
                    }),
                    context
                )

                assert.are.equal(1, #context.warnings, table.concat(context.warnings, " | "))
                assert.is_nil(context.warnings[1]:find("On the source photo", 1, true))
                assert.are.equal("1", result.copied_from.photo_id)
            end
        )

        it("maps the source pin out of the frame of a rotated source photo", function()
            local Handler, stores = setup({
                photos = {
                    { id = "1" },
                    { id = "2", orientation = "BC", entries = sourceEntries() },
                },
            })

            local result = Handler.createRangeMask(copyRequest({
                copy_sample_from = { source_photo_id = "2", mask_id = "C1", tool_id = "C1T1" },
            }))

            local range = written(stores, "1")[1].CorrectionMasks[1].CorrectionRangeMask
            assert.are.equal("0.522527 0.888059 0.758296 0.812000 0.050000 0", range.PointModels[1])
            assert.are.equal(0.812, result.color.samples[1].x)
            assert.are.equal(0.05, result.color.samples[1].y)
        end)

        it("refuses a source that is not a color range, writing nothing", function()
            local luminance = lightroomColorRange({
                CorrectionRangeMask = { Type = 2, Version = 3, SampleType = 0, LumRange = "0.1 0.2 0.3 0.4" },
            })
            local twoPoints = lightroomColorRange({
                CorrectionRangeMask = { Type = 1, ColorAmount = 0.5, PointModels = { RED, RED } },
            })
            local cases = {
                { components = { luminance }, expected = "is a luminance range, not a color range" },
                { components = { linearComponent({ MaskID = "C1T1" }) }, expected = "is not a range mask" },
                { components = { twoPoints }, expected = "has 2 color sample points; exactly one can be copied" },
            }
            for _, case in ipairs(cases) do
                local Handler, stores = setup({ photos = { { id = "1", entries = sourceEntries(case.components) } } })

                local message = helper.failedOf(function() Handler.createRangeMask(copyRequest()) end)

                assert.is_truthy(message:find("copy_sample_from: tool C1T1 " .. case.expected, 1, true), message)
                assert.are.equal(0, #stores["1"].writes)
            end
        end)

        it("refuses a tool of another mask and an unknown photo, writing nothing", function()
            local entries = sourceEntries()
            entries[2] = correction("Sky", { linearComponent({ MaskID = "C2T1" }) }, { CorrectionID = "C2" })
            local Handler, stores = setup({ photos = { { id = "1", entries = entries } } })

            local otherMask = helper.failedOf(
                function()
                    Handler.createRangeMask(copyRequest({ copy_sample_from = { mask_id = "C2", tool_id = "C1T1" } }))
                end
            )
            local unknownPhoto = helper.notFoundOf(
                function()
                    Handler.createRangeMask(
                        copyRequest({ copy_sample_from = { source_photo_id = "9", mask_id = "C1", tool_id = "C1T1" } })
                    )
                end
            )

            assert.is_truthy(otherMask:find("copy_sample_from: tool C1T1 is not in mask C2 on photo 1", 1, true))
            assert.are.equal("9", unknownPhoto)
            assert.are.equal(0, #stores["1"].writes)
        end)

        it("never queries or reads settings outside the gates", function()
            local Handler, stores, _, catalog =
                setup({ photos = { { id = "1", entries = sourceEntries() }, { id = "2" } } })

            Handler.createRangeMask(copyRequest({
                photo_ids = { "2" },
                copy_sample_from = { source_photo_id = "1", mask_id = "C1", tool_id = "C1T1" },
            }))

            assert.is_false(catalog.getQueriedInsideReadAccess())
            assert.are.equal(0, stores["1"].readsOutsideGate)
            assert.are.equal(0, stores["2"].readsOutsideGate)
        end)
    end)

    it("never queries or reads settings outside the gates", function()
        local Handler, stores, _, catalog = setup()

        Handler.createRangeMask(luminanceRequest())

        assert.is_false(catalog.getQueriedInsideReadAccess())
        assert.is_false(catalog.getQueriedInsideWriteAccess())
        assert.are.equal(0, stores["1"].readsOutsideGate)
        assert.are.equal(0, stores["1"].writesOutsideGate)
    end)

    it("writes without opening Develop or reading its mask list", function()
        local Handler, _, calls = setup()

        Handler.createRangeMask(colorRequest())

        assert.are.same({}, calls.modules)
        assert.are.equal(0, calls.getAllMasks)
    end)

    it("answers an unknown photo with not_found", function()
        local Handler = setup()

        assert.are.equal(
            "404",
            helper.notFoundOf(function() Handler.createRangeMask(luminanceRequest({ photo_ids = { "404" } })) end)
        )
    end)

    it("refuses on an uncertified Lightroom, leaving the photo and the view alone", function()
        local Handler, stores = setup({
            maskWrites = {
                refuse = "Lightroom Classic 16.0 (16.0 [ 202611041403-7ac14c66 ]) is not certified for writing mask geometry (certified: none).",
            },
        })

        local message = helper.failedOf(function() Handler.createRangeMask(luminanceRequest()) end)

        assert.is_truthy(message:find("is not certified", 1, true))
        assert.are.equal(0, #stores["1"].writes)
    end)

    it("restores the previous masks when Lightroom reads a different luminance range back", function()
        local Handler, stores = setup({
            photos = {
                {
                    id = "1",
                    entries = existingGradient(),
                    transformWrite = function(stored, writeNumber)
                        if writeNumber == 1 then
                            stored[2].CorrectionMasks[1].CorrectionRangeMask.LumRange =
                                "0.000000 0.000000 1.000000 1.000000"
                        end
                        return stored
                    end,
                },
            },
        })

        local message = helper.failedOf(function() Handler.createRangeMask(luminanceRequest()) end)

        assert.is_truthy(message:find("previous masks were restored", 1, true))
        assert.is_truthy(message:find("LumRange", 1, true))
        assert.are.equal(2, #stores["1"].writes)
        assert.are.equal(1, #stores["1"].entries)
        assert.are.equal("C1", stores["1"].entries[1].CorrectionID)
    end)

    it("restores the previous masks when Lightroom resets the range type", function()
        local Handler, stores = setup({
            photos = {
                {
                    id = "1",
                    transformWrite = function(stored, writeNumber)
                        if writeNumber == 1 then stored[1].CorrectionMasks[1].CorrectionRangeMask.Type = 0 end
                        return stored
                    end,
                },
            },
        })

        local message = helper.failedOf(function() Handler.createRangeMask(colorRequest()) end)

        assert.is_truthy(message:find("previous masks were restored", 1, true))
        assert.are.equal(0, #stores["1"].entries)
    end)

    it("restores the previous masks when Lightroom changes the color sample", function()
        local Handler, stores = setup({
            photos = {
                {
                    id = "1",
                    transformWrite = function(stored, writeNumber)
                        if writeNumber == 1 then
                            stored[1].CorrectionMasks[1].CorrectionRangeMask.PointModels[1] = "0.1 0.1 0.1 0.9 0.9 0"
                        end
                        return stored
                    end,
                },
            },
        })

        local message = helper.failedOf(function() Handler.createRangeMask(colorRequest()) end)

        assert.is_truthy(message:find("previous masks were restored", 1, true))
        assert.are.equal(0, #stores["1"].entries)
    end)

    it("restores the previous masks when Lightroom ignores the inversion", function()
        local Handler, stores = setup({
            photos = {
                {
                    id = "1",
                    transformWrite = function(stored, writeNumber)
                        if writeNumber == 1 then stored[1].CorrectionMasks[1].MaskInverted = false end
                        return stored
                    end,
                },
            },
        })

        local message = helper.failedOf(function() Handler.createRangeMask(luminanceRequest({ invert = true })) end)

        assert.is_truthy(message:find("MaskInverted", 1, true))
        assert.are.equal(0, #stores["1"].entries)
    end)
end)

describe("HandlerRangeMasks combine modes", function()
    it(
        "every_accepted_operation_reads_back_as_the_panel_labels_it: stores Lightroom's fields and reads the panel's badge, Invert check and invert",
        function()
            for _, case in ipairs({
                { request = { invert = false }, stored = { 0, 1, false }, operation = "add", inverted = false },
                { request = { invert = true }, stored = { 0, 1, true }, operation = "add", inverted = true },
                {
                    request = { mask_id = "C1", mode = "subtract", invert = false },
                    stored = { 1, 0, false },
                    operation = "subtract",
                    inverted = false,
                },
                {
                    request = { mask_id = "C1", mode = "intersect", invert = false },
                    stored = { 1, 0, true },
                    operation = "intersect",
                    inverted = true,
                },
            }) do
                for _, requestOf in ipairs({ luminanceRequest, colorRequest }) do
                    local Handler, stores = setup({ photos = { { id = "1", entries = existingGradient() } } })

                    local result = Handler.createRangeMask(requestOf(case.request))

                    local component = Store.storedComponent(stores["1"].entries, result.tool_id)
                    local listed = Store.listedTool("1", result.tool_id)
                    assert.are.same({
                        type = result.type,
                        stored = case.stored,
                        listed = { case.operation, case.inverted },
                        read = { case.operation, case.operation == "add" and case.inverted },
                    }, {
                        type = result.type,
                        stored = Store.combineFieldsOf(component),
                        listed = { listed.operation, listed.inverted },
                        read = { result.mode, result.invert },
                    })
                end
            end
        end
    )
end)

describe("colour samples on a cropped photo", function()
    it("stores the sample pin in the stored frame and reports the displayed one back", function()
        local Handler, stores = setup({
            photos = {
                {
                    id = "1",
                    settings = { CropLeft = 0.2, CropTop = 0.1, CropRight = 0.7, CropBottom = 0.9, CropAngle = 0 },
                },
            },
        })

        local result = Handler.createRangeMask(colorRequest())

        local range = stores["1"].writes[1][1].CorrectionMasks[1].CorrectionRangeMask
        assert.are.equal("0.462745 0.400000 0.100000 0.300000 0.740000 0", range.PointModels[1])
        assert.is_true(math.abs(result.color.samples[1].x - 0.2) < 1e-5)
        assert.is_true(math.abs(result.color.samples[1].y - 0.8) < 1e-5)
    end)
end)
