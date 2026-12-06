local helper = require "spec_helper"

local JSON = dofile("plugin/LightroomAgent.lrplugin/shared/JSON.lua")

local function windowsLeafName(path) return (path:match("([^\\]*)$")) end
local function windowsRemoveExtension(path) return (path:gsub("%.[^.\\]*$", "")) end

local function load(catalog, platform)
    local windows = platform == "win32"
    _G.WIN_ENV = windows or nil
    helper.installImport({
        LrApplication = {
            activeCatalog = function()
                return { getPath = function() return catalog end }
            end,
        },
        LrPathUtils = {
            leafName = windows and windowsLeafName or helper.leafName,
            removeExtension = windows and windowsRemoveExtension or helper.removeExtension,
        },
    })
    for _, name in ipairs({ "bridge/AllowedCatalogs", "catalog/CatalogIdentity" }) do
        package.loaded[name] = nil
    end
    return require "bridge/AllowedCatalogs"
end

describe("AllowedCatalogs.requireOpenCatalogIn", function()
    after_each(function()
        _G.WIN_ENV = nil
        package.loaded["bridge/AllowedCatalogs"] = nil
        package.loaded["catalog/CatalogIdentity"] = nil
    end)

    local file = assert(io.open("server/tests/fixtures/allowed-catalogs.json", "r"))
    local cases = JSON:decode(file:read("*a"))
    file:close()

    for _, case in ipairs(cases) do
        it("allowed_catalogs_matches_spec_cases: " .. case.case, function()
            local AllowedCatalogs = load(case.catalog, case.platform)

            if case.matches then
                AllowedCatalogs.requireOpenCatalogIn(case.parsed)
            else
                local problem = helper.failedOf(function() AllowedCatalogs.requireOpenCatalogIn(case.parsed) end)
                assert.is_truthy(problem:find(case.catalog, 1, true))
            end
        end)
    end

    local MAIN = '{"root":"/","names":[["Main.lrcat"]]}'

    local function withMain(entry) return "[" .. MAIN .. "," .. entry .. "]" end

    local function named(names) return withMain('{"root":"/","names":' .. names .. "}") end

    for _, case in ipairs({
        { what = "a list that is a string", list = '"/Main.lrcat"' },
        { what = "a list that is a boolean", list = "false" },
        { what = "a list that is an entry", list = MAIN },
        { what = "a list that is an object with numbered fields", list = '{"1":' .. MAIN .. "}" },
        { what = "an empty list", list = "[]" },
        { what = "a list that starts with null", list = "[null," .. MAIN .. "]" },
        { what = "a list with null before an unknown entry", list = withMain("null,7") },
        { what = "an entry that is a string", list = withMain('"/Main.lrcat"') },
        { what = "an entry that is an array", list = withMain('["/",[["Main.lrcat"]]]') },
        { what = "an entry without a root", list = withMain('{"names":[["Main.lrcat"]]}') },
        { what = "an entry whose root is a number", list = withMain('{"root":7,"names":[["Main.lrcat"]]}') },
        { what = "an entry without names", list = withMain('{"root":"/"}') },
        { what = "an entry with another field", list = withMain('{"root":"/","names":[["a"]],"more":true}') },
        { what = "an entry with no names", list = named("[]") },
        { what = "names that are an object", list = named('{"1":["Main.lrcat"]}') },
        { what = "names that start with null", list = named('[null,["Main.lrcat"]]') },
        {
            what = "null between ** and a name",
            list = '[{"root":"/","names":[{"any":"names"},null,["Main.lrcat"]]}]',
            open = "/Users/me/Other.lrcat",
        },
        {
            what = "null after ** and a name",
            list = '[{"root":"/","names":[{"any":"names"},["Work"],null,["Main.lrcat"]]}]',
            open = "/Volumes/Work",
        },
        {
            what = "null between * and the rest of a name",
            list = '[{"root":"/","names":[["Users"],["me"],[{"any":"run"},null,"Main.lrcat"]]}]',
            open = "/Users/me/Other.lrcat",
        },
        { what = "a name that is a string", list = named('["Main.lrcat"]') },
        { what = "a name of an unknown kind", list = named('[{"any":"run"}]') },
        { what = "a ** with another field", list = named('[{"any":"names","more":true}]') },
        { what = "an empty name", list = named("[[]]") },
        { what = "a name that is an object", list = named('[{"1":"Main.lrcat"}]') },
        { what = "a name that starts with null", list = named('[[null,"Main.lrcat"]]') },
        { what = "a part of an unknown kind", list = named('[[{"any":"names"}]]') },
        { what = "a part that is a number", list = named("[[7]]") },
        { what = "a * with another field", list = named('[[{"any":"run","more":true}]]') },
        { what = "a ? with another field", list = named('[[{"any":"character","more":true}]]') },
    }) do
        it("allowed_catalogs_refuses_unknown_form: " .. case.what, function()
            local AllowedCatalogs = load(case.open or "/Main.lrcat", "darwin")
            local list = JSON:decode(case.list)

            local problem = helper.failedOf(function() AllowedCatalogs.requireOpenCatalogIn(list) end)

            assert.is_truthy(problem:find("in a form the plug-in does not know", 1, true))
        end)
    end

    for _, case in ipairs({
        { what = "a byte no character has", path = "/Main\255.lrcat" },
        { what = "a continuation byte on its own", path = "/\128Main.lrcat" },
        { what = "a lead byte no character has", path = "/Ma\192in.lrcat" },
    }) do
        it("allowed_catalogs_refuses_invalid_bytes: a path with " .. case.what, function()
            local AllowedCatalogs = load(case.path, "darwin")
            local list = JSON:decode("[" .. MAIN .. "]")

            local problem = helper.failedOf(function() AllowedCatalogs.requireOpenCatalogIn(list) end)

            assert.is_truthy(problem:find("could not be read", 1, true))
        end)
    end
end)
