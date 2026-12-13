local LrApplicationView = import "LrApplicationView"
local LrSelection = import "LrSelection"
local LrDate = import "LrDate"
local LrDevelopController = import "LrDevelopController"
local LrFileUtils = import "LrFileUtils"
local LrPathUtils = import "LrPathUtils"
local LrTasks = import "LrTasks"

local PluginLoader = require "PluginLoader"
local Contract = PluginLoader.load "Contract"
local DevelopSession = PluginLoader.load "develop/DevelopSession"
local PhotoLookup = PluginLoader.load "catalog/PhotoLookup"
local Reply = PluginLoader.load "shared/Reply"

local CatalogWrite = {}

CatalogWrite.WAIT_SECONDS = Contract.CATALOG_WRITE_WAIT_SECONDS
CatalogWrite.NOTHING = {}

local RAISE_INSIDE_GATE = {
    applyDevelopSettings = { rolledBack = true, observed = "LrC 16.0, facts pass 2 (w): a develop setting" },
    setRawMetadata = { rolledBack = true, observed = "LrC 16.0, facts pass 2 (w): rating; gate rows D2: gps" },
    createCollectionSet = { rolledBack = true, observed = "LrC 16.0, facts pass 2 (w)" },
    addPhotos = { rolledBack = true, observed = "LrC 16.0, facts pass 2 (w): a photo added to a collection" },
    createKeyword = { rolledBack = true, observed = "LrC 16.0, gate rows 2026-11-16" },
    createDevelopSnapshot = { rolledBack = true, observed = "LrC 16.0, gate rows 2026-11-16" },
    setAttributes = { rolledBack = true, observed = "LrC 16.0, gate rows D2: a keyword's rename" },
    createCollection = { rolledBack = true, observed = "LrC 16.0, gate rows D2" },
    createSmartCollection = { rolledBack = true, observed = "LrC 16.0, gate rows D2" },
    removePhotos = { rolledBack = true, observed = "LrC 16.0, gate rows D2: photos removed from a collection" },
    addKeyword = { rolledBack = true, observed = "LrC 16.0, gate rows D2" },
    removeKeyword = { rolledBack = true, observed = "LrC 16.0, gate rows D2" },
    setPropertyForPlugin = { rolledBack = true, observed = "LrC 16.0, gate rows D2" },
    addPhoto = { rolledBack = false, observed = "LrC 16.0, gate rows 2026-11-16: the photo stays in the catalog" },
    applyDevelopPreset = { rolledBack = false, observed = "LrC 16.0, gate rows 2026-11-16: the preset's settings stay" },
    deleteAllEmptyMasks = {
        rolledBack = false,
        observed = "LrC 16.0, gate rows 2026-11-16: the empty group stays deleted",
    },
    applyDevelopSnapshot = { rolledBack = false, observed = "LrC 16.0, gate rows D2: the snapshot's settings stay" },
    deleteDevelopSnapshot = { rolledBack = false, observed = "LrC 16.0, gate rows D2: the snapshot stays deleted" },
    updateAISettings = {
        rolledBack = false,
        observed = "LrC 16.0, gate rows 2026-11-16: the compute runs outside the transaction",
    },
}

local function unlessStopped(context, what)
    local before = "writing " .. what
    context:requireRunning(before)
    return function() context:requireRunning(before) end
end

local function throughGate(context, catalog, title, fn)
    DevelopSession.commitPendingEdits()
    local returned
    local startedAt = LrDate.currentTime()
    local entered = false
    local outcome = catalog:withWriteAccessDo(title, function()
        entered = true
        context:phaseSince("gate_wait", startedAt, title)
        returned = fn()
    end, { timeout = CatalogWrite.WAIT_SECONDS })
    if not entered then context:phaseSince("gate_wait", startedAt, title) end
    if outcome == "aborted" then
        Reply.refuse(
            "The catalog stayed busy with another write for "
                .. CatalogWrite.WAIT_SECONDS
                .. " s, so Lightroom did not run "
                .. title
        )
    end
    if returned ~= CatalogWrite.NOTHING then context.ledger:record(title) end
end

function CatalogWrite.run(context, catalog, title, fn)
    local again = unlessStopped(context, title)
    throughGate(context, catalog, title, function()
        again()
        return fn()
    end)
end

local function settingsWrite(gate, context, catalog, photo, title, settingsFor)
    gate(context, catalog, title, function()
        local settings = settingsFor()
        if settings == nil then return CatalogWrite.NOTHING end
        CatalogWrite.call(context, photo, "applyDevelopSettings", settings, title)
    end)
end

function CatalogWrite.developSettings(...) settingsWrite(CatalogWrite.run, ...) end

function CatalogWrite.restoreSettings(...) settingsWrite(throughGate, ...) end

function CatalogWrite.call(context, object, method, ...)
    local raised = RAISE_INSIDE_GATE[method]
    if not (raised and raised.rolledBack) then context.ledger:record(method) end
    return object[method](object, ...)
end

local function recordAndCall(context, what, fn, ...)
    context.ledger:record(what)
    return fn(...)
end

local function nativeSettingsWrite(gate, context, catalog, photo, title, settingsFor)
    gate(context, catalog, title, function()
        local settings = settingsFor()
        if settings == nil then return CatalogWrite.NOTHING end
        recordAndCall(context, title, photo.applyDevelopSettings, photo, settings, title, false, true)
    end)
end

function CatalogWrite.nativeDevelopSettings(...) nativeSettingsWrite(CatalogWrite.run, ...) end

