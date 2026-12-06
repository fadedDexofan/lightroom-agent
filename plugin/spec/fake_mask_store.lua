local FakeMaskStore = {}

function FakeMaskStore.clone(value)
    if type(value) ~= "table" then return value end
    local copy = {}
    for key, item in pairs(value) do
        copy[key] = FakeMaskStore.clone(item)
    end
    return copy
end

local clone = FakeMaskStore.clone

local function merge(base, overrides)
    for key, value in pairs(overrides or {}) do
        base[key] = value
    end
    return base
end

function FakeMaskStore.linearComponent(overrides)
    return merge({
        What = "Mask/Gradient",
        MaskActive = true,
        MaskInverted = false,
        MaskBlendMode = 0,
        MaskValue = 1,
        MaskName = "Linear Gradient",
        ZeroX = 0.5,
        ZeroY = 0.6,
        FullX = 0.5,
        FullY = 0.2,
    }, overrides)
end

function FakeMaskStore.radialComponent(overrides)
    return merge({
        What = "Mask/CircularGradient",
        MaskActive = true,
        MaskInverted = false,
        MaskBlendMode = 0,
        MaskValue = 1,
        MaskName = "Radial Gradient",
        Top = 0.2,
        Left = 0.3,
        Bottom = 0.8,
        Right = 0.7,
        Angle = 10,
        Feather = 50,
        Midpoint = 50,
        Roundness = 0,
        Version = 2,
    }, overrides)
end

function FakeMaskStore.paint(overrides)
    return merge({
        What = "Mask/Paint",
        MaskActive = true,
        MaskInverted = false,
        MaskBlendMode = 0,
        MaskValue = 1,
        Flow = 1,
        Radius = 0.14,
        CenterWeight = 0,
        Dabs = { "d 0.200000 0.300000", "d 0.300000 0.300000" },
    }, overrides)
end

function FakeMaskStore.brushComponent(overrides, paints)
    return merge({
        What = "Mask/Aggregate",
        MaskActive = true,
        MaskInverted = false,
        MaskBlendMode = 0,
        MaskValue = 1,
        MaskName = "Brush",
        Masks = paints or { FakeMaskStore.paint() },
    }, overrides)
end

function FakeMaskStore.correction(name, components, overrides)
    return merge({
        What = "Correction",
        CorrectionName = name,
        CorrectionActive = true,
        CorrectionAmount = 1,
        CorrectionMasks = components,
        LocalExposure2012 = 0.25,
    }, overrides)
end

local function storedIds(entries)
    local ids = {}
    for _, entry in ipairs(entries or {}) do
        if type(entry) == "table" then
            if entry.CorrectionID ~= nil then ids[tostring(entry.CorrectionID)] = true end
            for _, component in ipairs(type(entry.CorrectionMasks) == "table" and entry.CorrectionMasks or {}) do
                if type(component) == "table" and component.MaskID ~= nil then
                    ids[tostring(component.MaskID)] = true
                end
            end
        end
    end
    return ids
end

function FakeMaskStore.lightroomFillsDerivedFields(written, counter, known)
    for _, entry in ipairs(written) do
        if entry.CorrectionSyncID == nil and (entry.CorrectionID == nil or not known[tostring(entry.CorrectionID)]) then
            counter.next = counter.next + 1
            entry.CorrectionSyncID = "CS" .. counter.next
            entry.CorrectionReferenceX = 0.5
            entry.CorrectionReferenceY = 0.5
            entry.LocalCurveRefineSaturation = 100
        end
        for _, component in ipairs(entry.CorrectionMasks) do
            if component.MaskSyncID == nil and component.MaskID ~= nil and not known[tostring(component.MaskID)] then
                component.MaskSyncID = "S" .. tostring(component.MaskID)
            end
            if component.What == "Mask/CircularGradient" then component.Flipped = not component.MaskInverted end
        end
    end
    return written
end

