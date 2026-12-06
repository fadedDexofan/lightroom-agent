local LrApplication = import "LrApplication"
local LrTasks = import "LrTasks"

local PluginLoader = require "PluginLoader"
local CatalogWrite = PluginLoader.load "catalog/CatalogWrite"
local KeywordTree = PluginLoader.load "catalog/KeywordTree"
local Reply = PluginLoader.load "shared/Reply"
local Log = PluginLoader.load "shared/Log"
local Paging = PluginLoader.load "catalog/Paging"

local KeywordsHandler = {}

-- Lists the catalog's keyword hierarchy as a flat, paginated list of full
-- paths, so a client can pick existing keywords (set_keywords accepts the same
-- "Parent|Child" paths) instead of guessing names and creating duplicates.
-- A hierarchy can hold thousands of keywords, so `query` narrows the list to
-- keywords whose name or a synonym contains the text, and `paths_only` returns
-- bare path strings instead of one object per keyword.
function KeywordsHandler.listKeywords(args)
    local catalog = LrApplication.activeCatalog()

    local parentParts = nil
    if args.parent ~= nil then parentParts = KeywordTree.split(args.parent) end

    local query = nil
    if args.query ~= nil then query = KeywordTree.fold(args.query) end

    local pathsOnly = args.paths_only == true

    local function matches(name, synonyms)
        if not query then return true end
        if KeywordTree.fold(name):find(query, 1, true) then return true end
        for _, synonym in ipairs(synonyms) do
            if KeywordTree.fold(synonym):find(query, 1, true) then return true end
        end
        return false
    end

    local window = Paging.window(args)
    local total = 0
    local slice = {}

    catalog:withReadAccessDo(function()
        local root = nil
        if parentParts then
            root = KeywordTree.resolve(catalog, parentParts)
            if not root then Reply.refuse("Keyword not found: " .. KeywordTree.join(parentParts)) end
        end

        KeywordTree.walk(catalog, root, function(keyword, path, attributes)
            local name = attributes.keywordName or keyword:getName()
            local synonyms = attributes.synonyms or {}
            if query and not matches(name, synonyms) then return end

            total = total + 1
            if not window:holds(total) then return end
            if pathsOnly then
                table.insert(slice, path)
            else
                table.insert(slice, {
                    path = path,
                    name = name,
                    synonyms = synonyms,
                    include_on_export = attributes.includeOnExport,
                })
            end
        end)
    end)

    local page = window:over(total)

    Log.info(string.format("Found %d keywords, returning %d", page.count, #slice))

    return {
        count = page.count,
        keywords = slice,
        has_more = page.has_more,
    }
end

-- Renames one keyword in place: every photo tagged with it shows the new name,
-- and its parent, children and synonyms are unchanged. A plain name must match
-- exactly one keyword; a "Parent|Child" path addresses it directly.
function KeywordsHandler.renameKeyword(args, context)
    -- Trimmed like a level of a path, so the keyword is found again by name.
    local newName = KeywordTree.trim(args.new_name)

    local catalog = LrApplication.activeCatalog()
    local keyword, oldPath, newPath, photoCount, tempName

    local function findKeyword()
        local found, problem = KeywordTree.find(catalog, args.keyword)
        if not found then Reply.refuse(problem) end
        return found
    end

    catalog:withReadAccessDo(function() keyword = findKeyword() end)
    photoCount = #(keyword:getPhotos() or {})

    CatalogWrite.run(context, catalog, "Rename Keyword", function()
        keyword = findKeyword()

        local currentName = keyword:getName()
        if currentName == newName then Reply.refuse("Keyword is already named '" .. newName .. "'") end

        -- Lightroom matches names ignoring case, so a sibling "callie" would
        -- clash with "Callie"; the keyword itself does not.
        local parent = keyword:getParent()
        local clash = KeywordTree.findChild(catalog, parent, newName)
        if clash and clash ~= keyword then
            Reply.refuse(
                "A keyword named '"
                    .. clash:getName()
                    .. "' already exists at "
                    .. KeywordTree.pathOf(clash)
                    .. "; rename cannot merge keywords"
            )
        end

        oldPath = KeywordTree.pathOf(keyword)
        -- Built rather than read back: until this transaction commits,
        -- getName() still returns the old name.
        newPath = parent and (KeywordTree.pathOf(parent) .. KeywordTree.SEPARATOR .. newName) or newName
        -- Lightroom silently ignores a rename that changes only the case, so
        -- that goes through a temporary name, committed first.
        if KeywordTree.fold(currentName) == KeywordTree.fold(newName) then
            tempName = newName .. " (renaming)"
            local n = 1
            while KeywordTree.findChild(catalog, parent, tempName) do
                n = n + 1
                tempName = string.format("%s (renaming %d)", newName, n)
            end
            if not CatalogWrite.call(context, keyword, "setAttributes", { keywordName = tempName }) then
                error("Lightroom refused to rename keyword '" .. oldPath .. "' to '" .. tempName .. "'")
            end
        else
            if not CatalogWrite.call(context, keyword, "setAttributes", { keywordName = newName }) then
                error("Lightroom refused to rename keyword '" .. oldPath .. "' to '" .. newName .. "'")
            end
        end
    end)

    if tempName then
        -- LrTasks.pcall, not pcall: a write gate yields, and Lua 5.1's pcall
        -- cannot yield, so withWriteAccessDo fails inside it with "must be
        -- called from within an LrTask".
        local ok, err = LrTasks.pcall(function()
            CatalogWrite.run(context, catalog, "Rename Keyword", function()
                if not CatalogWrite.call(context, keyword, "setAttributes", { keywordName = newName }) then
                    error("Lightroom refused the final rename to '" .. newName .. "'")
                end
            end)
        end)
        if not ok then
            error(
                string.format(
                    "Keyword '%s' was left named '%s' while changing its case: %s",
                    oldPath,
                    tempName,
                    Reply.messageOf(err)
                )
            )
        end
    end

    Log.info(string.format("Renamed keyword %s to %s (%d photos)", oldPath, newPath, photoCount))

    return {
        old_path = oldPath,
        new_path = newPath,
        photo_count = photoCount,
    }
end

local function synonymsOf(keyword) return keyword:getAttributes().synonyms or {} end

local function foldedSet(list)
    local set = {}
    for _, entry in ipairs(list) do
        set[KeywordTree.fold(entry)] = true
    end
    return set
end

local function quoted(list)
    local parts = {}
    for i, entry in ipairs(list) do
        parts[i] = "'" .. entry .. "'"
    end
    return #parts > 0 and table.concat(parts, ", ") or "none"
end

local function sameEntries(a, b)
    if #a ~= #b then return false end
    local left, right = { unpack(a) }, { unpack(b) }
    table.sort(left)
    table.sort(right)
    for i = 1, #left do
        if left[i] ~= right[i] then return false end
    end
    return true
end

local function trimmed(list)
    local entries = {}
    for i, entry in ipairs(list) do
        entries[i] = KeywordTree.trim(entry)
    end
    return entries
end

local function changedSynonyms(current, add, remove)
    local removing = foldedSet(remove)
    for _, entry in ipairs(add) do
        if removing[KeywordTree.fold(entry)] then
            Reply.refuse("Synonym '" .. entry .. "' is both added and removed")
        end
    end
    local present = foldedSet(current)
    local skipped = { had = {}, lacked = {}, repeated = {} }
    for _, entry in ipairs(remove) do
        local folded = KeywordTree.fold(entry)
        if present[folded] then
            present[folded] = nil
        else
            skipped.lacked[#skipped.lacked + 1] = entry
        end
    end
    local result, held = {}, {}
    for _, entry in ipairs(current) do
        if not removing[KeywordTree.fold(entry)] then
            result[#result + 1] = entry
            held[KeywordTree.fold(entry)] = "had"
        end
    end
    for _, entry in ipairs(add) do
        local folded = KeywordTree.fold(entry)
        local reason = held[folded]
        if reason then
            skipped[reason][#skipped[reason] + 1] = entry
        else
            result[#result + 1] = entry
            held[folded] = "repeated"
        end
    end
    return result, skipped
end

function KeywordsHandler.setKeywordSynonyms(args, context)
    local catalog = LrApplication.activeCatalog()
    local keyword, path, expected, skipped

    CatalogWrite.run(context, catalog, "Set Keyword Synonyms", function()
        local found, problem = KeywordTree.find(catalog, args.keyword)
        if not found then Reply.refuse(problem) end
        keyword, path = found, KeywordTree.pathOf(found)
        local current = synonymsOf(keyword)
        expected, skipped = changedSynonyms(current, trimmed(args.add or {}), trimmed(args.remove or {}))
        if sameEntries(current, expected) then return CatalogWrite.NOTHING end
        if not CatalogWrite.call(context, keyword, "setAttributes", { synonyms = expected }) then
            error("Lightroom refused to set the synonyms of keyword '" .. path .. "'")
        end
    end)

    local reasons = {}
    if #skipped.had > 0 then reasons[#reasons + 1] = "already present " .. quoted(skipped.had) end
    if #skipped.repeated > 0 then reasons[#reasons + 1] = "repeated in this call " .. quoted(skipped.repeated) end
    if #skipped.lacked > 0 then reasons[#reasons + 1] = "not present " .. quoted(skipped.lacked) end
    if #reasons > 0 then
        context:warn("Skipped synonyms of keyword '" .. path .. "': " .. table.concat(reasons, "; "))
    end

    local stored
    catalog:withReadAccessDo(function() stored = synonymsOf(keyword) end)
    if not sameEntries(stored, expected) then
        error(
            string.format(
                "Lightroom shows the synonyms of keyword '%s' as %s, not %s",
                path,
                quoted(stored),
                quoted(expected)
            )
        )
    end

    Log.info(string.format("Set the synonyms of keyword %s to %s", path, quoted(stored)))

    return {
        path = path,
        synonyms = stored,
    }
end

return KeywordsHandler
