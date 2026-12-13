local helper = require "spec_helper"

describe("Reply.outcome", function()
    it("preserves a call write when the unknown item has its own metatable", function()
        helper.installImport({})
        local Reply = require "shared/Reply"
        local item = setmetatable({ photo_id = "2", reason = "not confirmed" }, {})
        local class, answer = helper.outcomeOf(function(context)
            context.ledger:record("/out")
            return Reply.parts({ unknown = { item } })
        end)
        assert.are.equal("answered", class)
        assert.are.same({ "/out" }, answer.written)
        assert.are.same({ item }, answer.unknown)
    end)

    it("keeps call writes outside the unknown photo's own writes without matching path prefixes", function()
        helper.installImport({})
        local PhotoBatch = require "catalog/PhotoBatch"
        local catalog = helper.fakeCatalog({ photos = { helper.fakePhoto({ id = "7", path = "/p/a.jpg" }) } })
        local class, result = helper.outcomeOf(function(context)
            local ledger = context.ledger
            ledger:record("/out")
            local before = ledger:mark()
            ledger:record("/out/gone")
            ledger:undone(before)
            local batch = PhotoBatch.run(context, catalog, {
                inputs = { "7" },
                reserveSeconds = 1,
                each = function()
                    ledger:record("/out/a, b.jpg")
                    ledger:record("Export photo 7")
                    error("lost", 0)
                end,
            })
            return PhotoBatch.reply(batch)
        end)
        assert.are.equal("answered", class)
        assert.are.same({
            written = { "/out" },
            unknown = {
                { photo_id = "7", reason = "lost; written before this stopped: /out/a, b.jpg, Export photo 7" },
            },
        }, result)
    end)
end)
