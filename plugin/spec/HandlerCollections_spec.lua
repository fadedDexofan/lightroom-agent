local helper = require "spec_helper"

local function setup(opts)
    opts = opts or {}
    local catalog = helper.fakeCatalog(opts)
    helper.installImport({
        LrApplication = { activeCatalog = function() return catalog end },
        LrLogger = helper.defaultLrLogger(),
    })
    package.loaded["catalog/HandlerCollections"] = nil
    return catalog, require "catalog/HandlerCollections"
end

describe("HandlerCollections.listCollections", function()
    it("lists top-level collections", function()
        local _, Handler = setup({
            collections = {
                helper.fakeCollection("Trip", { 1, 2, 3 }),
                helper.fakeCollection("Family", { 1 }),
            },
        })
        local r = Handler.listCollections({})
        assert.are.equal(2, r.count)
        assert.are.equal("Trip", r.collections[1].name)
        assert.are.equal(3, r.collections[1].photo_count)
        assert.is_false(r.has_more)
    end)

    for _, case in ipairs(helper.pageCases()) do
        it("pages_by_limit_and_offset: list_collections, " .. case.name, function()
            local cols = {}
            for i = 1, 150 do
                table.insert(cols, helper.fakeCollection("c" .. i, {}))
            end
            local _, Handler = setup({ collections = cols })

            assert.are.same(
                case.page,
                helper.pageOf(
                    Handler.listCollections(case.args),
                    "collections",
                    function(row) return tonumber(row.name:sub(2)) end
                )
            )
        end)
    end

    it("reads members of the returned page only, outside the read gate", function()
        local cols = {}
        local reads = {}
        local catalog
        for i = 1, 10 do
            local coll = helper.fakeCollection("c" .. i, { i }, { smart = i % 2 == 0 })
            coll.getPhotos = function()
                table.insert(reads, { name = "c" .. i, gated = catalog:isInsideReadAccess() })
                return { i }
            end
            table.insert(cols, coll)
        end
        local Handler
        catalog, Handler = setup({ collections = cols })

        local r = Handler.listCollections({ limit = 2, offset = 4 })

        assert.are.equal(10, r.count)
        assert.are.same({ { name = "c5", gated = false }, { name = "c6", gated = false } }, reads)
        assert.are.same({ name = "c6", is_smart = true, photo_count = 1 }, r.collections[2])
    end)

    it("descends into collection sets and prefixes names", function()
        local nested = helper.fakeCollection("Inside", {})
        local outerSet = {
            getName = function() return "Outer" end,
            getChildCollections = function() return { nested } end,
            getChildCollectionSets = function() return {} end,
        }
        local _, Handler = setup({ collectionSets = { outerSet } })
        local r = Handler.listCollections({})
        assert.are.equal(1, r.count)
        assert.are.equal("Outer / Inside", r.collections[1].name)
        assert.is_nil(r.collections[1].parent)
    end)
end)

