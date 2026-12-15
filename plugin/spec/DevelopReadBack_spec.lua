local helper = require "spec_helper"

local function load()
    helper.installImport({ LrTasks = { pcall = pcall, sleep = function() end } })
    package.loaded["develop/DevelopReadBack"] = nil
    return require "develop/DevelopReadBack"
end

local function photoReading(id, settings)
    local photo = helper.fakePhoto({ id = id, path = "/" .. id .. ".arw" })
    photo.getDevelopSettings = function() return settings end
    return photo
end

describe("DevelopReadBack.read", function()
    it("is the only reader of a photo's saved develop settings in the plug-in", function()
        local directory = "plugin/LightroomAgent.lrplugin/"
        local found = {}
        for _, file in ipairs(helper.pluginLuaFiles()) do
            if file ~= "develop/DevelopReadBack.lua" then
                local source = assert(io.open(directory .. file)):read("*a"):gsub("%-%-[^\n]*", "")
                local count = 0
                for _ in source:gmatch("getDevelopSettings") do
                    count = count + 1
                end
                if count > 0 then found[file] = count end
            end
        end
        assert.are.same({}, found)
    end)

    it("raises, naming the photo, when Lightroom returns no saved settings", function()
        local DevelopReadBack = load()
        assert.has_error(
            function() DevelopReadBack.read(photoReading("7", nil)) end,
            "Lightroom returned no saved settings for photo 7"
        )
        assert.are.same({ Exposure2012 = 1 }, DevelopReadBack.read(photoReading("7", { Exposure2012 = 1 })):full())
    end)

    it("does not expose a saved table for iteration", function()
        local read = load()
        local settings = read.read(photoReading("7", { Exposure2012 = 1 })).settings
        assert.is_nil(next(settings))
    end)

    it("refuses unavailable keys on lookup", function()
        local read = load()
        local settings = read.read(photoReading("7", { Tint = -999999 })).settings
        assert.has_error(function() return settings.Tint end, "Tint is unavailable for photo 7")
    end)

    it("separates unavailable keys and refuses a whole family before a write", function()
        local read = load()
        local values = { CropLeft = -999999, CropRight = -999999, Exposure2012 = 0.5, Tint = -999999 }
        local reading = read.read(photoReading("7", values))
        assert.are.equal(0.5, reading.settings.Exposure2012)
        assert.is_nil(reading.settings.Contrast2012)
        assert.are.equal("settled", reading:state("Exposure2012"))
        assert.are.equal("absent", reading:state("Contrast2012"))
        assert.are.equal("unavailable", reading:state("Tint"))
        assert.are.same({ CropLeft = true, CropRight = true, Tint = true }, reading.unavailable)
        assert.are.same({ Exposure2012 = 0.5 }, reading:settled())
        assert.are.equal(-999999, values.Tint)
        for _ in pairs(reading.settings) do
            error("iterable view")
        end
        assert.has_error(function() reading:full() end, "CropLeft, CropRight, Tint are unavailable for photo 7")
        assert.has_error(
            function() reading:require({ "Tint", "CropLeft" }) end,
            "CropLeft, Tint are unavailable for photo 7"
        )
        assert.has_error(function()
            reading:only(function(key) return key:find("^Crop") end)
        end, "CropLeft, CropRight are unavailable for photo 7")
        assert.are.same({ Exposure2012 = 0.5 }, reading:only({ "Exposure2012", "Contrast2012" }))
        local whole, problem = reading:available()
        assert.is_nil(whole)
        assert.are.equal("CropLeft, CropRight, Tint are unavailable for photo 7", problem)
        local exposure, none = reading:available({ "Exposure2012" })
        assert.are.same({ Exposure2012 = 0.5 }, exposure)
        assert.is_nil(none)
    end)

    it("isolates the Reading from replacement, addition and deletion in a settled payload", function()
        local read = load()
        local reading = read.read(photoReading("7", { Exposure2012 = 1, Contrast2012 = 8, Tint = -999999 }))
        local payload = reading:settled()
        payload.Exposure2012, payload.Saturation, payload.Contrast2012 = 42, 9, nil
        assert.are.same(
            { 1, "absent", 8 },
            { reading.settings.Exposure2012, reading:state("Saturation"), reading.settings.Contrast2012 }
        )
        assert.are.same({ Exposure2012 = 1, Contrast2012 = 8 }, reading:settled())
        assert.are.same(
            { Exposure2012 = 1, Contrast2012 = 8 },
            reading:only({ "Exposure2012", "Contrast2012", "Saturation" })
        )
    end)

    it("limits partial reads to the copy source and reporting sites", function()
        local calls = {}
        for _, file in ipairs(helper.pluginLuaFiles()) do
            local source = assert(io.open("plugin/LightroomAgent.lrplugin/" .. file)):read("*a")
            for _ in source:gmatch("[:.]settled%s*%(") do
                calls[file] = (calls[file] or 0) + 1
            end
        end
        assert.are.same({
            ["develop/HandlerDevelop.lua"] = 1,
            ["develop/HandlerRawDevelopSettings.lua"] = 1,
            ["develop/HandlerStyleSummary.lua"] = 1,
        }, calls)
    end)

    it("keeps text and nested values that resemble the sentinel", function()
        local DevelopReadBack = load()
        local settings = { Name = "-999999", Look = { Amount = -999999 } }
        assert.are.same(settings, DevelopReadBack.read(photoReading("7", settings)):full())
    end)
end)

