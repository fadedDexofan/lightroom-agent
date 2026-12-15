local LrApplication = import "LrApplication"
local LrStringUtils = import "LrStringUtils"

local PluginLoader = require "PluginLoader"
local CatalogWrite = PluginLoader.load "catalog/CatalogWrite"
local Paging = PluginLoader.load "catalog/Paging"
local PhotoLookup = PluginLoader.load "catalog/PhotoLookup"
local PhotoRecord = PluginLoader.load "catalog/PhotoRecord"
local Reply = PluginLoader.load "shared/Reply"
local Log = PluginLoader.load "shared/Log"
local PhotoSummary = PluginLoader.load "catalog/PhotoSummary"
local SearchHandler = PluginLoader.load "catalog/HandlerSearch"

local CollectionsHandler = {}

local SET_SEPARATOR = " / "

local function contentsOf(parent, prefix)
    local contents = { collections = {}, sets = {} }
    local function add(node, nodePrefix)
        for _, collection in ipairs(node:getChildCollections()) do
            table.insert(contents.collections, {
                collection = collection,
                name = nodePrefix .. collection:getName(),
                is_smart = collection:isSmartCollection(),
            })
        end
        for _, set in ipairs(node:getChildCollectionSets()) do
            local path = nodePrefix .. set:getName()
            table.insert(contents.sets, { set = set, path = path })
            add(set, path .. SET_SEPARATOR)
        end
    end
    add(parent, prefix)
    return contents
end

