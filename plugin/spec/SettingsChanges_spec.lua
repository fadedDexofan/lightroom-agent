local helper = require "spec_helper"

describe("SettingsChanges", function()
    local changes, read
    before_each(function()
        helper.installImport({})
        read = require "develop/DevelopReadBack"
        changes = require "develop/SettingsChanges"
    end)
    local function reading(values) return read.read(helper.fakePhoto({ id = "7", developSettings = values })) end

    it("distinguishes changes from unavailable values on each side", function()
        local before = reading({ A = -999999, B = 2, C = -999999, D = 4 })
        local after = reading({ A = 1, B = -999999, C = -999999, D = 5 })
        local result = changes.compare(before, after)
        assert.are.same({ { key = "D", text = "D (was 4, now 5)" } }, result.changes)
        assert.are.same(
            { { key = "A", side = "before" }, { key = "B", side = "after" }, { key = "C", side = "both" } },
            result.unavailable
        )
        assert.are.equal(1, result.changeCount)
        assert.are.equal(3, result.unavailableCount)
    end)

    it("requires zero changes and zero unverified keys for proof", function()
        local before = reading({ A = -999999, B = 1 })
        assert.is_false(changes.unchanged(changes.compare(before, before)))
        assert.is_true(changes.unchanged(changes.compare(before, before, { scope = { "B" } })))
        assert.is_false(changes.unchanged(changes.compare(before, reading({ B = 2 }), { scope = { "B" } })))
    end)

    it("confirms a write separately from reporting unavailable collateral", function()
        local result =
            changes.compare(reading({ A = -999999, B = 1, C = -999999 }), reading({ A = 1, B = -999999, C = -999999 }))
        local problem, warning = changes.confirm(
            helper.requestContext(),
            result,
            function(key) return key == "A" end,
            "7"
        )
        assert.is_nil(problem)
        assert.matches("B is unavailable", warning)
        assert.matches(
            "C is unavailable",
            (changes.confirm(helper.requestContext(), result, function(key) return key == "C" end, "7"))
        )
    end)

    it("warns once per call about a key that became unavailable on a photo, and about each new one", function()
        local context = helper.requestContext()
        local function warningOf(photoId, before, after)
            local _, warning = changes.confirm(
                context,
                changes.compare(reading(before), reading(after)),
                function() return false end,
                photoId
            )
            return warning
        end
        local text = ". Open the photo in Develop and read it again."
        assert.are.equal("B is unavailable for photo 7" .. text, warningOf("7", { B = 1 }, { B = -999999 }))
        assert.is_nil(warningOf("7", { B = 1 }, { B = -999999 }))
        assert.are.equal(
            "C is unavailable for photo 7" .. text,
            warningOf("7", { B = 1, C = 1 }, { B = -999999, C = -999999 })
        )
        assert.are.equal("B is unavailable for photo 8" .. text, warningOf("8", { B = 1 }, { B = -999999 }))
    end)
end)
