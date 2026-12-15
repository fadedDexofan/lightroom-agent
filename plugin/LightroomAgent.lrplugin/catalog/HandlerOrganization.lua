local LrApplication = import "LrApplication"

local PluginLoader = require "PluginLoader"
local CatalogWrite = PluginLoader.load "catalog/CatalogWrite"
local Contract = PluginLoader.load "Contract"
local HandlerAiMetadata = PluginLoader.load "catalog/HandlerAiMetadata"
local KeywordTree = PluginLoader.load "catalog/KeywordTree"
local PhotoLookup = PluginLoader.load "catalog/PhotoLookup"
local PhotoWrites = PluginLoader.load "catalog/PhotoWrites"
local Log = PluginLoader.load "shared/Log"
local Reply = PluginLoader.load "shared/Reply"

local OrganizationHandler = {}

local function parseKeywordList(keywords)
    local entries = {}
    local seen = {}
    for _, kw in ipairs(keywords or {}) do
        local entry, dedupeKey
        if KeywordTree.isPath(kw) then
            local parts = KeywordTree.split(kw)
            entry = { parts = parts, key = KeywordTree.join(parts) }
            dedupeKey = KeywordTree.fold(entry.key)
        else
            local name = KeywordTree.trim(kw)
            if name == "" then Reply.refuse("Invalid keyword (empty): '" .. kw .. "'") end
            entry = { name = name, key = name }
            dedupeKey = "=" .. name
        end
        if not seen[dedupeKey] then
            seen[dedupeKey] = true
            table.insert(entries, entry)
        end
    end
    return entries
end

local function keysOf(entries)
    local keys = {}
    for i, entry in ipairs(entries) do
        keys[i] = entry.key
    end
    return keys
end

