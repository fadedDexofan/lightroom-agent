local helper = require "spec_helper"
local KeywordTree

local function setup(opts)
    opts = opts or {}
    local catalog = helper.fakeCatalog(opts)
    helper.installImport({
        LrApplication = { activeCatalog = function() return catalog end },
    })
    package.loaded["catalog/HandlerOrganization"] = nil
    package.loaded["catalog/KeywordTree"] = nil
    KeywordTree = require "catalog/KeywordTree"
    return catalog, require "catalog/HandlerOrganization"
end

describe("HandlerOrganization.setRatingAndFlag rating path", function()
    it("fails when the catalog stays busy with another write", function()
        local p1 = helper.fakePhoto({ id = "1", path = "/a.jpg", rating = 0 })
        local _, Handler = setup({ photos = { p1 }, writeAccessAborts = function() return true end })

        assert.are.same({ "failed", helper.catalogBusy("Set Rating and Flag") }, {
            helper.outcomeOf(
                function(context) Handler.setRatingAndFlag({ photo_ids = { "1" }, rating = 4 }, context) end
            ),
        })
        assert.are.equal(0, p1:getRawMetadata("rating"))
    end)

    it("resolves photos OUTSIDE the write-access gate", function()
        local p1 = helper.fakePhoto({ id = "1", path = "/a.jpg", rating = 0 })
        local catalog, Handler = setup({ photos = { p1 } })

        Handler.setRatingAndFlag({ photo_ids = { "1" }, rating = 4 })

        assert.is_false(catalog.getQueriedInsideWriteAccess())
    end)

    it("sets rating on found photos", function()
        local p1 = helper.fakePhoto({ id = "1", path = "/a.jpg", rating = 0 })
        local p2 = helper.fakePhoto({ id = "2", path = "/b.jpg", rating = 0 })
        local _, Handler = setup({ photos = { p1, p2 } })

        local r = Handler.setRatingAndFlag({ photo_ids = { "1", "2" }, rating = 4 })

        assert.are.equal(2, r.data.updated)
        assert.are.equal(4, p1.getRawMetadata(p1, "rating"))
        assert.are.equal(4, p2.getRawMetadata(p2, "rating"))
    end)

    it("reports unknown photos instead of claiming a silent success", function()
        local p1 = helper.fakePhoto({ id = "1", path = "/a.jpg", rating = 0 })
        local _, Handler = setup({ photos = { p1 } })

        local r = Handler.setRatingAndFlag({ photo_ids = { "1", "missing" }, rating = 2 })

        assert.are.equal(1, r.data.updated)
        assert.are.same({ "missing" }, r.not_found)
    end)
end)

describe("HandlerOrganization.setRatingAndFlag flag path", function()
    it("resolves photos OUTSIDE the write-access gate", function()
        local p1 = helper.fakePhoto({ id = "1", path = "/a.jpg", pickStatus = 0 })
        local catalog, Handler = setup({ photos = { p1 } })

        Handler.setRatingAndFlag({ photo_ids = { "1" }, flag = "pick" })

        assert.is_false(catalog.getQueriedInsideWriteAccess())
    end)

    it("maps pick, reject and none to the SDK pickStatus", function()
        local p1 = helper.fakePhoto({ id = "1", path = "/a.jpg", pickStatus = 0 })
        local p2 = helper.fakePhoto({ id = "2", path = "/b.jpg", pickStatus = 1 })
        local _, Handler = setup({ photos = { p1, p2 } })

        local r = Handler.setRatingAndFlag({ photo_ids = { "1", "2" }, flag = "reject" })
        assert.are.equal(2, r.data.updated)
        assert.are.equal(-1, p1:getRawMetadata("pickStatus"))
        assert.are.equal(-1, p2:getRawMetadata("pickStatus"))

        Handler.setRatingAndFlag({ photo_ids = { "1" }, flag = "pick" })
        assert.are.equal(1, p1:getRawMetadata("pickStatus"))

        Handler.setRatingAndFlag({ photo_ids = { "1" }, flag = "none" })
        assert.are.equal(0, p1:getRawMetadata("pickStatus"))
    end)

    it("reports unknown photos instead of claiming a silent success", function()
        local p1 = helper.fakePhoto({ id = "1", path = "/a.jpg", pickStatus = 0 })
        local _, Handler = setup({ photos = { p1 } })

        local r = Handler.setRatingAndFlag({ photo_ids = { "1", "missing" }, flag = "pick" })

        assert.are.equal(1, r.data.updated)
        assert.are.same({ "missing" }, r.not_found)
    end)
end)

