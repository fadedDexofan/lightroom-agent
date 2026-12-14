local helper = require "spec_helper"
local Store = require "fake_mask_store"

local DIGEST = Store.DIGEST
local RECOMPUTED = "0123456789ABCDEF0123456789ABCDEF"

local function sky(digest)
    return Store.correction("Sky", {
        {
            What = "Mask/Image",
            MaskActive = true,
            MaskInverted = false,
            MaskBlendMode = 0,
            MaskValue = 1,
            MaskSubType = 2,
            MaskDigest = digest,
            InputDigest = digest,
            LocalInputDigest = digest,
        },
    }, { CorrectionID = "C1" })
end

local function setup(specs, opts)
    local photos, worlds = {}, {}
    local slept = 0
    for index, spec in ipairs(specs) do
        local id = tostring(index)
        local ai = { stale = spec.stale, answer = spec.answer, methodMissing = spec.methodMissing }
        local photo = helper.fakePhoto({ id = id, path = "/" .. id .. ".jpg", __aiSettings = ai })
        local store = Store.attach(photo, { entries = spec.entries, settings = spec.settings })
        local world = { photo = photo, store = store, ai = ai, updates = 0 }
        photo.updateAISettings = function()
            world.updates = world.updates + 1
            if spec.compute then spec.compute(world) end
        end
        photos[index], worlds[id] = photo, world
    end
    local catalog = helper.fakeCatalog({ photos = photos, writeAccessAborts = opts and opts.writeAccessAborts })
    for _, world in pairs(worlds) do
        Store.trackGates(world.store, catalog)
    end
    helper.installImport({
        LrApplication = { activeCatalog = function() return catalog end },
        LrTasks = {
            pcall = pcall,
            sleep = function(seconds) slept = slept + seconds end,
        },
    })
    for _, name in ipairs({
        "masks/HandlerAiSettings",
        "masks/AIMaskCompute",
        "masks/GuardedMaskWrite",
        "develop/GuardedSettingsWrite",
    }) do
        package.loaded[name] = nil
    end
    local Handler = require "masks/HandlerAiSettings"
    local function run(context)
        local ids = {}
        for index in ipairs(specs) do
            ids[index] = tostring(index)
        end
        context = context or helper.requestContext()
        local class, reply = helper.outcomeOf(
            function() return Handler.updateAISettings({ photo_ids = ids }, context) end,
            context
        )
        return class, reply, context
    end
    return { run = run, worlds = worlds, catalog = catalog, slept = function() return slept end }
end

local function computesAll(changes)
    return function(world)
        Store.computeAI(world.store)
        for key, value in pairs(changes or {}) do
            world.store.settings[key] = Store.clone(value)
        end
        world.ai.stale = false
    end
end

local function contains(text, part) assert.truthy(text:find(part, 1, true), text) end

local function lacks(text, part) assert.is_nil(text:find(part, 1, true), text) end

