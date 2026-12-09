local helper = require "spec_helper"

local function setup(keywords)
    local catalog = helper.fakeCatalog({ keywords = keywords })
    helper.installImport({})
    package.loaded["catalog/KeywordTree"] = nil
    return catalog, require "catalog/KeywordTree"
end

describe("KeywordTree.resolver", function()
    it("matches names ignoring case, the first of a case pair winning, and reads each level once", function()
        local places = helper.fakeKeyword("Places")
        local paris = helper.fakeKeyword("Paris", { parent = places })
        helper.fakeKeyword("paris", { parent = places })
        local rome = helper.fakeKeyword("Rome", { parent = places })
        local reads = helper.countNameReads({ places, paris, rome })
        local catalog, KeywordTree = setup({ places })
        local resolve = KeywordTree.resolver(catalog)

        assert.are.equal(paris, resolve({ "places", "PARIS" }))
        assert.are.equal(rome, resolve({ "Places", "rome" }))
        assert.are.same({ nil, 1 }, { resolve({ "Places", "Oslo" }) })
        assert.are.same({ Places = 1, Paris = 1, Rome = 1 }, reads)
    end)
end)