describe("HandlerOrganization.setRatingAndFlag combined path", function()
    it("sets both fields in one write and resolves ids and paths before the gate", function()
        local p1 = helper.fakePhoto({ id = "1", path = "/a.jpg", rating = 1, pickStatus = -1 })
        local p2 = helper.fakePhoto({ id = "2", path = "/b.jpg", rating = 2, pickStatus = 0 })
        local catalog, Handler = setup({ photos = { p1, p2 } })

        local result = Handler.setRatingAndFlag({
            photo_ids = { "1", "/b.jpg", "missing", "1" },
            rating = 3,
            flag = "pick",
        })

        assert.are.same({ data = { updated = 2 }, not_found = { "missing" } }, result)
        assert.are.equal(1, catalog.getWriteAccessCount())
        assert.is_false(catalog.getQueriedInsideWriteAccess())
        for _, photo in ipairs({ p1, p2 }) do
            assert.are.equal(3, photo:getRawMetadata("rating"))
            assert.are.equal(1, photo:getRawMetadata("pickStatus"))
        end
    end)

    it("leaves omitted fields unchanged and clears rating and flag together", function()
        local photo = helper.fakePhoto({ id = "1", rating = 5, pickStatus = -1 })
        local _, Handler = setup({ photos = { photo } })

        Handler.setRatingAndFlag({ photo_ids = { "1" }, rating = 2 })
        assert.are.equal(2, photo:getRawMetadata("rating"))
        assert.are.equal(-1, photo:getRawMetadata("pickStatus"))
        Handler.setRatingAndFlag({ photo_ids = { "1" }, flag = "pick" })
        assert.are.equal(2, photo:getRawMetadata("rating"))
        assert.are.equal(1, photo:getRawMetadata("pickStatus"))
        Handler.setRatingAndFlag({ photo_ids = { "1" }, rating = 0, flag = "none" })
        assert.is_nil(photo:getRawMetadata("rating"))
        assert.are.equal(0, photo:getRawMetadata("pickStatus"))
    end)
end)

describe("HandlerOrganization.setColorLabel", function()
    it("resolves photos OUTSIDE the write-access gate", function()
        local p1 = helper.fakePhoto({ id = "1", path = "/a.jpg", colorNameForLabel = "none" })
        local catalog, Handler = setup({ photos = { p1 } })

        Handler.setColorLabel({ photo_ids = { "1" }, color_label = "red" })

        assert.is_false(catalog.getQueriedInsideWriteAccess())
    end)

    it("sets and clears SDK color labels", function()
        local p1 = helper.fakePhoto({ id = "1", path = "/a.jpg", colorNameForLabel = "none" })
        local p2 = helper.fakePhoto({ id = "2", path = "/b.jpg", colorNameForLabel = "red" })
        local _, Handler = setup({ photos = { p1, p2 } })

        local r = Handler.setColorLabel({ photo_ids = { "1", "2" }, color_label = "red" })
        assert.are.equal(2, r.data.updated)
        assert.are.equal("red", p1:getRawMetadata("colorNameForLabel"))
        assert.are.equal("red", p2:getRawMetadata("colorNameForLabel"))

        Handler.setColorLabel({ photo_ids = { "1" }, color_label = "red" })
        assert.are.equal("red", p1:getRawMetadata("colorNameForLabel"))

        Handler.setColorLabel({ photo_ids = { "1" }, color_label = "none" })
        assert.are.equal("none", p1:getRawMetadata("colorNameForLabel"))
    end)

    it("reports unknown photos instead of claiming a silent success", function()
        local p1 = helper.fakePhoto({ id = "1", path = "/a.jpg", colorNameForLabel = "none" })
        local catalog, Handler = setup({ photos = { p1 } })

        local r = Handler.setColorLabel({ photo_ids = { "1", "missing" }, color_label = "red" })

        assert.are.equal(1, r.data.updated)
        assert.are.same({ "missing" }, r.not_found)
        assert.is_false(catalog.getQueriedInsideWriteAccess())
    end)
end)