describe("HandlerAiSettings.updateAISettings", function()
    it("update_ai_settings_an_out_of_date_photo_reads_current_and_names_what_changed: done, naming each key", function()
        local world
        local setting = setup({
            {
                answer = function()
                    if world.updates == 0 then return true end
                    world.store.settings.DepthMapInfo = { Digest = "fresh" }
                    return false
                end,
                entries = { sky(nil) },
                settings = { FilterList = { Filters = { { CompressedSettings = "old" } } }, Exposure2012 = 0.5 },
                compute = computesAll({ FilterList = { Filters = { { CompressedSettings = "new" } } } }),
            },
        })
        world = setting.worlds["1"]

        local class, reply = setting.run()

        assert.are.equal("answered", class)
        assert.are.same({ { photo_id = "1", updated = true } }, reply.data.results)
        assert.is_nil(reply.unknown)
        assert.is_nil(reply.failed)
        assert.are.equal(1, setting.worlds["1"].updates)
        assert.are.equal(1, #(reply.warnings or {}))
        contains(reply.warnings[1], "Photo 1")
        contains(reply.warnings[1], "FilterList")
        contains(reply.warnings[1], "DepthMapInfo")
        contains(reply.warnings[1], "MaskGroupBasedCorrections")
        lacks(reply.warnings[1], "Exposure2012")
        assert.are.same({}, setting.worlds["1"].store.writes)
    end)

    it("update_ai_settings_names_a_recomputed_mask_as_a_change: a mask writer's report still leaves it out", function()
        local before
        local setting = setup({
            {
                stale = true,
                entries = { sky(DIGEST) },
                compute = function(world)
                    before = require("develop/DevelopReadBack").read(world.photo)
                    local component = world.store.entries[1].CorrectionMasks[1]
                    component.MaskDigest, component.InputDigest = RECOMPUTED, RECOMPUTED
                    world.ai.stale = false
                end,
            },
        })

        local class, reply = setting.run()

        assert.are.equal("answered", class)
        assert.are.same({ { photo_id = "1", updated = true } }, reply.data.results)
        assert.are.equal(1, #(reply.warnings or {}))
        contains(reply.warnings[1], "MaskGroupBasedCorrections")
        local photo = setting.worlds["1"].photo
        local AIMaskCompute = require("masks/AIMaskCompute")
        local comparison = AIMaskCompute.changesSince(setting.catalog, photo, before, AIMaskCompute.MASK_KEYS)
        assert.is_true(require("develop/SettingsChanges").unchanged(comparison))
    end)

    for _, case in ipairs({
        {
            what = "a cancellation",
            context = function(worlds)
                local context = helper.requestContext()
                local isCanceled = context.isCanceled
                context.isCanceled = function(self) return worlds["1"].updates > 0 or isCanceled(self) end
                return context
            end,
        },
        {
            what = "the time budget",
            context = function(worlds)
                return helper.requestContext(nil, {
                    timeLeft = function() return worlds["1"].updates > 0 and 0 or 3600 end,
                })
            end,
        },
    }) do
        it("update_ai_settings_an_unstarted_photo_is_remaining_without_an_update_call: " .. case.what, function()
            local setting = setup({
                { stale = true, entries = { sky(nil) }, compute = computesAll() },
                { stale = true, entries = { sky(nil) }, compute = computesAll() },
            })

            local class, reply = setting.run(case.context(setting.worlds))

            assert.are.equal("answered", class)
            assert.are.same({ { photo_id = "1", updated = true } }, reply.data.results)
            assert.are.same({ "2" }, reply.remaining)
            assert.are.equal(1, setting.worlds["1"].updates)
            assert.are.equal(0, setting.worlds["2"].updates)
            assert.is_true(setting.worlds["2"].ai.stale)
        end)
    end

    for _, case in ipairs({
        {
            what = "stays out of date",
            spec = {
                stale = true,
                entries = { sky(DIGEST) },
                compute = function() end,
            },
        },
        {
            what = "keeps an AI mask pending",
            spec = {
                stale = true,
                entries = { sky(nil) },
                compute = function(world) world.ai.stale = false end,
            },
        },
    }) do
        it("update_ai_settings_a_photo_still_computing_is_unknown: a photo that " .. case.what, function()
            local setting = setup({ case.spec })

            local class, reply = setting.run()

            assert.are.equal("answered", class)
            assert.is_nil(reply.data)
            assert.are.equal(1, #(reply.unknown or {}))
            assert.are.equal("1", reply.unknown[1].photo_id)
            contains(reply.unknown[1].reason, "nothing more was written")
            contains(reply.unknown[1].reason, "written before this stopped")
            assert.are.equal(1, setting.worlds["1"].updates)
            assert.are.same({}, setting.worlds["1"].store.writes)
            assert.is_true(setting.slept() >= require("Contract").AI_MASK_COMPUTE_WAIT_SECONDS)
        end)
    end

    for _, case in ipairs({
        {
            what = "raises",
            answer = function() error("the query failed", 0) end,
            cause = "the query failed",
        },
        { what = "is missing", missing = true, cause = "needsUpdateAISettings" },
        { what = "answers nil", answer = function() return nil end, cause = "nil" },
        { what = "answers a string", answer = function() return "yes" end, cause = "yes" },
    }) do
        it(
            "update_ai_settings_a_photo_still_computing_is_unknown: a freshness query that "
                .. case.what
                .. " keeps its cause",
            function()
                local world
                local setting = setup({
                    {
                        stale = true,
                        entries = { sky(nil) },
                        answer = function()
                            if world.updates > 0 then return case.answer() end
                            return true
                        end,
                        compute = function(current)
                            computesAll()(current)
                            if case.missing then current.photo.needsUpdateAISettings = nil end
                        end,
                    },
                    { answer = case.answer, methodMissing = case.missing, compute = computesAll() },
                })
                world = setting.worlds["1"]

                local class, reply = setting.run()

                assert.are.equal("answered", class)
                assert.is_nil(reply.data)
                assert.are.equal(1, #(reply.unknown or {}))
                assert.are.equal("1", reply.unknown[1].photo_id)
                contains(reply.unknown[1].reason, case.cause)
                contains(reply.unknown[1].reason, "written before this stopped")
                assert.are.equal(1, #(reply.failed or {}))
                assert.are.equal("2", reply.failed[1].photo_id)
                contains(reply.failed[1].reason, case.cause)
                assert.are.equal(0, setting.worlds["2"].updates)
            end
        )
    end

    it("update_ai_settings_a_busy_catalog_fails_the_photo: names the cause, with nothing written", function()
        local setting = setup({ { stale = true, entries = { sky(nil) }, compute = computesAll() } }, {
            writeAccessAborts = function() return true end,
        })

        local class, reply, context = setting.run()

        assert.are.equal("answered", class)
        assert.is_nil(reply.data)
        assert.are.equal(1, #(reply.failed or {}))
        contains(reply.failed[1].reason, "Lightroom could not update the AI settings of photo 1")
        contains(reply.failed[1].reason, helper.catalogBusy("Update AI Settings"))
        lacks(reply.failed[1].reason, "computing")
        assert.are.equal(0, setting.worlds["1"].updates)
        assert.are.same({}, context.ledger:live())
    end)

    it("update_ai_settings_a_current_photo_needs_no_compute: done with nothing written", function()
        local setting = setup({ { stale = false, entries = { sky(DIGEST) }, compute = computesAll() } })

        local class, reply, context = setting.run()

        assert.are.equal("answered", class)
        assert.are.same({ { photo_id = "1", updated = false } }, reply.data.results)
        assert.is_nil(reply.warnings)
        assert.are.equal(0, setting.worlds["1"].updates)
        assert.are.same({}, context.ledger:live())
    end)
end)