local function withPhotoCounts(rows)
    local counted = {}
    for i, row in ipairs(rows) do
        counted[i] = { name = row.name, is_smart = row.is_smart, photo_count = #(row.collection:getPhotos() or {}) }
    end
    return counted
end

function CollectionsHandler.listCollections(args)
    local catalog = LrApplication.activeCatalog()
    local all

    catalog:withReadAccessDo(function() all = contentsOf(catalog, "").collections end)

    local page = Paging.page(all, args)
    local collections = withPhotoCounts(page.items)

    Log.info(string.format("Found %d collections, returning %d", page.count, #page.items))

    return {
        count = page.count,
        collections = collections,
        has_more = page.has_more,
    }
end

local function splitSetPath(argument, path)
    local names = {}
    local rest = path
    while true do
        local first, last = rest:find(SET_SEPARATOR, 1, true)
        local name = first and rest:sub(1, first - 1) or rest
        if name:match("^%s*$") then Reply.refuse(argument .. " contains an empty collection set name: " .. path) end
        if name:match("^[%s/]") or name:match("[%s/]$") then
            Reply.refuse(
                string.format(
                    "%s has a malformed collection set name '%s'; separate sets with ' / ': %s",
                    argument,
                    name,
                    path
                )
            )
        end
        table.insert(names, name)
        if not first then return names end
        rest = rest:sub(last + 1)
    end
end

local function findNamed(items, name)
    local wanted = LrStringUtils.lower(name)
    for _, item in ipairs(items) do
        if LrStringUtils.lower(item:getName()) == wanted then return item end
    end
    return nil
end

local function existingSets(catalog, argument, setNames)
    local found = {}
    local parent = catalog
    for i, setName in ipairs(setNames) do
        local set = findNamed(parent:getChildCollectionSets(), setName)
        if not set then
            if findNamed(parent:getChildCollections(), setName) then
                Reply.refuse(string.format("%s '%s' names a collection, not a collection set", argument, setName))
            end
            return found
        end
        setNames[i] = set:getName()
        found[i] = set
        parent = set
    end
    return found
end

local function createCollection(args, context, searchDesc)
    local catalog = LrApplication.activeCatalog()
    local collectionName = args.name
    local setNames = args.parent and splitSetPath("parent", args.parent) or {}
    local existing = {}

    if setNames[1] then
        catalog:withReadAccessDo(function() existing = existingSets(catalog, "parent", setNames) end)
    end
    local existingLevels = #existing
    local parentSet = existing[existingLevels]

    local parentPath = table.concat(setNames, SET_SEPARATOR)
    local path = setNames[1] and (parentPath .. SET_SEPARATOR .. collectionName) or collectionName

    if existingLevels < #setNames then
        CatalogWrite.run(context, catalog, "Create Collection Sets", function()
            for i = existingLevels + 1, #setNames do
                local set = CatalogWrite.call(context, catalog, "createCollectionSet", setNames[i], parentSet, true)
                if not set then Reply.refuse("Lightroom did not create collection set: " .. setNames[i]) end
                parentSet = set
            end
        end)
    end

    CatalogWrite.run(context, catalog, "Create Collection", function()
        local collections = parentSet and parentSet:getChildCollections() or catalog:getChildCollections()
        local sets = parentSet and parentSet:getChildCollectionSets() or catalog:getChildCollectionSets()
        if findNamed(collections, collectionName) then Reply.refuse("Collection already exists: " .. path) end
        local clash = findNamed(sets, collectionName)
        if clash then
            Reply.refuse(
                string.format(
                    "A collection set named '%s' already exists %s",
                    clash:getName(),
                    parentSet and ("in " .. parentPath) or "at the top level"
                )
            )
        end

        local created
        if searchDesc then
            created = CatalogWrite.call(
                context,
                catalog,
                "createSmartCollection",
                collectionName,
                searchDesc,
                parentSet,
                false
            )
        else
            created = CatalogWrite.call(context, catalog, "createCollection", collectionName, parentSet, false)
        end
        if not created then Reply.refuse("Lightroom did not create collection: " .. path) end
        Log.info("Created collection: " .. path)
    end)

    return { path = path }
end

function CollectionsHandler.createCollection(args, context) return createCollection(args, context) end

function CollectionsHandler.createSmartCollection(args, context)
    return createCollection(args, context, SearchHandler.buildSearchDesc(args))
end

local function findAllCollections(catalog, name)
    local byPath = {}
    local byName = {}
    for _, row in ipairs(contentsOf(catalog, "").collections) do
        if row.name == name then
            table.insert(byPath, row.collection)
        elseif row.collection:getName() == name then
            table.insert(byName, row.collection)
        end
    end
    if byPath[1] then return byPath end
    return byName
end

local function findOneCollection(catalog, name)
    local matches = findAllCollections(catalog, name)
    if #matches == 0 then Reply.refuse("Collection not found: " .. name) end
    if #matches > 1 then
        Reply.refuse(string.format("%d collections are named '%s'; use a collection path", #matches, name))
    end
    return matches[1]
end

local function findOneRegularCollection(catalog, name)
    local collection = findOneCollection(catalog, name)
    if collection:isSmartCollection() then
        Reply.refuse("Cannot add or remove photos in a smart collection: " .. name)
    end
    return collection
end

CollectionsHandler.findOneRegularCollection = findOneRegularCollection

local function changeMembership(args, context, change)
    local catalog = LrApplication.activeCatalog()

    catalog:withReadAccessDo(function() findOneRegularCollection(catalog, args.collection_name) end)

    local entries, notFound = PhotoLookup.resolveDistinct(catalog, args.photo_ids)
    if #entries == 0 then return Reply.parts({ not_found = notFound }) end
    local changed = {}
    local skipped = {}

    CatalogWrite.run(context, catalog, change.title, function()
        local targetCollection = findOneRegularCollection(catalog, args.collection_name)
        local members = {}
        for _, photo in ipairs(targetCollection:getPhotos()) do
            members[photo] = true
        end
        for _, entry in ipairs(entries) do
            if (members[entry.photo] == true) == change.members then
                changed[#changed + 1] = entry.photo
            else
                skipped[#skipped + 1] = PhotoRecord.idOf(entry.photo)
            end
        end
        if #changed > 0 then CatalogWrite.call(context, targetCollection, change.method, changed) end
    end)

    Log.info(string.format("%s: %d photos, collection %s", change.title, #changed, args.collection_name))

    return Reply.parts({
        data = { [change.changed] = #changed, [change.skipped] = skipped },
        not_found = notFound,
    })
end

function CollectionsHandler.addToCollection(args, context)
    return changeMembership(args, context, {
        title = "Add Photos to Collection",
        method = "addPhotos",
        members = false,
        changed = "added",
        skipped = "already_in_collection",
    })
end

function CollectionsHandler.removeFromCollection(args, context)
    return changeMembership(args, context, {
        title = "Remove Photos from Collection",
        method = "removePhotos",
        members = true,
        changed = "removed",
        skipped = "not_in_collection",
    })
end

function CollectionsHandler.getCollectionPhotos(args)
    local catalog = LrApplication.activeCatalog()

    local collection
    catalog:withReadAccessDo(function() collection = findOneCollection(catalog, args.collection_name) end)

    local page = Paging.page(collection:getPhotos() or {}, args)
    local results = PhotoSummary.rows(catalog, page.items, args.include_path == true)

    Log.info(string.format("Collection %s has %d photos, returning %d", args.collection_name, page.count, #results))

    return {
        count = page.count,
        photos = results,
        has_more = page.has_more,
    }
end

function CollectionsHandler.deleteCollection(args, context)
    local catalog = LrApplication.activeCatalog()
    local found
    catalog:withReadAccessDo(function() found = findOneCollection(catalog, args.collection_name) end)
    local photoCount = #(found:getPhotos() or {})

    CatalogWrite.run(
        context,
        catalog,
        "Delete Collection",
        function() CatalogWrite.call(context, findOneCollection(catalog, args.collection_name), "delete") end
    )

    Log.info(
        string.format("Deleted collection: %s (%d photos, still in the catalog)", args.collection_name, photoCount)
    )

    return { photo_count = photoCount }
end

local function findOneSet(catalog, setNames, path)
    local found = existingSets(catalog, "path", setNames)
    if #found < #setNames then Reply.refuse("Collection set not found: " .. path) end
    return found[#found]
end

local function requireEmpty(set, path)
    local collections, sets = #set:getChildCollections(), #set:getChildCollectionSets()
    if collections + sets > 0 then
        Reply.refuse(
            string.format(
                "Collection set %s is not empty (collections: %d, collection sets: %d); give with_contents true to delete everything inside it",
                path,
                collections,
                sets
            )
        )
    end
end

local function inventoryOf(set, path)
    local contents = contentsOf(set, path .. SET_SEPARATOR)
    local members = {}
    local function add(kind, object, memberPath)
        if object.localIdentifier == nil then
            Reply.refuse(
                "Lightroom gave no local id for "
                    .. memberPath
                    .. ", so what collection set "
                    .. path
                    .. " holds cannot be checked before deleting; nothing was deleted"
            )
        end
        members[kind .. " " .. object.localIdentifier] = memberPath
    end
    add("set", set, path)
    for _, row in ipairs(contents.collections) do
        add("collection", row.collection, row.name)
    end
    for _, entry in ipairs(contents.sets) do
        add("set", entry.set, entry.path)
    end
    return contents, members
end

local function sameMembers(listed, now)
    for id, memberPath in pairs(listed) do
        if now[id] ~= memberPath then return false end
    end
    for id in pairs(now) do
        if listed[id] == nil then return false end
    end
    return true
end

function CollectionsHandler.deleteCollectionSet(args, context)
    local catalog = LrApplication.activeCatalog()
    local setNames = splitSetPath("path", args.path)
    local path, contents, members
    catalog:withReadAccessDo(function()
        local set = findOneSet(catalog, setNames, args.path)
        path = table.concat(setNames, SET_SEPARATOR)
        if not args.with_contents then requireEmpty(set, path) end
        contents, members = inventoryOf(set, path)
    end)
    local collections = withPhotoCounts(contents.collections)

    CatalogWrite.run(context, catalog, "Delete Collection Set", function()
        local set = findOneSet(catalog, setNames, args.path)
        local pathNow = table.concat(setNames, SET_SEPARATOR)
        if not args.with_contents then requireEmpty(set, pathNow) end
        local _, now = inventoryOf(set, pathNow)
        if not sameMembers(members, now) then
            Reply.refuse(
                "What collection set "
                    .. path
                    .. " holds changed after it was listed, so nothing was deleted; call again to list it anew"
            )
        end
        CatalogWrite.call(context, set, "delete")
    end)

    local gone
    catalog:withReadAccessDo(function() gone = #existingSets(catalog, "path", setNames) < #setNames end)
    if not gone then Reply.refuse("Collection set " .. path .. " is still in the catalog after the delete") end

    local sets = { path }
    for _, entry in ipairs(contents.sets) do
        table.insert(sets, entry.path)
    end
    Log.info(string.format("Deleted collection set: %s (%d collections)", path, #collections))

    return { deleted_sets = sets, deleted_collections = collections }
end

return CollectionsHandler