local function createMissingLevels(context, catalog, pathsToEnsure)
    local function prefixOf(parts, depth)
        local prefix = {}
        for i = 1, depth do
            prefix[i] = parts[i]
        end
        return prefix
    end

    local maxDepth = 0
    for _, parts in ipairs(pathsToEnsure) do
        maxDepth = math.max(maxDepth, #parts)
    end

    for depth = 1, maxDepth do
        local missing = {}
        catalog:withReadAccessDo(function()
            local resolve = KeywordTree.resolver(catalog)
            local seen = {}
            for _, parts in ipairs(pathsToEnsure) do
                if #parts >= depth then
                    local levelParts = prefixOf(parts, depth)
                    local folded = KeywordTree.fold(KeywordTree.join(levelParts))
                    if not seen[folded] then
                        seen[folded] = true
                        local parent = nil
                        if depth > 1 then
                            local parentParts = prefixOf(parts, depth - 1)
                            parent = resolve(parentParts)
                            if not parent then
                                error("Keyword level was not created: " .. KeywordTree.join(parentParts))
                            end
                        end
                        if not resolve(levelParts) then
                            table.insert(missing, {
                                parent = parent,
                                name = parts[depth],
                                path = KeywordTree.join(levelParts),
                            })
                        end
                    end
                end
            end
        end)

        if #missing > 0 then
            CatalogWrite.run(context, catalog, "Create Keywords", function()
                for _, level in ipairs(missing) do
                    CatalogWrite.call(context, catalog, "createKeyword", level.name, {}, true, level.parent, true)
                end
            end)
        end
    end
end

function OrganizationHandler.setKeywords(args, context)
    local createMissing = args.create_missing ~= false

    local catalog = LrApplication.activeCatalog()

    local addEntries = parseKeywordList(args.add_keywords)

    local removeNames = {}
    local removePaths = {}
    for _, entry in ipairs(parseKeywordList(args.remove_keywords)) do
        local removals = entry.parts and removePaths or removeNames
        removals[KeywordTree.fold(entry.key)] = true
    end
    local hasRemoveNames = next(removeNames) ~= nil
    local hasRemovePaths = next(removePaths) ~= nil

    if not createMissing and #addEntries > 0 then
        local problems = {}
        catalog:withReadAccessDo(function()
            for _, result in ipairs(KeywordTree.findAll(catalog, keysOf(addEntries))) do
                if result.problem then table.insert(problems, result.problem) end
            end
        end)
        if #problems > 0 then
            Reply.refuse("Keywords not resolved (create_missing is false): " .. table.concat(problems, "; "))
        end
    end

    local entries, notFound = PhotoLookup.resolveDistinct(catalog, args.photo_ids)
    if #entries == 0 then return Reply.parts({ not_found = notFound }) end

    if createMissing and #addEntries > 0 then
        local pathsToEnsure = {}
        for _, entry in ipairs(addEntries) do
            table.insert(pathsToEnsure, entry.parts or { entry.name })
        end
        createMissingLevels(context, catalog, pathsToEnsure)
    end

    CatalogWrite.run(context, catalog, "Set Keywords", function()
        local keywordObjs = {}
        local seenKeywords = {}
        local resolve = KeywordTree.resolver(catalog)
        local strict = not createMissing and KeywordTree.findAll(catalog, keysOf(addEntries))
        for i, entry in ipairs(addEntries) do
            local keyword
            if strict then
                keyword = strict[i].keyword
                if not keyword then Reply.refuse(strict[i].problem) end
            else
                keyword = resolve(entry.parts or { entry.name })
                if not keyword then
                    if entry.parts then Reply.refuse("Keyword not found: " .. entry.key) end
                    error("Keyword not resolved: " .. entry.key)
                end
            end
            if not seenKeywords[keyword] then
                seenKeywords[keyword] = true
                table.insert(keywordObjs, keyword)
            end
        end

        for _, entry in ipairs(entries) do
            local photo = entry.photo
            for _, kwObj in ipairs(keywordObjs) do
                CatalogWrite.call(context, photo, "addKeyword", kwObj)
            end

            if hasRemoveNames or hasRemovePaths then
                local existingKeywords = photo:getRawMetadata("keywords")
                if existingKeywords then
                    for _, kw in ipairs(existingKeywords) do
                        local byName = hasRemoveNames and removeNames[KeywordTree.fold(kw:getName())]
                        if byName or (hasRemovePaths and removePaths[KeywordTree.fold(KeywordTree.pathOf(kw))]) then
                            CatalogWrite.call(context, photo, "removeKeyword", kw)
                        end
                    end
                end
            end
        end
    end)

    Log.info(string.format("Updated keywords for %d photos", #entries))

    return Reply.parts({ data = { updated = #entries }, not_found = notFound })
end

function OrganizationHandler.removeKeywordSubtree(args, context)
    local catalog = LrApplication.activeCatalog()
    local parent = KeywordTree.resolve(catalog, KeywordTree.split(args.parent))
    if not parent then Reply.refuse("Keyword parent not found: " .. args.parent) end
    local keywords = { parent }
    local subtree = { [parent] = true }
    KeywordTree.walk(catalog, parent, function(keyword)
        keywords[#keywords + 1] = keyword
        subtree[keyword] = true
    end)

    local photos, notFound = {}, {}
    if args.catalog_wide == true then
        local seen = {}
        for _, keyword in ipairs(keywords) do
            for _, photo in ipairs(keyword:getPhotos()) do
                if not seen[photo] then
                    seen[photo] = true
                    photos[#photos + 1] = photo
                end
            end
        end
    else
        local entries
        entries, notFound = PhotoLookup.resolveDistinct(catalog, args.photo_ids)
        if #entries == 0 then return Reply.parts({ not_found = notFound }) end
        for i, entry in ipairs(entries) do
            photos[i] = entry.photo
        end
    end

    local updated, removed = 0, 0
    CatalogWrite.run(context, catalog, "Remove Keyword Subtree", function()
        for _, photo in ipairs(photos) do
            local changed = false
            for _, keyword in ipairs(photo:getRawMetadata("keywords") or {}) do
                if subtree[keyword] then
                    CatalogWrite.call(context, photo, "removeKeyword", keyword)
                    removed = removed + 1
                    changed = true
                end
            end
            if changed then updated = updated + 1 end
        end
    end)
    return Reply.parts({ data = { updated = updated, removed = removed }, not_found = notFound })
end

local PICK_STATUS = {}
for _, flag in ipairs(Contract.PHOTO_FLAGS) do
    PICK_STATUS[flag.name] = flag.pickStatus
end

function OrganizationHandler.setRatingAndFlag(args, context)
    local hasRating = args.rating ~= nil
    local hasFlag = args.flag ~= nil
    local pickStatus = hasFlag and PICK_STATUS[args.flag] or nil

    local ratingValue = args.rating
    if ratingValue == 0 then ratingValue = nil end

    return PhotoWrites.each(context, LrApplication.activeCatalog(), {
        photo_ids = args.photo_ids,
        title = "Set Rating and Flag",
        write = function(call)
            if hasRating then call("setRawMetadata", "rating", ratingValue) end
            if hasFlag then call("setRawMetadata", "pickStatus", pickStatus) end
            if args.reason ~= nil then HandlerAiMetadata.writeReason(call, args.reason) end
        end,
    })
end

function OrganizationHandler.setColorLabel(args, context)
    return PhotoWrites.each(context, LrApplication.activeCatalog(), {
        photo_ids = args.photo_ids,
        title = "Set Color Label",
        write = function(call) call("setRawMetadata", "colorNameForLabel", args.color_label) end,
    })
end

return OrganizationHandler
