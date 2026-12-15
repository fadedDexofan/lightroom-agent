local LrApplication = import "LrApplication"
local LrApplicationView = import "LrApplicationView"
local LrDate = import "LrDate"
local LrTasks = import "LrTasks"

local PluginLoader = require "PluginLoader"
local CatalogWrite = PluginLoader.load "catalog/CatalogWrite"
local DevelopSession = PluginLoader.load "develop/DevelopSession"
local PhotoRecord = PluginLoader.load "catalog/PhotoRecord"
local PhotoSources = PluginLoader.load "catalog/PhotoSources"
local Log = PluginLoader.load "shared/Log"
local PhotoLookup = PluginLoader.load "catalog/PhotoLookup"
local Reply = PluginLoader.load "shared/Reply"

local Handler = {}

local SELECT_TIMEOUT_SECONDS = 30
local RESELECT_SECONDS = 2
local CONFIRM_SECONDS = 10
Handler.CLEANUP_SECONDS = SELECT_TIMEOUT_SECONDS + CONFIRM_SECONDS
Handler.CONFIRMED = "removal_confirmed"

local VIEW_RESTORE = {
    timeoutSeconds = SELECT_TIMEOUT_SECONDS,
    reselectSeconds = RESELECT_SECONDS,
}

local function checkedPhotos(catalog, entries, resolved)
    local photos, seen, masters = {}, {}, {}
    for i, entry in ipairs(entries) do
        photos[i] = entry.photo
        seen[entry.photo] = true
    end
    catalog:withReadAccessDo(function()
        local raw = catalog:batchGetRawMetadata(photos, {
            "virtualCopies",
            "masterPhoto",
            "isVirtualCopy",
            "isInStackInFolder",
            "stackInFolderIsCollapsed",
            "topOfStackInFolderContainingPhoto",
        }) or {}
        for _, entry in ipairs(resolved) do
            local info = entry.photo and raw[entry.photo] or {}
            if tonumber(entry.id) == nil and (info.isVirtualCopy or #(info.virtualCopies or {}) > 0) then
                Reply.refuse(
                    "The path "
                        .. tostring(entry.id)
                        .. " names a master and its virtual copies; "
                        .. "pass each photo's numeric id instead"
                )
            end
        end
        for _, photo in ipairs(photos) do
            local info = raw[photo] or {}
            if info.isVirtualCopy and info.masterPhoto and not seen[info.masterPhoto] then
                masters[info.masterPhoto] = true
            end
            for _, copy in ipairs(info.virtualCopies or {}) do
                if not seen[copy] then
                    Reply.refuse("Include every virtual copy when removing its master from the catalog")
                end
            end
            if info.isInStackInFolder and info.stackInFolderIsCollapsed then
                local top = info.topOfStackInFolderContainingPhoto
                Reply.refuse(
                    "Photo "
                        .. PhotoRecord.idOf(photo)
                        .. " is in a collapsed stack whose top photo is "
                        .. tostring(PhotoRecord.idOf(top))
                        .. "; expand the stack in Lightroom first, then call again"
                        .. " (Lightroom cannot select a collapsed stack's hidden photos, and removing its top alone"
                        .. " could remove the whole stack)"
                )
            end
        end
    end)
    return photos, masters
end

local function ids(photos)
    local set = {}
    for _, photo in ipairs(photos) do
        set[photo.localIdentifier] = true
    end
    return set
end

local function family(master) return ids(master:getRawMetadata("virtualCopies")) end

local function observeRemoval(catalog, photos, masters, selection, temporary)
    local removing = ids(photos)
    local expectedCount = #catalog:getAllPhotos() - #photos
    local keep, seen, families = {}, {}, {}
    local function protect(id)
        if not removing[id] and not seen[id] then
            keep[#keep + 1] = id
            seen[id] = true
        end
    end
    for _, photo in ipairs(selection) do
        protect(photo.localIdentifier)
    end
    for master in pairs(masters) do
        protect(master.localIdentifier)
        families[master] = family(master)
        for id in pairs(families[master]) do
            protect(id)
        end
    end
    local confirmedIds
    local function confirmed()
        for master in pairs(families) do
            for id in pairs(family(master)) do
                if removing[id] then return false end
            end
        end
        if temporary then return true end
        local all = catalog:getAllPhotos()
        if #all ~= expectedCount then return false end
        local present = ids(all)
        for id in pairs(removing) do
            if present[id] then return false end
        end
        confirmedIds = present
        return true
    end
    local function survivors(view)
        local present = confirmedIds
        local countChanged = false
        if not present then
            local all = catalog:getAllPhotos()
            present = ids(all)
            countChanged = #all ~= expectedCount
        end
        local missing = {}
        for master, before in pairs(families) do
            if present[master.localIdentifier] then
                local after = family(master)
                for id in pairs(before) do
                    if not after[id] then present[id] = nil end
                end
            end
        end
        for _, id in ipairs(keep) do
            if not present[id] then missing[#missing + 1] = tostring(id) end
        end
        if view then
            local retained = {}
            for _, photo in ipairs(selection) do
                if present[photo.localIdentifier] and not removing[photo.localIdentifier] then
                    retained[#retained + 1] = photo
                end
            end
            view.selection = retained
        end
        if #missing > 0 then
            error(
                "Photos outside the requested removal are missing from the catalog: " .. table.concat(missing, ", "),
                0
            )
        end
        if view and countChanged then
            error("The catalog photo count did not drop by " .. #photos .. " as expected", 0)
        end
    end
    return confirmed, survivors
end

local function remove(context, catalog, state, photos, masters, cleanup)
    local sendBy = (cleanup and cleanup.deadline or context.deadline) - CONFIRM_SECONDS
    LrApplicationView.switchToModule("library")
    LrApplicationView.gridView()
    local folders = PhotoSources.foldersOf(catalog, photos)
    local inFolders = folders ~= nil and DevelopSession.showSources(catalog, state, folders)
    if not inFolders and not DevelopSession.showSources(catalog, state, { catalog.kAllPhotos }) then
        Reply.refuse("Lightroom did not show the photos' folders or All Photographs; nothing was removed")
    end
    Log.info(
        string.format(
            "remove_photos_from_catalog: selecting %d photo(s) in %s",
            #photos,
            inFolders and (#folders .. " folder(s)") or "All Photographs"
        )
    )
    if
        not DevelopSession.selectExactly(
            catalog,
            photos[1],
            photos,
            math.min(SELECT_TIMEOUT_SECONDS, sendBy - LrDate.currentTime()),
            RESELECT_SECONDS
        )
    then
        Reply.refuse("Lightroom did not select exactly the requested photos; nothing was removed")
    end
    local view = state.view
    local gone, survivors = observeRemoval(catalog, photos, masters, view.selection, cleanup ~= nil)
    local sent, problem, written =
        context.ledger:attempt(CatalogWrite.removeFromCatalog, context, catalog, photos, cleanup, sendBy)
    if not sent and #written == 0 then error(problem, 0) end
    state.view = nil
    local confirmed = DevelopSession.waitFor(function()
        local read, absent = LrTasks.pcall(gone)
        return read and absent
    end, CONFIRM_SECONDS)
    if confirmed then
        state.view = view
    else
        context:warn(
            "Removal was not confirmed. The source and selection were left in Library because Lightroom may still remove the selected photos. Check the catalog before changing the selection or taking another action."
        )
    end
    local checked, issue = LrTasks.pcall(survivors, state.view)
    if not checked then
        if confirmed then Reply.refuse(Reply.messageOf(issue), Handler.CONFIRMED) end
        context:warn(Reply.messageOf(issue))
    end
    if not sent and not confirmed then error(problem, 0) end
    if not confirmed then
        error("Lightroom did not remove every requested photo; check the catalog before retrying", 0)
    end
end

local function verifiedMaster(copy, identity)
    local master = PhotoLookup.copyMaster(copy)
    if
        PhotoRecord.idOf(copy) ~= identity.copy_photo_id
        or not master
        or PhotoRecord.idOf(master) ~= identity.master_photo_id
    then
        Reply.refuse("The temporary copy could not be identified")
    end
    if not family(master)[copy.localIdentifier] then
        Reply.refuse("The temporary copy was not in its master's virtual copies")
    end
    return master
end

function Handler.removeTemporary(context, catalog, state, copy, identity)
    local deadline = LrDate.currentTime() + Handler.CLEANUP_SECONDS
    local verified, result = LrTasks.pcall(verifiedMaster, copy, identity)
    if not verified then
        for _, photo in ipairs(catalog:getAllPhotos()) do
            if PhotoRecord.idOf(photo) == identity.copy_photo_id then error(result, 0) end
        end
        return
    end
    local master = result
    local cleanup = { copy = copy, master = master, deadline = deadline }
    local resolved = { { id = identity.copy_photo_id, photo = copy } }
    local photos = checkedPhotos(catalog, resolved, resolved)
    remove(context, catalog, state, photos, { [master] = true }, cleanup)
end

function Handler.removePhotos(args, context)
    local catalog = LrApplication.activeCatalog()
    local entries, notFound, resolved = PhotoLookup.resolveDistinct(catalog, args.photo_ids)
    if #entries == 0 then return Reply.parts({ not_found = notFound }) end
    local photos, masters = checkedPhotos(catalog, entries, resolved)
    return DevelopSession.run(context, catalog, VIEW_RESTORE, function(state)
        remove(context, catalog, state, photos, masters)
        return Reply.parts({ data = { removed = #photos }, not_found = notFound })
    end)
end

return Handler
