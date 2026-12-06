local helper = require "spec_helper"

describe("the plug-in loader", function()
    local loader

    before_each(function()
        helper.installImport({ LrPathUtils = { child = function(parent, name) return parent .. "/" .. name end } })
        _G._PLUGIN = { path = "plugin/spec/fixtures/loader" }
        loader = dofile("plugin/LightroomAgent.lrplugin/PluginLoader.lua")
        package.loaded.PluginLoader = loader
    end)

    it("loads_a_nested_module_once_and_shares_its_table: every caller gets the table of one run", function()
        _G.loaderFixtureRuns = 0

        local first = loader.load "nested/Counter"
        local second = loader.load "nested/Counter"

        assert.are.equal(1, _G.loaderFixtureRuns)
        assert.are.equal(first, second)
    end)

    it("a_module_cycle_is_an_error_naming_it: names each module on the cycle, also on a later load", function()
        local ok, problem = pcall(loader.load, "cycle/A")
        assert.is_false(ok)
        assert.truthy(tostring(problem):find("cycle/A -> cycle/B -> cycle/A", 1, true), tostring(problem))

        ok, problem = pcall(loader.load, "cycle/B")
        assert.is_false(ok)
        assert.truthy(tostring(problem):find("cycle/B -> cycle/A -> cycle/B", 1, true), tostring(problem))
    end)
end)
