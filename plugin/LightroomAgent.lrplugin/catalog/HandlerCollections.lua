local LrApplication = import "LrApplication"
local LrStringUtils = import "LrStringUtils"

local PluginLoader = require "PluginLoader"
local CatalogWrite = PluginLoader.load "catalog/CatalogWrite"
local Paging = PluginLoader.load "catalog/Paging"
local PhotoLookup = PluginLoader.load "catalog/PhotoLookup"
local Reply = PluginLoader.load "shared/Reply"
local Log = PluginLoader.load "shared/Log"
local PhotoSummary = PluginLoader.load "catalog/PhotoSummary"
local SearchHandler = PluginLoader.load "catalog/HandlerSearch"

local CollectionsHandler = {}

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
            add(set, path .. " / ")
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

-- Splits a collection set path on the " / " separator listCollections uses.
local function splitSetPath(argument, path)
    local names = {}
    local rest = path
    while true do
        local first, last = rest:find(" / ", 1, true)
        local name = first and rest:sub(1, first - 1) or rest
        if name:match("^%s*$") then Reply.refuse(argument .. " contains an empty collection set name: " .. path) end
        -- Edge spaces or slashes come from a malformed separator ("A /",
        -- "A / /B"); the set would exist but its path could not be read back.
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

-- Lightroom compares sibling names ignoring case, and collections and
-- collection sets under one parent share those names.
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

    -- Existing sets are reused under their stored names: asking Lightroom to
    -- create "trips" beside "Trips" fails with "name is not unique".
    if setNames[1] then
        catalog:withReadAccessDo(function() existing = existingSets(catalog, "parent", setNames) end)
    end
    local existingLevels = #existing
    local parentSet = existing[existingLevels]

    local parentPath = table.concat(setNames, " / ")
    local path = setNames[1] and (parentPath .. " / " .. collectionName) or collectionName

    -- Lightroom refuses to read a collection set in the withWriteAccessDo that
    -- created it ("Can't get collection information after creating collection
    -- inside the same withWriteAccessDo function"), so the collection goes in
    -- a second gate, where the new set can be read.
    if existingLevels < #setNames then
        CatalogWrite.run(context, catalog, "Create Collection Sets", function()
            for i = existingLevels + 1, #setNames do
                local set = CatalogWrite.call(context, catalog, "createCollectionSet", setNames[i], parentSet, true)
                -- A name clash returns nil instead of raising; the failed gate
                -- rolls back the sets created before it.
                if not set then Reply.refuse("Lightroom did not create collection set: " .. setNames[i]) end
                parentSet = set
            end
        end)
    end

    CatalogWrite.run(context, catalog, "Create Collection", function()
        -- Checked inside the gate that creates, so a concurrent create cannot
        -- slip in between. A same-named collection would also make
        -- add_to_collection's bare-name lookup ambiguous.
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

-- Match the paths returned by listCollections, then bare names of nested
-- collections. A listed path wins: a top-level "City" beside "Trips / City"
-- has no other name to be addressed by.
local function findAllCollections(catalog, name)
    local byPath = {}
    local byName = {}
    for _, collection in ipairs(catalog:getChildCollections()) do
        if collection:getName() == name then table.insert(byPath, collection) end
    end

    local function findInSet(collSet, prefix)
        for _, coll in ipairs(collSet:getChildCollections()) do
            if prefix .. coll:getName() == name then
                table.insert(byPath, coll)
            elseif coll:getName() == name then
                table.insert(byName, coll)
            end
        end
        for _, childSet in ipairs(collSet:getChildCollectionSets()) do
            findInSet(childSet, prefix .. childSet:getName() .. " / ")
        end
    end

    for _, set in ipairs(catalog:getChildCollectionSets()) do
        findInSet(set, set:getName() .. " / ")
    end

    if byPath[1] then return byPath end
    return byName
end

-- Resolves a bare name or listed path to exactly one collection. A bare name
-- shared by several collections is rejected rather than resolved to whichever
-- enumerates first.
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

function CollectionsHandler.addToCollection(args, context)
    local catalog = LrApplication.activeCatalog()

    -- Reject an unknown collection BEFORE resolving ids. Resolution scans the
    -- whole catalog and costs tens of seconds on a large library; spending that
    -- only to discover a typo'd name pushed the request past the server's
    -- timeout, so the caller got no answer at all instead of "Collection not
    -- found".
    catalog:withReadAccessDo(function() findOneRegularCollection(catalog, args.collection_name) end)

    local entries, notFound = PhotoLookup.resolveDistinct(catalog, args.photo_ids)
    if #entries == 0 then return Reply.parts({ not_found = notFound }) end
    local addedCount = 0
    local alreadyInCollection = {}

    CatalogWrite.run(context, catalog, "Add Photos to Collection", function()
        -- Looked up again rather than carried across gates: the check above
        -- only proved the name resolved then, and the write gate is what makes
        -- the result safe to act on.
        local targetCollection = findOneRegularCollection(catalog, args.collection_name)
        local members = {}
        for _, photo in ipairs(targetCollection:getPhotos()) do
            members[photo] = true
        end
        local photosToAdd = {}
        for _, entry in ipairs(entries) do
            if members[entry.photo] then
                alreadyInCollection[#alreadyInCollection + 1] = tostring(entry.photo.localIdentifier)
            else
                photosToAdd[#photosToAdd + 1] = entry.photo
            end
        end
        if #photosToAdd > 0 then
            CatalogWrite.call(context, targetCollection, "addPhotos", photosToAdd)
            addedCount = #photosToAdd
        end
    end)

    Log.info(string.format("Added %d photos to collection: %s", addedCount, args.collection_name))

    return Reply.parts({
        data = { added = addedCount, already_in_collection = alreadyInCollection },
        not_found = notFound,
    })
end

-- Removes photos from a collection only; they stay in the catalog.
function CollectionsHandler.removeFromCollection(args, context)
    local catalog = LrApplication.activeCatalog()
    local removedCount = 0
    local notInCollection = {}

    -- Checked before resolving ids, as add_to_collection does: resolution scans
    -- the catalog, too slow to spend on a typo'd name.
    catalog:withReadAccessDo(function() findOneRegularCollection(catalog, args.collection_name) end)

    local entries, notFound = PhotoLookup.resolveDistinct(catalog, args.photo_ids)
    if #entries == 0 then return Reply.parts({ not_found = notFound }) end

    CatalogWrite.run(context, catalog, "Remove Photos from Collection", function()
        local targetCollection = findOneRegularCollection(catalog, args.collection_name)

        local members = {}
        for _, photo in ipairs(targetCollection:getPhotos()) do
            members[photo] = true
        end

        -- Only members count as removed, so `removed` says what changed rather
        -- than echoing how many ids were sent.
        local photosToRemove = {}
        for _, entry in ipairs(entries) do
            if members[entry.photo] then
                photosToRemove[#photosToRemove + 1] = entry.photo
            else
                notInCollection[#notInCollection + 1] = tostring(entry.photo.localIdentifier)
            end
        end

        if #photosToRemove > 0 then
            CatalogWrite.call(context, targetCollection, "removePhotos", photosToRemove)
            removedCount = #photosToRemove
        end
    end)

    Log.info(string.format("Removed %d photos from collection: %s", removedCount, args.collection_name))

    return Reply.parts({
        data = { removed = removedCount, not_in_collection = notInCollection },
        not_found = notFound,
    })
end

-- Returns a page of a collection's photos, regular or smart, in the shape
-- search_photos uses.
function CollectionsHandler.getCollectionPhotos(args)
    local catalog = LrApplication.activeCatalog()

    local collection
    catalog:withReadAccessDo(function() collection = findOneCollection(catalog, args.collection_name) end)

    -- OUTSIDE withReadAccessDo: a smart collection's getPhotos() runs a
    -- catalog search, and a query that yields inside the read gate deadlocks
    -- on Windows (#134/#124), as getTargetPhotos and findPhotos do.
    local page = Paging.page(collection:getPhotos() or {}, args)
    local results = PhotoSummary.rows(catalog, page.items, args.include_path == true)

    Log.info(string.format("Collection %s has %d photos, returning %d", args.collection_name, page.count, #results))

    return {
        count = page.count,
        photos = results,
        has_more = page.has_more,
    }
end

-- Deletes the collection itself; its photos stay in the catalog.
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
    local contents = contentsOf(set, path .. " / ")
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
    for id, path in pairs(listed) do
        if now[id] ~= path then return false end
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
        path = table.concat(setNames, " / ")
        if not args.with_contents then requireEmpty(set, path) end
        contents, members = inventoryOf(set, path)
    end)
    local collections = withPhotoCounts(contents.collections)

    CatalogWrite.run(context, catalog, "Delete Collection Set", function()
        local set = findOneSet(catalog, setNames, args.path)
        local pathNow = table.concat(setNames, " / ")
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