function CatalogWrite.restoreNativeSettings(...) nativeSettingsWrite(throughGate, ...) end

local function prepareInvocation(context, what)
    local again = unlessStopped(context, what)
    DevelopSession.commitPendingEdits()
    again()
end

function CatalogWrite.invoke(context, what, fn, ...)
    prepareInvocation(context, what)
    return recordAndCall(context, what, fn, ...)
end

function CatalogWrite.removeFromCatalog(context, catalog, photos, cleanup, sendBy)
    local what = "Remove from Catalog"
    local function running()
        if not cleanup then
            context:requireRunning("writing " .. what)
        elseif #photos ~= 1 or photos[1] ~= cleanup.copy then
            Reply.refuse("The temporary copy could not be identified")
        end
        if LrDate.currentTime() >= sendBy then Reply.refuse("Too little time to confirm removal. Nothing was sent.") end
    end
    running()
    DevelopSession.commitPendingEdits()
    if cleanup and PhotoLookup.copyMaster(cleanup.copy) ~= cleanup.master then
        Reply.refuse("The selected photo is no longer the verified temporary copy")
    end
    if
        LrApplicationView.getCurrentModuleName() ~= "library"
        or not DevelopSession.selectionMatches(catalog, photos[1], photos)
    then
        Reply.refuse("The selection changed; nothing was removed")
    end
    running()
    return recordAndCall(context, what, LrSelection.removeFromCatalog)
end

function CatalogWrite.invokeGroup(context, items, reserve, fn)
    prepareInvocation(context, items[1].write)
    if reserve and context:timeLeft() < reserve then return false end
    for _, item in ipairs(items) do
        local mark = context.ledger:mark()
        context.ledger:record(item.write)
        item.written = context.ledger:since(mark)
    end
    fn()
    return true
end

function CatalogWrite.recordPending(context, what) context.ledger:record(what) end

local function prepareAlone(context, catalog, photo, what)
    local again = unlessStopped(context, what)
    DevelopSession.commitPendingEdits()
    DevelopSession.requireSelectedAlone(catalog, photo, what)
    again()
end

function CatalogWrite.createVirtualCopies(context, catalog, photo, name, reserve)
    local what = "createVirtualCopies"
    prepareAlone(context, catalog, photo, what)
    if reserve and context:timeLeft() < reserve then return end
    return recordAndCall(context, what, catalog.createVirtualCopies, catalog, name) or {}
end

function CatalogWrite.invokeAlone(context, catalog, photo, what, fn, ...)
    prepareAlone(context, catalog, photo, what)
    return recordAndCall(context, what, fn, ...)
end

function CatalogWrite.trackFolders(context, pending, path)
    local missing = {}
    while path and not pending[path] and not LrFileUtils.exists(path) do
        missing[#missing + 1] = path
        path = LrPathUtils.parent(path)
    end
    for index = #missing, 1, -1 do
        local folder = missing[index]
        local before = context.ledger:mark()
        CatalogWrite.recordPending(context, folder)
        pending[folder] = { path = folder, before = before, after = context.ledger:mark() }
    end
end

function CatalogWrite.confirmFolders(context, pending)
    local ordered, seen, created = {}, {}, {}
    for _, folder in pairs(pending) do
        ordered[#ordered + 1] = folder
    end
    table.sort(ordered, function(left, right) return left.before < right.before end)
    for _, folder in ipairs(ordered) do
        local path = folder.path
        local key = LrFileUtils.exists(path) == "directory" and LrPathUtils.standardizePath(path)
        if key and not seen[key] then
            seen[key] = true
            created[#created + 1] = path
        else
            context.ledger:undone(folder.before, folder.after)
        end
    end
    table.sort(created)
    return created
end

function CatalogWrite.createFolder(context, path)
    if LrFileUtils.exists(path) then return {} end
    prepareInvocation(context, path)
    local pending = {}
    CatalogWrite.trackFolders(context, pending, path)
    local ok, success, made = LrTasks.pcall(LrFileUtils.createAllDirectories, path)
    if ok and success and made == false then
        for _, folder in pairs(pending) do
            context.ledger:undone(folder.before, folder.after)
        end
        return {}
    end
    local created = CatalogWrite.confirmFolders(context, pending)
    if not ok then error("could not create folder " .. path .. ": " .. Reply.messageOf(success), 0) end
    if success and made == true and #created == 1 and created[1] == path then return created, pending[path] end
    return created
end

function CatalogWrite.copyFile(context, source, target)
    local mark = context.ledger:mark()
    local copied, problem = CatalogWrite.invoke(context, target, LrFileUtils.copy, source, target)
    if copied and LrFileUtils.exists(target) == "file" then return end
    if not LrFileUtils.exists(target) then context.ledger:undone(mark) end
    error("could not copy " .. source .. " to " .. target .. (problem and ": " .. tostring(problem) or ""), 0)
end

local function controllerWrite(again, context, catalog, photo, name, ...)
    DevelopSession.requireFunctions(context.title, "LrDevelopController", LrDevelopController, { name })
    DevelopSession.requireActive(catalog, photo, name)
    DevelopSession.requireSelectedAlone(catalog, photo, name)
    again()
    context.ledger:record(name, true)
    return LrDevelopController[name](...)
end

function CatalogWrite.develop(context, catalog, photo, name, ...)
    return controllerWrite(unlessStopped(context, name), context, catalog, photo, name, ...)
end

local function unchecked() end

function CatalogWrite.restoreDevelop(...) return controllerWrite(unchecked, ...) end

return CatalogWrite
