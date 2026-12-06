local helper = require "spec_helper"

describe("PhotoRecord", function()
    local PhotoRecord

    before_each(function()
        helper.installImport({})
        package.loaded["catalog/PhotoRecord"] = nil
        PhotoRecord = require "catalog/PhotoRecord"
    end)

    local function rowsOf(photos) return PhotoRecord.rows(helper.fakeCatalog({ photos = photos }), photos) end

    it("keeps a group only when one of its fields carries a value", function()
        local rows = rowsOf({
            helper.fakePhoto({ id = 1, city = "" }),
            helper.fakePhoto({ id = 2, city = "", country = "JP" }),
        })
        assert.is_nil(rows[1].location)
        assert.are.same({ city = "", country = "JP" }, rows[2].location)
    end)

    it("builds the marks, keywords, gps and location groups", function()
        local parent = helper.fakeKeyword("Animals")
        local bird = helper.fakeKeyword("Bird", { parent = parent })
        local row = rowsOf({
            helper.fakePhoto({
                id = 1,
                rating = 3,
                pickStatus = 1,
                colorNameForLabel = "green",
                keywords = { bird },
                gps = { latitude = 35.6, longitude = 139.7 },
                gpsAltitude = 12,
                city = "Tokyo",
                country = "",
            }),
        })[1]
        assert.are.same({
            rating = 3,
            flag = "pick",
            color_label = "green",
            keywords = { "Bird" },
            keyword_paths = { "Animals|Bird" },
            gps = { latitude = 35.6, longitude = 139.7, altitude = 12 },
            location = { city = "Tokyo", country = "" },
        }, {
            rating = row.rating,
            flag = row.flag,
            color_label = row.color_label,
            keywords = row.keywords,
            keyword_paths = row.keyword_paths,
            gps = row.gps,
            location = row.location,
        })
        assert.is_nil(rowsOf({ helper.fakePhoto({ id = 2, gps = {} }) })[1].gps)
    end)

    it("walks a keyword's parents once per read however many photos carry it", function()
        local parent = helper.fakeKeyword("Animals")
        local bird = helper.fakeKeyword("Bird", { parent = parent })
        local walks = 0
        local getParent = bird.getParent
        bird.getParent = function(self)
            walks = walks + 1
            return getParent(self)
        end
        rowsOf({ helper.fakePhoto({ id = 1, keywords = { bird } }), helper.fakePhoto({ id = 2, keywords = { bird } }) })
        assert.are.equal(1, walks)
    end)

    it("reads each keyword's name once per read, for its name and its path", function()
        local parent = helper.fakeKeyword("Animals")
        local bird = helper.fakeKeyword("Bird", { parent = parent })
        local reads = 0
        local getName = bird.getName
        bird.getName = function(self)
            reads = reads + 1
            return getName(self)
        end

        local rows = rowsOf({
            helper.fakePhoto({ id = 1, keywords = { bird } }),
            helper.fakePhoto({ id = 2, keywords = { bird } }),
        })

        assert.are.equal(1, reads)
        assert.are.same({ { "Bird" }, { "Animals|Bird" } }, { rows[2].keywords, rows[2].keyword_paths })
    end)
end)