describe("HandlerOrganization.setKeywords", function()
    it("answers unknown, naming the keywords it created, when the catalog stays busy before tagging", function()
        local p1 = helper.fakePhoto({ id = "1", path = "/a.jpg", keywords = {} })
        local _, Handler =
            setup({ photos = { p1 }, writeAccessAborts = function(name) return name == "Set Keywords" end })

        assert.are.same(
            { "unknown", helper.catalogBusy("Set Keywords") .. "; written before this stopped: Create Keywords" },
            {
                helper.outcomeOf(
                    function(context)
                        Handler.setKeywords({ photo_ids = { "1" }, add_keywords = { "Places|Paris" } }, context)
                    end
                ),
            }
        )
    end)

    it("answers unknown, naming the level it created, when the catalog stays busy before the next level", function()
        local p1 = helper.fakePhoto({ id = "1", path = "/a.jpg", keywords = {} })
        local createGates = 0
        local catalog, Handler = setup({
            photos = { p1 },
            writeAccessAborts = function(name)
                if name ~= "Create Keywords" then return false end
                createGates = createGates + 1
                return createGates == 2
            end,
        })

        assert.are.same(
            { "unknown", helper.catalogBusy("Create Keywords") .. "; written before this stopped: Create Keywords" },
            {
                helper.outcomeOf(
                    function(context) Handler.setKeywords({ photo_ids = { "1" }, add_keywords = { "A|B" } }, context) end
                ),
            }
        )
        assert.are.equal(1, #catalog.getCreatedKeywords())
    end)

    it("reports unknown ids", function()
        local p1 = helper.fakePhoto({ id = "1", path = "/a.jpg" })
        local _, Handler = setup({ photos = { p1 } })
        local r = Handler.setKeywords({ photo_ids = { "1", "999" }, add_keywords = { "summer" } })
        assert.are.equal(1, r.data.updated)
        assert.are.same({ "999" }, r.not_found)
    end)

    it("creates no keyword when no photo matched", function()
        local catalog, Handler = setup({ photos = {} })
        local create = catalog.createKeyword
        local created = 0
        catalog.createKeyword = function(...)
            created = created + 1
            return create(...)
        end
        local r = Handler.setKeywords({ photo_ids = { "999" }, add_keywords = { "summer" } })
        assert.is_nil(r.data)
        assert.are.same({ "999" }, r.not_found)
        assert.are.equal(0, created)
    end)

    it("resolves photos OUTSIDE the write-access gate", function()
        local p1 = helper.fakePhoto({ id = "1", path = "/a.jpg", keywords = {} })
        local catalog, Handler = setup({ photos = { p1 } })

        Handler.setKeywords({ photo_ids = { "1" }, add_keywords = { "summer" } })

        assert.is_false(catalog.getQueriedInsideWriteAccess())
    end)

    it("adds keywords to the photo via createKeyword", function()
        local p1 = helper.fakePhoto({ id = "1", path = "/a.jpg", keywords = {} })
        local catalog, Handler = setup({ photos = { p1 } })

        local r = Handler.setKeywords({ photo_ids = { "1" }, add_keywords = { "summer", "beach" } })

        assert.are.equal(1, r.data.updated)
        assert.are.equal(2, #catalog.getCreatedKeywords())
    end)

    it("creates duplicate add keywords once", function()
        local p1 = helper.fakePhoto({ id = "1", path = "/a.jpg", keywords = {} })
        local catalog, Handler = setup({ photos = { p1 } })

        Handler.setKeywords({ photo_ids = { "1" }, add_keywords = { "summer", "summer" } })

        assert.are.equal(1, #catalog.getCreatedKeywords())
    end)

    -- Catalog tree used by the hierarchy specs:
    --   Places > Europe > Paris
    --   Orientation > portrait
    --   Type > portrait
    --   summer
    local function tree()
        local places = helper.fakeKeyword("Places")
        local europe = helper.fakeKeyword("Europe", { parent = places })
        local paris = helper.fakeKeyword("Paris", { parent = europe })
        local orientation = helper.fakeKeyword("Orientation")
        local orientationPortrait = helper.fakeKeyword("portrait", { parent = orientation })
        local kind = helper.fakeKeyword("Type")
        local typePortrait = helper.fakeKeyword("portrait", { parent = kind })
        local summer = helper.fakeKeyword("summer")
        return {
            top = { places, orientation, kind, summer },
            places = places,
            europe = europe,
            paris = paris,
            orientationPortrait = orientationPortrait,
            typePortrait = typePortrait,
            summer = summer,
        }
    end

    local function added(photo) return photo:getRawMetadata("__addedKeywords") or {} end

    local function removed(photo) return photo:getRawMetadata("__removedKeywords") or {} end

    it("adds an existing keyword addressed by its hierarchy path", function()
        local t = tree()
        local p1 = helper.fakePhoto({ id = "1", path = "/a.jpg", keywords = {} })
        local catalog, Handler = setup({ photos = { p1 }, keywords = t.top })

        local r = Handler.setKeywords({ photo_ids = { "1" }, add_keywords = { "Places|Europe|Paris" } })

        assert.are.equal(1, r.data.updated)
        assert.are.same({ t.paris }, added(p1))
        assert.are.equal(0, #catalog.getCreatedKeywords())
    end)

    it("tells same-named keywords apart by path", function()
        local t = tree()
        local p1 = helper.fakePhoto({ id = "1", path = "/a.jpg", keywords = {} })
        local _, Handler = setup({ photos = { p1 }, keywords = t.top })

        Handler.setKeywords({ photo_ids = { "1" }, add_keywords = { "Type|portrait" } })

        assert.are.same({ t.typePortrait }, added(p1))
    end)

    it("ignores spaces around the path separator", function()
        local t = tree()
        local p1 = helper.fakePhoto({ id = "1", path = "/a.jpg", keywords = {} })
        local _, Handler = setup({ photos = { p1 }, keywords = t.top })

        Handler.setKeywords({ photo_ids = { "1" }, add_keywords = { "Places | Europe | Paris" } })

        assert.are.same({ t.paris }, added(p1))
    end)

    it("creates only the missing levels of a path, under the existing parent", function()
        local t = tree()
        local p1 = helper.fakePhoto({ id = "1", path = "/a.jpg", keywords = {} })
        local catalog, Handler = setup({ photos = { p1 }, keywords = t.top })

        Handler.setKeywords({ photo_ids = { "1" }, add_keywords = { "Places|Europe|Rome|Trastevere" } })

        local created = catalog.getCreatedKeywords()
        assert.are.equal(2, #created)
        assert.are.equal("Rome", created[1]:getName())
        assert.are.equal(t.europe, created[1]:getParent())
        assert.are.equal("Trastevere", created[2]:getName())
        assert.are.equal(created[1], created[2]:getParent())
        assert.are.same({ created[2] }, added(p1))
    end)

    it("creates a shared new parent once for several paths", function()
        local p1 = helper.fakePhoto({ id = "1", path = "/a.jpg", keywords = {} })
        local catalog, Handler = setup({ photos = { p1 } })

        Handler.setKeywords({ photo_ids = { "1" }, add_keywords = { "Animals|cat", "Animals|dog" } })

        local created = catalog.getCreatedKeywords()
        assert.are.equal(3, #created)
        assert.are.equal("Animals", created[1]:getName())
        assert.are.equal(created[1], created[2]:getParent())
        assert.are.equal(created[1], created[3]:getParent())
    end)

    it("creates each new level in its own write transaction", function()
        local p1 = helper.fakePhoto({ id = "1", path = "/a.jpg", keywords = {} })
        local catalog, Handler = setup({ photos = { p1 } })

        Handler.setKeywords({ photo_ids = { "1" }, add_keywords = { "A|B|C" } })

        -- One per level, then one for the photo.
        assert.are.equal(4, catalog.getWriteAccessCount())
        local created = catalog.getCreatedKeywords()
        assert.are.equal(3, #created)
        assert.are.same({ created[3] }, added(p1))
        assert.are.equal("A|B|C", KeywordTree.pathOf(created[3]))
    end)

    for _, order in ipairs({ { "Animals", "Animals|cat" }, { "Animals|cat", "Animals" } }) do
        it(
            "creates a new name once when given plain and as a path's first level: " .. table.concat(order, ", "),
            function()
                local p1 = helper.fakePhoto({ id = "1", path = "/a.jpg", keywords = {} })
                local catalog, Handler = setup({ photos = { p1 } })

                Handler.setKeywords({ photo_ids = { "1" }, add_keywords = order })

                local created = catalog.getCreatedKeywords()
                assert.are.equal(2, #created)
                local animals = catalog:getKeywords()
                assert.are.equal(1, #animals)
                assert.are.equal("Animals|cat", KeywordTree.pathOf(animals[1]:getChildren()[1]))
                assert.are.equal(2, #added(p1))
            end
        )
    end

    it("creates a name differing only in case once", function()
        local p1 = helper.fakePhoto({ id = "1", path = "/a.jpg", keywords = {} })
        local catalog, Handler = setup({ photos = { p1 } })

        Handler.setKeywords({ photo_ids = { "1" }, add_keywords = { "Summer", "summer", "A|b", "a|B" } })

        assert.are.equal(3, #catalog.getCreatedKeywords())
        assert.are.equal(2, #added(p1))
    end)

    it("matches existing keywords ignoring case", function()
        local t = tree()
        local p1 = helper.fakePhoto({ id = "1", path = "/a.jpg", keywords = {} })
        local catalog, Handler = setup({ photos = { p1 }, keywords = t.top })

        Handler.setKeywords({ photo_ids = { "1" }, add_keywords = { "places|EUROPE|paris", "SUMMER", "places|Rome" } })

        local created = catalog.getCreatedKeywords()
        assert.are.equal(1, #created)
        assert.are.equal(t.places, created[1]:getParent())
        assert.are.same({ t.paris, t.summer, created[1] }, added(p1))
    end)

    it("keeps the committed levels when the photo write fails", function()
        local p1 = helper.fakePhoto({ id = "1", path = "/a.jpg", keywords = {} })
        p1.addKeyword = function() error("write failed") end
        local catalog, Handler = setup({ photos = { p1 } })

        local class, message = helper.outcomeOf(
            function(context) Handler.setKeywords({ photo_ids = { "1" }, add_keywords = { "A|B" } }, context) end
        )
        assert.are.equal("unknown", class)
        assert.matches("write failed; written before this stopped: Create Keywords$", message)
        -- The levels were committed before the photo write; they stay, empty.
        assert.are.equal(2, #catalog.getCreatedKeywords())
    end)

    it("rejects a path with an empty level", function()
        local p1 = helper.fakePhoto({ id = "1", path = "/a.jpg", keywords = {} })
        local catalog, Handler = setup({ photos = { p1 } })

        assert.are.equal(
            "Invalid keyword path (empty level): Places||Paris",
            helper.failedOf(
                function() Handler.setKeywords({ photo_ids = { "1" }, add_keywords = { "Places||Paris" } }) end
            )
        )
        assert.are.equal(0, catalog.getWriteAccessCount())
    end)

    describe("with create_missing = false", function()
        it("adds existing keywords by path and by unambiguous name", function()
            local t = tree()
            local p1 = helper.fakePhoto({ id = "1", path = "/a.jpg", keywords = {} })
            local catalog, Handler = setup({ photos = { p1 }, keywords = t.top })

            Handler.setKeywords({
                photo_ids = { "1" },
                add_keywords = { "Places|Europe|Paris", "summer", "Europe" },
                create_missing = false,
            })

            assert.are.same({ t.paris, t.summer, t.europe }, added(p1))
            assert.are.equal(0, #catalog.getCreatedKeywords())
        end)

        it("matches paths and names ignoring case", function()
            local t = tree()
            local p1 = helper.fakePhoto({ id = "1", path = "/a.jpg", keywords = {} })
            local catalog, Handler = setup({ photos = { p1 }, keywords = t.top })

            Handler.setKeywords({
                photo_ids = { "1" },
                add_keywords = { "places|europe|PARIS", "Summer" },
                create_missing = false,
            })

            assert.are.same({ t.paris, t.summer }, added(p1))
            assert.are.equal(0, #catalog.getCreatedKeywords())
            assert.are.equal(1, catalog.getWriteAccessCount())
        end)

        it("set_keywords_refuses_an_ambiguous_name_with_the_one_text: lists the paths that share the name", function()
            local europe = helper.fakeKeyword("Europe")
            local places = helper.fakeKeyword("Places")
            helper.fakeKeyword("Europe", { parent = places })
            local p1 = helper.fakePhoto({ id = "1", path = "/a.jpg", keywords = {} })
            local catalog, Handler = setup({ photos = { p1 }, keywords = { europe, places } })

            assert.are.equal(
                "Keywords not resolved (create_missing is false): "
                    .. "Keyword is ambiguous, give its path: Europe (Europe, Places|Europe)",
                helper.failedOf(
                    function()
                        Handler.setKeywords({ photo_ids = { "1" }, add_keywords = { "Europe" }, create_missing = false })
                    end
                )
            )
            assert.are.equal(0, catalog.getWriteAccessCount())
        end)

        it("refuses a name that became ambiguous before the write with the one text", function()
            local europe = helper.fakeKeyword("Europe")
            local places = helper.fakeKeyword("Places")
            local p1 = helper.fakePhoto({ id = "1", path = "/a.jpg", keywords = {} })
            local catalog, Handler = setup({ photos = { p1 }, keywords = { europe, places } })
            local write = catalog.withWriteAccessDo
            catalog.withWriteAccessDo = function(...)
                helper.fakeKeyword("Europe", { parent = places })
                return write(...)
            end

            assert.are.equal(
                "Keyword is ambiguous, give its path: Europe (Europe, Places|Europe)",
                helper.failedOf(
                    function()
                        Handler.setKeywords({ photo_ids = { "1" }, add_keywords = { "Europe" }, create_missing = false })
                    end
                )
            )
            assert.are.same({}, added(p1))
        end)

        it("rejects unknown and ambiguous keywords without writing anything", function()
            local t = tree()
            local p1 = helper.fakePhoto({ id = "1", path = "/a.jpg", keywords = {} })
            local catalog, Handler = setup({ photos = { p1 }, keywords = t.top })

            assert.are.equal(
                "Keywords not resolved (create_missing is false): Keyword not found: Places|Asia; "
                    .. "Keyword not found: winter; "
                    .. "Keyword is ambiguous, give its path: portrait (Orientation|portrait, Type|portrait)",
                helper.failedOf(
                    function()
                        Handler.setKeywords({
                            photo_ids = { "1" },
                            add_keywords = { "summer", "Places|Asia", "winter", "portrait" },
                            create_missing = false,
                        })
                    end
                )
            )

            assert.are.equal(0, catalog.getWriteAccessCount())
            assert.are.equal(0, catalog.getQueryCount())
            assert.are.equal(0, #catalog.getCreatedKeywords())
            assert.are.same({}, added(p1))
        end)

        it("still allows removals", function()
            local t = tree()
            local p1 = helper.fakePhoto({ id = "1", path = "/a.jpg", keywords = { t.summer } })
            local _, Handler = setup({ photos = { p1 }, keywords = t.top })

            Handler.setKeywords({ photo_ids = { "1" }, remove_keywords = { "summer" }, create_missing = false })

            assert.are.same({ t.summer }, removed(p1))
        end)
    end)

    describe("keyword lookup", function()
        local function mostReads(reads)
            local most = 0
            for _, count in pairs(reads) do
                most = math.max(most, count)
            end
            return most
        end

        it("reads each top-level name a fixed number of times however many keywords a call adds", function()
            local top = {}
            for i = 1, 2000 do
                top[i] = helper.fakeKeyword(string.format("k%04d", i))
            end
            local reads = helper.countNameReads(top)
            local adds = {}
            for i = 1, 200 do
                adds[#adds + 1] = string.format("k%04d", 2000 - i)
                adds[#adds + 1] = string.format("K%04d|leaf", i)
            end
            local p1 = helper.fakePhoto({ id = "1", path = "/a.jpg", keywords = {} })
            local catalog, Handler = setup({ photos = { p1 }, keywords = top })

            Handler.setKeywords({ photo_ids = { "1" }, add_keywords = adds })

            assert.are.equal(400, #added(p1))
            assert.are.equal(200, #catalog.getCreatedKeywords())
            local most = mostReads(reads)
            assert.is_true(most <= 3, "a top-level name was read " .. most .. " times")
        end)

        local function bareNameTree(ambiguous)
            local top, all = {}, {}
            for i = 1, 50 do
                local parent = helper.fakeKeyword(string.format("p%02d", i))
                top[i] = parent
                all[#all + 1] = parent
                for j = 1, 20 do
                    all[#all + 1] = helper.fakeKeyword(string.format("n%02d%02d", i, j), { parent = parent })
                end
            end
            if ambiguous then all[#all + 1] = helper.fakeKeyword(ambiguous, { parent = top[50] }) end
            local reads = {}
            for _, kw in ipairs(all) do
                local getAttributes = kw.getAttributes
                reads[kw] = 0
                kw.getAttributes = function(self)
                    reads[kw] = reads[kw] + 1
                    return getAttributes(self)
                end
            end
            local names = {}
            for i = 1, 10 do
                names[i] = string.format("n%02d%02d", i * 5, i)
            end
            return top, reads, names
        end

        it("scans the tree once per gate for bare names when create_missing is false", function()
            local top, reads, names = bareNameTree()
            local p1 = helper.fakePhoto({ id = "1", path = "/a.jpg", keywords = {} })
            local _, Handler = setup({ photos = { p1 }, keywords = top })

            Handler.setKeywords({ photo_ids = { "1" }, add_keywords = names, create_missing = false })

            assert.are.equal(10, #added(p1))
            assert.are.equal(2, mostReads(reads))
        end)

        it("refuses an ambiguous bare name after one scan of the tree", function()
            local top, reads, names = bareNameTree("n0501")
            local p1 = helper.fakePhoto({ id = "1", path = "/a.jpg", keywords = {} })
            local catalog, Handler = setup({ photos = { p1 }, keywords = top })

            assert.are.equal(
                "Keywords not resolved (create_missing is false): "
                    .. "Keyword is ambiguous, give its path: n0501 (p05|n0501, p50|n0501)",
                helper.failedOf(
                    function()
                        Handler.setKeywords({ photo_ids = { "1" }, add_keywords = names, create_missing = false })
                    end
                )
            )
            assert.are.equal(0, catalog.getWriteAccessCount())
            assert.are.equal(1, mostReads(reads))
        end)

        it("refuses a bare name made ambiguous while the write gate waited", function()
            local top, _, names = bareNameTree()
            local p1 = helper.fakePhoto({ id = "1", path = "/a.jpg", keywords = {} })
            local _, Handler = setup({
                photos = { p1 },
                keywords = top,
                writeAccessAborts = function(action)
                    if action == "Set Keywords" then helper.fakeKeyword("n0501", { parent = top[50] }) end
                    return false
                end,
            })

            assert.are.equal(
                "Keyword is ambiguous, give its path: n0501 (p05|n0501, p50|n0501)",
                helper.failedOf(
                    function()
                        Handler.setKeywords({ photo_ids = { "1" }, add_keywords = names, create_missing = false })
                    end
                )
            )
            assert.are.same({}, added(p1))
        end)

        it("finds the keywords it creates, in that call and the next", function()
            local p1 = helper.fakePhoto({ id = "1", path = "/a.jpg", keywords = {} })
            local summer = helper.fakeKeyword("summer")
            local catalog, Handler = setup({ photos = { p1 }, keywords = { summer } })

            Handler.setKeywords({ photo_ids = { "1" }, add_keywords = { "summer", "new" } })
            Handler.setKeywords({ photo_ids = { "1" }, add_keywords = { "new" } })

            local created = catalog.getCreatedKeywords()
            assert.are.equal(1, #created)
            assert.are.same({ summer, created[1], created[1] }, added(p1))
        end)

        it("adds a keyword deleted and created again under the same name", function()
            local summer = helper.fakeKeyword("summer")
            local p1 = helper.fakePhoto({ id = "1", path = "/a.jpg", keywords = {} })
            local catalog, Handler = setup({ photos = { p1 }, keywords = { summer } })

            Handler.setKeywords({ photo_ids = { "1" }, add_keywords = { "summer" } })
            local recreated = helper.fakeKeyword("summer")
            catalog:getKeywords()[1] = recreated
            summer.getName = function() error("keyword deleted") end
            summer.getParent = function() error("keyword deleted") end
            Handler.setKeywords({ photo_ids = { "1" }, add_keywords = { "summer" } })

            assert.are.equal(0, #catalog.getCreatedKeywords())
            assert.are.equal(recreated, added(p1)[2])
        end)

        it("does not add a keyword renamed since an earlier call", function()
            local summer = helper.fakeKeyword("summer")
            local p1 = helper.fakePhoto({ id = "1", path = "/a.jpg", keywords = {} })
            local catalog, Handler = setup({ photos = { p1 }, keywords = { summer } })

            Handler.setKeywords({ photo_ids = { "1" }, add_keywords = { "summer" } })
            summer:setAttributes({ keywordName = "renamed" })
            Handler.setKeywords({ photo_ids = { "1" }, add_keywords = { "summer" } })

            local created = catalog.getCreatedKeywords()
            assert.are.equal(1, #created)
            assert.are.equal("summer", created[1]:getName())
            assert.are.same({ summer, created[1] }, added(p1))
        end)
    end)

    it("removes by path only the keyword at that place", function()
        local t = tree()
        local p1 = helper.fakePhoto({
            id = "1",
            path = "/a.jpg",
            keywords = { t.orientationPortrait, t.typePortrait, t.paris },
        })
        local _, Handler = setup({ photos = { p1 }, keywords = t.top })

        Handler.setKeywords({ photo_ids = { "1" }, remove_keywords = { "Type|portrait" } })

        assert.are.same({ t.typePortrait }, removed(p1))
    end)

    for _, names in ipairs({ { "heron" }, { "HERON" }, { "Heron", "heron" } }) do
        it("removes every matching plain name once for " .. table.concat(names, ", "), function()
            local upper = helper.fakeKeyword("Heron")
            local lower = helper.fakeKeyword("heron", { parent = helper.fakeKeyword("Birds") })
            local p1 = helper.fakePhoto({ id = "1", keywords = { upper, lower, helper.fakeKeyword("Egret") } })
            local _, Handler = setup({ photos = { p1 } })

            local result = Handler.setKeywords({ photo_ids = { "1" }, remove_keywords = names })

            assert.are.same({ upper, lower }, removed(p1))
            assert.are.same({ updated = 1 }, result.data)
        end)
    end

    it("trims plain names and rejects a blank one", function()
        local p1 = helper.fakePhoto({ id = "1", path = "/a.jpg", keywords = {} })
        local catalog, Handler = setup({ photos = { p1 } })

        Handler.setKeywords({ photo_ids = { "1" }, add_keywords = { " summer ", "summer" } })

        local created = catalog.getCreatedKeywords()
        assert.are.equal(1, #created)
        assert.are.equal("summer", created[1]:getName())
        assert.are.same({ created[1] }, added(p1))
        assert.are.equal(
            "Invalid keyword (empty): '  '",
            helper.failedOf(function() Handler.setKeywords({ photo_ids = { "1" }, add_keywords = { "  " } }) end)
        )
    end)

    it("removes by path ignoring case", function()
        local t = tree()
        local p1 = helper.fakePhoto({ id = "1", path = "/a.jpg", keywords = { t.orientationPortrait, t.typePortrait } })
        local _, Handler = setup({ photos = { p1 }, keywords = t.top })

        Handler.setKeywords({ photo_ids = { "1" }, remove_keywords = { "type|PORTRAIT" } })

        assert.are.same({ t.typePortrait }, removed(p1))
    end)

    it("removes by plain name every keyword so named", function()
        local t = tree()
        local p1 = helper.fakePhoto({
            id = "1",
            path = "/a.jpg",
            keywords = { t.orientationPortrait, t.typePortrait, t.paris },
        })
        local _, Handler = setup({ photos = { p1 }, keywords = t.top })

        Handler.setKeywords({ photo_ids = { "1" }, remove_keywords = { "portrait" } })

        assert.are.same({ t.orientationPortrait, t.typePortrait }, removed(p1))
    end)
end)

describe("HandlerOrganization.removeKeywordSubtree", function()
    local function fixture()
        local parent = helper.fakeKeyword("AI Keywords")
        local beach = helper.fakeKeyword("Beach", { parent = parent })
        local sea = helper.fakeKeyword("Sea", { parent = parent })
        local wave = helper.fakeKeyword("Wave", { parent = sea })
        local outside = helper.fakeKeyword("Beach")
        local places = helper.fakeKeyword("Places")
        local paris = helper.fakeKeyword("Paris", { parent = places })
        local photo = helper.fakePhoto({ id = "1", keywords = { parent, beach, wave, outside, paris } })
        local other = helper.fakePhoto({ id = "2", keywords = { wave } })
        local function detach(self, keyword)
            local remaining = {}
            for _, existing in ipairs(self:getRawMetadata("keywords")) do
                if existing ~= keyword then remaining[#remaining + 1] = existing end
            end
            self:setRawMetadata("keywords", remaining)
        end
        photo.removeKeyword = detach
        other.removeKeyword = detach
        local catalog, Handler = setup({ photos = { photo, other }, keywords = { parent, outside, places } })
        parent.getPhotos = function()
            catalog:getTargetPhotos()
            assert.is_false(catalog.isInsideReadAccess())
            assert.is_false(catalog.getQueriedInsideWriteAccess())
            return { photo }
        end
        beach.getPhotos = parent.getPhotos
        sea.getPhotos = function() return {} end
        wave.getPhotos = function()
            catalog:getTargetPhotos()
            assert.is_false(catalog.isInsideReadAccess())
            return { photo, other }
        end
        return catalog, Handler, photo, other, parent, outside, paris
    end

    it("detaches parent and descendants case-insensitively while preserving unrelated names and nodes", function()
        local catalog, Handler, photo, other, parent, outside, paris = fixture()

        local result = Handler.removeKeywordSubtree({ parent = "ai keywords", photo_ids = { "1", "1", "missing" } })

        assert.are.same({ outside, paris }, photo:getRawMetadata("keywords"))
        assert.are.equal(1, #other:getRawMetadata("keywords"))
        assert.are.equal(1, result.data.updated)
        assert.are.equal(3, result.data.removed)
        assert.are.same({ "missing" }, result.not_found)
        assert.are.equal(parent, KeywordTree.resolve(catalog, { "AI Keywords" }))
        assert.is_not_nil(KeywordTree.resolve(catalog, { "AI Keywords", "Sea", "Wave" }))
        assert.is_false(catalog.getQueriedInsideReadAccess())
        assert.is_false(catalog.getQueriedInsideWriteAccess())
    end)

    it("explicitly removes catalog-wide assignments and reports a repeated call as unchanged", function()
        local _, Handler, photo, other, _, outside, paris = fixture()

        local result = Handler.removeKeywordSubtree({ parent = "AI Keywords", catalog_wide = true })
        local repeated = Handler.removeKeywordSubtree({ parent = "AI Keywords", catalog_wide = true })

        assert.are.same({ outside, paris }, photo:getRawMetadata("keywords"))
        assert.are.same({}, other:getRawMetadata("keywords"))
        assert.are.equal(2, result.data.updated)
        assert.are.equal(4, result.data.removed)
        assert.are.equal(0, repeated.data.updated)
        assert.are.equal(0, repeated.data.removed)
    end)

    it("rejects unknown parents before changing photos", function()
        local _, Handler, photo = fixture()

        assert.are.equal(
            "Keyword parent not found: Unknown|Parent",
            helper.failedOf(
                function() Handler.removeKeywordSubtree({ parent = "Unknown|Parent", photo_ids = { "1" } }) end
            )
        )

        assert.are.equal(5, #photo:getRawMetadata("keywords"))
    end)

    it("refuses a malformed path without changes", function()
        local _, Handler, photo = fixture()

        assert.are.equal(
            "Invalid keyword path (empty level): AI Keywords||Sea",
            helper.failedOf(
                function() Handler.removeKeywordSubtree({ parent = "AI Keywords||Sea", photo_ids = { "1" } }) end
            )
        )

        assert.are.equal(5, #photo:getRawMetadata("keywords"))
    end)
end)

describe("HandlerOrganization writes when no photo_id is known", function()
    for _, case in ipairs({
        { "setRatingAndFlag", { rating = 2 } },
        { "setColorLabel", { color_label = "red" } },
        { "setKeywords", { add_keywords = { "summer" } } },
    }) do
        it(case[1] .. " answers with not_found and no data, writing nothing", function()
            local catalog, Handler = setup({ photos = {} })
            local args = case[2]
            args.photo_ids = { "404", "/gone.jpg" }
            local reply = Handler[case[1]](args)
            assert.is_nil(reply.data)
            assert.are.same({ "404", "/gone.jpg" }, reply.not_found)
            assert.are.equal(0, catalog.getWriteAccessCount())
        end)
    end
end)

describe("HandlerOrganization.setRatingAndFlag reason", function()
    local function withPluginProperties(catalog, photos)
        _G._PLUGIN = { id = "io.github.fadeddexofan.lightroomagent" }
        local stored, gates = {}, {}
        for _, photo in ipairs(photos) do
            stored[photo] = {}
            photo.setPropertyForPlugin = function(self, plugin, field, value)
                assert.are.equal(_PLUGIN, plugin)
                gates[#gates + 1] = catalog.getWriteAccessCount()
                stored[self][field] = value
            end
        end
        catalog.batchGetPropertyForPlugin = function(_, _, plugin)
            assert.are.equal(_PLUGIN, plugin)
            return stored
        end
        package.loaded["catalog/HandlerAiMetadata"] = nil
        return stored, gates, require "catalog/HandlerAiMetadata"
    end

    it("writes the flag, the rating and the reason in one gate and get_ai_metadata reads the reason", function()
        local p1 = helper.fakePhoto({ id = "1", rating = 1, pickStatus = 0 })
        local p2 = helper.fakePhoto({ id = "2", rating = 2, pickStatus = 0 })
        local catalog, Handler = setup({ photos = { p1, p2 } })
        local stored, gates, AiMetadata = withPluginProperties(catalog, { p1, p2 })

        local result = Handler.setRatingAndFlag({
            photo_ids = { "1", "2", "missing" },
            rating = 4,
            flag = "reject",
            reason = "eye out of focus",
        })

        assert.are.same({ data = { updated = 2 }, not_found = { "missing" } }, result)
        assert.are.equal(1, catalog.getWriteAccessCount())
        assert.are.same({ 1, 1 }, gates)
        for _, photo in ipairs({ p1, p2 }) do
            assert.are.equal(4, photo:getRawMetadata("rating"))
            assert.are.equal(-1, photo:getRawMetadata("pickStatus"))
        end
        local read = AiMetadata.getAiMetadata({ photo_ids = { "1", "2" } })
        assert.are.same({
            { photo_id = "1", reason = "eye out of focus" },
            { photo_id = "2", reason = "eye out of focus" },
        }, read.data.photos)
        assert.is_nil(stored[p1].aiScore)
    end)

    it("clears the reason with an empty string and leaves it alone when omitted", function()
        local photo = helper.fakePhoto({ id = "1", pickStatus = 0 })
        local catalog, Handler = setup({ photos = { photo } })
        local stored = withPluginProperties(catalog, { photo })

        Handler.setRatingAndFlag({ photo_ids = { "1" }, flag = "pick", reason = "sharp eye" })
        assert.are.equal("sharp eye", stored[photo].aiReason)
        Handler.setRatingAndFlag({ photo_ids = { "1" }, rating = 3 })
        assert.are.equal("sharp eye", stored[photo].aiReason)
        Handler.setRatingAndFlag({ photo_ids = { "1" }, flag = "none", reason = "" })
        assert.is_nil(stored[photo].aiReason)
        assert.are.equal(0, photo:getRawMetadata("pickStatus"))
    end)
end)
