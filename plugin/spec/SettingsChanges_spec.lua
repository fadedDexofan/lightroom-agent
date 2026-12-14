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
        local problem, warning = changes.confirm(result, function(key) return key == "A" end, "7")
        assert.is_nil(problem)
        assert.matches("B is unavailable", warning)
        assert.matches("C is unavailable", (changes.confirm(result, function(key) return key == "C" end, "7")))
    end)
end)
