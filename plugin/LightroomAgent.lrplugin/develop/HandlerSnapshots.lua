local LrApplication = import "LrApplication"

local PluginLoader = require "PluginLoader"
local CatalogWrite = PluginLoader.load "catalog/CatalogWrite"
local DevelopReadBack = PluginLoader.load "develop/DevelopReadBack"
local DevelopSession = PluginLoader.load "develop/DevelopSession"
local PhotoBatch = PluginLoader.load "catalog/PhotoBatch"
local PhotoLookup = PluginLoader.load "catalog/PhotoLookup"
local PhotoRecord = PluginLoader.load "catalog/PhotoRecord"
local Reply = PluginLoader.load "shared/Reply"
local SettingsChanges = PluginLoader.load "develop/SettingsChanges"

local Handler = {}

local function resolve(args)
    local catalog = LrApplication.activeCatalog()
    local photo = PhotoLookup.requireOne(catalog, args.photo_ids[1])
    return catalog, photo, PhotoRecord.idOf(photo)
end

local function snapshots(photo)
    local result = {}
    for _, snapshot in ipairs(photo:getDevelopSnapshots() or {}) do
        result[#result + 1] = { id = tostring(snapshot.snapshotID), name = snapshot.name }
    end
    return result
end

local function find(photo, id)
    for _, snapshot in ipairs(photo:getDevelopSnapshots() or {}) do
        if tostring(snapshot.snapshotID) == id then return snapshot end
    end
    return nil
end

local function requireSnapshot(photo, id)
    if not find(photo, id) then Reply.refuse("Snapshot not found on this photo: " .. id) end
end

function Handler.list(args)
    local _, photo, photoId = resolve(args)
    return { photo_id = photoId, snapshots = snapshots(photo) }
end

function Handler.createVerified(context, catalog, photo, name, replace)
    CatalogWrite.run(context, catalog, "Create Develop Snapshot", function()
        if not CatalogWrite.call(context, photo, "createDevelopSnapshot", name, replace) then
            Reply.refuse("Snapshot name already exists: " .. name)
        end
    end)
    for _, snapshot in ipairs(snapshots(photo)) do
        if snapshot.name == name then return snapshot end
    end
    error("Created snapshot could not be read back")
end

local CREATE_RESERVE_SECONDS = CatalogWrite.WAIT_SECONDS + DevelopReadBack.REPLY_SECONDS

local function sharedMasters(catalog, entries)
    local photos = {}
    for index, entry in ipairs(entries) do
        photos[index] = entry.photo
    end
    local masters = catalog:batchGetRawMetadata(photos, { "masterPhoto" }) or {}
    local first, held = {}, {}
    for _, photo in ipairs(photos) do
        local master = (masters[photo] or {}).masterPhoto or photo
        local key = master.localIdentifier
        if first[key] then
            held[photo] = string.format(
                "shares its snapshots with photo %s, listed earlier: both are photo %s or its virtual copies,"
                    .. " and snapshots are stored per master",
                PhotoRecord.idOf(first[key]),
                PhotoRecord.idOf(master)
            )
        else
            first[key] = photo
        end
    end
    return held
end

function Handler.create(args, context)
    local catalog = LrApplication.activeCatalog()
    local held = {}
    local batch = PhotoBatch.run(context, catalog, {
        inputs = args.photo_ids,
        progress = "Creating develop snapshots",
        reserveSeconds = CREATE_RESERVE_SECONDS,
        around = function(loop, entries)
            held = sharedMasters(catalog, entries)
            loop()
        end,
        held = function(entry) return held[entry.photo] and { reason = held[entry.photo] } end,
        each = function(photo)
            return { snapshot = Handler.createVerified(context, catalog, photo, args.name, args.replace == true) }
        end,
    })
    return PhotoBatch.reply(batch, function(results) return { results = results } end)
end

function Handler.apply(args, context)
    local catalog, photo, photoId = resolve(args)
    requireSnapshot(photo, args.snapshot_id)
    DevelopSession.withPhoto(context, catalog, photo, function()
        local before = DevelopReadBack.readIn(catalog, photo)
        CatalogWrite.run(
            context,
            catalog,
            "Apply Develop Snapshot",
            function()
                CatalogWrite.call(context, photo, "applyDevelopSnapshot", find(photo, args.snapshot_id).snapshotID)
            end
        )
        local after = DevelopReadBack.readAfterWrite(context, catalog, photo)
        local changes = SettingsChanges.compare(before, after)
        SettingsChanges.warn(context, changes, photoId)
        if changes.changeCount == 0 then
            context:warn(
                "No change was visible on photo "
                    .. photoId
                    .. ". It already matched the snapshot or Lightroom did not apply it."
            )
        end
    end)
    return { photo_id = photoId, snapshot_id = args.snapshot_id }
end

function Handler.delete(args, context)
    local catalog, photo, photoId = resolve(args)
    requireSnapshot(photo, args.snapshot_id)
    DevelopSession.withPhoto(context, catalog, photo, function()
        CatalogWrite.run(
            context,
            catalog,
            "Delete Develop Snapshot",
            function()
                CatalogWrite.call(context, photo, "deleteDevelopSnapshot", find(photo, args.snapshot_id).id_global)
            end
        )
        local deleted = DevelopSession.waitFor(function() return find(photo, args.snapshot_id) == nil end, 5)
        if not deleted then error("Lightroom did not delete snapshot: " .. args.snapshot_id) end
    end)
    return { photo_id = photoId, snapshot_id = args.snapshot_id }
end

return Handler
