local M = { clock = 0 }

-- Make plugin sources requireable.
local sep = package.config:sub(1, 1)
local pluginRoot = "plugin" .. sep .. "LightroomAgent.lrplugin" .. sep .. "?.lua"
if not package.path:find(pluginRoot, 1, true) then package.path = package.path .. ";" .. pluginRoot end
package.preload.PluginLoader = function()
    return { load = function(path) return require(path) end }
end
package.preload["shared/Log"] = function()
    local function discard() end
    return {
        filePath = function() return "/Users/me/Documents/LrClassicLogs/LightroomAgent.log" end,
        info = discard,
        warn = discard,
        error = discard,
    }
end

function M.pluginLuaFiles()
    local files = {}
    for file in io.popen('cd "plugin/LightroomAgent.lrplugin" && find . -type f -name "*.lua"'):lines() do
        files[#files + 1] = file:sub(3)
    end
    table.sort(files)
    return files
end

-- Install a mock `import` global. Subsequent `import 'X'` calls return the mock for X.
-- Pure helper namespaces every spec gets unless it installs its own. lower is
-- ASCII-only here; Lightroom's folds Unicode.
local function cocoaOfPosix(posix) return posix - 978307200 end

M.FAR_EXPIRY_MS = 9999999999999

local defaultImports = {
    LrStringUtils = { lower = string.lower },
    LrTasks = { pcall = pcall },
    LrDate = { currentTime = function() return M.clock end, timeFromPosixDate = cocoaOfPosix },
    LrApplicationView = { getCurrentModuleName = function() return "library" end },
    LrDevelopController = {},
    LrSelection = {},
    LrFileUtils = {},
    LrPathUtils = { parent = function(path) return path:match("^(.+)/[^/]+$") end },
    LrProgressScope = function()
        return {
            setCancelable = function() end,
            setPortionComplete = function() end,
            setCaption = function() end,
            isCanceled = function() return false end,
            done = function() end,
        }
    end,
}

function M.leafName(path) return (path:match("([^/]*)$")) end

function M.removeExtension(path) return (path:gsub("%.[^./]*$", "")) end

local function range(first, last)
    local values = {}
    for value = first, last do
        values[#values + 1] = value
    end
    return values
end

function M.pageCases()
    local function case(name, args, first, last, hasMore)
        return { name = name, args = args, page = { count = 150, ids = range(first, last), has_more = hasMore } }
    end
    return {
        case("no limit takes the default 100", {}, 1, 100, true),
        case("limit 0 counts", { limit = 0 }, 1, 0, true),
        case("limit 0 at a nonzero offset", { limit = 0, offset = 149 }, 1, 0, true),
        case("a nonzero offset", { limit = 20, offset = 100 }, 101, 120, true),
        case("a nonzero offset to the end", { offset = 100 }, 101, 150, false),
        case("a limit past the total", { limit = 500 }, 1, 150, false),
        case("an offset past the end", { offset = 1000 }, 1, 0, false),
    }
end

function M.pageOf(result, itemsKey, idOf)
    local ids = {}
    for i, item in ipairs(result[itemsKey]) do
        ids[i] = idOf(item)
    end
    return { count = result.count, ids = ids, has_more = result.has_more }
end

local function clockedTasks(tasks)
    if tasks == nil or tasks.sleep == nil then return tasks end
    return setmetatable({
        sleep = function(seconds, ...)
            M.clock = M.clock + seconds
            return tasks.sleep(seconds, ...)
        end,
    }, { __index = tasks })
end

function M.installImport(modules)
    if modules.LrPathUtils and not modules.LrPathUtils.standardizePath then
        modules.LrPathUtils.standardizePath = function(path) return path end
    end
    package.loaded["catalog/CatalogWrite"] = nil
    package.loaded["export/ExportNames"] = nil
    package.loaded["export/DetailFolders"] = nil
    package.loaded["export/FreshThumbnail"] = nil
    M.clock = 0
    local tasks = clockedTasks(modules.LrTasks)
    if modules.LrDate and modules.LrDate.timeFromPosixDate == nil then
        modules.LrDate.timeFromPosixDate = cocoaOfPosix
    end
    _G.import = function(name)
        local m = name == "LrTasks" and tasks or modules[name]
        if m == nil then m = defaultImports[name] end
        if m == nil then error("No mock installed for import('" .. tostring(name) .. "')", 2) end
        return m
    end
end

local contexts = setmetatable({}, { __mode = "k" })

local function attempt(fn)
    local marks = {}
    for context in pairs(contexts) do
        marks[context] = context.ledger:mark()
    end
    local ok, err = pcall(fn)
    local written = {}
    for context in pairs(contexts) do
        for _, what in ipairs(context.ledger:since(marks[context] or 0)) do
            written[#written + 1] = what
        end
    end
    return ok, err, written
end

local function classOf(fn)
    local ok, err, written = attempt(fn)
    if ok then return "succeeded", err, written end
    local answer = require("shared/Reply").outcome(false, err, {
        ledger = { live = function() return written end },
        warnings = {},
    })
    if answer.result then return "not found", err, written end
    return answer.effect == "none" and "failed" or "unknown", err, written
end

local function expected(wanted, class, err, written)
    local Reply = require("shared/Reply")
    local detail = class == "succeeded" and "the call succeeded"
        or class == "not found" and "not found: " .. tostring(err)
        or #written > 0 and "the call wrote " .. table.concat(written, ", ") .. ": " .. Reply.messageOf(err)
        or "the call wrote nothing: " .. Reply.messageOf(err)
    error("expected " .. wanted .. ", but " .. detail, 3)
end

function M.failedOf(fn)
    local class, err, written = classOf(fn)
    if class ~= "failed" then expected("a failed outcome", class, err, written) end
    return require("shared/Reply").messageOf(err)
end

function M.unknownOf(fn)
    local class, err, written = classOf(fn)
    if class ~= "unknown" then expected("an unknown outcome", class, err, written) end
    return require("shared/Reply").messageOf(err)
end

function M.notFoundOf(fn)
    local class, err, written = classOf(fn)
    if class ~= "not found" then expected("not found", class, err, written) end
    return require("shared/Reply").notFoundOf(err)
end

function M.onePhoto(reply)
    if reply.data then return reply.data.results[1] end
    local item = (reply.failed or {})[1] or (reply.unknown or {})[1]
    if item then error(item.reason, 0) end
    if reply.not_found and reply.not_found[1] then require("shared/Reply").notFound(reply.not_found[1]) end
    error("the reply holds no photo", 0)
end

function M.catalogBusy(title)
    local aborting = { withWriteAccessDo = function() return "aborted" end }
    local _, err = pcall(require("catalog/CatalogWrite").run, M.requestContext(), aborting, title, function() end)
    return require("shared/Reply").messageOf(err)
end

function M.outcomeOf(fn, context)
    context = context or M.requestContext()
    local ok, value = pcall(fn, context)
    local answer = require("shared/Reply").outcome(ok, value, context)
    if answer.result then return "answered", answer.result, answer.created_folders end
    return answer.effect == "none" and "failed" or "unknown", answer.error, answer.created_folders
end

function M.admitMaskWrites(decision)
    package.loaded["masks/MaskWriteAdmission"] = {
        status = function() return {} end,
        requireAdmitted = function(_, _, family)
            if decision and decision.refuse and (decision.family == nil or decision.family == family) then
                require("shared/Reply").refuse(decision.refuse)
            end
        end,
    }
end

function M.requestContext(budgetSeconds, overrides)
    package.loaded["bridge/RequestContext"] = nil
    local RequestContext = require "bridge/RequestContext"
    local context = RequestContext.new("test", (budgetSeconds or 3600) * 1000, nil, M.FAR_EXPIRY_MS)
    contexts[context] = true
    context.report = function() end
    for key, value in pairs(overrides or {}) do
        context[key] = value
    end
    return context
end

function M.capturePhases(finally)
    local phases, durations = {}, {}
    local function discard() end
    package.loaded["shared/Log"] = {
        filePath = function() return "/Users/me/Documents/LrClassicLogs/LightroomAgent.log" end,
        info = function(message)
            local name, ms, detail = tostring(message):match("^Phase id=%S+ action=%S+ phase=(%S+) ms=(%d+)(.*)$")
            if name then
                phases[#phases + 1] = name .. detail
                durations[#durations + 1] = tonumber(ms)
            end
        end,
        warn = discard,
        error = discard,
    }
    finally(function() package.loaded["shared/Log"] = nil end)
    return phases, durations
end

function M.withFixtureSlider(fn)
    local keys = require("Contract").LOCAL_KEYS
    keys[#keys + 1] = { name = "local_Fixture", stored = "LocalFixture", scale = 100 }
    package.loaded["masks/LocalSliders"] = nil
    local ok, err = pcall(fn)
    keys[#keys] = nil
    package.loaded["masks/LocalSliders"] = nil
    if not ok then error(err, 0) end
end

local uuidCount = 0
defaultImports.LrUUID = {
    generateUUID = function()
        uuidCount = uuidCount + 1
        return string.format("%08x-0000-4000-8000-%012x", uuidCount, uuidCount)
    end,
}

-- Valid Lightroom SDK metadata keys. The real getRawMetadata/getFormattedMetadata
-- THROW on an unsupported key, taking down the enclosing withReadAccessDo.
-- Add genuinely-new SDK keys here.
local VALID_METADATA_KEYS = {}
for _, key in ipairs({
    -- File / catalog
    "fileName",
    "fileSize",
    "fileFormat",
    "bitDepth",
    "path",
    "dimensions",
    "rating",
    "colorNameForLabel",
    "pickStatus",
    "keywords",
    "uuid",
    "isVirtualCopy",
    "isExported",
    "smartPreviewInfo",
    "croppedDimensions",
    "dateTimeOriginalISO8601",
    "masterPhoto",
    "virtualCopies",
    "orientation",
    "isInStackInFolder",
    "stackInFolderIsCollapsed",
    "stackPositionInFolder",
    "topOfStackInFolderContainingPhoto",
    "stackInFolderMembers",
    -- EXIF
    "dateTimeOriginal",
    "dateTimeDigitized",
    "cameraMake",
    "cameraModel",
    "cameraSerialNumber",
    "lens",
    "isoSpeedRating",
    "focalLength",
    "focalLength35mm",
    "aperture",
    "shutterSpeed",
    "exposureBias",
    "exposureProgram",
    "meteringMode",
    "flash",
    "artist",
    "software",
    "gps",
    "gpsAltitude",
    -- IPTC content / location / rights
    "title",
    "caption",
    "headline",
    "location",
    "city",
    "stateProvince",
    "country",
    "isoCountryCode",
    "creator",
    "copyright",
    "copyrightState",
    "rightsUsageTerms",
    "copyrightInfoUrl",
    "creatorUrl",
    "altTextAccessibility",
    "extDescrAccessibility",
}) do
    VALID_METADATA_KEYS[key] = true
end

local FORMATTED_ONLY_METADATA_KEYS = { copyName = true }

local function readMetadata(meta, key)
    -- `__`-prefixed keys are test-internal sentinels (e.g. __appliedSettings)
    -- that specs read back to assert what a handler wrote; never SDK keys.
    if key:sub(1, 2) ~= "__" and not VALID_METADATA_KEYS[key] then
        error(
            "unsupported metadata key '"
                .. tostring(key)
                .. "' (add it to spec_helper VALID_METADATA_KEYS if it is a real SDK key)",
            2
        )
    end
    return meta[key]
end

local function readRawMetadata(meta, key)
    if FORMATTED_ONLY_METADATA_KEYS[key] then
        error("unsupported raw metadata key '" .. key .. "' (Lightroom reads it only through getFormattedMetadata)", 2)
    end
    return readMetadata(meta, key)
end

local function readFormattedMetadata(meta, key)
    if FORMATTED_ONLY_METADATA_KEYS[key] then return meta[key] end
    return readMetadata(meta, key)
end

local function copiedValue(value)
    if type(value) ~= "table" then return value end
    local copy = {}
    for key, inner in pairs(value) do
        copy[key] = copiedValue(inner)
    end
    return copy
end

-- Build a fake photo with the given metadata table.
-- meta keys correspond to keys passed to getRawMetadata / getFormattedMetadata / localIdentifier.
function M.fakePhoto(meta)
    if meta.fileFormat == nil then meta.fileFormat = "JPG" end
    if meta.uuid == nil and not meta.__dangling then
        meta.uuid = "uuid-" .. tostring(meta.localIdentifier or meta.id or "photo-id")
    end
    local photo = {
        localIdentifier = meta.localIdentifier or meta.id or "photo-id",
        getRawMetadata = function(_, key) return readRawMetadata(meta, key) end,
        getFormattedMetadata = function(_, key) return readFormattedMetadata(meta, key) end,
        getDevelopSettings = function() return meta.developSettings or {} end,
        addKeyword = function(_, kw)
            meta.__addedKeywords = meta.__addedKeywords or {}
            table.insert(meta.__addedKeywords, kw)
        end,
        removeKeyword = function(_, kw)
            meta.__removedKeywords = meta.__removedKeywords or {}
            table.insert(meta.__removedKeywords, kw)
        end,
        setRawMetadata = function(_, key, value) meta[key] = value end,
        applyDevelopPreset = function(_, preset, plugin)
            meta.__appliedPreset = preset
            meta.__appliedPresetPlugin = plugin
            meta.developSettings = meta.developSettings or {}
            for key, value in pairs(preset.stores or preset:getSetting()) do
                if key == "MaskGroupBasedCorrections" then
                    local masks = plugin == nil and copiedValue(meta.developSettings.MaskGroupBasedCorrections) or {}
                    for _, entry in ipairs(value) do
                        masks[#masks + 1] = copiedValue(entry)
                    end
                    meta.developSettings.MaskGroupBasedCorrections = masks
                else
                    meta.developSettings[key] = copiedValue(value)
                end
            end
        end,
        copySettings = function(_, kind, groups)
            if meta.copyFails then return false end
            meta.__copies = meta.__copies or {}
            table.insert(meta.__copies, { kind = kind, groups = groups })
            M.clipboard = {
                from = copiedValue(meta.developSettings or {}),
                kind = kind,
                groups = groups,
                whiteBalance = meta.whiteBalancePasted,
            }
            return true
        end,
        pasteSettings = function()
            local clipboard = M.clipboard
            if clipboard == nil then error("nothing to paste", 0) end
            meta.developSettings = meta.developSettings or {}
            meta.__writes = meta.__writes or {}
            table.insert(meta.__writes, "paste")
            for key, value in pairs(meta.pasteAlso or {}) do
                meta.developSettings[key] = value
            end
            if meta.pasteRefuses then return false end
            if clipboard.groups.look then
                for _, key in ipairs({ "CameraProfile", "Look" }) do
                    meta.developSettings[key] = copiedValue(clipboard.from[key])
                end
            end
            local pasted = clipboard.groups.whiteBalance and clipboard.whiteBalance or {}
            if next(pasted) ~= nil then
                for _, key in ipairs({ "Temperature", "Tint", "IncrementalTemperature", "IncrementalTint" }) do
                    meta.developSettings[key] = pasted[key]
                end
                meta.developSettings.WhiteBalance = pasted.WhiteBalance or meta.developSettings.WhiteBalance
            end
            meta.__pastedFrom = clipboard
            return true
        end,
        applyDevelopSettings = function(_, settings, historyName, flattenAutoNow)
            meta.developSettings = meta.developSettings or {}
            for key, value in pairs(settings) do
                meta.developSettings[key] = value
            end
            for key, value in pairs(meta.applyAlso or {}) do
                meta.developSettings[key] = value
            end
            for _, key in ipairs(meta.applyClears or {}) do
                meta.developSettings[key] = nil
            end
            meta.__writes = meta.__writes or {}
            table.insert(meta.__writes, "apply")
            meta.__appliedSettings = settings
            meta.__appliedHistoryName = historyName
            meta.__appliedFlattenAutoNow = flattenAutoNow
        end,
    }
    local ai = meta.__aiSettings
    if ai and not ai.methodMissing then
        photo.needsUpdateAISettings = function(self)
            assert(self == photo, "needsUpdateAISettings was not called on its photo")
            ai.asked = (ai.asked or 0) + 1
            if ai.onAsk then ai.onAsk() end
            if ai.answer then return ai.answer() end
            return ai.stale, ai.stale and { { nameForAnalytics = "masking", ok = false } } or {}
        end
    end
    -- Opt in with aiUpdate = "ok" | "error" | "nothing" | "fail" | "mixed".
    if meta.aiUpdate then
        photo.updateAISettings = function()
            meta.__aiUpdateCalls = (meta.__aiUpdateCalls or 0) + 1
            if meta.aiUpdate == "fail" then error("AI update failed") end
            if meta.aiUpdate == "mixed" then
                for _, correction in ipairs((meta.developSettings or {}).MaskGroupBasedCorrections or {}) do
                    local first = (correction.CorrectionMasks or {})[1]
                    if first and first.What == "Mask/Image" and first.MaskDigest == nil then first.ErrorReason = 1 end
                end
                return
            end
            if meta.aiUpdate ~= "ok" and meta.aiUpdate ~= "error" then return end
            for key, value in pairs(meta.aiAlso or {}) do
                meta.developSettings[key] = copiedValue(value)
            end
            for _, correction in ipairs((meta.developSettings or {}).MaskGroupBasedCorrections or {}) do
                for _, component in ipairs(correction.CorrectionMasks or {}) do
                    if component.What == "Mask/Image" and component.MaskDigest == nil then
                        component.MaskDigest = "digest-" .. tostring(photo.localIdentifier)
                        if meta.aiUpdate == "error" then component.ErrorReason = 1 end
                    end
                end
            end
        end
    end
    return photo
end

-- Build a fake keyword. opts: parent (fake keyword), synonyms, includeOnExport,
-- photos (what getPhotos returns).
-- Registers itself with its parent so getChildren() sees it, as a keyword that
-- already exists in the catalog would be.
function M.fakeKeyword(name, opts)
    opts = opts or {}
    local children = {}
    local synonyms = opts.synonyms or {}
    local kw = {
        getName = function() return name end,
        getParent = function() return opts.parent end,
        getChildren = function() return children end,
        getSynonyms = function() return synonyms end,
        getPhotos = function() return opts.photos or {} end,
        -- Only keywordName and synonyms are modelled. Like Lightroom, a rename
        -- that changes only the case is ignored. Applied at once: the fake has
        -- no transactions to defer it to.
        setAttributes = function(_, attributes)
            local newName = attributes.keywordName
            if newName and newName:lower() ~= name:lower() then name = newName end
            if attributes.synonyms then synonyms = attributes.synonyms end
            return true
        end,
        getAttributes = function()
            return {
                keywordName = name,
                synonyms = synonyms,
                includeOnExport = opts.includeOnExport ~= false,
            }
        end,
        __addChild = function(_, child) table.insert(children, child) end,
    }
    if opts.parent and not opts.detached then opts.parent:__addChild(kw) end
    return kw
end

-- Counts getName() calls on each of `keywords` (fake keywords), keyed by the
-- name it had when wrapped. Reading names is what makes keyword lookup slow on
-- a large catalog, so specs count it.
function M.countNameReads(keywords)
    local reads = {}
    for _, kw in ipairs(keywords) do
        local getName = kw.getName
        local name = getName(kw)
        reads[name] = 0
        kw.getName = function(self)
            reads[name] = reads[name] + 1
            return getName(self)
        end
    end
    return reads
end

function M.fakeFolder(path, photos, children)
    return {
        getPath = function() return path end,
        getName = function() return path:match("[^/]+$") end,
        getChildren = function() return children or {} end,
        getPhotos = function(_, includeChildren)
            local result = {}
            for _, photo in ipairs(photos or {}) do
                table.insert(result, photo)
            end
            if includeChildren then
                for _, child in ipairs(children or {}) do
                    for _, photo in ipairs(child:getPhotos(true)) do
                        table.insert(result, photo)
                    end
                end
            end
            return result
        end,
    }
end

-- Build a fake collection.
-- opts (optional): smart = true for a smart collection.
local lastCollectionId = 0
local function nextCollectionId()
    lastCollectionId = lastCollectionId + 1
    return lastCollectionId
end

function M.fakeCollection(name, photos, opts)
    photos = photos or {}
    opts = opts or {}
    local addedPhotos = {}
    local removedPhotos = {}
    local deleted = false
    return {
        localIdentifier = nextCollectionId(),
        getName = function() return name end,
        isSmartCollection = function() return opts.smart == true end,
        getPhotos = function() return photos end,
        addPhotos = function(_, ps)
            for _, p in ipairs(ps) do
                table.insert(addedPhotos, p)
                table.insert(photos, p)
            end
        end,
        removePhotos = function(_, ps)
            for _, p in ipairs(ps) do
                table.insert(removedPhotos, p)
                for i = #photos, 1, -1 do
                    if photos[i] == p then table.remove(photos, i) end
                end
            end
        end,
        delete = function() deleted = true end,
        getAddedPhotos = function() return addedPhotos end,
        getRemovedPhotos = function() return removedPhotos end,
        isDeleted = function() return deleted end,
    }
end

-- Build a fake collection set. opts: parent (fake set), collections, sets.
-- Registers itself with its parent so getChildCollectionSets() sees it, as a
-- set that already exists in the catalog would be, unless detached.
function M.fakeCollectionSet(name, opts)
    opts = opts or {}
    local collections = opts.collections or {}
    local sets = opts.sets or {}
    local set = { localIdentifier = nextCollectionId() }
    -- The catalog installs __readGuard on sets it creates, to model the SDK
    -- refusing reads in the transaction that created them.
    local function read(value)
        if set.__readGuard then set.__readGuard() end
        return value
    end
    set.getName = function() return read(name) end
    set.getParent = function() return read(opts.parent) end
    set.getChildCollections = function() return read(collections) end
    set.getChildCollectionSets = function() return read(sets) end
    -- Unguarded, for the fake catalog's own bookkeeping.
    set.__name = function() return name end
    set.__childCollections = function() return collections end
    set.__childSets = function() return sets end
    if opts.parent and not opts.detached then table.insert(opts.parent.__childSets(), set) end
    return set
end

local function removeValue(list, value)
    for i = #list, 1, -1 do
        if list[i] == value then table.remove(list, i) end
    end
end

-- Build a fake catalog. opts:
--   photos: array of fake photos
--   collections: array of fake collections
--   collectionSets: array of fake collection sets
--   keywords: array of top-level fake keywords
function M.fakeCatalog(opts)
    opts = opts or {}
    local photos = opts.photos or {}
    local collections = opts.collections or {}
    local collectionSets = opts.collectionSets or {}
    local createdCollections = {}
    local createdCollectionSets = {}
    local createdKeywords = {}
    local topKeywords = opts.keywords or {}
    local pendingKeywords = {}
    local setsCreatedInWrite = {}
    local undoInWrite = {}
    local readAccessCount = 0
    local writeAccessCount = 0
    -- Tracks whether a catalog query (getTargetPhotos/findPhotos/getAllPhotos/
    -- findPhotoByPath) was invoked while a withReadAccessDo gate was open. The Windows deadlock
    -- (#134/#124) is exactly that nesting, so handlers must keep their query
    -- OUTSIDE the gate; specs assert getQueriedInsideReadAccess() == false.
    local insideReadAccess = false
    local queriedInsideReadAccess = false
    -- Same nesting, write side. withWriteAccessDo is an EXCLUSIVE gate, so a
    -- full-catalog scan held inside it serializes every other handler behind a
    -- scan that writes nothing. Handlers must resolve their photos BEFORE
    -- opening the gate; specs assert getQueriedInsideWriteAccess() == false.
    local insideWriteAccess = false
    local queriedInsideWriteAccess = false
    local selectedPhotos = nil
    -- How MANY catalog scans ran, not just where. A handler that can reject bad
    -- input before scanning should prove it never scanned.
    local queryCount = 0
    local function markQuery()
        queryCount = queryCount + 1
        if insideReadAccess then queriedInsideReadAccess = true end
        if insideWriteAccess then queriedInsideWriteAccess = true end
    end
    local function deletable(set, siblings)
        set.delete = function()
            if not insideWriteAccess then error("delete outside withWriteAccessDo") end
            removeValue(siblings, set)
        end
    end
    local function deletableTree(sets)
        for _, set in ipairs(sets) do
            deletable(set, sets)
            deletableTree(set:getChildCollectionSets())
        end
    end
    deletableTree(collectionSets)

    local function photoMatches(photo, criterion)
        local crit = criterion.criteria
        local op = criterion.operation
        if crit == "filename" and op == "any" then
            local name = photo:getFormattedMetadata("fileName")
            if not name then return false end
            return name:lower():find(criterion.value:lower(), 1, true) ~= nil
        elseif crit == "rating" and op == "==" then
            return photo:getRawMetadata("rating") == criterion.value
        elseif crit == "rating" and op == ">=" then
            local r = photo:getRawMetadata("rating")
            return r ~= nil and r >= criterion.value
        elseif crit == "keywords" and op == "all" then
            local kws = photo:getRawMetadata("keywords") or {}
            local target = criterion.value:lower()
            for _, kw in ipairs(kws) do
                if kw:getName():lower() == target then return true end
            end
            return false
        elseif
            (
                crit == "camera"
                or crit == "lens"
                or crit == "isoSpeedRating"
                or crit == "focalLength"
                or crit == "pick"
                or crit == "labelColor"
                or crit == "fileFormat"
            ) and op == "=="
        then
            local keys = { camera = "cameraModel", pick = "pickStatus", labelColor = "colorNameForLabel" }
            local value = photo:getRawMetadata(keys[crit] or crit)
            if crit == "labelColor" then
                local colors = { red = 1, yellow = 2, green = 3, blue = 4, purple = 5, none = "none" }
                value = colors[value or "none"]
            end
            return value == criterion.value
        elseif crit == "hasAdjustments" and (op == "isTrue" or op == "isFalse") then
            return (photo:getRawMetadata("__hasAdjustments") == true) == (op == "isTrue")
        elseif crit == "folder" and op == "all" then
            local folder = (photo:getRawMetadata("path") or ""):match("^(.*)/[^/]+$") or ""
            folder = folder:lower()
            for word in criterion.value:lower():gmatch("%S+") do
                if not folder:find(word, 1, true) then return false end
            end
            return true
        elseif crit == "captureTime" then
            local t = photo:getRawMetadata("dateTimeOriginal")
            if not t then return false end
            if op == "in" then
                return t >= criterion.value and t <= criterion.value2
            elseif op == ">" then
                return t > criterion.value
            elseif op == "<" then
                return t < criterion.value
            end
        end
        error("fakeCatalog.findPhotos: unsupported criterion " .. tostring(crit) .. "/" .. tostring(op))
    end

    return {
        getAllPhotos = function()
            markQuery()
            return photos
        end,
        getPhotoByLocalId = function(_, id)
            markQuery()
            for _, photo in ipairs(photos) do
                if tostring(photo.localIdentifier) == tostring(id) then return photo end
            end
            return M.fakePhoto({ id = id, __dangling = true })
        end,
        getTargetPhotos = function()
            markQuery()
            return opts.targetPhotos or selectedPhotos or photos
        end,
        findPhotoByPath = function(_, path, caseSensitive)
            markQuery()
            for _, photo in ipairs(photos) do
                local candidate = photo:getRawMetadata("path")
                if candidate == path or (caseSensitive == false and candidate:lower() == path:lower()) then
                    return photo
                end
            end
            return nil
        end,
        findPhotos = function(_, query)
            markQuery()
            local desc = query and query.searchDesc or {}
            local out = {}
            for _, photo in ipairs(photos) do
                local ok = true
                for _, criterion in ipairs(desc) do
                    if not photoMatches(photo, criterion) then
                        ok = false
                        break
                    end
                end
                if ok then table.insert(out, photo) end
            end
            return out
        end,
        batchGetRawMetadata = function(_, list, keys)
            local out = {}
            for _, photo in ipairs(list) do
                local values = {}
                for _, key in ipairs(keys) do
                    values[key] = photo:getRawMetadata(key)
                end
                out[photo] = values
            end
            return out
        end,
        batchGetFormattedMetadata = function(_, list, keys)
            local out = {}
            for _, photo in ipairs(list) do
                local values = {}
                for _, key in ipairs(keys) do
                    values[key] = photo:getFormattedMetadata(key)
                end
                out[photo] = values
            end
            return out
        end,
        getFolders = function() return opts.folders or {} end,
        getFolderByPath = function(_, path)
            markQuery()
            local function find(list)
                for _, folder in ipairs(list) do
                    if folder:getPath() == path then return folder end
                    local found = find(folder:getChildren() or {})
                    if found then return found end
                end
                return nil
            end
            return find(opts.folders or {})
        end,
        getChildCollections = function() return collections end,
        getChildCollectionSets = function() return collectionSets end,
        withReadAccessDo = function(_, fn)
            readAccessCount = readAccessCount + 1
            insideReadAccess = true
            local ok, err = pcall(fn)
            insideReadAccess = false
            if not ok then error(err, 0) end
        end,
        markQuery = markQuery,
        getQueriedInsideReadAccess = function() return queriedInsideReadAccess end,
        -- For queries that live off the catalog (a smart collection's
        -- getPhotos) and so cannot call markQuery themselves.
        isInsideReadAccess = function() return insideReadAccess end,
        setSelectedPhotos = function(_, _, selected)
            markQuery()
            selectedPhotos = selected
        end,
        withWriteAccessDo = function(_, actionName, fn, timeoutParams)
            if timeoutParams and opts.writeAccessAborts and opts.writeAccessAborts(actionName) then return "aborted" end
            writeAccessCount = writeAccessCount + 1
            insideWriteAccess = true
            pendingKeywords = {}
            setsCreatedInWrite = {}
            undoInWrite = {}
            local ok, err = pcall(fn)
            insideWriteAccess = false
            setsCreatedInWrite = {}
            -- Lightroom rolls back a failed transaction, including the
            -- collections and sets it created.
            local undo = undoInWrite
            undoInWrite = {}
            if not ok then
                for i = #undo, 1, -1 do
                    undo[i]()
                end
            end
            -- Keywords created in the transaction become visible once it
            -- commits; a failed transaction leaves none behind.
            local pending = pendingKeywords
            pendingKeywords = {}
            if not ok then error(err, 0) end
            for _, kw in ipairs(pending) do
                createdKeywords[#createdKeywords + 1] = kw
                if kw:getParent() then
                    kw:getParent():__addChild(kw)
                else
                    table.insert(topKeywords, kw)
                end
            end
            return "executed"
        end,
        getQueriedInsideWriteAccess = function() return queriedInsideWriteAccess end,
        createCollection = function(_, name, parent, canReturnPrior)
            if not insideWriteAccess then error("createCollection outside withWriteAccessDo") end
            local siblings = parent and parent.__childCollections() or collections
            local siblingSets = parent and parent.__childSets() or collectionSets
            -- Live Lightroom: an exact duplicate returns nil (or the prior
            -- collection), a case-only variant raises, and a sibling set of
            -- the same name returns nil.
            for _, c in ipairs(siblings) do
                if c:getName() == name then
                    if canReturnPrior then return c end
                    return nil
                end
                if c:getName():lower() == name:lower() then error("name is not unique: " .. name) end
            end
            for _, set in ipairs(siblingSets) do
                if set.__name():lower() == name:lower() then return nil end
            end
            local c = M.fakeCollection(name, {})
            table.insert(createdCollections, c)
            table.insert(siblings, c)
            table.insert(undoInWrite, function()
                removeValue(createdCollections, c)
                removeValue(siblings, c)
            end)
            return c
        end,
        createSmartCollection = function(self, name, searchDesc, parent, canReturnPrior)
            local collection = self:createCollection(name, parent, canReturnPrior)
            if collection then
                collection.isSmartCollection = function() return true end
                collection.getSearchDescription = function() return searchDesc end
                setsCreatedInWrite[collection] = true
                for _, method in ipairs({ "getName", "isSmartCollection", "getPhotos", "getSearchDescription" }) do
                    local original = collection[method]
                    collection[method] = function(...)
                        if setsCreatedInWrite[collection] then
                            error("Smart collection is unavailable until its write gate returns")
                        end
                        return original(...)
                    end
                end
            end
            return collection
        end,
        -- Models the SDK restriction the handler has to work around: a set
        -- created in a write transaction cannot be read (name, children) until
        -- that transaction ends; Lightroom raises the error below. It can still
        -- be passed as the parent of further sets in the same transaction.
        createCollectionSet = function(_, name, parent, canReturnPrior)
            if not insideWriteAccess then error("createCollectionSet outside withWriteAccessDo") end
            local siblings = parent and parent.__childSets() or collectionSets
            local siblingCollections = parent and parent.__childCollections() or collections
            -- Live Lightroom: a case-only variant of a sibling set raises, and
            -- a sibling collection of the same name returns nil.
            for _, set in ipairs(siblings) do
                local setName = set.__name()
                if setName == name then
                    if canReturnPrior then return set end
                    return nil
                end
                if setName:lower() == name:lower() then error("name is not unique: " .. name) end
            end
            for _, c in ipairs(siblingCollections) do
                if c:getName():lower() == name:lower() then return nil end
            end
            local set = M.fakeCollectionSet(name, { parent = parent, detached = true })
            set.__readGuard = function()
                if setsCreatedInWrite[set] then
                    error(
                        "Can't get collection information after creating collection"
                            .. " inside the same withWriteAccessDo function"
                    )
                end
            end
            setsCreatedInWrite[set] = true
            deletable(set, siblings)
            table.insert(createdCollectionSets, set)
            table.insert(siblings, set)
            table.insert(undoInWrite, function()
                removeValue(createdCollectionSets, set)
                removeValue(siblings, set)
            end)
            return set
        end,
        getKeywords = function() return topKeywords end,
        -- Models the SDK behaviour the handlers have to work around: a keyword
        -- created in a write transaction is invisible to getKeywords() and
        -- getChildren() until it commits, cannot be used as a parent before
        -- then, and creating the same name twice in one transaction asserts.
        -- returnExisting matches committed keywords ignoring case.
        createKeyword = function(_, name, synonyms, includeOnExport, parent, returnExisting)
            if not insideWriteAccess then error("createKeyword outside withWriteAccessDo") end
            for _, kw in ipairs(pendingKeywords) do
                if kw == parent then error("bad argument #2 to 'format' (number expected, got string)") end
                if kw:getParent() == parent and kw:getName():lower() == name:lower() then
                    error("createKeyword: " .. name .. " already created in this transaction")
                end
            end
            if returnExisting then
                local siblings = parent and parent:getChildren() or topKeywords
                for _, kw in ipairs(siblings) do
                    if kw:getName():lower() == name:lower() then return kw end
                end
            end
            local kw = M.fakeKeyword(name, {
                parent = parent,
                synonyms = synonyms,
                includeOnExport = includeOnExport,
                detached = true,
            })
            table.insert(pendingKeywords, kw)
            return kw
        end,
        addPhoto = function(_, path)
            local p = M.fakePhoto({ path = path, id = path })
            table.insert(photos, p)
            return p
        end,
        getCreatedCollections = function() return createdCollections end,
        getCreatedCollectionSets = function() return createdCollectionSets end,
        getCreatedKeywords = function() return createdKeywords end,
        getReadAccessCount = function() return readAccessCount end,
        getWriteAccessCount = function() return writeAccessCount end,
        getQueryCount = function() return queryCount end,
    }
end

function M.aiUpdatesCancelled(photo)
    local ai = photo:getRawMetadata("__aiSettings")
    return ai and ai.stale and "<AgErrorID>canceled</AgErrorID>" or nil
end

local EXPORT_EXTENSIONS = { JPEG = "jpg", PNG = "png", TIFF = "tif", AVIF = "avif", JXL = "jxl" }

local function exportExtension(photo, settings)
    if settings.LR_format == "ORIGINAL" then return photo:getRawMetadata("path"):match("%.([^./]*)$") end
    return EXPORT_EXTENSIONS[settings.LR_format] or "jpg"
end

local function exportStem(photo, settings, sequenceNumber)
    local fileStem = M.removeExtension(M.leafName(photo:getRawMetadata("path")))
    if not settings.LR_renamingTokensOn then return fileStem end
    local values = {
        image_name = fileStem,
        image_originalName = fileStem,
        copy_name = photo:getFormattedMetadata("copyName") or "",
        ["com.adobe.title"] = photo:getFormattedMetadata("title") or "",
    }
    local template = settings.LR_tokens or "{{image_name}}"
    local name = template:gsub("{{(.-)}}", function(token)
        local digits = token:match("^naming_sequenceNumber_(%d)Digits?$")
        if digits then return string.format("%0" .. digits .. "d", sequenceNumber) end
        return values[token] or error("the export fake does not model {{" .. token .. "}}", 0)
    end)
    return (name:gsub("[/:\\]", "-"))
end

local function exportFolder(photo, settings)
    local folder = tostring(settings.LR_export_destinationPathPrefix)
    if settings.LR_export_destinationType == "sourceFolder" then
        folder = photo:getRawMetadata("path"):match("^(.*)/[^/]*$")
    end
    if settings.LR_export_useSubfolder then folder = folder .. "/" .. settings.LR_export_destinationPathSuffix end
    return folder
end

local function exportedFiles(session, disk, hooks)
    local settings = session.exportSettings
    local handling = settings.LR_collisionHandling
    local planned, named = {}, {}
    for index, photo in ipairs(session.photosToExport) do
        local folder = exportFolder(photo, settings)
        if settings.LR_export_destinationType == "specificFolder" and not disk.exists(folder) then
            error("The destination folder for this operation is missing.\n\n" .. folder, 0)
        end
        local stem = folder .. "/" .. exportStem(photo, settings, (settings.LR_initialSequenceNumber or 1) + index - 1)
        local extension = "." .. exportExtension(photo, settings)
        local paths = { stem .. extension }
        if hooks.destinationPaths then paths = hooks.destinationPaths(photo, settings, paths[1]) end
        for _, path in ipairs(paths) do
            if not (handling == "skip" and disk.exists(path) == "file") then
                local number = 1
                while named[path] or (handling == "rename" and disk.exists(path) == "file") do
                    number = number + 1
                    path = stem .. "-" .. number .. extension
                end
                named[path] = true
                planned[#planned + 1] = { photo = photo, path = path }
            end
        end
    end
    return planned
end

function M.fakeExports(disk, hooks)
    hooks = hooks or {}
    local exports = { sessions = {}, exported = {} }
    local function recorded(list, session)
        list[#list + 1] = {
            photosToExport = session.photosToExport,
            exportSettings = copiedValue(session.exportSettings),
        }
    end
    function exports.LrExportSession(session)
        recorded(exports.sessions, session)
        if hooks.onSession then hooks.onSession(session) end
        local planned
        local function files()
            planned = planned or exportedFiles(session, disk, hooks)
            return planned
        end
        return {
            doExportOnCurrentTask = function()
                recorded(exports.exported, session)
                if hooks.onExport then hooks.onExport(session.photosToExport[1]) end
                for _, file in ipairs(files()) do
                    if not M.aiUpdatesCancelled(file.photo) then disk.write(file.path, file.photo) end
                end
            end,
            renditions = function()
                local index = 0
                return function()
                    index = index + 1
                    local file = files()[index]
                    if not file then return nil end
                    return index,
                        {
                            photo = file.photo,
                            destinationPath = file.path,
                            waitForRender = function()
                                local cancelled = hooks.renderMessage or M.aiUpdatesCancelled(file.photo)
                                if cancelled then return false, cancelled end
                                return true, file.path
                            end,
                        }
                end
            end,
        }
    end
    return exports
end

function M.temporaryRender(develop, opts)
    opts = opts or {}
    local source = {
        id = "7",
        path = "/photo.cr3",
        fileName = "photo.cr3",
        smartPreviewInfo = opts.smartPreviewInfo,
        fileFormat = "RAW",
        developSettings = opts.saved or { CameraProfile = "Adobe Standard", Exposure2012 = 0 },
        __aiSettings = { stale = opts.sourceStaleAI },
    }
    for key, value in pairs(opts.source or {}) do
        source[key] = value
    end
    local original = M.fakePhoto(source)
    source.masterPhoto = original
    source.virtualCopies = {}
    source.isInStackInFolder = opts.collapsed
    source.stackPositionInFolder = 1
    source.stackInFolderIsCollapsed = opts.collapsed
    source.topOfStackInFolderContainingPhoto = original
    local photos = { original, M.fakePhoto({ id = "8" }) }
    local catalog = M.fakeCatalog({ photos = photos })
    local view = {
        active = photos[2],
        selected = { photos[2], original },
        sources = { "collection" },
        module = opts.stall and "develop" or "map",
    }
    if opts.masterOutside then view.selected = { photos[2] } end
    if opts.inherited then source.developSettings.MaskGroupBasedCorrections = opts.inherited end
    local trial = { view = view, source = source, photos = photos, removed = {}, created = 0 }
    catalog.kAllPhotos = "all"
    catalog.getTargetPhoto = function() return view.active end
    catalog.getTargetPhotos = function() return view.selected end
    catalog.getActiveSources = function()
        trial.sourcesRead = true
        return view.sources
    end
    catalog.setSelectedPhotos = function(_, active, list)
        view.active, view.selected = active, list
        if opts.promotedDuringSelection and view.module == "library" and active == photos[3] then
            trial.copy.isVirtualCopy = false
        end
    end
    catalog.setActiveSources = function(_, sources)
        view.sources = sources
        if sources[1] == "all" and opts.refuse then return false end
        if sources[1] == "all" and opts.expireCleanup then M.clock = M.clock + 90 end
        if sources[1] == "all" and opts.slowSource then M.clock = M.clock + 38 end
    end
    local context
    catalog.createVirtualCopies = function(_, name)
        trial.created = trial.created + 1
        trial.name = name
        local meta = {
            id = opts.sameId and "7" or "9",
            path = source.path,
            smartPreviewInfo = source.smartPreviewInfo,
            fileFormat = "RAW",
            isVirtualCopy = not opts.notVirtual,
            masterPhoto = view.active,
            aiUpdate = "ok",
            developSettings = copiedValue(source.developSettings),
            applyAlso = opts.copyApplyAlso,
            __aiSettings = {},
        }
        trial.copy = meta
        local copy = M.fakePhoto(meta)
        copy.requestJpegThumbnail = opts.copyThumbnail
        local initial, lateAt, replacing, overWrite = copiedValue(meta.developSettings), nil, false, 0
        if opts.lateWriteAt then lateAt = M.clock + opts.lateWriteAt end
        local changingUntil = opts.changingUntil and M.clock + opts.changingUntil
        local createdAt = M.clock
        trial.lateWrites = 0
        local function writeInitial()
            meta.developSettings = copiedValue(initial)
            for key, value in pairs(opts.lateFill or {}) do
                meta.developSettings[key] = value
            end
            trial.lateWrites = trial.lateWrites + 1
        end
        local readCopy, applyCopy = copy.getDevelopSettings, copy.applyDevelopSettings
        copy.getDevelopSettings = function(self)
            if lateAt and M.clock >= lateAt then
                lateAt = nil
                writeInitial()
            end
            if replacing then
                replacing = false
                writeInitial()
            end
            if opts.cancelAt and M.clock >= createdAt + opts.cancelAt then context.cancelled = true end
            if changingUntil and M.clock < changingUntil then
                meta.developSettings.Exposure2012 = (meta.developSettings.Exposure2012 or 0) + 0.01
            end
            return readCopy(self)
        end
        copy.applyDevelopSettings = function(self, ...)
            applyCopy(self, ...)
            overWrite = overWrite + 1
            if overWrite <= (opts.writesReplaced or 0) then replacing = true end
        end
        local applyPreset = copy.applyDevelopPreset
        copy.applyDevelopPreset = function(self, ...)
            trial.beforePreset = copiedValue(self:getDevelopSettings())
            local applied = applyPreset(self, ...)
            if opts.afterPreset then opts.afterPreset(self:getDevelopSettings()) end
            return applied
        end
        if opts.afterAI then
            local compute = copy.updateAISettings
            copy.updateAISettings = function(self, ...)
                compute(self, ...)
                opts.afterAI(self:getDevelopSettings())
            end
        end
        photos[3] = copy
        source.virtualCopies = { copy }
        if opts.collapsed then source.stackInFolderIsCollapsed = false end
        if opts.staleAI then meta.__aiSettings.stale = true end
        if opts.afterSelection then
            local raw = copy.getRawMetadata
            copy.getRawMetadata = function(self, key)
                if key == "isVirtualCopy" and view.active == copy and view.module == "library" then
                    M.clock = M.clock + 31
                end
                return raw(self, key)
            end
        end
        if opts.cancel then context.cancelled = true end
        if opts.expire then M.clock = M.clock + 301 end
        if opts.slowCreate then M.clock = M.clock + 251 end
        return { copy }
    end
    local files = { ["/tmp"] = "directory" }
    if not opts.offline then files[source.path] = "file" end
    trial.files, trial.contents = files, {}
    local function exists(path)
        if opts.onExists then opts.onExists(path, trial) end
        return files[path] or false
    end
    local exports = M.fakeExports({
        exists = exists,
        write = function(path, photo)
            files[path] = "file"
            trial.renderPath = path
            if opts.onWritten then opts.onWritten(path, photo, trial) end
        end,
    }, {
        renderMessage = opts.renderMessage,
        onSession = function()
            if opts.sessionError then error(opts.sessionError, 0) end
            if opts.slowPlan then M.clock = M.clock + 260 end
        end,
        onExport = function(photo)
            trial.exported = photo.localIdentifier
            trial.rendered = copiedValue(photo:getDevelopSettings())
            if opts.duringExport then opts.duringExport(trial) end
            if opts.gone then
                photos[3] = nil
                source.virtualCopies = {}
                trial.copy.uuid = nil
            end
            if opts.dangling then
                trial.copy.isVirtualCopy, trial.copy.masterPhoto = nil, nil
            elseif opts.unreadable then
                local raw = photo.getRawMetadata
                photo.getRawMetadata = function(self, key)
                    if key == "masterPhoto" then error("photo unavailable", 0) end
                    return raw(self, key)
                end
            end
            if opts.promoted then trial.copy.isVirtualCopy = false end
            if opts.changedMaster then trial.copy.masterPhoto = photos[2] end
            if opts.renderError then error("render failed", 0) end
        end,
    })
    M.installImport({
        LrApplication = {
            activeCatalog = function() return catalog end,
            developPresetFolders = function() return {} end,
            getDevelopPresetsForPlugin = function()
                return { { getName = function() return "Trial" end, getSetting = function() return opts.preset end } }
            end,
        },
        LrApplicationView = {
            getCurrentModuleName = function() return view.module end,
            switchToModule = function(name) view.module = name end,
            gridView = function() end,
        },
        LrDevelopController = {
            stopTracking = function()
                if opts.stall then M.clock = M.clock + 60 end
            end,
            setAutoTone = function()
                trial.auto = { view.module, view.active.localIdentifier, view.active:getDevelopSettings().Exposure2012 }
                view.active:getDevelopSettings().Exposure2012 = 2
            end,
        },
        LrSelection = {
            removeFromCatalog = function()
                trial.sentAt = M.clock
                trial.land = function()
                    for _, photo in ipairs(view.selected) do
                        table.insert(trial.removed, photo.localIdentifier)
                        if not opts.stale then photo:setRawMetadata("uuid", nil) end
                        if not opts.familyLag then source.virtualCopies = {} end
                        for index, p in ipairs(photos) do
                            if p == photo then table.remove(photos, index) end
                        end
                    end
                    if opts.loseMaster then table.remove(photos, 1) end
                end
                if not opts.unconfirmed then trial.land() end
            end,
        },
        LrTasks = {
            pcall = pcall,
            sleep = function()
                if opts.familyLag and trial.sentAt and M.clock - trial.sentAt >= opts.familyLag then
                    source.virtualCopies = {}
                end
            end,
        },
        LrPathUtils = {
            getStandardFilePath = function() return "/tmp" end,
            child = function(dir, name) return dir .. "/" .. name end,
            parent = function(path) return path:match("^(.+)/[^/]+$") end,
            leafName = function(path) return path:match("[^/]+$") end,
            replaceExtension = function(path, extension) return M.removeExtension(path) .. "." .. extension end,
        },
        LrFileUtils = {
            exists = exists,
            readFile = function(path) return trial.contents[path] end,
            createAllDirectories = function(path)
                files[path] = "directory"
                return true, true
            end,
            files = function(directory)
                local paths = {}
                for path, kind in pairs(files) do
                    if kind == "file" and path:match("^(.+)/[^/]+$") == directory then paths[path] = true end
                end
                return next, paths
            end,
            delete = function(path)
                files[path] = nil
                trial.deleted = trial.deleted or {}
                trial.deleted[#trial.deleted + 1] = path
            end,
        },
        LrExportSession = exports.LrExportSession,
    })
    for _, module in ipairs({
        "catalog/PhotoSources",
        "catalog/HandlerVirtualCopies",
        "catalog/HandlerRemoveFromCatalog",
        "develop/DevelopSession",
        "develop/DevelopReadBack",
        "develop/GuardedSettingsWrite",
        "develop/WhiteBalance",
        "develop/HandlerDevelop",
        "export/HandlerPreview",
        "export/HandlerExport",
        "export/TemporaryCopy",
        "masks/PresetMasks",
        "masks/AIMaskCompute",
        "masks/HandlerSubjectBox",
    }) do
        package.loaded[module] = nil
    end
    M.admitMaskWrites(opts.admission)
    context = M.requestContext(opts.seconds or 300)
    trial.context = context
    local handler = require "export/HandlerExport"
    trial.handler, trial.sessions = handler, exports.sessions
    local function renderCopy()
        if opts.call then return opts.call(context, trial) end
        return handler.renderCopy({
            photo_id = "7",
            long_edge = not opts.wholeFrame and 864 or nil,
            tool = opts.tool or "render_photo",
            sheet = opts.sheet,
            develop = develop,
        }, context)
    end
    local function render()
        if not opts.locked then return M.outcomeOf(renderCopy, context) end
        local outcome
        local exporting = M.requestContext(nil, {
            title = "export_photos",
            isCanceled = function()
                if not outcome then
                    local before = #exports.sessions
                    outcome = { M.outcomeOf(renderCopy, context) }
                    trial.renderSessions = #exports.sessions - before
                end
                return false
            end,
        })
        handler.exportPhotos({ photo_ids = { source.id }, destination = "/tmp/out" }, exporting)
        return unpack(outcome)
    end
    trial.class, trial.answer, trial.createdFolders = render()
    trial.written = context.ledger:live()
    return trial
end

local function loadPrivateJson()
    local file = assert(package.searchpath("shared/JSON", package.path))
    return assert(loadfile(file))()
end

local privateJson = loadPrivateJson()

function M.recordedPreset(name)
    local file = assert(io.open("plugin/spec/fixtures/preset-treatments.json", "r"))
    local recorded = privateJson:decode(file:read("*a"))
    file:close()
    return assert(recorded[name], "no recorded preset " .. name).settings
end
local plainRequire = require

local function dispatchedHandlers()
    local contract = assert(loadfile(assert(package.searchpath("Contract", package.path))))()
    local handlers = {}
    for action, target in pairs(contract.DISPATCH) do
        handlers[target[1]] = handlers[target[1]] or {}
        handlers[target[1]][target[2]] = action
    end
    return handlers
end

local DISPATCHED = dispatchedHandlers()

local function packed(...) return { n = select("#", ...), ... } end

local function encodingResults(module, name)
    local wrapped = {}
    for key, value in pairs(module) do
        if type(value) == "function" and DISPATCHED[name][key] then
            local action = DISPATCHED[name][key]
            wrapped[key] = function(args, context, ...)
                local results = packed(value(args, context or M.requestContext(nil, { title = action }), ...))
                if type(results[1]) == "table" then
                    local ok, err = pcall(function() return privateJson:encode(results[1]) end)
                    if not ok then
                        error(
                            string.format(
                                "%s.%s returned a result JSON cannot encode: %s",
                                name,
                                tostring(key),
                                tostring(err)
                            ),
                            0
                        )
                    end
                end
                return unpack(results, 1, results.n)
            end
        else
            wrapped[key] = value
        end
    end
    return setmetatable(wrapped, { __index = module, __newindex = module })
end

function require(name)
    local fromDisk = package.loaded[name] == nil
    local module = plainRequire(name)
    if
        fromDisk
        and type(name) == "string"
        and DISPATCHED[name]
        and type(module) == "table"
        and getmetatable(module) == nil
    then
        local wrapped = encodingResults(module, name)
        package.loaded[name] = wrapped
        return wrapped
    end
    return module
end

return M