local TOOL_TYPE_OF_WHAT = {
    ["Mask/Gradient"] = "gradient",
    ["Mask/CircularGradient"] = "radialGradient",
    ["Mask/Aggregate"] = "brush",
    ["Mask/RangeMask"] = "rangeMask",
    ["Mask/Image"] = "aiSelection",
}

function FakeMaskStore.maskListOf(entries)
    local masks = {}
    for index, entry in ipairs(entries) do
        local tools = {}
        for _, component in ipairs(entry.CorrectionMasks) do
            tools[#tools + 1] = {
                ID = component.MaskID,
                Type = TOOL_TYPE_OF_WHAT[component.What],
                Inverted = component.MaskInverted == true,
            }
        end
        masks[index] = { ID = entry.CorrectionID, Name = entry.CorrectionName, Hidden = false, Tools = tools }
    end
    return masks
end

function FakeMaskStore.listedTool(photoId, toolId)
    package.loaded["masks/HandlerMasks"] = nil
    for _, mask in ipairs(require("masks/HandlerMasks").listMasks({ photo_ids = { photoId } }).masks) do
        for _, tool in ipairs(mask.tools) do
            if tool.id == toolId then return tool end
        end
    end
    return nil
end

function FakeMaskStore.storedComponent(entries, toolId)
    for _, entry in ipairs(entries) do
        for _, component in ipairs(entry.CorrectionMasks) do
            if component.MaskID == toolId then return component end
        end
    end
    return nil
end

function FakeMaskStore.combineFieldsOf(component)
    return { component.MaskBlendMode, component.MaskValue, component.MaskInverted }
end

local SPOT_KEYS = { RetouchAreas = true, RetouchInfo = true }
local PATCH_FIELDS = {
    "pm_black_level",
    "pm_search_bottom",
    "pm_search_left",
    "pm_search_right",
    "pm_search_top",
    "pm_target_bottom",
    "pm_target_left",
    "pm_target_right",
    "pm_target_top",
    "pm_whole_image_bottom",
    "pm_whole_image_left",
    "pm_whole_image_right",
    "pm_whole_image_top",
}

function FakeMaskStore.derivedSpotInfo(areas)
    local info = {}
    for index, entry in ipairs(areas) do
        info[index] = {
            Method = entry.Method,
            centerX = entry.centerX,
            centerY = entry.centerY,
            opacity = entry.opacity,
            radius = entry.radius,
            sourceState = entry.sourceState,
            sourceX = entry.sourceX,
            sourceY = entry.sourceY,
            spotType = entry.spotType,
        }
    end
    return info
end

local function lightroomProcessesSpots(written, counter)
    local stored = clone(written)
    for _, entry in ipairs(stored) do
        local ellipse = entry.Masks[1]
        if ellipse.MaskID == nil then
            counter.next = counter.next + 1
            ellipse.MaskID = "SPOT-" .. counter.next
            ellipse.MaskSyncID = "SPOTSYNC" .. counter.next
            entry.Seed = 0
            entry.spotType, entry.sourceState = entry.SpotType, entry.SourceState
            entry.centerX, entry.centerY, entry.radius = ellipse.X, ellipse.Y, ellipse.SizeX
            entry.opacity, entry.seed = entry.Opacity, 0
            entry.sourceX, entry.sourceY = entry.SourceX or 0, entry.OffsetY or 0
            if entry.SpotType == "heal_patchmatch" then
                entry.Method = "poisson"
                entry.pm_source_type, entry.pm_version = "full", 327680
                for _, field in ipairs(PATCH_FIELDS) do
                    entry[field] = 0
                end
            end
        end
    end
    return stored
end

local function rebuiltFromInfo(info)
    local areas = {}
    for index, derived in ipairs(info) do
        areas[index] = {
            SpotType = derived.spotType,
            Method = "poisson",
            Seed = 1,
            Masks = { { What = "Mask/Ellipse", X = derived.centerX, Y = derived.centerY, MaskID = "REBUILT" .. index } },
        }
    end
    return areas
