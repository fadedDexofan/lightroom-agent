local LrStringUtils = import "LrStringUtils"

local PluginLoader = require "PluginLoader"
local Reply = PluginLoader.load "shared/Reply"

local KeywordTree = {}

KeywordTree.SEPARATOR = "|"

function KeywordTree.fold(s) return LrStringUtils.lower(s) end

function KeywordTree.trim(s) return (s:gsub("^%s+", ""):gsub("%s+$", "")) end
local trim = KeywordTree.trim

function KeywordTree.isPath(name) return type(name) == "string" and name:find(KeywordTree.SEPARATOR, 1, true) ~= nil end

function KeywordTree.split(path)
    local parts = {}
    for segment in (path .. KeywordTree.SEPARATOR):gmatch("(.-)|") do
        local name = trim(segment)
        if name == "" then Reply.refuse("Invalid keyword path (empty level): " .. path) end
        parts[#parts + 1] = name
    end
    return parts
end

function KeywordTree.join(parts) return table.concat(parts, KeywordTree.SEPARATOR) end

function KeywordTree.pathOf(keyword)
    local names = {}
    local current = keyword
    while current do
        table.insert(names, 1, current:getName())
        current = current:getParent()
    end
    return KeywordTree.join(names)
end

function KeywordTree.children(catalog, parent)
    if parent then return parent:getChildren() or {} end
    return catalog:getKeywords() or {}
end

function KeywordTree.findChild(catalog, parent, name)
    local folded = KeywordTree.fold(name)
    for _, child in ipairs(KeywordTree.children(catalog, parent)) do
        if KeywordTree.fold(child:getName()) == folded then return child end
    end
    return nil
end

local function indexByName(keywords)
    local index = {}
    for _, child in ipairs(keywords) do
        local folded = KeywordTree.fold(child:getName())
        if index[folded] == nil then index[folded] = child end
    end
    return index
end

function KeywordTree.resolver(catalog)
    local top = {}
    local indexes = {}
    return function(parts)
        local current = nil
        for i, name in ipairs(parts) do
            local key = current or top
            indexes[key] = indexes[key] or indexByName(KeywordTree.children(catalog, current))
            local child = indexes[key][KeywordTree.fold(name)]
            if not child then return nil, i - 1 end
            current = child
        end
        return current, #parts
    end
end

function KeywordTree.resolve(catalog, parts) return KeywordTree.resolver(catalog)(parts) end

function KeywordTree.walk(catalog, root, visit)
    local function descend(parent, prefix)
        local kids = {}
        for _, child in ipairs(KeywordTree.children(catalog, parent)) do
            local attributes = child:getAttributes() or {}
            local name = attributes.keywordName or child:getName()
            kids[#kids + 1] = {
                keyword = child,
                name = name,
                lower = KeywordTree.fold(name),
                attributes = attributes,
            }
        end
        table.sort(kids, function(a, b)
            if a.lower ~= b.lower then return a.lower < b.lower end
            return a.name < b.name
        end)
        for _, kid in ipairs(kids) do
            local path = prefix .. kid.name
            visit(kid.keyword, path, kid.attributes)
            descend(kid.keyword, path .. KeywordTree.SEPARATOR)
        end
    end

    if root then
        descend(root, KeywordTree.pathOf(root) .. KeywordTree.SEPARATOR)
    else
        descend(nil, "")
    end
end

local function matchesOf(catalog, foldedNames)
    local matches = {}
    for folded in pairs(foldedNames) do
        matches[folded] = {}
    end
    KeywordTree.walk(catalog, nil, function(keyword, path, attributes)
        local found = matches[KeywordTree.fold(attributes.keywordName or keyword:getName())]
        if found then found[#found + 1] = { keyword = keyword, path = path } end
    end)
    return matches
end

local function chosen(name, matches)
    if #matches == 0 then return { problem = "Keyword not found: " .. name } end
    if #matches > 1 then
        local paths = {}
        for _, match in ipairs(matches) do
            paths[#paths + 1] = match.path
        end
        return { problem = "Keyword is ambiguous, give its path: " .. name .. " (" .. table.concat(paths, ", ") .. ")" }
    end
    return { keyword = matches[1].keyword }
end

function KeywordTree.findAll(catalog, namesOrPaths)
    local resolve = KeywordTree.resolver(catalog)
    local results, bare = {}, {}
    for i, nameOrPath in ipairs(namesOrPaths) do
        if KeywordTree.isPath(nameOrPath) then
            local parts = KeywordTree.split(nameOrPath)
            local keyword = resolve(parts)
            results[i] = keyword and { keyword = keyword }
                or { problem = "Keyword not found: " .. KeywordTree.join(parts) }
        else
            bare[KeywordTree.fold(trim(nameOrPath))] = true
        end
    end
    if next(bare) then
        local matches = matchesOf(catalog, bare)
        for i, nameOrPath in ipairs(namesOrPaths) do
            if not results[i] then
                local name = trim(nameOrPath)
                results[i] = chosen(name, matches[KeywordTree.fold(name)])
            end
        end
    end
    return results
end

function KeywordTree.find(catalog, nameOrPath)
    local result = KeywordTree.findAll(catalog, { nameOrPath })[1]
    return result.keyword, result.problem
end

return KeywordTree
