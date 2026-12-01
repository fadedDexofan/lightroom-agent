local helper = require "spec_helper"

local function setup(opts)
    opts = opts or {}
    local photos = { helper.fakePhoto({ id = "1", path = "/1.dng" }), helper.fakePhoto({ id = "2", path = "/2.dng" }) }
    local catalog = helper.fakeCatalog({ photos = photos })
    local active, selection, module = photos[2], { photos[2] }, "library"
    local sources = { "collection" }
    local values = opts.values
        or {
            LensBlurActive = false,
            LensBlurAmount = 35,
            LensBlurCatEye = 0,
            LensBlurHighlightsBoost = 50,
            LensBlurFocalRange = "-80 0 28 108",
        }
    local saved = {
        Active = values.LensBlurActive,
        BlurAmount = values.LensBlurAmount,
        CatEyeAmount = values.LensBlurCatEye,
        HighlightsBoost = values.LensBlurHighlightsBoost,
        FocalRange = values.LensBlurFocalRange,
        BokehShape = 0,
    }
    local bokeh = "Circle"
    local writes = 0
    local amountReads = 0
    local pendingActive, activationWait, prematureFlush = nil, 0, false
    local colorGradeBlending
    local away, lastWritten, inFinalRead = false, nil, false
    local visitPending, visited = false, false
    local function show(photo)
        active, selection, away = photo, { photo }, photo == photos[2]
    end
    catalog.getTargetPhoto = function()
        local target = active
        if visitPending then
            visitPending = false
            show(photos[2])
        end
        return target
    end
    catalog.getTargetPhotos = function() return selection end
    catalog.setSelectedPhotos = function(_, photo, selected)
        active, selection = photo, selected
    end
    catalog.getActiveSources = function() return sources end
    catalog.setActiveSources = function(_, nextSources) sources = nextSources end
    photos[1].getDevelopSettings = function()
        if opts.nilRead then return nil end
        if opts.visitUntilRead == "LensBlurActive" and saved.BlurAmount == 50 and not visited then
            visited = true
            show(photos[2])
        end
        if opts.photoAtAmountRead and saved.BlurAmount == 50 then
            amountReads = amountReads + 1
            local shown = photos[opts.photoAtAmountRead[amountReads]]
            if shown then
                active, selection = shown, { shown }
            end
        end
        return { LensBlur = saved, ProcessVersion = opts.storedProcess, ColorGradeBlending = colorGradeBlending }
    end
    local controller = {
        getValue = function(name)
            if name == "LensBlurActive" and saved.BlurAmount == 50 then inFinalRead = true end
            if opts.visitDuringFinal and inFinalRead then
                show(name == opts.visitDuringFinal and photos[2] or photos[1])
            end
            if opts.visitUntilRead == name and active == photos[2] then
                show(photos[1])
                return opts.otherValues[name]
            end
            if opts.visitUntilRead == "LensBlurFocalRange" and inFinalRead and name == "LensBlurHighlightsBoost" then
                visitPending = true
            end
            if active == photos[2] and opts.otherValues then return opts.otherValues[name] end
            if opts.switchAfterFinal == name and saved.BlurAmount == 50 then
                active, selection = photos[2], { photos[2] }
            end
            return values[name]
        end,
        getRange = function(name)
            if name == "LensBlurAmount" then return 0, opts.amountMax or 100 end
            return -100, 100
        end,
        setValue = function(name, value)
            writes = writes + 1
            lastWritten = name
            if opts.switchAfterWrite == name then show(photos[2]) end
            if name == "LensBlurActive" and opts.activationDelay then
                pendingActive, activationWait = value, opts.activationDelay
                return
            end
            if name == "LensBlurActive" or values.LensBlurActive then values[name] = value end
        end,
        getSelectedLensBlurBokeh = function()
            if opts.switchDuringFinalBokeh and saved.BlurAmount == 50 then
                active, selection = photos[2], { photos[2] }
            end
            if active == photos[2] and opts.otherValues then return opts.otherValues.bokeh end
            if values.LensBlurActive then return bokeh end
        end,
        setLensBlurBokeh = function(value)
            writes = writes + 1
            lastWritten = "bokeh"
            bokeh = value
        end,
        stopTracking = function(localParam)
            if localParam or opts.ignoreSave then return end
            if pendingActive ~= nil then prematureFlush = true end
            if prematureFlush then return end
            local amount = opts.ignoreAmountSave and saved.BlurAmount or values.LensBlurAmount
            saved = {
                Active = values.LensBlurActive,
                BlurAmount = values.LensBlurAmount,
                CatEyeAmount = values.LensBlurCatEye,
                HighlightsBoost = values.LensBlurHighlightsBoost,
                FocalRange = values.LensBlurFocalRange,
                BokehShape = opts.ignoreBokehSave and "Circle" or bokeh,
            }
            saved.BlurAmount = amount
        end,
    }
    helper.installImport({
        LrApplication = {
            activeCatalog = function() return catalog end,
            versionTable = function() return opts.version or { major = 15, minor = 6 } end,
        },
        LrDevelopController = controller,
        LrApplicationView = {
            getCurrentModuleName = function() return module end,
            switchToModule = function(value)
                module = value
                if value == "develop" and opts.normalizeDevelop then colorGradeBlending = 50 end
            end,
        },
        LrSelection = {
            selectNone = function()
                active, selection = nil, {}
            end,
        },
        LrTasks = {
            pcall = pcall,
            sleep = function(seconds)
                if away then
                    show(photos[1])
                elseif opts.switchInSaveOf ~= nil and opts.switchInSaveOf == lastWritten and seconds == 5 then
                    show(photos[2])
                end
                if pendingActive ~= nil then
                    activationWait = activationWait - seconds
                    if activationWait <= 0 then
                        values.LensBlurActive, pendingActive = pendingActive, nil
                    end
                end
            end,
        },
        LrLogger = helper.defaultLrLogger(),
    })
    package.loaded.DevelopSession = nil
    package.loaded.PhotoLookup = nil
    package.loaded.HandlerLensBlur = nil
    return {
        Handler = require "HandlerLensBlur",
        values = values,
        saved = function() return saved end,
        bokeh = function() return bokeh end,
        writes = function() return writes end,
        settings = function() return photos[1]:getDevelopSettings() end,
        view = function() return { active = active.localIdentifier, module = module, sources = sources } end,
    }