describe("DevelopReadBack.check", function()
    it("checks presence without comparing normalised values outside the develop table", function()
        local read = load()
        local context = helper.requestContext()
        local from = context.ledger:mark()
        context.ledger:record("Copy Develop Settings")
        local to = context.ledger:mark()
        local photo = photoReading("7", { RetouchAreas = { { Opacity = 0.8 } }, GrainSeed = -999999 })
        local before = read.fromValues({ RetouchAreas = {} })
        local checked = read.check(context, helper.fakeCatalog({ photos = {} }), {
            read.entry(photo, { RetouchAreas = { { Opacity = 0.81 } } }, before, from, to),
            read.entry(photo, { GrainSeed = 3 }, before, from, to),
        })
        assert.are.same({}, checked[1].adjusted)
        assert.matches("GrainSeed is unavailable for photo 7", checked[1].unavailableWarning)
        assert.matches("GrainSeed is unavailable for photo 7", checked[2].error)
        assert.are.same({}, checked[2].absent)
        assert.are.same({}, checked[2].notStored)
        assert.are.same({ RetouchAreas = { { Opacity = 0.8 } } }, checked[1].stored)
    end)

    it("keeps an unavailable Extended curve separate from missing keys on a base curve write", function()
        local read = load()
        local context = helper.requestContext()
        local mark = context.ledger:mark()
        context.ledger:record("Set Develop Settings")
        local photo = photoReading("7", { ExtendedToneCurvePV2012 = -999999 })
        local requested = { ToneCurvePV2012 = { 0, 0, 255, 255 } }
        local checked = read.check(context, helper.fakeCatalog({ photos = {} }), {
            read.entry(photo, requested, read.fromValues({}), mark, context.ledger:mark()),
        })
        assert.matches("ExtendedToneCurvePV2012 is unavailable", checked[1].error)
        assert.are.same({}, checked[1].absent)
        assert.are.same({}, checked[1].notStored)
    end)

    it("keeps a previously unavailable written key unknown when it disappears", function()
        local read = load()
        local photo = photoReading("7", { Exposure2012 = -999999 })
        local context = helper.requestContext()
        local mark = context.ledger:mark()
        local before = read.read(photo)
        context.ledger:record("Set Develop Settings")
        photo.getDevelopSettings = function() return {} end
        local checked = read.check(
            context,
            helper.fakeCatalog({ photos = {} }),
            { read.entry(photo, { Exposure2012 = 1 }, before, mark, context.ledger:mark()) }
        )
        assert.are.same({}, checked[1].notStored)
        local _, unknown = read.classify(checked)
        assert.matches("Exposure2012", unknown[1].reason)
    end)

    it("confirms settled writes but names a written increment that is still unavailable", function()
        local read = load()
        local catalog = helper.fakeCatalog({ photos = {} })
        local context = helper.requestContext()
        local mark = context.ledger:mark()
        context.ledger:record("Set Develop Settings")
        local photo = photoReading("7", {
            WhiteBalance = "As Shot",
            IncrementalTemperature = -999999,
            IncrementalTint = -999999,
            Exposure2012 = 1,
        })
        local checked = read.check(context, catalog, {
            read.entry(photo, { Exposure2012 = 1 }, read.fromValues({}), mark, context.ledger:mark()),
            read.entry(
                photo,
                { IncrementalTemperature = 1, IncrementalTint = 2 },
                read.fromValues({}),
                mark,
                context.ledger:mark()
            ),
        })
        local failed, unknown = read.classify(checked)
        assert.are.same({ Exposure2012 = 1 }, checked[1].stored)
        assert.are.same({}, failed)
        assert.are.equal(1, #unknown)
        assert.matches("IncrementalTemperature, IncrementalTint are unavailable for photo 7", unknown[1].reason)
        assert.are.same({}, checked[2].notStored)
    end)

    it("read_back_homes: checks, classes and reports only in DevelopReadBack and single-photo settings", function()
        local directory = "plugin/LightroomAgent.lrplugin/"
        local homes = { check = true, classify = true, report = true }
        local own = assert(io.open(directory .. "develop/DevelopReadBack.lua")):read("*a")
        local defined, single, outside = {}, {}, {}
        for name in pairs(homes) do
            defined[name] = own:find("\nfunction DevelopReadBack%." .. name .. "%(") ~= nil
        end
        for _, file in ipairs(helper.pluginLuaFiles()) do
            if file ~= "develop/DevelopReadBack.lua" then
                local source = "\n" .. assert(io.open(directory .. file)):read("*a")
                local from = source:find("\nfunction DevelopHandler%.setDevelopSettings%(")
                local to = from
                    and math.min(
                        source:find("\nfunction ", from + 1) or math.huge,
                        source:find("\nlocal function ", from + 1) or math.huge
                    )
                for start, name in source:gmatch("()%f[%w_]DevelopReadBack%.([%w_]+)") do
                    if homes[name] then
                        if from and start > from and start < to then
                            single[name] = true
                        else
                            outside[#outside + 1] = file .. ": " .. name
                        end
                    end
                end
            end
        end
        table.sort(outside)

        assert.are.same(
            { defined = homes, single = homes, outside = {} },
            { defined = defined, single = single, outside = outside }
        )
    end)

    it(
        "answers a written photo whose read-back returns nothing unknown, not as a key Lightroom does not store",
        function()
            local DevelopReadBack = load()
            local catalog = helper.fakeCatalog({ photos = {} })
            local context = helper.requestContext()
            local from = context.ledger:mark()
            context.ledger:record("Set Develop Settings")

            local checked = DevelopReadBack.check(context, catalog, {
                {
                    photo = photoReading("7", nil),
                    settings = { Exposure2012 = 1 },
                    before = DevelopReadBack.fromValues({}),
                    from = from,
                    to = context.ledger:mark(),
                },
            })
            local _, unknown = DevelopReadBack.classify(checked)

            assert.are.same({}, checked[1].notStored)
            assert.are.equal("7", unknown[1].photo_id)
            assert.truthy(unknown[1].reason:find("Lightroom returned no saved settings for photo 7", 1, true))
        end
    )
end)

describe("DevelopReadBack.check within the time budget", function()
    local function written(context, count)
        local entries, reads = {}, { count = 0 }
        for index = 1, count do
            local photo = helper.fakePhoto({ id = tostring(index), path = "/" .. index .. ".arw" })
            photo.getDevelopSettings = function()
                reads.count = reads.count + 1
                return { Exposure2012 = 1 }
            end
            local entry = {
                photo = photo,
                settings = { Exposure2012 = 1 },
                before = require("develop/DevelopReadBack").fromValues({ Exposure2012 = 0 }),
            }
            entry.from = context.ledger:mark()
            context.ledger:record("Set Develop Settings", true)
            entry.to = context.ledger:mark()
            entries[index] = entry
        end
        return entries, reads
    end

    it("stops reading back when the reply reserve is reached and answers the photos it did not read unknown", function()
        local DevelopReadBack = load()
        local context = helper.requestContext()
        local entries, reads = written(context, 2)
        context.timeLeft = function() return reads.count >= 1 and DevelopReadBack.REPLY_SECONDS - 0.1 or 60 end

        local _, unknown =
            DevelopReadBack.classify(DevelopReadBack.check(context, helper.fakeCatalog({ photos = {} }), entries))

        assert.are.equal(1, reads.count)
        assert.are.same({
            {
                photo_id = "2",
                reason = "written; not read back within the time budget; written before this stopped: Set Develop Settings",
            },
        }, unknown)
    end)

    it("still reads back every written photo after a cancel when time is left", function()
        local DevelopReadBack = load()
        local context = helper.requestContext(nil, { isCanceled = function() return true end })
        local entries, reads = written(context, 2)

        local _, unknown =
            DevelopReadBack.classify(DevelopReadBack.check(context, helper.fakeCatalog({ photos = {} }), entries))

        assert.are.equal(2, reads.count)
        assert.are.same({}, unknown)
    end)
end)

describe("DevelopReadBack.check of a calibration key", function()
    it("reads a written RedHue back as stored, through the generic key path", function()
        local DevelopReadBack = load()
        local photo = photoReading("7", { RedHue = 20 })
        local context = helper.requestContext()
        local from = context.ledger:mark()
        context.ledger:record("Set Develop Settings")

        local checked = DevelopReadBack.check(context, helper.fakeCatalog({ photos = {} }), {
            {
                photo = photo,
                settings = { RedHue = 20 },
                before = DevelopReadBack.fromValues({}),
                from = from,
                to = context.ledger:mark(),
            },
        })

        assert.are.same({ RedHue = 20 }, checked[1].stored)
        assert.are.same({}, checked[1].adjusted)
    end)
end)
