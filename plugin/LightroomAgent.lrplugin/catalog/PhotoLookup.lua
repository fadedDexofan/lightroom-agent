local PluginLoader = require "PluginLoader"
local PathForms = PluginLoader.load "shared/PathForms"
local PhotoId = PluginLoader.load "catalog/PhotoId"
local Reply = PluginLoader.load "shared/Reply"

local PhotoLookup = {}

function PhotoLookup.findByPath(catalog, path, caseSensitive)
    local photo = catalog:findPhotoByPath(path, caseSensitive)
    if photo or PathForms.isAscii(path) then return photo end
    local nfd = PathForms.toNfd(path)
    if nfd ~= path then
        photo = catalog:findPhotoByPath(nfd, caseSensitive)
        if photo then return photo end
    end
    local nfc = PathForms.toNfc(path)
    if nfc ~= path then return catalog:findPhotoByPath(nfc, caseSensitive) end
    return nil
end

function PhotoLookup.inCatalog(catalog, photos)
    if #photos == 0 then return {} end
    local raw = catalog:batchGetRawMetadata(photos, { "uuid" }) or {}
    local result = {}
    for _, photo in ipairs(photos) do
        if (raw[photo] or {}).uuid ~= nil then result[#result + 1] = photo end
    end
    return result
end

function PhotoLookup.masterOf(photo) return photo:getRawMetadata("masterPhoto") or photo end

function PhotoLookup.copyMaster(photo)
    if photo:getRawMetadata("isVirtualCopy") ~= true then return end
    local master = photo:getRawMetadata("masterPhoto")
    if master and PhotoId.of(master) ~= PhotoId.of(photo) then return master end
end

local function localIdOf(id)
    if type(id) == "number" then return id end
    if type(id) == "string" and id:match("^[1-9]%d*$") then return tonumber(id) end
    return nil
end

function PhotoLookup.resolveMany(catalog, photoIds)
    local results = {}
    local byLocalId, byPath = {}, {}
    local unverified, keyOf = {}, {}

    for i, id in ipairs(photoIds) do
        results[i] = { id = id, photo = nil }
        local localId = localIdOf(id)
        if localId then
            local key = tostring(localId)
            if byLocalId[key] == nil then
                byLocalId[key] = false
                local photo = catalog:getPhotoByLocalId(localId)
                if photo then
                    unverified[#unverified + 1] = photo
                    keyOf[photo] = key
                end
            end
        elseif byPath[id] == nil then
            byPath[id] = false
            local photo = PhotoLookup.findByPath(catalog, id)
            if photo and PathForms.same(photo:getRawMetadata("path"), id) then
                byPath[id] = PhotoLookup.masterOf(photo)
            end
        end
    end

    for _, photo in ipairs(PhotoLookup.inCatalog(catalog, unverified)) do
        byLocalId[keyOf[photo]] = photo
    end

    for i, id in ipairs(photoIds) do
        local localId = localIdOf(id)
        if localId then
            results[i].photo = byLocalId[tostring(localId)] or nil
        else
            results[i].photo = byPath[id] or nil
        end
    end

    return results
end

function PhotoLookup.resolveDistinct(catalog, photoIds)
    local resolved = PhotoLookup.resolveMany(catalog, photoIds)
    local entries, notFound, seen, missed = {}, {}, {}, {}
    for _, entry in ipairs(resolved) do
        if not entry.photo then
            if not missed[tostring(entry.id)] then
                missed[tostring(entry.id)] = true
                notFound[#notFound + 1] = entry.id
            end
        elseif not seen[entry.photo] then
            seen[entry.photo] = true
            entries[#entries + 1] = entry
        end
    end
    return entries, notFound, resolved
end

function PhotoLookup.resolveOne(catalog, photoId) return PhotoLookup.resolveMany(catalog, { photoId })[1].photo end

function PhotoLookup.requireOne(catalog, photoId)
    local photo = PhotoLookup.resolveOne(catalog, photoId)
    if not photo then Reply.notFound(photoId) end
    return photo
end

return PhotoLookup