end

describe("HandlerLensBlur", function()
    it("refuses a photo whose saved settings Lightroom does not return before opening Develop", function()
        local ctx = setup({ nilRead = true })
        assert.has_error(
            function() ctx.Handler.set({ photo_ids = { "1" }, amount = 50 }, helper.requestContext()) end,
            "Lightroom returned no saved settings for photo 1"
        )
        assert.are.equal(0, ctx.writes())
        assert.are.equal("library", ctx.view().module)
    end)

    it("enables an inactive photo before saving Amount50 and restores the view", function()
        local ctx = setup()

        local result = ctx.Handler.set({ photo_ids = { "/1.dng" }, amount = 50 })

        assert.are.equal("1", result.photo_id)
        assert.is_nil(result.success)
        assert.is_true(result.active)
        assert.are.equal(50, result.amount)
        assert.are.equal(50, ctx.saved().BlurAmount)
        assert.is_true(ctx.saved().Active)
        assert.are.same({ active = "2", module = "library", sources = { "collection" } }, ctx.view())
    end)

    it("waits for asynchronous activation before committing and saving Amount50", function()
        local ctx = setup({ activationDelay = 12 })

        local result = ctx.Handler.set({ photo_ids = { "1" }, amount = 50 })

        assert.is_true(result.active)
        assert.are.equal(50, result.amount)
        assert.are.equal(50, ctx.saved().BlurAmount)
        assert.is_true(ctx.saved().Active)
        assert.are.same({ active = "2", module = "library", sources = { "collection" } }, ctx.view())
    end)

    it("stops before Amount when activation never becomes ready", function()
        local ctx = setup({ activationDelay = 30 })

        local class, err = helper.outcomeOf(
            function(context) ctx.Handler.set({ photo_ids = { "1" }, amount = 50 }, context) end
        )

        assert.are.equal("unknown", class)

        assert.matches("did not finish changing LensBlurActive", err, 1, true)
        assert.are.equal(1, ctx.writes())
        assert.are.equal(35, ctx.saved().BlurAmount)
        assert.are.same({ active = "2", module = "library", sources = { "collection" } }, ctx.view())
    end)

    it("reads an uninitialized photo as off without writing", function()
        local ctx = setup({ values = {} })

        local result = ctx.Handler.get({ photo_ids = { "/1.dng" } })

        assert.are.equal("1", result.photo_id)
        assert.is_false(result.active)
        assert.is_nil(result.amount)
        assert.are.same({ "amount", "cat_eye", "highlights_boost", "focal_range", "bokeh" }, result.unavailable)
        assert.are.equal(0, ctx.writes())
    end)

    it("sets combined controls and returns the focal range inner endpoints", function()
        local ctx = setup()

        local result = ctx.Handler.set({
            photo_ids = { "1" },
            amount = 50,
            cat_eye = 20,
            highlights_boost = 30,
            focal_range = { near = 10, far = 30 },
            bokeh = "Ring",
        })

        assert.are.equal(20, result.cat_eye)
        assert.are.equal(30, result.highlights_boost)
        assert.are.same({ near = 10, far = 30 }, result.focal_range)
        assert.are.equal("-70 10 30 110", result.focal_range_raw)
        assert.are.equal("Ring", result.bokeh)
    end)

    it("writes the focal range with a decimal point under a comma-decimal locale", function()
        local ctx = setup()
        assert.truthy(os.setlocale("ru_RU.UTF-8", "numeric"))

        local ok, result = pcall(ctx.Handler.set, { photo_ids = { "1" }, focal_range = { near = 12.5, far = 30.25 } })
        os.setlocale("C", "numeric")

        assert.is_true(ok, tostring(result))
        assert.are.equal("-67.5 12.5 30.25 110.25", result.focal_range_raw)
    end)

    it("can save adjustments and leave Lens Blur disabled", function()
        local ctx = setup()

        local result = ctx.Handler.set({ photo_ids = { "1" }, active = false, amount = 50 })

        assert.is_false(result.active)
        assert.is_false(ctx.saved().Active)
        assert.are.equal(50, ctx.saved().BlurAmount)
    end)

    it("writes a value the schema admits without asking Lightroom for a range", function()
        local ctx = setup({ amountMax = 40 })

        ctx.Handler.set({ photo_ids = { "1" }, amount = 50 })

        assert.are.equal(50, ctx.saved().BlurAmount)
    end)

    for _, case in ipairs({
        { "5.0", "Version 1" },
        { "5.7", "Version 2" },
        { 5.0, "Version 1" },
        { 5.7, "Version 2" },
    }) do
        local storedProcess = case[1]
        for _, operation in ipairs({ "get", "set" }) do
            it(
                operation
                    .. " refuses stored legacy process "
                    .. tostring(storedProcess)
                    .. " without normalizing settings",
                function()
                    local ctx = setup({ storedProcess = storedProcess, normalizeDevelop = true })
                    local before = ctx.settings()

                    local err = helper.failedOf(
                        function() ctx.Handler[operation]({ photo_ids = { "1" }, amount = 50 }) end
                    )

                    assert.matches("Process Version 3 or later", err, 1, true)
                    assert.are.same(before, ctx.settings())
                    assert.is_nil(ctx.settings().ColorGradeBlending)
                    assert.are.equal(0, ctx.writes())
                    assert.are.same({ active = "2", module = "library", sources = { "collection" } }, ctx.view())
                end
            )
        end
    end

    it("stops when the controller accepts a value but never saves it", function()
        local ctx = setup({ ignoreSave = true })

        local class, err = helper.outcomeOf(
            function(context) ctx.Handler.set({ photo_ids = { "1" }, amount = 50 }, context) end
        )

        assert.are.equal("unknown", class)

        assert.matches("did not save LensBlurActive", err, 1, true)
        assert.are.equal(35, ctx.saved().BlurAmount)
        assert.are.same({ active = "2", module = "library", sources = { "collection" } }, ctx.view())
    end)

    it("stops later adjustments when Amount readback differs from saved settings", function()
        local ctx = setup({ ignoreAmountSave = true })

        local class, err = helper.outcomeOf(
            function(context) ctx.Handler.set({ photo_ids = { "1" }, amount = 50, cat_eye = 20 }, context) end
        )

        assert.are.equal("unknown", class)

        assert.matches("did not save LensBlurAmount", err, 1, true)
        assert.are.equal(50, ctx.values.LensBlurAmount)
        assert.are.equal(35, ctx.saved().BlurAmount)
        assert.are.equal(0, ctx.values.LensBlurCatEye)
    end)

    for _, case in ipairs({
        { args = { cat_eye = 20 }, refused = "setValue", photoAtAmountRead = { 2 } },
        { args = { bokeh = "Ring" }, refused = "setLensBlurBokeh", photoAtAmountRead = { [2] = 2 } },
    }) do
        it(
            "later_write_refuses_after_photo_switch: stops before "
                .. case.refused
                .. " and names the slider already written",
            function()
                local ctx = setup({ photoAtAmountRead = case.photoAtAmountRead })
                local args = { photo_ids = { "1" }, amount = 50 }
                for key, value in pairs(case.args) do
                    args[key] = value
                end

                local class, err = helper.outcomeOf(function(context) ctx.Handler.set(args, context) end)

                assert.are.equal("unknown", class)
                assert.are.equal(
                    "another photo became active before " .. case.refused .. "; written before this stopped: setValue",
                    err
                )
                assert.are.equal(2, ctx.writes())
                assert.are.equal(50, ctx.values.LensBlurAmount)
                assert.are.equal(0, ctx.values.LensBlurCatEye)
                assert.are.equal("Circle", ctx.bokeh())
            end
        )
    end

    it("previous_bokeh_is_read_from_its_own_photo: another photo's shape never confirms the write", function()
        local ctx = setup({
            photoAtAmountRead = { 2, 1 },
            otherValues = { LensBlurActive = true, LensBlurAmount = 50, bokeh = "Ring" },
            ignoreBokehSave = true,
        })

        local class, err = helper.outcomeOf(
            function(context) ctx.Handler.set({ photo_ids = { "1" }, amount = 50, bokeh = "Ring" }, context) end
        )

        assert.are.equal("Circle", ctx.saved().BokehShape)
        assert.are.equal("unknown", class)
        assert.are.equal(
            "another photo became active before the result was read back; written before this stopped: setValue",
            err
        )
    end)

    for _, case in ipairs({
        { when = "after its first read", opts = { switchAfterFinal = "LensBlurActive" } },
        { when = "during its last read", opts = { switchDuringFinalBokeh = true } },
        { when = "during one read and is back for the next", opts = { visitDuringFinal = "LensBlurAmount" } },
        { when = "only for the LensBlurActive read", opts = { visitUntilRead = "LensBlurActive" } },
        { when = "only for the focal range read", opts = { visitUntilRead = "LensBlurFocalRange" } },
    }) do
        it("final_reply_never_mixes_photos: answers unknown when the photo changes " .. case.when, function()
            case.opts.otherValues = { LensBlurActive = true, LensBlurAmount = 91, bokeh = "Ring" }
            local ctx = setup(case.opts)
            local context = helper.requestContext()

            local class, err = helper.outcomeOf(
                function() return ctx.Handler.set({ photo_ids = { "1" }, amount = 50 }, context) end,
                context
            )

            assert.are.equal("unknown", class)
            assert.truthy(err:find("another photo became active", 1, true), err)
            assert.is_nil(err:find("91", 1, true), err)
            assert.is_nil(err:find("Ring", 1, true), err)
            assert.are.same({ "setValue" }, context.ledger:live())
            assert.are.equal(2, ctx.writes())
        end)
    end

    for _, case in ipairs({
        { site = "while waiting for activation", opts = { switchAfterWrite = "LensBlurActive" }, saved = 35 },
        { site = "before it saves a slider", opts = { switchAfterWrite = "LensBlurAmount" }, saved = 35 },
        { site = "while checking a saved slider", opts = { switchInSaveOf = "LensBlurAmount" }, saved = 50 },
        {
            site = "while checking the saved bokeh",
            opts = { switchInSaveOf = "bokeh" },
            args = { bokeh = "Ring" },
            saved = 35,
        },
    }) do
        it("stops on a photo switch " .. case.site .. ", even once its own photo is active again", function()
            case.opts.otherValues = {}
            local ctx = setup(case.opts)
            local args = case.args or { amount = 50 }
            args.photo_ids = { "1" }

            local class, err = helper.outcomeOf(function(context) return ctx.Handler.set(args, context) end)

            assert.are.equal("unknown", class)
            assert.truthy(err:find("another photo became active", 1, true), err)
            assert.are.equal(case.saved, ctx.saved().BlurAmount)
        end)
    end

    it("leaves an uninitialized disabled photo unchanged when disabling it", function()
        local ctx = setup({ values = {} })

        local result = ctx.Handler.set({ photo_ids = { "1" }, active = false })

        assert.is_false(result.active)
        assert.are.equal(0, ctx.writes())
    end)

    it("answers an unknown photo as not found without writing", function()
        local ctx = setup()
        assert.are.equal(
            "999",
            helper.notFoundOf(function() ctx.Handler.set({ photo_ids = { "999" }, amount = 50 }) end)
        )
        assert.are.equal(0, ctx.writes())
    end)
end)
