local helper = require "spec_helper"
local fake = require "fake_mask_develop"

describe("develop snapshots", function()
    local handler, photo, other, state, calls, develop
    before_each(function()
        state, calls = {}, {}
        develop = fake.build({
            photos = { { id = "1" }, { id = "2" } },
            handler = "develop/HandlerSnapshots",
            modules = {
                "develop/HandlerSnapshots",
                "develop/DevelopSession",
                "catalog/PhotoLookup",
                "catalog/CatalogWrite",
            },
        })
        photo, other = develop.photos[1], develop.photos[2]
        local function inDevelop() return develop.module == "develop" and develop.active == photo end
        local serial = 0
        local writing, createdInGate = false, false
        photo.getDevelopSnapshots = function()
            if writing and createdInGate then return {} end
            return state
        end
        other.getDevelopSnapshots = function() return {} end
        photo.createDevelopSnapshot = function(_, name, replace)
            createdInGate = true
            for _, item in ipairs(state) do
                if item.name == name then
                    if not replace then return false end
                    calls.replaced = item.snapshotID
                    return true
                end
            end
            serial = serial + 1
            state[#state + 1] = { snapshotID = "snapshot-" .. serial, id_global = "global-" .. serial, name = name }
            return true
        end
        photo.applyDevelopSnapshot = function(_, id)
            assert.is_true(inDevelop())
            calls.applied = id
        end
        photo.deleteDevelopSnapshot = function(_, id)
            assert.is_true(inDevelop())
            calls.deleted = id
            for i, item in ipairs(state) do
                if item.id_global == id then
                    table.remove(state, i)
                    return
                end
            end
        end
        local catalog = develop.catalog
        local writeAccess = catalog.withWriteAccessDo
        catalog.withWriteAccessDo = function(self, name, fn)
            writing, createdInGate = true, false
            local ok, result = pcall(writeAccess, self, name, fn)
            writing = false
            if not ok then error(result) end
            return result
        end
        handler = develop.Handler
    end)

    local function create(args) return helper.onePhoto(handler.create(args, helper.requestContext())) end

    it("lists an empty photo and returns created ids and names under the resolved photo id", function()
        local listed = handler.list({ photo_ids = { "/1.jpg" } })
        assert.same({ photo_id = "1", snapshots = {} }, listed)
        local result = create({ photo_ids = { "/1.jpg" }, name = "before" })
        assert.same({ photo_id = "1", snapshot = { id = "snapshot-1", name = "before" } }, result)
        assert.same({ result.snapshot }, handler.list({ photo_ids = { 1 } }).snapshots)
    end)

    it("refuses duplicate names unless replacement is requested", function()
        local first = create({ photo_ids = { "1" }, name = "before" }).snapshot
        assert.equals(
            "Snapshot name already exists: before",
            helper.failedOf(function() create({ photo_ids = { "1" }, name = "before" }) end)
        )
        assert.same({ first }, handler.list({ photo_ids = { "1" } }).snapshots)
        assert.is_nil(calls.replaced)
        assert.same(first, create({ photo_ids = { "1" }, name = "before", replace = true }).snapshot)
        assert.equals(first.id, calls.replaced)
    end)

    it("applies and deletes only the requested snapshot, answering with the resolved photo id", function()
        local first = create({ photo_ids = { "1" }, name = "a" }).snapshot
        local second = create({ photo_ids = { "1" }, name = "b" }).snapshot
        assert.same(
            { photo_id = "1", snapshot_id = first.id },
            handler.apply({ photo_ids = { "/1.jpg" }, snapshot_id = first.id })
        )
        assert.equals(first.id, calls.applied)
        assert.same(
            { photo_id = "1", snapshot_id = first.id },
            handler.delete({ photo_ids = { "/1.jpg" }, snapshot_id = first.id })
        )
        assert.equals("global-1", calls.deleted)
        assert.same({ second }, handler.list({ photo_ids = { "1" } }).snapshots)
        assert.same({ "develop", "library", "develop", "library" }, develop.calls.modules)
    end)

    it("warns when the saved settings show no change after applying a snapshot", function()
        local snapshot = create({ photo_ids = { "1" }, name = "saved" }).snapshot
        local class, reply = helper.outcomeOf(
            function(context) return handler.apply({ photo_ids = { "1" }, snapshot_id = snapshot.id }, context) end
        )
        assert.are.equal("answered", class)
        assert.are.same({ photo_id = "1", snapshot_id = "snapshot-1" }, reply.data)
        assert.are.same({
            "No change was visible on photo 1. It already matched the snapshot or Lightroom did not apply it.",
        }, reply.warnings)
    end)

    it("recognises an edit that lands during the wait after applying a snapshot", function()
        local snapshot = create({ photo_ids = { "1" }, name = "saved" }).snapshot
        local appliedAt
        photo.applyDevelopSnapshot = function() appliedAt = helper.clock end
        photo.getDevelopSettings = function()
            return { Exposure2012 = appliedAt and helper.clock - appliedAt >= 2 and 1 or 0 }
        end
        local context = helper.requestContext()
        handler.apply({ photo_ids = { "1" }, snapshot_id = snapshot.id }, context)
        assert.are.equal(1, photo:getDevelopSettings().Exposure2012)
        assert.are.same({}, context.warnings)
    end)

    it("answers unknown when Lightroom silently ignores a deletion", function()
        local first = create({ photo_ids = { "1" }, name = "a" }).snapshot
        photo.deleteDevelopSnapshot = function() end
        local class, message = helper.outcomeOf(
            function(context) handler.delete({ photo_ids = { "1" }, snapshot_id = first.id }, context) end
        )
        assert.equals("unknown", class)
        assert.matches("Lightroom did not delete snapshot", message, 1, true)
        assert.same({ first }, handler.list({ photo_ids = { "1" } }).snapshots)
    end)

    for _, action in ipairs({ "apply", "delete" }) do
        it("refuses unknown and foreign snapshot ids for " .. action, function()
            local first = create({ photo_ids = { "1" }, name = "a" }).snapshot
            assert.equals(
                "Snapshot not found on this photo: missing",
                helper.failedOf(function() handler[action]({ photo_ids = { "1" }, snapshot_id = "missing" }) end)
            )
            assert.equals(
                "Snapshot not found on this photo: " .. first.id,
                helper.failedOf(function() handler[action]({ photo_ids = { "2" }, snapshot_id = first.id }) end)
            )
            assert.same({}, calls)
            assert.same({ first }, handler.list({ photo_ids = { "1" } }).snapshots)
        end)
    end

    it("answers an unknown photo as not found for every operation", function()
        local callers = { create = create, list = handler.list, apply = handler.apply, delete = handler.delete }
        for _, action in ipairs({ "create", "list", "apply", "delete" }) do
            assert.equals(
                "999",
                helper.notFoundOf(
                    function() callers[action]({ photo_ids = { "999" }, name = "a", snapshot_id = "missing" }) end
                )
            )
        end
        assert.same({}, state)
        assert.same({}, calls)
    end)
end)

describe("create_develop_snapshot on several photos", function()
    local function setup(metas)
        local photos, stores = {}, {}
        for index, meta in ipairs(metas) do
            local photo = helper.fakePhoto(meta)
            photos[index] = photo
        end
        for index, photo in ipairs(photos) do
            local master = metas[index].masterPhoto
            local key = master and master.localIdentifier or photo.localIdentifier
            stores[key] = stores[key] or {}
            local store = stores[key]
            photo.getDevelopSnapshots = function() return store end
            photo.createDevelopSnapshot = function(_, name, replace)
                for _, item in ipairs(store) do
                    if item.name == name then return replace end
                end
                store[#store + 1] = { snapshotID = photo.localIdentifier .. "-" .. name, name = name }
                return true
            end
        end
        local catalog = helper.fakeCatalog({ photos = photos })
        helper.installImport({
            LrApplication = { activeCatalog = function() return catalog end },
        })
        package.loaded["develop/HandlerSnapshots"] = nil
        return require "develop/HandlerSnapshots", photos, stores
    end

    it("gives each photo its own outcome", function()
        local Handler, _, stores = setup({ { id = "1" }, { id = "2" }, { id = "3" } })
        stores["2"][1] = { snapshotID = "kept", name = "pick" }

        local reply =
            Handler.create({ photo_ids = { "1", "2", "3", "missing" }, name = "pick" }, helper.requestContext())

        assert.are.same({
            results = {
                { photo_id = "1", snapshot = { id = "1-pick", name = "pick" } },
                { photo_id = "3", snapshot = { id = "3-pick", name = "pick" } },
            },
        }, reply.data)
        assert.are.same({ { photo_id = "2", reason = "Snapshot name already exists: pick" } }, reply.failed)
        assert.are.same({ "missing" }, reply.not_found)
        assert.are.same({ { snapshotID = "kept", name = "pick" } }, stores["2"])
    end)

    it("creates a snapshot once per master and fails its later copies, naming the earlier photo", function()
        local master = helper.fakePhoto({ id = "10" })
        local Handler, _, stores = setup({
            { id = "11", masterPhoto = master },
            { id = "12", masterPhoto = master },
            { id = "20" },
        })

        local reply =
            Handler.create({ photo_ids = { "11", "12", "20" }, name = "pick", replace = true }, helper.requestContext())

        assert.are.same({ "11", "20" }, { reply.data.results[1].photo_id, reply.data.results[2].photo_id })
        assert.are.equal("12", reply.failed[1].photo_id)
        assert.matches("photo 11, listed earlier: both are photo 10", reply.failed[1].reason, 1, true)
        assert.are.same({ { snapshotID = "11-pick", name = "pick" } }, stores["10"])
    end)
end)
