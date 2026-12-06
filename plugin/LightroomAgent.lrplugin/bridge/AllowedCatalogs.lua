local LrApplication = import "LrApplication"
local LrTasks = import "LrTasks"

local PluginLoader = require "PluginLoader"
local CatalogIdentity = PluginLoader.load "catalog/CatalogIdentity"
local Contract = PluginLoader.load "Contract"
local JsonValue = PluginLoader.load "shared/JsonValue"
local PathForms = PluginLoader.load "shared/PathForms"
local Reply = PluginLoader.load "shared/Reply"

local AllowedCatalogs = {}

local SETTING = Contract.ALLOWED_CATALOGS_SETTING

local function refuseForm()
    Reply.refuse(
        "This request's "
            .. SETTING
            .. " list is in a form the plug-in does not know, so nothing was run for this request"
    )
end

local function isAny(item, kind) return type(item) == "table" and item.any == kind end

local function comparable(text) return WIN_ENV and PathForms.folded(text) or PathForms.toNfc(text) end

local function hasShape(value, wanted, size)
    if type(value) ~= "table" then return false end
    local shape, count = JsonValue.shapeOf(value)
    return shape == wanted and (size == nil or count == size)
end

local function arrayOf(value)
    if not hasShape(value, "array") then refuseForm() end
    return value
end

local function isWildcard(value, kind) return isAny(value, kind) and hasShape(value, "object", 1) end

local function compiledName(name)
    if isWildcard(name, "names") then return name end
    local tokens = {}
    for _, part in ipairs(arrayOf(name)) do
        if type(part) == "string" then
            for _, character in ipairs(PathForms.characters(comparable(part))) do
                tokens[#tokens + 1] = character
            end
        elseif isWildcard(part, "run") or isWildcard(part, "character") then
            tokens[#tokens + 1] = part
        else
            refuseForm()
        end
    end
    return tokens
end

local function compiledEntry(entry)
    if not hasShape(entry, "object", 2) or type(entry.root) ~= "string" then refuseForm() end
    local names = {}
    for index, name in ipairs(arrayOf(entry.names)) do
        names[index] = compiledName(name)
    end
    return { root = comparable(entry.root), names = names }
end

local function sequenceMatches(pattern, items, span, matchesOne)
    local at, item, spanAt, spanEnd = 1, 1, nil, nil
    while item <= #items do
        if isAny(pattern[at], span) then
            spanAt, spanEnd = at, item
            at = at + 1
        elseif pattern[at] ~= nil and matchesOne(pattern[at], items[item]) then
            at, item = at + 1, item + 1
        elseif spanAt then
            spanEnd = spanEnd + 1
            at, item = spanAt + 1, spanEnd
        else
            return false
        end
    end
    while isAny(pattern[at], span) do
        at = at + 1
    end
    return at > #pattern
end

local function characterMatches(token, character) return token == character or isAny(token, "character") end

local function nameMatches(tokens, name)
    return sequenceMatches(tokens, PathForms.characters(comparable(name)), "run", characterMatches)
end

local function openCatalog()
    local path = CatalogIdentity.requireOf(LrApplication.activeCatalog()).path
    local root, names = PathForms.split(PathForms.absolute(path, "its path"))
    for _, name in ipairs(names) do
        if table.concat(PathForms.characters(name)) ~= name then Reply.refuse("its path is not valid UTF-8") end
    end
    return { path = path, root = comparable(root), names = names }
end

function AllowedCatalogs.requireOpenCatalogIn(list)
    local entries = {}
    for index, entry in ipairs(arrayOf(list)) do
        entries[index] = compiledEntry(entry)
    end
    local read, catalog = LrTasks.pcall(openCatalog)
    if not read then
        Reply.refuse(
            SETTING
                .. " is set and the open catalog could not be read, so nothing was run for this request: "
                .. Reply.messageOf(catalog)
        )
    end
    for _, entry in ipairs(entries) do
        if entry.root == catalog.root and sequenceMatches(entry.names, catalog.names, "names", nameMatches) then
            return
        end
    end
    Reply.refuse(
        "The open catalog " .. catalog.path .. " is not in " .. SETTING .. ", so nothing was run for this request"
    )
end

return AllowedCatalogs
