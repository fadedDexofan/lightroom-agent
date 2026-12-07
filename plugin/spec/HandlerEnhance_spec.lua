local helper = require "spec_helper"

local RAW_PANEL = {
    rawDetailsState = false,
    rawDetailsEnabled = true,
    rawDetailsInfoText = "Improves details and reduces artifacts in most raw files.",
    superResState = false,
    superResEnabled = true,
    superResInfoText = "Doubles image resolution. Ideal for large displays and prints.",
    denoiseState = false,
    denoiseEnabled = true,
    denoiseInfoText = "Reduces noise while preserving detail.",
    denoiseAmount = 50,
    enhanceNeedsUpdate = false,
}

local JPEG_PANEL = {
    rawDetailsState = false,
    rawDetailsEnabled = false,
    rawDetailsInfoText = "Raw Details is not compatible with this photo format.",
    superResState = false,
    superResEnabled = true,
    superResInfoText = "Doubles image resolution. Ideal for large displays and prints.",
    denoiseState = false,
    denoiseEnabled = false,
    denoiseInfoText = "Denoise is not currently compatible with this photo format.",
    denoiseAmount = 50,
    enhanceNeedsUpdate = false,
}

local function enhanceFilter(digest) return { FilterID = 1, Name = "Enhance", CompressedSettings = digest } end

local function copied(value)
    local copy = {}
    for key, inner in pairs(value) do
        copy[key] = inner
    end
    return copy
end

local function rawPanel(states)
    local panel = copied(RAW_PANEL)
    for key, value in pairs(states or {}) do
        panel[key] = value
    end
    return panel
end