end

local function landSpots(state, written, opts, writeNumber)
    local areas, info = written.RetouchAreas, written.RetouchInfo
    local stored
    if areas == nil then
        stored = state.settings.RetouchAreas
    elseif next(areas) ~= nil then
        stored = lightroomProcessesSpots(areas, state.counter)
    elseif (info ~= nil and next(info) == nil) or next(state.settings.RetouchInfo or {}) == nil then
        stored = nil
    else
        stored = rebuiltFromInfo(state.settings.RetouchInfo)
    end
    if opts.transformSpots then stored = opts.transformSpots(stored, writeNumber) end
    state.settings.RetouchAreas = stored
    state.settings.RetouchInfo = stored and FakeMaskStore.derivedSpotInfo(stored) or nil
    if opts.transformSpotInfo then
        state.settings.RetouchInfo = opts.transformSpotInfo(state.settings.RetouchInfo, writeNumber)
    end
    state.spotStale = (opts.aiState or {}).aiContent == true and stored ~= nil
    if opts.processingChanges then
        for key, value in pairs(opts.processingChanges) do
            state.settings[key] = clone(value)
        end
    end
end

local function storeSpots(state, written, opts, native)
    state.spotWrites[#state.spotWrites + 1] = clone(written)
    state.events[#state.events + 1] = "write"
    if native then state.nativeWrites[#state.nativeWrites + 1] = clone(written) end
    if not state.processed and not native then
        state.unprocessed = { written = clone(written), number = #state.spotWrites }
        for key in pairs(SPOT_KEYS) do
            if written[key] ~= nil then state.settings[key] = clone(written[key]) end
        end
        return
    end
    state.spotEcho = {
        areas = clone(written.RetouchAreas ~= nil and written.RetouchAreas or state.settings.RetouchAreas),
        info = clone(written.RetouchInfo ~= nil and written.RetouchInfo or state.settings.RetouchInfo),
        left = opts.spotEchoReads or 1,
    }
    landSpots(state, written, opts, #state.spotWrites)
end

function FakeMaskStore.processSpots(state)
    state.processed = true
    local pending = state.unprocessed
    if pending == nil then return end
    state.unprocessed = nil
    landSpots(state, pending.written, state.spotOpts, pending.number)
end

local function spotsStale(state, ai)
    if ai.alwaysStaleAfterWrite and #state.spotWrites > 0 then return true end
    if state.staleCountdown > 0 then
        state.staleCountdown = state.staleCountdown - 1
        return true
    end
    if state.spotStale then return true end
    if ai.currentWithoutPatch then return false end
    for _, entry in ipairs(state.settings.RetouchAreas or {}) do
        local ellipse = type(entry.Masks) == "table" and entry.Masks[1] or {}
        if entry.SpotType == "heal_patchmatch" and entry.pm_patch == nil and ellipse.MaskID ~= nil then return true end
    end
    return false
end

function FakeMaskStore.computeSpots(state, patches)
    for _, entry in ipairs(state.settings.RetouchAreas or {}) do
        if entry.SpotType == "heal_patchmatch" and entry.pm_patch == nil and patches ~= false then
            entry.pm_patch = "PATCH" .. tostring(entry.Masks[1].MaskID)
            entry.pm_input_digest, entry.pm_local_input_digest = FakeMaskStore.DIGEST, FakeMaskStore.DIGEST
        end
    end
    state.spotStale = false
    state.staleCountdown = (state.aiState or {}).staleReadsAfterCompute or 0
end

function FakeMaskStore.attach(photo, opts)
    opts = opts or {}
    local state = {
        entries = clone(opts.entries or {}),
        writes = {},
        attempts = 0,
        reads = 0,
        readsSinceWrite = 0,
        previousEntries = {},
        counter = { next = 0 },
        insideRead = false,
        insideWrite = false,
        readsOutsideGate = 0,
        readsInsideWrite = 0,
        writesOutsideGate = 0,
        settings = clone(opts.settings or {}),
        spotWrites = {},
        nativeWrites = {},
        processed = opts.resolved == true,
        spotOpts = opts,
        exports = 0,
        events = {},
        staleCountdown = 0,
        asked = 0,
        aiState = opts.aiState,
    }
    if opts.spots then
        state.settings.RetouchAreas = clone(opts.spots)
        if opts.retouchInfo ~= false then
            state.settings.RetouchInfo = clone(opts.retouchInfo or FakeMaskStore.derivedSpotInfo(opts.spots))
        end
    end
    state.settings.ProcessVersion = opts.processVersion or "15.4"
    for _, entry in ipairs(state.entries) do
        local number = tostring(entry.CorrectionID):match("^C(%d+)$")
        if number then state.counter.next = math.max(state.counter.next, tonumber(number)) end
    end
    for index, entry in ipairs(state.entries) do
        if type(entry) == "table" and entry.CorrectionID == nil then
            entry.CorrectionID, entry.CorrectionSyncID = "E" .. index, "ES" .. index
        end
        for position, component in
            ipairs(type(entry) == "table" and type(entry.CorrectionMasks) == "table" and entry.CorrectionMasks or {})
        do
            if type(component) == "table" and component.MaskID == nil then
                component.MaskID = tostring(entry.CorrectionID) .. "T" .. position
                component.MaskSyncID = "S" .. component.MaskID
            end
            if
                type(component) == "table"
                and component.What == "Mask/CircularGradient"
                and component.Flipped == nil
            then
                component.Flipped = not component.MaskInverted
            end
        end
    end
    state.seenIds = storedIds(state.entries)
    photo.getDevelopSettings = function()
        state.events[#state.events + 1] = "read"
        if not state.insideRead and not state.insideWrite then state.readsOutsideGate = state.readsOutsideGate + 1 end
        state.reads = state.reads + 1
        if state.insideWrite then state.readsInsideWrite = state.readsInsideWrite + 1 end
        local settings = clone(state.settings)
        local source = state.entries
        if #state.writes > 0 and state.readsSinceWrite < (opts.lagReadsAfterWrite or 0) then
            source = state.previousEntries
        end
        state.readsSinceWrite = state.readsSinceWrite + 1
        if #source > 0 or (opts.writtenEmptyKept and #state.writes > 0) then
            settings.MaskGroupBasedCorrections = clone(source)
        end
        local echo = state.spotEcho
        if echo and echo.left > 0 then
            echo.left = echo.left - 1
            settings.RetouchAreas, settings.RetouchInfo = clone(echo.areas), clone(echo.info)
        end
        return settings
    end
    local ai = opts.aiState
    if ai and ai.query ~= "missing" then
        photo.needsUpdateAISettings = function()
            state.asked = state.asked + 1
            if ai.query == "raises" then error("the AI query failed", 0) end
            if ai.answer then return ai.answer() end
            return spotsStale(state, ai)
        end
    end
    photo.applyDevelopSettings = function(_, settings, _, _, native)
        if not state.insideWrite then state.writesOutsideGate = state.writesOutsideGate + 1 end
        state.attempts = state.attempts + 1
        if opts.rejectWrite and opts.rejectWrite(state.attempts) then error("write rejected") end
        for key, value in pairs(settings) do
            if key ~= "MaskGroupBasedCorrections" and not SPOT_KEYS[key] then state.settings[key] = clone(value) end
        end
        if settings.RetouchAreas ~= nil or settings.RetouchInfo ~= nil then
            storeSpots(state, settings, opts, native == true)
        end
        if native and opts.nativeRaises then error("the native write raised", 0) end
        if settings.MaskGroupBasedCorrections == nil then return end
        local writeNumber = #state.writes + 1
        local written = clone(settings.MaskGroupBasedCorrections)
        state.writes[writeNumber] = clone(written)
        state.previousEntries = state.entries
        state.readsSinceWrite = 0
        local stored = FakeMaskStore.lightroomFillsDerivedFields(written, state.counter, state.seenIds)
        for id in pairs(storedIds(stored)) do
            state.seenIds[id] = true
        end
        if opts.transformWrite then stored = opts.transformWrite(stored, writeNumber) end
        state.entries = stored
    end
    return state
end

FakeMaskStore.DIGEST = "ABCDEF0123456789ABCDEF0123456789"

function FakeMaskStore.computeAI(state, outcomeOf)
    for _, entry in ipairs(state.entries) do
        for _, component in ipairs(type(entry.CorrectionMasks) == "table" and entry.CorrectionMasks or {}) do
            if component.What == "Mask/Image" then
                local outcome = outcomeOf and outcomeOf(entry, component) or "computed"
                if type(outcome) == "table" then
                    for key, value in pairs(outcome) do
                        component[key] = value
                    end
                elseif component.MaskDigest == nil and (component.ErrorReason or 0) == 0 then
                    if outcome == "absent" then
                        component.ErrorReason = 1
                    elseif outcome == "computed" then
                        local digest = FakeMaskStore.DIGEST
                        component.MaskDigest, component.InputDigest, component.LocalInputDigest = digest, digest, digest
                    end
                end
            end
        end
    end
end

function FakeMaskStore.trackGates(state, catalog)
    local read, write = catalog.withReadAccessDo, catalog.withWriteAccessDo
    catalog.withReadAccessDo = function(self, fn)
        state.insideRead = true
        local ok, err = pcall(read, self, fn)
        state.insideRead = false
        if not ok then error(err, 0) end
    end
    catalog.withWriteAccessDo = function(self, description, fn, ...)
        return write(self, description, function()
            state.insideWrite = true
            local ok, err = pcall(fn)
            state.insideWrite = false
            if not ok then error(err, 0) end
        end, ...)
    end
end

function FakeMaskStore.guardedHandler(handlerName, modules, opts)
    local helper = require "spec_helper"
    opts = opts or {}
    local photos, stores, storeOf = {}, {}, {}
    local catalog
    for _, spec in ipairs(opts.photos or { { id = "1" } }) do
        local photo = helper.fakePhoto({
            id = spec.id,
            path = "/" .. spec.id .. ".jpg",
            fileFormat = spec.fileFormat,
            orientation = spec.orientation or "AB",
            dimensions = not spec.noDimensions and (spec.dimensions or { width = 3000, height = 2000 }) or nil,
        })
        stores[spec.id] = FakeMaskStore.attach(photo, spec)
        storeOf[photo] = stores[spec.id]
        photos[#photos + 1] = photo
    end
    local active = photos[1]
    local module = "library"
    local calls = { modules = {}, getAllMasks = 0 }
    catalog = helper.fakeCatalog({ photos = photos })
    for _, photo in ipairs(photos) do
        FakeMaskStore.trackGates(storeOf[photo], catalog)
    end
    catalog.getTargetPhoto = function() return active end
    local recordSelection = catalog.setSelectedPhotos
    catalog.setSelectedPhotos = function(self, photo, selected)
        recordSelection(self, photo, selected)
        active = photo
    end
    catalog.kAllPhotos = "all photographs"
    catalog.getActiveSources = function() return { "folder" } end
    catalog.setActiveSources = function() end

    local selectedMask
    local controller = {
        getAllMasks = function()
            calls.getAllMasks = calls.getAllMasks + 1
            return FakeMaskStore.maskListOf(storeOf[active].entries)
        end,
        getAllSpots = function() return clone(storeOf[active].settings.RetouchAreas or {}) end,
        selectMask = function(id) selectedMask = id end,
        getSelectedMask = function() return selectedMask end,
        getRange = function(name)
            if opts.narrowRange then return -0.5, 0.5 end
            if name == "local_Exposure" then return -4, 4 end
            if name:match("Hue$") then return 0, 360 end
            return -100, 100
        end,
        selectMaskTool = function() end,
        stopTracking = function() end,
    }

    helper.admitMaskWrites(opts.maskWrites)

    local disk = { files = {}, folders = {} }
    local function renderOf(photo) return storeOf[photo].spotOpts.render or {} end
    local renders = {
        LrDate = { currentTime = function() return 0 end },
        LrFileUtils = {
            exists = function(path)
                if path == "/tmp" or disk.folders[path] then return "directory" end
                return disk.files[path] and "file" or false
            end,
            files = function(directory)
                local found = {}
                for path in pairs(disk.files) do
                    if path:sub(1, #directory + 1) == directory .. "/" then found[#found + 1] = path end
                end
                local index = 0
                return function()
                    index = index + 1
                    return found[index]
                end
            end,
            directoryEntries = function()
                return function() end
            end,
            delete = function(path)
                if opts.renderDeleteRaises then error("the render folder could not be deleted", 0) end
                if opts.renderFolderStays then return end
                disk.files[path], disk.folders[path] = nil, nil
            end,
            createAllDirectories = function(path)
                if opts.renderFolderRaises then error("the render folder could not be made", 0) end
                disk.folders["/tmp/lightroom-agent-detail"] = true
                disk.folders[path] = true
            end,
        },
        LrPathUtils = {
            parent = function(path) return path:match("^(.+)/[^/]+$") end,
            child = function(directory, name) return directory .. "/" .. name end,
            leafName = function(path) return path:match("[^/]+$") end,
            getStandardFilePath = function() return "/tmp" end,
        },
        LrExportSession = function(session)
            local photo = session.photosToExport[1]
            local render = renderOf(photo)
            if render.constructorRaises then error("the export session could not be made", 0) end
            return {
                doExportOnCurrentTask = function()
                    local store = storeOf[photo]
                    store.exports = store.exports + 1
                    store.events[#store.events + 1] = "export"
                    if render.exportRaises then error("the export failed", 0) end
                    if render.processes ~= false then FakeMaskStore.processSpots(store) end
                end,
                renditions = function()
                    local given = false
                    return function()
                        if given then return nil end
                        given = true
                        return 1,
                            {
                                waitForRender = function()
                                    if render.noFile then return false, "the rendition could not be written" end
                                    local path = session.exportSettings.LR_export_destinationPathPrefix .. "/1.jpg"
                                    disk.files[path] = "jpeg"
                                    return true, path
                                end,
                            }
                    end
                end,
            }
        end,
    }
    calls.disk = disk

    helper.installImport({
        LrApplication = { activeCatalog = function() return catalog end },
        LrApplicationView = {
            getCurrentModuleName = function() return module end,
            switchToModule = function(name)
                module = name
                calls.modules[#calls.modules + 1] = name
            end,
        },
        LrDevelopController = controller,
        LrSelection = { selectNone = function() active = nil end },
        LrTasks = { pcall = pcall, sleep = function() end },
        LrLogger = helper.defaultLrLogger(),
        LrDate = renders.LrDate,
        LrFileUtils = renders.LrFileUtils,
        LrPathUtils = renders.LrPathUtils,
        LrExportSession = renders.LrExportSession,
    })
    for _, name in ipairs(modules) do
        package.loaded[name] = nil
    end
    for _, name in ipairs({
        handlerName,
        "masks/GuardedMaskWrite",
        "develop/GuardedSettingsWrite",
        "develop/DevelopSession",
        "shared/Log",
        "masks/MaskValues",
        "masks/MaskSelection",
        "masks/LocalSliders",
        "export/ExportPresets",
        "export/HandlerExport",
    }) do
        package.loaded[name] = nil
    end
    return require(handlerName), stores, calls, catalog, photos
end

return FakeMaskStore