describe("HandlerCollections.createCollection", function()
    it("fails when the catalog stays busy, and answers unknown once it created sets", function()
        local catalog, Handler = setup({ writeAccessAborts = function() return true end })
        assert.are.same(
            { "failed", helper.catalogBusy("Create Collection") },
            { helper.outcomeOf(function(context) Handler.createCollection({ name = "Album" }, context) end) }
        )
        assert.are.same({}, catalog.getCreatedCollections())

        catalog, Handler = setup({ writeAccessAborts = function(name) return name == "Create Collection Sets" end })
        assert.are.same({ "failed", helper.catalogBusy("Create Collection Sets") }, {
            helper.outcomeOf(
                function(context) Handler.createCollection({ name = "City", parent = "Trips / 2026" }, context) end
            ),
        })
        assert.are.same({}, catalog.getCreatedCollectionSets())
        assert.are.same({}, catalog.getCreatedCollections())

        catalog, Handler = setup({ writeAccessAborts = function(name) return name == "Create Collection" end })
        assert.are.same({
            "unknown",
            helper.catalogBusy("Create Collection") .. "; written before this stopped: Create Collection Sets",
        }, {
            helper.outcomeOf(
                function(context) Handler.createCollection({ name = "City", parent = "Trips / 2026" }, context) end
            ),
        })
        assert.are.equal(2, #catalog.getCreatedCollectionSets())
    end)

    it("creates a collection with the given name", function()
        local catalog, Handler = setup({})
        local r = Handler.createCollection({ name = "New Album" })
        assert.is_nil(r.message)
        local created = catalog.getCreatedCollections()
        assert.are.equal(1, #created)
        assert.are.equal("New Album", created[1].getName())
    end)

    it("rejects a duplicate name that would make lookup ambiguous", function()
        local existing = helper.fakeCollection("Album", {})
        local catalog, Handler = setup({ collections = { existing } })

        assert.are.equal(
            "Collection already exists: Album",
            helper.failedOf(function() Handler.createCollection({ name = "Album" }) end)
        )
        assert.is_nil(catalog.getCreatedCollections()[1])
    end)

    it("creates a top-level collection when parent is omitted", function()
        local catalog, Handler = setup({})
        local r = Handler.createCollection({ name = "Album" })
        assert.are.equal("Album", r.path)
        assert.are.equal(0, #catalog.getCreatedCollectionSets())
        assert.are.equal(1, #catalog.getChildCollections())
    end)

    it("creates missing collection sets along a parent path", function()
        local catalog, Handler = setup({})

        local r = Handler.createCollection({ name = "City", parent = "Trips / 2026 / Coast" })

        assert.are.equal("Trips / 2026 / Coast / City", r.path)
        assert.are.equal(3, #catalog.getCreatedCollectionSets())
        assert.are.equal(0, #catalog.getChildCollections())
        local listed = Handler.listCollections({})
        assert.are.equal(1, listed.count)
        assert.are.equal("Trips / 2026 / Coast / City", listed.collections[1].name)
        assert.is_nil(listed.collections[1].parent)
    end)

    it("reuses existing collection sets instead of duplicating them", function()
        local trips = helper.fakeCollectionSet("Trips")
        local year = helper.fakeCollectionSet("2026", { parent = trips })
        local catalog, Handler = setup({ collectionSets = { trips } })

        Handler.createCollection({ name = "One", parent = "Trips / 2026" })
        Handler.createCollection({ name = "Two", parent = "Trips / 2026" })

        assert.are.equal(0, #catalog.getCreatedCollectionSets())
        assert.are.equal(1, #catalog.getChildCollectionSets())
        assert.are.equal(1, #trips.getChildCollectionSets())
        assert.are.equal(2, #year.getChildCollections())
    end)

    it("rejects a duplicate name within the same set", function()
        local trips = helper.fakeCollectionSet("Trips", { collections = { helper.fakeCollection("City", {}) } })
        local catalog, Handler = setup({ collectionSets = { trips } })

        assert.are.equal(
            "Collection already exists: Trips / City",
            helper.failedOf(function() Handler.createCollection({ name = "City", parent = "Trips" }) end)
        )
        assert.are.equal(0, #catalog.getCreatedCollections())
    end)

    it("allows the same name in different sets", function()
        local catalog, Handler = setup({ collections = { helper.fakeCollection("City", {}) } })

        Handler.createCollection({ name = "City", parent = "A" })
        Handler.createCollection({ name = "City", parent = "B" })

        assert.are.equal(2, #catalog.getCreatedCollections())
        local names = {}
        for _, c in ipairs(Handler.listCollections({}).collections) do
            table.insert(names, c.name)
        end
        assert.are.same({ "City", "A / City", "B / City" }, names)
    end)

    it("rejects a parent path with an empty set name", function()
        local catalog, Handler = setup({})
        for _, parent in ipairs({ "Trips /  / City", " / Trips", "Trips / " }) do
            assert.are.equal(
                "parent contains an empty collection set name: " .. parent,
                helper.failedOf(function() Handler.createCollection({ name = "X", parent = parent }) end)
            )
        end
        assert.are.equal(0, #catalog.getCreatedCollectionSets())
        assert.are.equal(0, #catalog.getCreatedCollections())
    end)

    it("rejects an empty parent set name", function()
        local catalog, Handler = setup({})
        for _, parent in ipairs({ "", "   " }) do
            assert.are.equal(
                "parent contains an empty collection set name: " .. parent,
                helper.failedOf(function() Handler.createCollection({ name = "X", parent = parent }) end)
            )
        end
        assert.are.equal(0, #catalog.getCreatedCollections())
    end)

    it("rejects a set name left over from a malformed separator", function()
        local catalog, Handler = setup({})
        local cases = {
            { "Trips /", "Trips /" },
            { "Trips / /City", "/City" },
            { "Trips/ ", "Trips/ " },
            { "Trips /  City", " City" },
        }
        for _, case in ipairs(cases) do
            assert.are.equal(
                string.format(
                    "parent has a malformed collection set name '%s'; separate sets with ' / ': %s",
                    case[2],
                    case[1]
                ),
                helper.failedOf(function() Handler.createCollection({ name = "X", parent = case[1] }) end)
            )
        end
        assert.are.equal(0, #catalog.getCreatedCollectionSets())
        assert.are.equal(0, #catalog.getCreatedCollections())
    end)

    it("keeps slashes inside a set name", function()
        local _, Handler = setup({})
        local r = Handler.createCollection({ name = "X", parent = "AC/DC" })
        assert.are.equal("AC/DC / X", r.path)
    end)

    it("reuses an existing set whose name differs only in case", function()
        local trips = helper.fakeCollectionSet("Trips")
        local catalog, Handler = setup({ collectionSets = { trips } })

        local r = Handler.createCollection({ name = "City", parent = "trips / 2026" })

        assert.are.equal("Trips / 2026 / City", r.path)
        assert.are.equal(1, #catalog.getCreatedCollectionSets())
        assert.are.equal(1, #catalog.getChildCollectionSets())
        assert.are.equal(1, #trips.getChildCollectionSets())
    end)

    it("rejects a duplicate that differs only in case", function()
        local trips = helper.fakeCollectionSet("Trips", { collections = { helper.fakeCollection("City", {}) } })
        local catalog, Handler =
            setup({ collections = { helper.fakeCollection("Album", {}) }, collectionSets = { trips } })

        assert.are.equal(
            "Collection already exists: Trips / city",
            helper.failedOf(function() Handler.createCollection({ name = "city", parent = "Trips" }) end)
        )
        assert.are.equal(
            "Collection already exists: ALBUM",
            helper.failedOf(function() Handler.createCollection({ name = "ALBUM" }) end)
        )
        assert.are.equal(0, #catalog.getCreatedCollections())
    end)

    it("rejects a collection named like a sibling set instead of reporting success", function()
        local inner = helper.fakeCollectionSet("Inner")
        local outer = helper.fakeCollectionSet("Outer", { sets = { inner } })
        local catalog, Handler = setup({ collectionSets = { outer } })

        assert.are.equal(
            "A collection set named 'Inner' already exists in Outer",
            helper.failedOf(function() Handler.createCollection({ name = "inner", parent = "Outer" }) end)
        )
        assert.are.equal(
            "A collection set named 'Outer' already exists at the top level",
            helper.failedOf(function() Handler.createCollection({ name = "Outer" }) end)
        )
        assert.are.equal(0, #catalog.getCreatedCollections())
    end)

    it("rejects a parent level that is a collection", function()
        local catalog, Handler = setup({ collections = { helper.fakeCollection("Album", {}) } })

        assert.are.equal(
            "parent 'album' names a collection, not a collection set",
            helper.failedOf(function() Handler.createCollection({ name = "X", parent = "album / 2026" }) end)
        )
        assert.are.equal(0, #catalog.getCreatedCollectionSets())
        assert.are.equal(0, #catalog.getCreatedCollections())
    end)

    it("answers unknown naming what it wrote when Lightroom returns no collection", function()
        local catalog, Handler = setup({})
        catalog.createCollection = function() return nil end

        assert.are.same({
            "unknown",
            "Lightroom did not create collection: Trips / X; written before this stopped:" .. " Create Collection Sets",
        }, {
            helper.outcomeOf(function(context) Handler.createCollection({ name = "X", parent = "Trips" }, context) end),
        })
    end)

    it("rolls back the new sets when Lightroom returns no set", function()
        local catalog, Handler = setup({})
        local create = catalog.createCollectionSet
        catalog.createCollectionSet = function(self, name, parent, canReturnPrior)
            if name == "2026" then return nil end
            return create(self, name, parent, canReturnPrior)
        end

        assert.are.equal(
            "Lightroom did not create collection set: 2026",
            helper.failedOf(function() Handler.createCollection({ name = "X", parent = "Trips / 2026" }) end)
        )
        assert.are.equal(0, #catalog.getChildCollectionSets())
        assert.are.equal(0, #catalog.getCreatedCollections())
    end)

    -- Lightroom raises "Can't get collection information after creating
    -- collection inside the same withWriteAccessDo function" when a new set is
    -- read in the transaction that created it, so the handler needs separate
    -- gates. The fake raises the same error.
    it("does not read a new collection set in the gate that created it", function()
        local catalog, Handler = setup({})

        Handler.createCollection({ name = "City", parent = "Trips / 2026" })

        assert.are.equal(2, catalog.getWriteAccessCount())
        local naive = setup({})
        assert.has_error(
            function()
                naive:withWriteAccessDo("Single gate", function()
                    local set = naive:createCollectionSet("Trips", nil, true)
                    set:getChildCollections()
                end)
            end,
            "Can't get collection information after creating collection"
                .. " inside the same withWriteAccessDo function"
        )
    end)
end)

describe("HandlerCollections.createSmartCollection", function()
    it("saves the same intersecting search description as searchPhotos", function()
        local catalog, Handler = setup()
        local args = {
            name = "Review",
            rating = 5,
            edited = false,
            focal_length = 35,
            camera = "Test",
            keywords = { "Trip" },
            start_date = "2026-01-01",
        }
        local r = Handler.createSmartCollection(args)
        local created = catalog:getCreatedCollections()[1]
        assert.are.equal("Review", r.path)
        assert.is_nil(r.message)
        assert.is_true(created:isSmartCollection())
        assert.are.same(require("catalog/HandlerSearch").buildSearchDesc(args), created:getSearchDescription())
        assert.is_true(Handler.listCollections({}).collections[1].is_smart)
    end)

    it("makes the smart collection readable only after its creating gate returns", function()
        local catalog = helper.fakeCatalog()
        local created
        catalog:withWriteAccessDo("Create", function()
            created = catalog:createSmartCollection(
                "Review",
                { combine = "intersect", { criteria = "rating", operation = "==", value = 5 } },
                nil,
                false
            )
            assert.has_error(
                function() created:getName() end,
                "Smart collection is unavailable until its write gate returns"
            )
        end)
        assert.are.equal("Review", created:getName())
    end)

    it("creates missing parent sets while reusing existing sets", function()
        local trips = helper.fakeCollectionSet("Trips")
        local catalog, Handler = setup({ collectionSets = { trips } })
        local r = Handler.createSmartCollection({ name = "Review", parent = "Trips / 2026", rating = 5 })
        assert.are.equal("Trips / 2026 / Review", r.path)
        assert.are.equal(1, #catalog:getCreatedCollectionSets())
        assert.is_true(trips:getChildCollectionSets()[1]:getChildCollections()[1]:isSmartCollection())
    end)

    it("rejects a duplicate name without creating anything", function()
        local catalog, Handler = setup({ collections = { helper.fakeCollection("Review") } })
        assert.are.equal(
            "Collection already exists: review",
            helper.failedOf(function() Handler.createSmartCollection({ name = "review", rating = 5 }) end)
        )
        assert.are.equal(0, #catalog:getCreatedCollections())
        assert.are.equal(0, #catalog:getCreatedCollectionSets())
    end)

    it("accepts false and zero valued filters", function()
        local catalog, Handler = setup()
        Handler.createSmartCollection({ name = "Unedited", edited = false })
        Handler.createSmartCollection({ name = "Unrated", rating = 0 })
        assert.are.equal(2, #catalog:getCreatedCollections())
    end)

    it("reports an SDK creation failure as failed, since its gate rolls back", function()
        local _, Handler = setup()
        local catalog = import("LrApplication").activeCatalog()
        catalog.createSmartCollection = function() return nil end
        assert.are.equal(
            "Lightroom did not create collection: Review",
            helper.failedOf(function() Handler.createSmartCollection({ name = "Review", rating = 5 }) end)
        )
    end)
end)

describe("HandlerCollections.addToCollection", function()
    it("refuses a smart collection before resolving or adding photos", function()
        local p1 = helper.fakePhoto({ id = "1", path = "/a.jpg" })
        local smart = helper.fakeCollection("Five Stars", {}, { smart = true })
        local catalog, Handler = setup({ photos = { p1 }, collections = { smart } })

        assert.are.equal(
            "Cannot add or remove photos in a smart collection: Five Stars",
            helper.failedOf(
                function() Handler.addToCollection({ collection_name = "Five Stars", photo_ids = { "1" } }) end
            )
        )
        assert.are.equal(0, catalog.getQueryCount())
        assert.are.same({}, smart.getAddedPhotos())
    end)

    it("resolves photos OUTSIDE the write-access gate", function()
        local p1 = helper.fakePhoto({ id = "1", path = "/a.jpg" })
        local target = helper.fakeCollection("Target", {})
        local catalog, Handler = setup({ photos = { p1 }, collections = { target } })

        Handler.addToCollection({ collection_name = "Target", photo_ids = { "1" } })

        assert.is_false(catalog.getQueriedInsideWriteAccess())
    end)

    it("adds matching photos to the named collection", function()
        local p1 = helper.fakePhoto({ id = "1", path = "/a.jpg" })
        local p2 = helper.fakePhoto({ id = "2", path = "/b.jpg" })
        local target = helper.fakeCollection("Target", {})
        local _, Handler = setup({ photos = { p1, p2 }, collections = { target } })

        local r = Handler.addToCollection({
            collection_name = "Target",
            photo_ids = { "1", "2" },
        })

        assert.are.equal(2, r.data.added)
        assert.are.equal(2, #target.getAddedPhotos())
    end)

    it("counts only photos that were not members as added and lists the members it skipped", function()
        local p1 = helper.fakePhoto({ id = "1", path = "/a.jpg" })
        local p2 = helper.fakePhoto({ id = "2", path = "/b.jpg" })
        local target = helper.fakeCollection("Target", { p1 })
        local _, Handler = setup({ photos = { p1, p2 }, collections = { target } })

        local r = Handler.addToCollection({ collection_name = "Target", photo_ids = { "1", "2" } })

        assert.are.same({ added = 1, already_in_collection = { "1" } }, r.data)
        assert.are.same({ p2 }, target.getAddedPhotos())
    end)

    -- Resolving ids scans the whole catalog, which on a large library outruns
    -- the server's request timeout. Paying that before noticing a typo'd
    -- collection name turns a clear "Collection not found" into no answer.
    it("rejects an unknown collection without scanning the catalog", function()
        local p1 = helper.fakePhoto({ id = "1", path = "/a.jpg" })
        local catalog, Handler = setup({ photos = { p1 } })

        assert.are.equal(
            "Collection not found: Nope",
            helper.failedOf(
                function() Handler.addToCollection({ collection_name = "Nope", photo_ids = { "/missing.raw" } }) end
            )
        )

        assert.are.equal(0, catalog.getQueryCount())
    end)

    it("reports ids that matched no photo", function()
        local p1 = helper.fakePhoto({ id = "1", path = "/a.jpg" })
        local target = helper.fakeCollection("Target", {})
        local _, Handler = setup({ photos = { p1 }, collections = { target } })

        local r = Handler.addToCollection({
            collection_name = "Target",
            photo_ids = { "1", "ghost" },
        })

        assert.are.equal(1, r.data.added)
        assert.are.same({ "ghost" }, r.not_found)
    end)

    it("adds to a nested collection addressed by its listed path", function()
        local p1 = helper.fakePhoto({ id = "1", path = "/a.jpg" })
        local top = helper.fakeCollection("Shared", {})
        local nested = helper.fakeCollection("Shared", {})
        local outer = helper.fakeCollectionSet("Outer", { collections = { nested } })
        local _, Handler = setup({ photos = { p1 }, collections = { top }, collectionSets = { outer } })

        local r = Handler.addToCollection({ collection_name = "Outer / Shared", photo_ids = { "1" } })

        assert.are.equal(1, r.data.added)
        assert.are.same({ p1 }, nested.getAddedPhotos())
        assert.are.same({}, top.getAddedPhotos())
    end)

    it("rejects an ambiguous name without adding to either collection", function()
        local p1 = helper.fakePhoto({ id = "1", path = "/a.jpg" })
        local first = helper.fakeCollection("Shared", {})
        local second = helper.fakeCollection("Shared", {})
        local a = helper.fakeCollectionSet("A", { collections = { first } })
        local b = helper.fakeCollectionSet("B", { collections = { second } })
        local catalog, Handler = setup({ photos = { p1 }, collectionSets = { a, b } })

        assert.are.equal(
            "2 collections are named 'Shared'; use a collection path",
            helper.failedOf(function() Handler.addToCollection({ collection_name = "Shared", photo_ids = { "1" } }) end)
        )

        assert.are.same({}, first.getAddedPhotos())
        assert.are.same({}, second.getAddedPhotos())
        assert.are.equal(0, catalog.getQueryCount())
    end)

    -- A top-level collection's listed path is its bare name, so it must win
    -- over nested namesakes or no name would reach it.
    it("adds to a top-level collection by name beside a nested namesake", function()
        local p1 = helper.fakePhoto({ id = "1", path = "/a.jpg" })
        local top = helper.fakeCollection("Shared", {})
        local nested = helper.fakeCollection("Shared", {})
        local outer = helper.fakeCollectionSet("Outer", { collections = { nested } })
        local _, Handler = setup({ photos = { p1 }, collections = { top }, collectionSets = { outer } })

        local r = Handler.addToCollection({ collection_name = "Shared", photo_ids = { "1" } })

        assert.are.equal(1, r.data.added)
        assert.are.same({ p1 }, top.getAddedPhotos())
        assert.are.same({}, nested.getAddedPhotos())
    end)
end)

describe("HandlerCollections.removeFromCollection", function()
    it("resolves photos OUTSIDE the write-access gate", function()
        local p1 = helper.fakePhoto({ id = "1", path = "/a.jpg" })
        local target = helper.fakeCollection("Target", { p1 })
        local catalog, Handler = setup({ photos = { p1 }, collections = { target } })

        Handler.removeFromCollection({ collection_name = "Target", photo_ids = { "1" } })

        assert.is_false(catalog.getQueriedInsideWriteAccess())
    end)

    it("removes member photos and leaves the rest of the collection", function()
        local p1 = helper.fakePhoto({ id = "1", path = "/a.jpg" })
        local p2 = helper.fakePhoto({ id = "2", path = "/b.jpg" })
        local p3 = helper.fakePhoto({ id = "3", path = "/c.jpg" })
        local target = helper.fakeCollection("Target", { p1, p2, p3 })
        local _, Handler = setup({ photos = { p1, p2, p3 }, collections = { target } })

        local r = Handler.removeFromCollection({ collection_name = "Target", photo_ids = { "1", "3" } })

        assert.are.equal(2, r.data.removed)
        assert.are.same({ p2 }, target.getPhotos())
    end)

    it("names photos that were not in the collection instead of claiming them removed", function()
        local p1 = helper.fakePhoto({ id = "1", path = "/a.jpg" })
        local p2 = helper.fakePhoto({ id = "2", path = "/b.jpg" })
        local target = helper.fakeCollection("Target", { p1 })
        local _, Handler = setup({ photos = { p1, p2 }, collections = { target } })

        local r = Handler.removeFromCollection({ collection_name = "Target", photo_ids = { "1", "2" } })

        assert.are.equal(1, r.data.removed)
        assert.are.same({ "2" }, r.data.not_in_collection)
        assert.are.same({ p1 }, target.getRemovedPhotos())
    end)

    it("counts a photo once when its id and path are repeated", function()
        local p1 = helper.fakePhoto({ id = "1", path = "/a.jpg" })
        local p2 = helper.fakePhoto({ id = "2", path = "/b.jpg" })
        local target = helper.fakeCollection("Target", { p1, p2 })
        local _, Handler = setup({ photos = { p1, p2 }, collections = { target } })

        local r = Handler.removeFromCollection({
            collection_name = "Target",
            photo_ids = { "1", "/a.jpg", "1" },
        })

        assert.are.equal(1, r.data.removed)
        assert.are.same({}, r.data.not_in_collection)
        assert.are.same({ p2 }, target.getPhotos())
    end)

    it("finds a collection inside a collection set", function()
        local p1 = helper.fakePhoto({ id = "1", path = "/a.jpg" })
        local nested = helper.fakeCollection("Inside", { p1 })
        local outerSet = {
            getName = function() return "Outer" end,
            getChildCollections = function() return { nested } end,
            getChildCollectionSets = function() return {} end,
        }
        local _, Handler = setup({ photos = { p1 }, collectionSets = { outerSet } })

        local r = Handler.removeFromCollection({ collection_name = "Inside", photo_ids = { "1" } })

        assert.are.equal(1, r.data.removed)
    end)

    it("accepts a nested collection path returned by listing", function()
        local p1 = helper.fakePhoto({ id = "1", path = "/a.jpg" })
        local nested = helper.fakeCollection("Inside", { p1 })
        local outerSet = {
            getName = function() return "Outer" end,
            getChildCollections = function() return { nested } end,
            getChildCollectionSets = function() return {} end,
        }
        local _, Handler = setup({ photos = { p1 }, collectionSets = { outerSet } })
        local listed = Handler.listCollections({})

        local r = Handler.removeFromCollection({
            collection_name = listed.collections[1].name,
            photo_ids = { "1" },
        })

        assert.are.equal(1, r.data.removed)
        assert.are.same({}, nested.getPhotos())
    end)

    it("rejects an ambiguous name without changing either collection", function()
        local p1 = helper.fakePhoto({ id = "1", path = "/a.jpg" })
        local first = helper.fakeCollection("Shared", { p1 })
        local second = helper.fakeCollection("Shared", { p1 })
        local a = helper.fakeCollectionSet("A", { collections = { first } })
        local b = helper.fakeCollectionSet("B", { collections = { second } })
        local catalog, Handler = setup({ photos = { p1 }, collectionSets = { a, b } })

        assert.are.equal(
            "2 collections are named 'Shared'; use a collection path",
            helper.failedOf(
                function() Handler.removeFromCollection({ collection_name = "Shared", photo_ids = { "1" } }) end
            )
        )

        assert.are.same({ p1 }, first.getPhotos())
        assert.are.same({ p1 }, second.getPhotos())
        assert.are.equal(0, catalog.getQueryCount())
    end)

    it("removes from a top-level collection by name beside a nested namesake", function()
        local p1 = helper.fakePhoto({ id = "1", path = "/a.jpg" })
        local top = helper.fakeCollection("Shared", { p1 })
        local nested = helper.fakeCollection("Shared", { p1 })
        local outer = helper.fakeCollectionSet("Outer", { collections = { nested } })
        local _, Handler = setup({ photos = { p1 }, collections = { top }, collectionSets = { outer } })

        local r = Handler.removeFromCollection({ collection_name = "Shared", photo_ids = { "1" } })

        assert.are.equal(1, r.data.removed)
        assert.are.same({}, top.getPhotos())
        assert.are.same({ p1 }, nested.getPhotos())
    end)

    it("reports ids that matched no photo", function()
        local p1 = helper.fakePhoto({ id = "1", path = "/a.jpg" })
        local target = helper.fakeCollection("Target", { p1 })
        local _, Handler = setup({ photos = { p1 }, collections = { target } })

        local r = Handler.removeFromCollection({ collection_name = "Target", photo_ids = { "1", "ghost" } })

        assert.are.equal(1, r.data.removed)
        assert.are.same({ "ghost" }, r.not_found)
    end)

    it("rejects an unknown or smart collection without scanning the catalog", function()
        local p1 = helper.fakePhoto({ id = "1", path = "/a.jpg" })
        local smart = helper.fakeCollection("Five Stars", { p1 }, { smart = true })
        local catalog, Handler = setup({ photos = { p1 }, collections = { smart } })

        assert.are.equal(
            "Collection not found: Nope",
            helper.failedOf(
                function() Handler.removeFromCollection({ collection_name = "Nope", photo_ids = { "1" } }) end
            )
        )
        assert.are.equal(
            "Cannot add or remove photos in a smart collection: Five Stars",
            helper.failedOf(
                function() Handler.removeFromCollection({ collection_name = "Five Stars", photo_ids = { "1" } }) end
            )
        )

        assert.are.equal(0, catalog.getQueryCount())
        assert.are.same({}, smart.getRemovedPhotos())
    end)
end)

describe("HandlerCollections.deleteCollection", function()
    it("reads a collection's photos before opening the write gate to delete it", function()
        local photo = helper.fakePhoto({ id = "1", path = "/a.jpg" })
        local collection = helper.fakeCollection("Smart", { photo }, { smart = true })
        local catalog, Handler = setup({ collections = { collection } })
        local inside, insideWrite = nil, false
        local photos = collection.getPhotos
        local withWrite = catalog.withWriteAccessDo
        catalog.withWriteAccessDo = function(...)
            insideWrite = true
            local result = withWrite(...)
            insideWrite = false
            return result
        end
        collection.getPhotos = function(...)
            inside = insideWrite
            return photos(...)
        end
        local r = Handler.deleteCollection({ collection_name = "Smart" })
        assert.are.equal(1, r.photo_count)
        assert.is_false(inside)
        assert.is_true(collection.isDeleted())
    end)

    it("deletes the named collection and reports how many photos it held", function()
        local p1 = helper.fakePhoto({ id = "1", path = "/a.jpg" })
        local p2 = helper.fakePhoto({ id = "2", path = "/b.jpg" })
        local target = helper.fakeCollection("Temp", { p1, p2 })
        local other = helper.fakeCollection("Keep", { p1 })
        local _, Handler = setup({ photos = { p1, p2 }, collections = { target, other } })

        local r = Handler.deleteCollection({ collection_name = "Temp" })

        assert.are.equal(2, r.photo_count)
        assert.is_nil(r.message)
        assert.is_true(target.isDeleted())
        assert.is_false(other.isDeleted())
    end)

    it("answers unknown, naming delete, when the collection's delete raises inside its gate", function()
        local target = helper.fakeCollection("Temp", {})
        target.delete = function() error("delete failed", 0) end
        local _, Handler = setup({ collections = { target } })

        local message = helper.unknownOf(function() Handler.deleteCollection({ collection_name = "Temp" }) end)

        assert.are.equal("delete failed", message)
    end)

    it("refuses to guess when several nested collections share the name", function()
        local first = helper.fakeCollection("Temp", {})
        local second = helper.fakeCollection("Temp", {})
        local a = helper.fakeCollectionSet("A", { collections = { first } })
        local b = helper.fakeCollectionSet("B", { collections = { second } })
        local _, Handler = setup({ collectionSets = { a, b } })

        assert.are.equal(
            "2 collections are named 'Temp'; use a collection path",
            helper.failedOf(function() Handler.deleteCollection({ collection_name = "Temp" }) end)
        )
        assert.is_false(first.isDeleted())
        assert.is_false(second.isDeleted())
    end)

    it("deletes the top-level collection by name beside a nested namesake", function()
        local top = helper.fakeCollection("Temp", {})
        local nested = helper.fakeCollection("Temp", {})
        local outer = helper.fakeCollectionSet("Outer", { collections = { nested } })
        local _, Handler = setup({ collections = { top }, collectionSets = { outer } })

        Handler.deleteCollection({ collection_name = "Temp" })

        assert.is_true(top.isDeleted())
        assert.is_false(nested.isDeleted())
    end)

    it("deletes the nested collection selected by its listed path", function()
        local top = helper.fakeCollection("Temp", {})
        local nested = helper.fakeCollection("Temp", {})
        local outerSet = {
            getName = function() return "Outer" end,
            getChildCollections = function() return { nested } end,
            getChildCollectionSets = function() return {} end,
        }
        local _, Handler = setup({ collections = { top }, collectionSets = { outerSet } })

        Handler.deleteCollection({ collection_name = "Outer / Temp" })

        assert.is_false(top.isDeleted())
        assert.is_true(nested.isDeleted())
    end)

    it("refuses an unknown collection", function()
        local _, Handler = setup({})
        assert.are.equal(
            "Collection not found: Nope",
            helper.failedOf(function() Handler.deleteCollection({ collection_name = "Nope" }) end)
        )
    end)

    it("deletes collections only: a collection set's path is not found and the set stays", function()
        local inner = helper.fakeCollectionSet("Inner")
        local outer = helper.fakeCollectionSet("Outer", { sets = { inner } })
        local catalog, Handler = setup({ collectionSets = { outer } })

        for _, name in ipairs({ "Outer", "Outer / Inner" }) do
            assert.are.equal(
                "Collection not found: " .. name,
                helper.failedOf(function(context) Handler.deleteCollection({ collection_name = name }, context) end)
            )
        end
        assert.are.same({ outer }, catalog:getChildCollectionSets())
        assert.are.same({ inner }, outer:getChildCollectionSets())
    end)
end)

describe("HandlerCollections.deleteCollectionSet", function()
    local function deleting(Handler, args)
        return helper.outcomeOf(function(context) return Handler.deleteCollectionSet(args, context) end)
    end

    it("delete_collection_set_removes_an_empty_set: deletes the set its path names and names it", function()
        local trips = helper.fakeCollectionSet("Trips")
        helper.fakeCollectionSet("2026", { parent = trips })
        local spain = helper.fakeCollectionSet("Spain", { parent = trips })
        local catalog, Handler = setup({ collectionSets = { trips } })

        local class, result = deleting(Handler, { path = "trips / 2026" })

        assert.are.same({ "answered", { deleted_sets = { "Trips / 2026" }, deleted_collections = {} } }, {
            class,
            result.data,
        })
        assert.are.same({ spain }, trips:getChildCollectionSets())
        assert.are.same({ trips }, catalog:getChildCollectionSets())
    end)

    it(
        "delete_collection_set_removes_an_empty_set: answers unknown when the set is still there after the delete",
        function()
            local temp = helper.fakeCollectionSet("Temp")
            local _, Handler = setup({ collectionSets = { temp } })
            temp.delete = function() end

            local class, message = deleting(Handler, { path = "Temp" })

            assert.are.equal("unknown", class)
            assert.truthy(message:find("Temp", 1, true))
        end
    )

    it("delete_collection_set_removes_an_empty_set: refuses a path that names no set, deleting nothing", function()
        local album = helper.fakeCollection("Album", {})
        local trips = helper.fakeCollectionSet("Trips", { collections = { album } })
        local catalog, Handler = setup({ collectionSets = { trips } })

        for _, path in ipairs({ "Nope", "Trips / Nope", "Trips / Album" }) do
            local class, message = deleting(Handler, { path = path, with_contents = true })
            assert.are.equal("failed", class)
            assert.truthy(message:find(path:match("[^/ ]+$"), 1, true))
        end
        assert.are.same({ trips }, catalog:getChildCollectionSets())
        assert.are.equal(0, catalog.getWriteAccessCount())
    end)

    it(
        "delete_collection_set_refuses_a_non_empty_set_unless_asked: refuses a set holding collections or sets",
        function()
            local album = helper.fakeCollection("Album", {})
            local withCollection = helper.fakeCollectionSet("Albums", { collections = { album } })
            local withSet = helper.fakeCollectionSet("Outer")
            helper.fakeCollectionSet("Inner", { parent = withSet })
            local catalog, Handler = setup({ collectionSets = { withCollection, withSet } })

            for _, args in ipairs({ { path = "Albums" }, { path = "Outer", with_contents = false } }) do
                local class, message = deleting(Handler, args)
                assert.are.equal("failed", class)
                assert.truthy(message:find("with_contents", 1, true))
            end
            assert.are.same({ withCollection, withSet }, catalog:getChildCollectionSets())
            assert.is_false(album.isDeleted())
        end
    )

    it(
        "delete_collection_set_refuses_a_non_empty_set_unless_asked: with_contents deletes and lists everything inside",
        function()
            local p1 = helper.fakePhoto({ id = "1", path = "/a.jpg" })
            local p2 = helper.fakePhoto({ id = "2", path = "/b.jpg" })
            local madrid = helper.fakeCollection("Madrid", { p1, p2 })
            local best = helper.fakeCollection("Best", { p1 }, { smart = true })
            local trips = helper.fakeCollectionSet("Trips", { collections = { madrid } })
            local spain = helper.fakeCollectionSet("Spain", { parent = trips, collections = { best } })
            helper.fakeCollectionSet("Empty", { parent = spain })
            local keep = helper.fakeCollection("Keep", { p2 })
            local catalog, Handler = setup({ photos = { p1, p2 }, collections = { keep }, collectionSets = { trips } })

            local class, result = deleting(Handler, { path = "Trips", with_contents = true })

            assert.are.equal("answered", class)
            assert.are.same({
                deleted_sets = { "Trips", "Trips / Spain", "Trips / Spain / Empty" },
                deleted_collections = {
                    { name = "Trips / Madrid", is_smart = false, photo_count = 2 },
                    { name = "Trips / Spain / Best", is_smart = true, photo_count = 1 },
                },
            }, result.data)
            assert.are.same({}, catalog:getChildCollectionSets())
            assert.are.same({ keep }, catalog:getChildCollections())
        end
    )

    it(
        "delete_collection_set_refuses_a_non_empty_set_unless_asked: refuses from the set's own children before reading anything inside them",
        function()
            local best = helper.fakeCollection("Best", {}, { smart = true })
            best.getPhotos = function() error("counted photos of a set it refuses") end
            local trips = helper.fakeCollectionSet("Trips", { collections = { best } })
            local spain = helper.fakeCollectionSet("Spain", { parent = trips })
            local catalog, Handler = setup({ collectionSets = { trips } })
            spain.getChildCollections = function() error("read inside a child set") end
            spain.getChildCollectionSets = spain.getChildCollections

            local class, message = deleting(Handler, { path = "Trips" })

            assert.are.equal("failed", class)
            assert.truthy(message:find("with_contents", 1, true))
            assert.are.same({ trips }, catalog:getChildCollectionSets())
        end
    )

    it(
        "delete_collection_set_refuses_a_non_empty_set_unless_asked: refuses a child added after the set was read",
        function()
            local temp = helper.fakeCollectionSet("Temp")
            local catalog, Handler = setup({ collectionSets = { temp } })
            local withWrite = catalog.withWriteAccessDo
            catalog.withWriteAccessDo = function(...)
                table.insert(temp.__childCollections(), helper.fakeCollection("Late", {}))
                return withWrite(...)
            end

            local class, message = deleting(Handler, { path = "Temp" })

            assert.are.equal("failed", class)
            assert.truthy(message:find("with_contents", 1, true))
            assert.are.same({ temp }, catalog:getChildCollectionSets())
        end
    )

    for _, case in ipairs({
        {
            name = "a collection added inside",
            change = function(spain) table.insert(spain.__childCollections(), helper.fakeCollection("Late", {})) end,
        },
        { name = "a collection removed", change = function(spain) table.remove(spain.__childCollections(), 1) end },
        {
            name = "a collection replaced by a namesake",
            change = function(spain) spain.__childCollections()[1] = helper.fakeCollection("Best", {}) end,
        },
        {
            name = "a set added inside",
            change = function(spain) helper.fakeCollectionSet("Late", { parent = spain }) end,
        },
        {
            name = "a set inside renamed",
            change = function(spain)
                spain.getName = function() return "España" end
            end,
        },
        {
            name = "the set replaced by a namesake",
            change = function(spain, catalog)
                catalog:getChildCollectionSets()[1] = helper.fakeCollectionSet("Trips", { sets = { spain } })
            end,
        },
        {
            name = "the set renamed in case only",
            change = function(_, catalog)
                catalog:getChildCollectionSets()[1].getName = function() return "TRIPS" end
            end,
        },
    }) do
        it(
            "delete_collection_set_refuses_a_non_empty_set_unless_asked: refuses with_contents, deleting nothing, after "
                .. case.name,
            function()
                local trips = helper.fakeCollectionSet("Trips")
                local spain = helper.fakeCollectionSet(
                    "Spain",
                    { parent = trips, collections = { helper.fakeCollection("Best", {}) } }
                )
                local catalog, Handler = setup({ collectionSets = { trips } })
                local withWrite = catalog.withWriteAccessDo
                catalog.withWriteAccessDo = function(...)
                    case.change(spain, catalog)
                    return withWrite(...)
                end

                assert.are.equal("failed", (deleting(Handler, { path = "Trips", with_contents = true })))
                assert.are.equal(1, #catalog:getChildCollectionSets())
            end
        )
    end

    it(
        "delete_collection_set_refuses_a_non_empty_set_unless_asked: tells a removed collection from a set with the same number",
        function()
            local best = helper.fakeCollection("Best", {})
            local trips = helper.fakeCollectionSet("Trips", { collections = { best } })
            local spain = helper.fakeCollectionSet("Spain", { parent = trips })
            best.localIdentifier = spain.localIdentifier
            local catalog, Handler = setup({ collectionSets = { trips } })
            local withWrite = catalog.withWriteAccessDo
            catalog.withWriteAccessDo = function(...)
                table.remove(trips.__childCollections(), 1)
                return withWrite(...)
            end

            assert.are.equal("failed", (deleting(Handler, { path = "Trips", with_contents = true })))
            assert.are.same({ trips }, catalog:getChildCollectionSets())
        end
    )

    it(
        "delete_collection_set_refuses_a_non_empty_set_unless_asked: refuses, deleting nothing, when Lightroom gives a member no local id",
        function()
            local best = helper.fakeCollection("Best", {})
            best.localIdentifier = nil
            local trips = helper.fakeCollectionSet("Trips", { collections = { best } })
            local catalog, Handler = setup({ collectionSets = { trips } })

            local class, message = deleting(Handler, { path = "Trips", with_contents = true })

            assert.are.equal("failed", class)
            assert.truthy(message:find("Trips / Best", 1, true))
            assert.are.same({ trips }, catalog:getChildCollectionSets())
        end
    )

    it(
        "delete_collection_set_removes_an_empty_set: matches a non-ASCII name ignoring case as Lightroom does",
        function()
            local zurich = helper.fakeCollectionSet("Zürich")
            local catalog = helper.fakeCatalog({ collectionSets = { zurich } })
            helper.installImport({
                LrApplication = { activeCatalog = function() return catalog end },
                LrLogger = helper.defaultLrLogger(),
                LrStringUtils = { lower = function(s) return (s:lower():gsub("Ü", "ü")) end },
            })
            package.loaded["catalog/HandlerCollections"] = nil
            local Handler = require "catalog/HandlerCollections"

            local class, result = deleting(Handler, { path = "ZÜRICH" })

            assert.are.same({ "answered", { "Zürich" } }, { class, result.data.deleted_sets })
            assert.are.same({}, catalog:getChildCollectionSets())
        end
    )
end)

describe("HandlerCollections.getCollectionPhotos", function()
    local function photos(n)
        local out = {}
        for i = 1, n do
            out[i] = helper.fakePhoto({
                id = tostring(i),
                path = "/p" .. i .. ".jpg",
                fileName = "p" .. i .. ".jpg",
                rating = i % 5,
                dateTimeOriginal = "2026-01-0" .. (i % 9 + 1),
            })
        end
        return out
    end

    local function set(name, collections, childSets)
        return {
            getName = function() return name end,
            getChildCollections = function() return collections or {} end,
            getChildCollectionSets = function() return childSets or {} end,
        }
    end

    it("returns a regular collection's photos in the search_photos shape", function()
        local ps = photos(2)
        local _, Handler = setup({ photos = ps, collections = { helper.fakeCollection("Trip", ps) } })

        local r = Handler.getCollectionPhotos({ collection_name = "Trip" })

        assert.are.equal(2, r.count)
        assert.is_false(r.has_more)
        assert.are.same({
            photo_id = "1",
            filename = "p1.jpg",
            rating = 1,
            date_time_original = "2026-01-02",
            flag = "none",
            color_label = "none",
        }, r.photos[1])
        assert.are.equal("2", r.photos[2].photo_id)
        assert.are.same(r, Handler.getCollectionPhotos({ collection_name = "Trip", include_path = false }))
        local full = Handler.getCollectionPhotos({ collection_name = "Trip", include_path = true })
        assert.are.equal("/p1.jpg", full.photos[1].path)
        assert.are.equal("/p2.jpg", full.photos[2].path)
        full.photos[1].path = nil
        full.photos[2].path = nil
        assert.are.same(r, full)
    end)

    it("finds a collection nested two sets deep, by bare name or listed path", function()
        local ps = photos(1)
        local deep = helper.fakeCollection("Deep", ps)
        local _, Handler = setup({ photos = ps, collectionSets = { set("Outer", {}, { set("Inner", { deep }) }) } })

        assert.are.equal(1, Handler.getCollectionPhotos({ collection_name = "Deep" }).count)
        local row = Handler.listCollections({}).collections[1]
        assert.are.same({ name = "Outer / Inner / Deep", is_smart = false, photo_count = 1 }, row)
        local listed = row.name
        assert.are.equal("Outer / Inner / Deep", listed)
        assert.are.equal("1", Handler.getCollectionPhotos({ collection_name = listed }).photos[1].photo_id)
    end)

    it("returns a smart collection's photos, querying outside the read gate", function()
        local ps = photos(3)
        local smart = helper.fakeCollection("Five stars", ps, { smart = true })
        local catalog, Handler = setup({ photos = ps, collections = { smart } })
        local insideGate = nil
        smart.getPhotos = function()
            insideGate = catalog:isInsideReadAccess()
            return ps
        end

        local r = Handler.getCollectionPhotos({ collection_name = "Five stars" })

        assert.are.equal(3, r.count)
        assert.is_false(insideGate)
    end)

    for _, case in ipairs(helper.pageCases()) do
        it("pages_by_limit_and_offset: get_collection_photos, " .. case.name, function()
            local ps = photos(150)
            local _, Handler = setup({ photos = ps, collections = { helper.fakeCollection("Trip", ps) } })
            case.args.collection_name = "Trip"

            assert.are.same(
                case.page,
                helper.pageOf(
                    Handler.getCollectionPhotos(case.args),
                    "photos",
                    function(row) return tonumber(row.photo_id) end
                )
            )
        end)
    end

    it("rejects an ambiguous bare name but accepts its path", function()
        local ps = photos(2)
        local first = helper.fakeCollection("Shared", { ps[1] })
        local second = helper.fakeCollection("Shared", { ps[2] })
        local _, Handler = setup({ photos = ps, collectionSets = { set("A", { first }), set("B", { second }) } })

        assert.are.equal(
            "2 collections are named 'Shared'; use a collection path",
            helper.failedOf(function() Handler.getCollectionPhotos({ collection_name = "Shared" }) end)
        )
        assert.are.equal("2", Handler.getCollectionPhotos({ collection_name = "B / Shared" }).photos[1].photo_id)
    end)

    it("reads a top-level collection by name beside a nested namesake", function()
        local ps = photos(2)
        local top = helper.fakeCollection("Shared", { ps[1] })
        local nested = helper.fakeCollection("Shared", { ps[2] })
        local _, Handler = setup({ photos = ps, collections = { top }, collectionSets = { set("Outer", { nested }) } })

        assert.are.equal("1", Handler.getCollectionPhotos({ collection_name = "Shared" }).photos[1].photo_id)
        assert.are.equal("2", Handler.getCollectionPhotos({ collection_name = "Outer / Shared" }).photos[1].photo_id)
    end)

    it("errors on an unknown collection", function()
        local _, Handler = setup({})
        assert.are.equal(
            "Collection not found: Nope",
            helper.failedOf(function() Handler.getCollectionPhotos({ collection_name = "Nope" }) end)
        )
    end)
end)

describe("HandlerCollections membership writes when no photo_id is known", function()
    for _, name in ipairs({ "addToCollection", "removeFromCollection" }) do
        it(name .. " answers with not_found and no data, writing nothing", function()
            local target = helper.fakeCollection("Target", {})
            local catalog, Handler = setup({ photos = {}, collections = { target } })
            local reply = Handler[name]({ collection_name = "Target", photo_ids = { "404" } })
            assert.is_nil(reply.data)
            assert.are.same({ "404" }, reply.not_found)
            assert.are.equal(0, catalog.getWriteAccessCount())
        end)
    end

    it("names photos that were not members by their string ids", function()
        local p1 = helper.fakePhoto({ id = "1", path = "/a.jpg" })
        local p2 = helper.fakePhoto({ id = "2", path = "/b.jpg" })
        local target = helper.fakeCollection("Target", { p1 })
        local _, Handler = setup({ photos = { p1, p2 }, collections = { target } })
        local reply = Handler.removeFromCollection({ collection_name = "Target", photo_ids = { 1, "/b.jpg" } })
        assert.are.same({ removed = 1, not_in_collection = { "2" } }, reply.data)
    end)
end)