describe("HandlerEnhance.set", function()
    local Handler, photos, view, panels, settings, sent, clock

    local function setup(opts)
        clock = 0
        sent = {}
        local landing = {}
        local lastRead
        photos = {
            helper.fakePhoto({
                id = "1",
                path = "/1.arw",
                fileFormat = "RAW",
                croppedDimensions = opts.cropped or { width = 6000, height = 4000 },
            }),
            helper.fakePhoto({
                id = "2",
                path = "/2.jpg",
                fileFormat = "JPG",
                croppedDimensions = { width = 1835, height = 1444 },
            }),
            helper.fakePhoto({ id = "3", path = "/3.arw", fileFormat = "RAW" }),
        }
        panels = {
            [photos[1]] = opts.panel or rawPanel(),
            [photos[2]] = copied(JPEG_PANEL),
            [photos[3]] = opts.previousPanel or rawPanel(),
        }
        settings = { [photos[1]] = opts.settings or {}, [photos[2]] = {}, [photos[3]] = opts.previousSettings or {} }
        for _, photo in ipairs(photos) do
            photo.getDevelopSettings = function()
                if opts.filterOnUnpairedRead and lastRead == "settings" then
                    settings[photo].FilterList = { Filters = { enhanceFilter(opts.filterOnUnpairedRead) } }
                end
                lastRead = "settings"
                return copied(settings[photo])
            end
        end
        view = {
            active = photos[3],
            selected = { photos[3] },
            module = opts.startIn or "library",
            sources = { "collection" },
            tool = "masking",
        }
        local started = copied(view)
        local shownBefore, switchedAt
        local panelReads = 0
        local catalog = helper.fakeCatalog({ photos = photos })
        catalog.kAllPhotos = "all"
        catalog.getTargetPhoto = function() return view.active end
        catalog.getTargetPhotos = function() return view.selected end
        catalog.getActiveSources = function() return view.sources end
        catalog.setActiveSources = function(_, sources) view.sources = sources end
        catalog.setSelectedPhotos = function(_, active, selected)
            if active ~= view.active then
                shownBefore, switchedAt = view.active, clock
            end
            view.active, view.selected = active, selected
        end
        local function sleep(seconds)
            clock = clock + seconds * (opts.wakeLate or 1)
            local waiting = {}
            for _, step in ipairs(landing) do
                if step.at <= clock then
                    step.land()
                else
                    waiting[#waiting + 1] = step
                end
            end
            landing = waiting
        end
        helper.installImport({
            LrApplication = { activeCatalog = function() return catalog end },
            LrApplicationView = {
                getCurrentModuleName = function() return view.module end,
                switchToModule = function(name) view.module = name end,
            },
            LrDevelopController = {
                getEnhancePanelState = function()
                    panelReads = panelReads + 1
                    lastRead = "panel"
                    if panelReads == 1 and opts.landsAfterFirstPanelRead then
                        local step = opts.landsAfterFirstPanelRead
                        landing[#landing + 1] = {
                            at = clock + step.after,
                            land = function() step.land(panels[photos[1]], settings[photos[1]], photos[1]) end,
                        }
                    end
                    clock = clock + (opts.readCost or 0)
                    if opts.joinsSelection and panelReads == 1 then view.selected = { view.active, photos[3] } end
                    if view.module ~= "develop" or not panels[view.active] then return nil end
                    if shownBefore and clock - switchedAt < (opts.panelLag or 0) then
                        return copied(opts.lagPanel or panels[shownBefore])
                    end
                    return copied(panels[view.active])
                end,
                setEnhance = function(mode, on)
                    local photo = view.active
                    sent[#sent + 1] = { photo = photo.localIdentifier, mode = mode, on = on }
                    for _, step in ipairs(opts.lands or {}) do
                        landing[#landing + 1] = {
                            at = clock + step.after,
                            land = function() step.land(panels[photo], settings[photo], photo) end,
                        }
                    end
                end,
                getSelectedTool = function() return view.tool end,
                selectTool = function(tool) view.tool = tool end,
                stopTracking = function() end,
            },
            LrDate = { currentTime = function() return clock end },
            LrSelection = {
                selectNone = function()
                    view.active, view.selected = nil, {}
                end,
            },
            LrTasks = { pcall = pcall, sleep = sleep },
            LrLogger = helper.defaultLrLogger(),
        })
        package.loaded["develop/DevelopSession"] = nil
        package.loaded["develop/HandlerEnhance"] = nil
        Handler = require "develop/HandlerEnhance"
        return started
    end

    local function assertRestored(started)
        assert.are.same(
            { active = photos[3], selected = { photos[3] }, module = started.module, sources = { "collection" } },
            { active = view.active, selected = view.selected, module = view.module, sources = view.sources }
        )
        assert.are.equal("masking", view.tool)
    end

    local function enhance(args)
        return helper.outcomeOf(function(context) return Handler.set(args, context) end)
    end

    it("super_resolution_doubles_cropped_dimensions: done with Raw Details on and the view restored", function()
        local started = setup({
            startIn = "develop",
            lands = {
                {
                    after = 1,
                    land = function(panel)
                        panel.superResState, panel.rawDetailsState = true, true
                        panel.rawDetailsEnabled, panel.denoiseEnabled = false, false
                    end,
                },
                {
                    after = 9,
                    land = function(_, saved, photo)
                        saved.FilterList = { Filters = { enhanceFilter("RDSR") } }
                        photo:setRawMetadata("croppedDimensions", { width = 11999.999999999998, height = 8000 })
                    end,
                },
            },
        })

        local class, data = enhance({ photo_ids = { "/1.arw" }, mode = "super_resolution", on = true })

        assert.are.equal("answered", class)
        assert.are.same({
            photo_id = "1",
            mode = "super_resolution",
            on = true,
            before = {
                modes = { raw_details = false, super_resolution = false, denoise = false },
                cropped_dimensions = { width = 6000, height = 4000 },
            },
            after = {
                modes = { raw_details = true, super_resolution = true, denoise = false },
                cropped_dimensions = { width = 12000, height = 8000 },
            },
        }, data.data)
        assert.are.same({ { photo = "1", mode = "superRes", on = true } }, sent)
        assertRestored(started)
    end)

    it("super_resolution_on_a_jpeg_leaves_raw_details_off: done with doubled cropped dimensions", function()
        setup({
            lands = {
                { after = 1, land = function(panel) panel.superResState = true end },
                {
                    after = 8,
                    land = function(_, saved, photo)
                        saved.FilterList = { Filters = { enhanceFilter("SR") } }
                        photo:setRawMetadata("croppedDimensions", { width = 3670, height = 2888 })
                    end,
                },
            },
        })

        local class, data = enhance({ photo_ids = { "2" }, mode = "super_resolution", on = true })

        assert.are.equal("answered", class)
        assert.are.same({
            modes = { raw_details = false, super_resolution = true, denoise = false },
            cropped_dimensions = { width = 3670, height = 2888 },
        }, data.data.after)
        assert.are.same({ width = 1835, height = 1444 }, data.data.before.cropped_dimensions)
    end)

    it(
        "super_resolution_beside_raw_details_waits_for_doubled_dimensions: an Enhance filter is already saved",
        function()
            setup({
                panel = rawPanel({ rawDetailsState = true }),
                settings = { FilterList = { Filters = { enhanceFilter("RD") } } },
                lands = {
                    {
                        after = 1,
                        land = function(panel, saved)
                            panel.superResState = true
                            panel.rawDetailsEnabled, panel.denoiseEnabled = false, false
                            saved.FilterList = { Filters = { enhanceFilter("RDSR") } }
                        end,
                    },
                    {
                        after = 9,
                        land = function(_, _, photo)
                            photo:setRawMetadata("croppedDimensions", { width = 11999.999999999998, height = 8000 })
                        end,
                    },
                },
            })

            local class, data = enhance({ photo_ids = { "1" }, mode = "super_resolution", on = true })

            assert.are.equal("answered", class)
            assert.are.same({
                modes = { raw_details = true, super_resolution = true, denoise = false },
                cropped_dimensions = { width = 12000, height = 8000 },
            }, data.data.after)
            assert.is_true(clock >= 9)
        end
    )

    for _, on in ipairs({ true, false }) do
        it("a_disabled_mode_is_refused_with_lightrooms_text: nothing is sent, on = " .. tostring(on), function()
            local started = setup({})

            local class, message = enhance({ photo_ids = { "2" }, mode = "raw_details", on = on })

            assert.are.equal("failed", class)
            assert.matches("Raw Details is not compatible with this photo format.", message, 1, true)
            assert.are.same({}, sent)
            assertRestored(started)
        end)
    end

    it("a_filter_saved_in_the_last_second_of_admission_is_not_done_unsent: Raw Details off", function()
        setup({
            panel = rawPanel({ rawDetailsEnabled = false }),
            landsAfterFirstPanelRead = {
                after = 11.5,
                land = function(panel, saved, photo)
                    panel.superResState, panel.rawDetailsState = true, true
                    saved.FilterList = { Filters = { enhanceFilter("RDSR") } }
                    photo:setRawMetadata("croppedDimensions", { width = 12000, height = 8000 })
                end,
            },
        })

        local class, message = enhance({ photo_ids = { "1" }, mode = "raw_details", on = false })

        assert.are.equal("failed", class)
        assert.matches("did not settle", message, 1, true)
        assert.are.same({}, sent)
    end)

    it("a_filter_saved_after_admission_is_not_done_unsent: the saved side is read again before answering", function()
        setup({ filterOnUnpairedRead = "RD" })

        enhance({ photo_ids = { "1" }, mode = "raw_details", on = false })

        assert.are.same({ { photo = "1", mode = "rawDetails", on = false } }, sent)
    end)

    it("a_lagging_panel_is_refused_with_the_targets_text: the previous raw's panel shows for a second", function()
        setup({ startIn = "develop", panelLag = 1 })

        local class, message = enhance({ photo_ids = { "2" }, mode = "raw_details", on = true })

        assert.are.equal("failed", class)
        assert.matches("Raw Details is not compatible with this photo format.", message, 1, true)
        assert.are.same({}, sent)
    end)

    it("a_photo_joining_the_selection_gets_nothing_sent: refused before setEnhance", function()
        setup({ joinsSelection = true })

        local class, message = enhance({ photo_ids = { "1" }, mode = "raw_details", on = true })

        assert.are.equal("failed", class)
        assert.matches("was no longer the only one selected before setEnhance", message, 1, true)
        assert.are.same({}, sent)
    end)

    it("off_with_another_mode_on_is_confirmed_by_state: Super Resolution off while Raw Details stays on", function()
        setup({
            cropped = { width = 12000, height = 8000 },
            panel = rawPanel({ superResState = true, rawDetailsState = true }),
            settings = { FilterList = { Filters = { enhanceFilter("RDSR") } } },
            lands = {
                {
                    after = 3,
                    land = function(panel, _, photo)
                        panel.superResState = false
                        photo:setRawMetadata("croppedDimensions", { width = 6000, height = 4000 })
                    end,
                },
            },
        })

        local class, data = enhance({ photo_ids = { "1" }, mode = "super_resolution", on = false })

        assert.are.equal("answered", class)
        assert.are.same({
            modes = { raw_details = true, super_resolution = false, denoise = false },
            cropped_dimensions = { width = 6000, height = 4000 },
        }, data.data.after)
        assert.is_true(clock >= 3 and clock < 10)
    end)

    it("super_resolution_off_needs_halved_dimensions: State and filter off without halving is unknown", function()
        setup({
            cropped = { width = 7200, height = 4800 },
            panel = rawPanel({ superResState = true, rawDetailsState = true }),
            settings = { FilterList = { Filters = { enhanceFilter("RDSR") } } },
            lands = {
                {
                    after = 0.16,
                    land = function(panel, saved)
                        panel.superResState, panel.rawDetailsState = false, false
                        saved.FilterList = nil
                    end,
                },
            },
        })

        local class, message = enhance({ photo_ids = { "1" }, mode = "super_resolution", on = false })

        assert.are.equal("unknown", class)
        assert.matches("40 s", message, 1, true)
    end)

    it("a_mixed_panel_after_the_switch_is_not_admitted: the probe's third state shows for 3.1 s", function()
        setup({
            startIn = "develop",
            panelLag = 3.1,
            lagPanel = rawPanel({
                superResState = true,
                superResEnabled = false,
                rawDetailsEnabled = false,
                rawDetailsInfoText = "Raw Details is not compatible with this photo format.",
            }),
            cropped = { width = 12000, height = 8000 },
            panel = rawPanel({
                superResState = true,
                rawDetailsState = true,
                rawDetailsEnabled = false,
                rawDetailsInfoText = "Automatically applied when using Super Resolution or Denoise.",
            }),
            settings = { FilterList = { Filters = { enhanceFilter("RDSR") } } },
        })

        local class, message = enhance({ photo_ids = { "1" }, mode = "raw_details", on = false })

        assert.are.equal("failed", class)
        assert.matches("Automatically applied when using Super Resolution or Denoise.", message, 1, true)
        assert.are.same({}, sent)
    end)

    it("an_off_request_without_a_saved_filter_sends_nothing: the saved settings show every mode off", function()
        setup({})

        local class, data = enhance({ photo_ids = { "1" }, mode = "raw_details", on = false })

        assert.are.equal("answered", class)
        assert.are.same(data.data.before, data.data.after)
        assert.is_false(data.data.after.modes.raw_details)
        assert.are.same({}, sent)
    end)

    it("a_request_the_panel_already_shows_is_sent: Raw Details on with its filter saved", function()
        setup({
            panel = rawPanel({ rawDetailsState = true }),
            settings = { FilterList = { Filters = { enhanceFilter("RD") } } },
        })

        local class, data = enhance({ photo_ids = { "1" }, mode = "raw_details", on = true })

        assert.are.equal("answered", class)
        assert.is_true(data.data.after.modes.raw_details)
        assert.are.same({ { photo = "1", mode = "rawDetails", on = true } }, sent)
    end)

    it("super_resolution_already_shown_is_sent: confirmed without a second doubling", function()
        setup({
            cropped = { width = 12000, height = 8000 },
            panel = rawPanel({ superResState = true, rawDetailsState = true }),
            settings = { FilterList = { Filters = { enhanceFilter("RDSR") } } },
        })

        local class, data = enhance({ photo_ids = { "1" }, mode = "super_resolution", on = true })

        assert.are.equal("answered", class)
        assert.are.same({ width = 12000, height = 8000 }, data.data.after.cropped_dimensions)
        assert.are.same({ { photo = "1", mode = "superRes", on = true } }, sent)
    end)

    it("a_panel_lagging_between_two_enhanced_raws_never_answers_done_unsent: Super Resolution off", function()
        setup({
            startIn = "develop",
            panelLag = 2,
            cropped = { width = 12000, height = 8000 },
            previousPanel = rawPanel({ rawDetailsState = true }),
            previousSettings = { FilterList = { Filters = { enhanceFilter("RD") } } },
            panel = rawPanel({ superResState = true, rawDetailsState = true }),
            settings = { FilterList = { Filters = { enhanceFilter("RDSR") } } },
        })

        enhance({ photo_ids = { "1" }, mode = "super_resolution", on = false })

        assert.are.same({ { photo = "1", mode = "superRes", on = false } }, sent)
    end)

    it("a_late_admissible_sample_sends_nothing: the first steady panel read ends after the panel deadline", function()
        setup({ readCost = 6.2 })

        local class = enhance({ photo_ids = { "1" }, mode = "raw_details", on = true })

        assert.are.equal("failed", class)
        assert.are.same({}, sent)
    end)

    it("a_queued_call_without_room_sends_nothing: 30 s left cannot cover the settle wait", function()
        setup({})
        local context = helper.requestContext(30, { title = "test" })

        local class, message = helper.outcomeOf(
            function() return Handler.set({ photo_ids = { "1" }, mode = "raw_details", on = true }, context) end,
            context
        )

        assert.are.equal("failed", class)
        assert.matches("too little time", message, 1, true)
        assert.are.same({}, sent)
    end)

    it("an_unsettled_job_is_unknown: the panel shows Raw Details on but no Enhance filter is saved", function()
        local started = setup({
            lands = { { after = 1, land = function(panel) panel.rawDetailsState = true end } },
        })

        local class, message = enhance({ photo_ids = { "1" }, mode = "raw_details", on = true })

        assert.are.equal("unknown", class)
        assert.matches("40 s", message, 1, true)
        assert.are.same({ { photo = "1", mode = "rawDetails", on = true } }, sent)
        assert.is_true(clock >= 40)
        assertRestored(started)
    end)

    it("the_settle_wait_stops_at_forty_seconds_of_real_time: late wake-ups", function()
        setup({
            wakeLate = 1.25,
            lands = {
                {
                    after = 45,
                    land = function(panel, saved)
                        panel.rawDetailsState = true
                        saved.FilterList = { Filters = { enhanceFilter("RD") } }
                    end,
                },
            },
        })

        local class = enhance({ photo_ids = { "1" }, mode = "raw_details", on = true })

        assert.are.equal("unknown", class)
        assert.are.equal(1, #sent)
    end)

    it("the_panel_wait_stops_at_twelve_seconds_of_real_time: costly panel reads", function()
        setup({ readCost = 0.5 })

        local class = enhance({ photo_ids = { "2" }, mode = "raw_details", on = true })

        assert.are.equal("failed", class)
        assert.is_true(clock < 16, "waited " .. clock .. " s")
    end)
end)
