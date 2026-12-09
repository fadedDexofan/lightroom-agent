require "spec_helper"

describe("PluginServerPolicy", function()
    local PluginServerPolicy

    before_each(function()
        package.loaded["bridge/PluginServerPolicy"] = nil
        PluginServerPolicy = require "bridge/PluginServerPolicy"
    end)

    describe("isSuperseded", function()
        it("treats only a readable, different token as proof of a newer instance", function()
            assert.is_true(PluginServerPolicy.isSuperseded("mine", "theirs"))
            assert.is_false(PluginServerPolicy.isSuperseded("mine", "mine"))
            assert.is_false(PluginServerPolicy.isSuperseded("mine", nil))
            assert.is_false(PluginServerPolicy.isSuperseded("mine", ""))
            assert.is_false(PluginServerPolicy.isSuperseded(nil, "theirs"))
        end)
    end)

    describe("staleRestart", function()
        for _, case in ipairs({
            { "within the soft threshold while idle", 89, 0, false, "" },
            { "exactly at the soft threshold, which is not past it", 90, 0, false, "" },
            { "past the soft threshold with nothing in flight", 91, 0, true, "" },
            { "past the soft threshold while a request is in flight", 91, 1, false, "" },
            { "exactly at the hard cap while a request is in flight", 120, 1, false, "" },
            { "past the hard cap even with a request in flight", 121, 1, true, " [hard cap, request still in flight]" },
        }) do
            local name, idle, inFlight, restarts, suffix = case[1], case[2], case[3], case[4], case[5]
            it((restarts and "restarts " or "does not restart ") .. name, function()
                local restart, reported = PluginServerPolicy.staleRestart(idle, inFlight)
                assert.are.equal(restarts, restart)
                assert.are.equal(suffix, reported)
            end)
        end
    end)

    describe("bindFailureLogDue", function()
        it("logs the first failure and repeats only once the interval has passed", function()
            assert.is_true(PluginServerPolicy.bindFailureLogDue(nil, 2000))
            assert.is_false(PluginServerPolicy.bindFailureLogDue(2000, 2009))
            assert.is_true(PluginServerPolicy.bindFailureLogDue(2000, 2010))
        end)
    end)
end)
