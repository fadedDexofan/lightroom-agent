local helper = require "spec_helper"

describe("HandlerSelection.getSelectedPhotos", function()
    local Handler

    local lastCatalog

    local function setup(opts)
        local catalog = helper.fakeCatalog(opts)
        lastCatalog = catalog
        helper.installImport({
            LrApplication = { activeCatalog = function() return catalog end },
            LrLogger = helper.defaultLrLogger(),
        })
        package.loaded["catalog/HandlerSelection"] = nil
        Handler = require "catalog/HandlerSelection"
    end

    it("returns selected photos when selection is non-empty", function()
        local p1 = helper.fakePhoto({ id = "1", path = "/a.jpg", fileName = "a.jpg", rating = 5 })
        local p2 = helper.fakePhoto({ id = "2", path = "/b.jpg", fileName = "b.jpg", rating = 3 })
        local p3 = helper.fakePhoto({ id = "3", path = "/c.jpg", fileName = "c.jpg", rating = 0 })
        setup({ photos = { p1, p2, p3 }, targetPhotos = { p1, p3 } })

        local r = Handler.getSelectedPhotos({})
        assert.are.equal(2, r.count)
        assert.are.equal("1", r.photos[1].photo_id)
        assert.are.equal("3", r.photos[2].photo_id)
        assert.is_false(r.has_more)
    end)

    it("falls back to filmstrip when no selection (targetPhotos defaults to all)", function()
        setup({
            photos = {
                helper.fakePhoto({ id = "1", fileName = "a.jpg" }),
                helper.fakePhoto({ id = "2", fileName = "b.jpg" }),
            },
        })
        local r = Handler.getSelectedPhotos({})
        assert.are.equal(2, r.count)
        assert.are.equal(2, #r.photos)
    end)

    it("returns serialized photo fields", function()
        setup({
            photos = {
                helper.fakePhoto({
                    localIdentifier = 42,
                    path = "/x.jpg",
                    fileName = "x.jpg",
                    rating = 4,
                    dateTimeOriginal = "2026-05-06",
                }),
            },
        })
        local r = Handler.getSelectedPhotos({})
        local p = r.photos[1]
        assert.are.equal("42", p.photo_id)
        assert.is_nil(p.path)
        assert.are.equal("x.jpg", p.filename)
        assert.are.equal(4, p.rating)
        assert.are.equal("2026-05-06", p.date_time_original)
        assert.are.same(r, Handler.getSelectedPhotos({ include_path = false }))
        local full = Handler.getSelectedPhotos({ include_path = true })
        assert.are.equal("/x.jpg", full.photos[1].path)
        full.photos[1].path = nil
        assert.are.same(r, full)
    end)

    for _, case in ipairs(helper.pageCases()) do
        it("pages_by_limit_and_offset: " .. case.name, function()
            local photos = {}
            for i = 1, 150 do
                table.insert(photos, helper.fakePhoto({ id = tostring(i), fileName = "p" .. i .. ".jpg" }))
            end
            setup({ photos = photos })

            assert.are.same(
                case.page,
                helper.pageOf(
                    Handler.getSelectedPhotos(case.args),
                    "photos",
                    function(row) return tonumber(row.photo_id) end
                )
            )
        end)
    end

    it("returns empty when nothing is targeted", function()
        setup({ photos = {}, targetPhotos = {} })
        local r = Handler.getSelectedPhotos({})
        assert.are.equal(0, r.count)
        assert.are.same({}, r.photos)
        assert.is_false(r.has_more)
    end)

    it("calls getTargetPhotos OUTSIDE the read-access gate (#134 deadlock guard)", function()
        local p1 = helper.fakePhoto({ id = "1", path = "/a.jpg", fileName = "a.jpg", rating = 5 })
        setup({ photos = { p1 }, targetPhotos = { p1 } })
        Handler.getSelectedPhotos({})
        assert.is_false(lastCatalog.getQueriedInsideReadAccess())
    end)
end)
