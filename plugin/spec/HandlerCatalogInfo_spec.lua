local helper = require "spec_helper"

local function setup(opts)
    helper.installImport({
        LrApplication = {
            activeCatalog = function()
                return { getPath = function() return opts.path end }
            end,
            versionTable = function() return opts.version end,
        },
        LrPathUtils = {
            leafName = helper.leafName,
            removeExtension = helper.removeExtension,
        },
    })
    for _, name in ipairs({ "catalog/HandlerCatalogInfo", "catalog/CatalogIdentity", "shared/RunningLightroom" }) do
        package.loaded[name] = nil
    end
    return require "catalog/HandlerCatalogInfo"
end

describe("HandlerCatalogInfo.get", function()
    it(
        "catalog_info_with_build: answers the open catalog's path and name with Lightroom's version and build",
        function()
            local Handler = setup({
                path = "/Users/tester/Pictures/Trips/Iceland 2026.v2.lrcat",
                version = { major = 16, minor = 0, revision = 1, build = 1234567 },
            })

            local class, result = helper.outcomeOf(Handler.get)

            assert.are.equal("answered", class)
            assert.are.same({
                data = {
                    path = "/Users/tester/Pictures/Trips/Iceland 2026.v2.lrcat",
                    name = "Iceland 2026.v2",
                    lightroom = { version = "16.0", build = "16.0.1 build 1234567" },
                },
            }, result)
        end
    )

    it("catalog_info_without_build: leaves out only the build when Lightroom reports none", function()
        local Handler = setup({
            path = "/Users/tester/Pictures/Trips/Iceland.lrcat",
            version = { major = 16, minor = 0 },
        })

        local class, result = helper.outcomeOf(Handler.get)

        assert.are.equal("answered", class)
        assert.are.same({
            data = {
                path = "/Users/tester/Pictures/Trips/Iceland.lrcat",
                name = "Iceland",
                lightroom = { version = "16.0" },
            },
        }, result)
    end)

    for _, case in ipairs({
        { reported = "no path" },
        { reported = "an empty path", path = "" },
        { reported = "a path that is not a string", path = 7 },
    }) do
        it("catalog_info_without_path: refuses with a reason when Lightroom reports " .. case.reported, function()
            local Handler = setup({ path = case.path, version = { major = 16, minor = 0 } })

            local _, refusal = pcall(Handler.get)

            assert.is_table(refusal, "a refusal, not a Lua error")
            assert.is_true(#helper.failedOf(Handler.get) > 0)
        end)
    end
end)
