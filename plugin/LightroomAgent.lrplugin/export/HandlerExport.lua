local LrApplication = import "LrApplication"
local LrDate = import "LrDate"
local LrExportSession = import "LrExportSession"
local LrFileUtils = import "LrFileUtils"
local LrPathUtils = import "LrPathUtils"
local LrTasks = import "LrTasks"

local PluginLoader = require "PluginLoader"
local AIMaskCompute = PluginLoader.load "masks/AIMaskCompute"
local CatalogWrite = PluginLoader.load "catalog/CatalogWrite"
local Contract = PluginLoader.load "Contract"
local DevelopHandler = PluginLoader.load "develop/HandlerDevelop"
local DevelopSession = PluginLoader.load "develop/DevelopSession"
local VirtualCopies = PluginLoader.load "catalog/HandlerVirtualCopies"
local Removal = PluginLoader.load "catalog/HandlerRemoveFromCatalog"
local JSON = PluginLoader.load "shared/JSON"
local CatalogFolders = PluginLoader.load "catalog/CatalogFolders"
local DetailFolders = PluginLoader.load "export/DetailFolders"
local PathForms = PluginLoader.load "shared/PathForms"
local PhotoBatch = PluginLoader.load "catalog/PhotoBatch"
local PhotoLookup = PluginLoader.load "catalog/PhotoLookup"
local Log = PluginLoader.load "shared/Log"
local ExportNames = PluginLoader.load "export/ExportNames"
local ExportOutput = PluginLoader.load "export/ExportOutput"
local ExportPresets = PluginLoader.load "export/ExportPresets"
local PreviewHandler = PluginLoader.load "export/HandlerPreview"
local PrivateNegative = PluginLoader.load "develop/PrivateNegative"
local PhotoRecord = PluginLoader.load "catalog/PhotoRecord"
local Reply = PluginLoader.load "shared/Reply"
local TemporaryCopy = PluginLoader.load "export/TemporaryCopy"
local WhiteBalance = PluginLoader.load "develop/WhiteBalance"

local ExportHandler = {}

local DEFAULT_COLLISION_HANDLING = "rename"
local MAX_EXPORT_EDGE = 65000

local STANDARD_FOLDER_DESTINATIONS = { desktop = true, home = true, documents = true, pictures = true }

local function exportFolderOf(photo, exportSettings, fixedFolder)
    if fixedFolder then return fixedFolder end
    local destinationType = exportSettings.LR_export_destinationType
    local base
    if destinationType == "sourceFolder" then
        base = LrPathUtils.parent(photo:getRawMetadata("path"))
    elseif STANDARD_FOLDER_DESTINATIONS[destinationType] then
        base = LrPathUtils.getStandardFilePath(destinationType)
    end
    if not base then return nil end
    local suffix = exportSettings.LR_export_destinationPathSuffix
    if exportSettings.LR_export_useSubfolder and type(suffix) == "string" and suffix ~= "" then
        return LrPathUtils.child(base, suffix)
    end
    return base
end

local function isCatalogFolder(known, folder)
    return CatalogFolders.spellingsOf(known, folder) ~= nil
        or CatalogFolders.spellingsOf(known, LrPathUtils.standardizePath(folder)) ~= nil
end

local function overwriteFolder(plan, photo)
    local folder = exportFolderOf(photo, plan.exportSettings, plan.fixedFolder)
    if not folder then error("Could not determine the overwrite destination", 0) end
    return folder
end

local function overwriteCheck(plan, photo) return plan.overwriteChecks and plan.overwriteChecks[PhotoRecord.idOf(photo)] end

local function approvedOverwriteFolder(plan, photo, mismatch)
    local folder = overwriteFolder(plan, photo)
    local check = overwriteCheck(plan, photo)
    if not check or check.destination ~= folder then error(mismatch, 0) end
    return folder
end

local function jpegQuality(quality) return quality / 100 end

local RENDITION_FORMAT = "JPEG"
local RENDITION_QUALITY = jpegQuality(Contract.RENDITION_JPEG_QUALITY)
local DETAIL_QUALITY = jpegQuality(Contract.DETAIL_RENDER.jpeg_quality)
local FULL_RESOLUTION = "Full resolution requires the original file; only a Smart Preview is available"

local function defaultSettings(args)
    local format = ExportOutput.session(args.format)
    local settings = { LR_format = format }
    if ExportOutput.takesQuality(format) then
        settings.LR_jpeg_quality = jpegQuality(args.quality or Contract.EXPORT_JPEG_QUALITY_DEFAULT)
    end
    if format == "TIFF" then settings.LR_tiff_compressionMethod = "compressionMethod_LZW" end
    return settings
end

local function fillDefaultColorSpace(settings)
    if settings.LR_format == "JPEG" and settings.LR_export_colorSpace == nil and not ExportOutput.isHdr(settings) then
        settings.LR_export_colorSpace = Contract.SDR_JPEG_COLOR_SPACE
    end
end

local function presetSettings(preset, args)
    local settings = preset.settings
    if args.format ~= nil then settings.LR_format = ExportOutput.session(args.format) end
    if not ExportOutput.takesQuality(settings.LR_format) then
        settings.LR_jpeg_quality = nil
    elseif args.quality ~= nil then
        settings.LR_jpeg_quality = jpegQuality(args.quality)
        settings.LR_jpeg_useLimitSize = false
    end
    return settings
end

local function applySizeLimit(settings, args)
    if not args.width and not args.height then return end
    local keepsOtherEdge = settings.LR_size_doConstrain
        and settings.LR_size_resizeType == "wh"
        and (settings.LR_size_units == nil or settings.LR_size_units == "pixels")
    settings.LR_size_maxWidth = args.width or (keepsOtherEdge and settings.LR_size_maxWidth) or MAX_EXPORT_EDGE
    settings.LR_size_maxHeight = args.height or (keepsOtherEdge and settings.LR_size_maxHeight) or MAX_EXPORT_EDGE
    settings.LR_size_doConstrain = true
    settings.LR_size_resizeType = "wh"
    settings.LR_size_units = "pixels"
    settings.LR_size_doNotEnlarge = true
end

local function scaleForPhoto(settings, dimensions)
    if settings.LR_size_resizeType == "percentage" then return settings.LR_size_percentage / 100 end
    return math.sqrt(settings.LR_size_megapixels * 1000000 / (dimensions.width * dimensions.height))
end

local function needsProportionalSize(settings)
    if not settings.LR_size_doConstrain then return false end
    local megapixels = settings.LR_size_megapixels
    return settings.LR_size_resizeType == "percentage"
        or (settings.LR_size_resizeType == "megapixels" and megapixels ~= math.floor(megapixels))
end

local function settingsForPhoto(baseSettings, photo, index, total)
    local settings = ExportPresets.layered(baseSettings)
    settings.LR_initialSequenceNumber = (settings.LR_initialSequenceNumber or 1) + index - 1
    if type(settings.LR_tokens) == "string" then
        settings.LR_tokens = settings.LR_tokens:gsub(
            "{{naming_sequenceTotal_(%d)Digits?}}",
            function(digits) return string.format("%0" .. digits .. "d", total) end
        )
    end
    if needsProportionalSize(settings) then
        local dimensions = photo:getRawMetadata("croppedDimensions")
        if type(dimensions) ~= "table" or not dimensions.width or not dimensions.height then
            return nil, "Lightroom reported no dimensions for this photo"
        end
        local edge = math.max(dimensions.width, dimensions.height) * scaleForPhoto(settings, dimensions)
        edge = math.max(1, math.floor(edge + 0.5))
        settings.LR_size_resizeType = "longEdge"
        settings.LR_size_units = "pixels"
        settings.LR_size_maxWidth = edge
        settings.LR_size_maxHeight = edge
    end
    return settings
end

local PHOTO_RESERVE_SECONDS = Contract.EXPORT_PHOTO_RESERVE_SECONDS

local function prepareExport(args)
    local preset
    if args.export_preset ~= nil then preset = ExportPresets.resolve(args.export_preset, args.export_preset_folder) end

    local destination
    if args.destination ~= nil then
        destination = PathForms.absolute(args.destination, "destination")
    else
        local destinationType = preset.settings.LR_export_destinationType
        if
            not ExportPresets.FIXED_DESTINATION_TYPES[destinationType]
            or (destinationType == "specificFolder" and not preset.settings.LR_export_destinationPathPrefix)
        then
            error(
                "Export preset '"
                    .. preset.name
                    .. "' has no fixed destination ("
                    .. tostring(destinationType)
                    .. "); pass destination"
            )
        end
    end

    local collisionHandling = args.on_existing or DEFAULT_COLLISION_HANDLING
    local version = collisionHandling == "version"

    local supplied = ExportPresets.layered(preset and preset.settings or {})
    local exportSettings = preset and presetSettings(preset, args) or defaultSettings(args)
    applySizeLimit(exportSettings, args)
    for key, value in pairs(ExportPresets.sessionSettings(args.settings or {})) do
        exportSettings[key] = value
    end
    if not preset then fillDefaultColorSpace(exportSettings) end
    local problem = ExportOutput.complete(exportSettings, args, supplied)
    if problem then error(problem, 0) end
    exportSettings.LR_collisionHandling = version and "skip" or collisionHandling
    exportSettings.LR_export_postProcessing = "doNothing"
    exportSettings.LR_reimportExportedPhoto = false

    local fixedFolder = destination
    if not destination and exportSettings.LR_export_destinationType == "specificFolder" then
        fixedFolder = ExportPresets.specificFolderPath(
            exportSettings.LR_export_destinationPathPrefix,
            exportSettings.LR_export_useSubfolder,
            exportSettings.LR_export_destinationPathSuffix
        )
    end
    if destination then
        exportSettings.LR_export_destinationType = "specificFolder"
        exportSettings.LR_export_destinationPathPrefix = destination
        exportSettings.LR_export_useSubfolder = false
    end
    return {
        fixedFolder = fixedFolder,
        destination = fixedFolder or exportSettings.LR_export_destinationType,
        overwriteChecks = args.overwrite_checks,
        checkedFolders = args.checked_catalog_folders,
        pendingFolders = {},
        preset = preset,
        exportSettings = exportSettings,
        version = version,
        hdr = ExportOutput.isHdr(exportSettings),
    }
end

local function catalogPaths(known)
    local folders = {}
    for _, spellings in pairs(known) do
        for _, folder in ipairs(spellings) do
            folders[#folders + 1] = folder
        end
    end
    return folders
end

function ExportHandler.readExportFolders(args)
    local plan = prepareExport(args)
    local catalog = LrApplication.activeCatalog()
    local entries = PhotoLookup.resolveDistinct(catalog, args.photo_ids)
    local destinations = {}
    for _, entry in ipairs(entries) do
        destinations[PhotoRecord.idOf(entry.photo)] = overwriteFolder(plan, entry.photo)
    end
    return { destinations = destinations, catalog_folders = catalogPaths(CatalogFolders.of(catalog)) }
end

local function checkedCatalog(catalog, folders)
    local checked = {}
    for _, folder in ipairs(folders or {}) do
        checked[folder] = true
    end
    local known = CatalogFolders.of(catalog)
    for _, folder in ipairs(catalogPaths(known)) do
        if not checked[folder] then error("the catalog changed since the folder check; retry export_photos", 0) end
    end
    return known
end

local function prepareDestination(context, catalog, plan, eligible, holds)
    local total = #eligible
    if plan.exportSettings.LR_collisionHandling == "overwrite" then
        local known
        for _, entry in ipairs(eligible) do
            local folder = approvedOverwriteFolder(
                plan,
                entry.photo,
                "Overwrite destinations changed since the folder check; retry export_photos"
            )
            known = known or checkedCatalog(catalog, plan.checkedFolders)
            if isCatalogFolder(known, folder) then
                holds[entry] = { reason = string.format(Contract.CATALOG_OVERWRITE_REFUSAL, folder) }
                total = total - 1
            end
        end
    end
    local exportFolder = plan.fixedFolder
    if exportFolder and total > 0 then
        local existing = LrFileUtils.exists(exportFolder)
        if existing == false then
            plan.createdFolders = CatalogWrite.createFolder(context, exportFolder)
            if LrFileUtils.exists(exportFolder) ~= "directory" then
                error("could not create destination folder: " .. exportFolder)
            end
        elseif existing ~= "directory" then
            error("destination is not a directory: " .. exportFolder)
        end
    end
    return total
end

local function preparePhotoFolder(context, plan, photo)
    local settings = plan.exportSettings
    local folder
    if settings.LR_collisionHandling == "overwrite" then
        folder = approvedOverwriteFolder(
            plan,
            photo,
            "its export folder changed since the folder check; retry export_photos"
        )
    else
        folder = exportFolderOf(photo, settings, plan.fixedFolder)
    end
    if not plan.fixedFolder then CatalogWrite.trackFolders(context, plan.pendingFolders, folder) end
end

local LEFT_BY_EXPORT = Contract.LEFT_BY_EXPORT

local function versionMismatch(plan, name, path)
    if plan.version and PathForms.fileKey(path) ~= name.key then
        return "Lightroom returned " .. path .. " instead of " .. name.path
    end
end

local function destinationPath(directory, path)
    local relative = directory and PathForms.relative(directory, path)
    return relative and LrPathUtils.child(directory, relative) or path
end

local function confirmFile(plan, photoId, rendition, name)
    local rendered, pathOrMessage = rendition:waitForRender()
    if not rendered then error(pathOrMessage or "Lightroom did not confirm the render", 0) end
    if LrFileUtils.exists(pathOrMessage) ~= "file" then error("Lightroom wrote no file", 0) end
    local mismatch = versionMismatch(plan, name, pathOrMessage)
    if mismatch then error(mismatch, 0) end
    local file = { photo_id = photoId, path = pathOrMessage }
    plan.files[#plan.files + 1] = file
    file.path = destinationPath(plan.destination, pathOrMessage)
end

local function hasSequenceToken(settings)
    local template = settings.LR_renamingTokensOn and settings.LR_tokens
    return template and template:find("{{naming_sequence", 1, true) ~= nil
end

local function sourceProblem(photo, format)
    if LrFileUtils.exists(photo:getRawMetadata("path")) ~= false then return nil end
    local preview = format ~= "ORIGINAL" and photo:getRawMetadata("smartPreviewInfo")
    if not (preview and preview.smartPreviewPath) then return "The file could not be found." end
    return nil, true
end

local function allocatedItems(plan, session, items, byId)
    local seen
    if items[1].settings.LR_collisionHandling == "skip" then
        seen = {}
        for _, rendition in session:renditions() do
            local item = byId[PhotoRecord.idOf(rendition.photo)]
            seen[item] = true
            item.problem = item.problem or versionMismatch(plan, item.name, rendition.destinationPath)
        end
    end
    local allocated, changed = {}, false
    for _, item in ipairs(items) do
        if not seen or seen[item] then
            if not item.problem then
                item.problem, item.smartPreview = sourceProblem(item.photo, item.settings.LR_format)
                if item.smartPreview and plan.fullResolution then item.problem = FULL_RESOLUTION end
            end
            if item.problem then
                changed = true
            else
                allocated[#allocated + 1] = item
            end
        elseif LrFileUtils.exists(item.name.path) ~= "file" then
            item.problem = "Lightroom allocated no rendition"
        elseif plan.version then
            item.problem = "File already exists: " .. item.name.path
        else
            item.skipped = true
        end
    end
    return allocated, changed
end

local function planSession(plan, items, byId, finished)
    local photos = {}
    for index, item in ipairs(items) do
        photos[index] = item.photo
    end
    local settings = items[1].settings
    local session = LrExportSession { photosToExport = photos, exportSettings = settings }
    local allocated, changed = allocatedItems(plan, session, items, byId)
    if not changed or #allocated == 0 then return session, allocated, finished end
    if hasSequenceToken(settings) then
        for i = 2, #allocated do
            if allocated[i].index ~= allocated[i - 1].index + 1 then
                return planSession(plan, { unpack(allocated, 1, i - 1) }, byId, allocated[i].index - 1)
            end
        end
    end
    return planSession(plan, allocated, byId, finished)
end

local function exportRenditions(context, run, plan, items, reserve)
    local byId = {}
    for index, item in ipairs(items) do
        local id = PhotoRecord.idOf(item.photo)
        byId[id] = item
        item.index = index
        item.write = "Export photo " .. id .. " (" .. table.concat(LEFT_BY_EXPORT, " and ") .. ")"
        item.renditions = {}
    end
    local session, allocated, finished = planSession(plan, items, byId, #items)
    if #allocated == 0 then return { finished = finished } end
    local collected, problem
    local sent = CatalogWrite.invokeGroup(context, allocated, reserve, function()
        run.startedAt, run.size = LrDate.currentTime(), #allocated
        collected, problem = LrTasks.pcall(function()
            session:doExportOnCurrentTask()
            for _, rendition in session:renditions() do
                local renditions = byId[PhotoRecord.idOf(rendition.photo)].renditions
                renditions[#renditions + 1] = rendition
            end
        end)
    end)
    if not sent then return { finished = 0 } end
    for _, item in ipairs(allocated) do
        local id = PhotoRecord.idOf(item.photo)
        if #item.renditions == 0 then
            item.problem = collected and "Lightroom rendered no file" or problem
        else
            local failures = {}
            for _, rendition in ipairs(item.renditions) do
                local ok, issue = LrTasks.pcall(confirmFile, plan, id, rendition, item.name)
                if not ok then failures[#failures + 1] = Reply.messageOf(issue) end
            end
            if #failures > 0 then item.problem = table.concat(failures, "; ") end
        end
    end
    return { finished = finished }
end

local function renderSession(context, run, plan, items, reserve)
    local detail = "photo " .. PhotoRecord.idOf(items[1].photo)
    return context:timed("render", detail, exportRenditions, context, run, plan, items, reserve)
end

local function requireCurrentAISettings(photo, temporary)
    local state, detail = AIMaskCompute.freshness(photo)
    if state == "raised" then
        return string.format(
            "Could not check whether the AI settings of photo %s are out of date: %s",
            PhotoRecord.idOf(photo),
            detail
        )
    elseif state == "outdated" then
        if temporary then Reply.refuse("Lightroom reports that the temporary copy's AI settings are out of date") end
        Reply.refuse(
            "Lightroom reports that this photo's AI settings are out of date. Exporting it could wait on"
                .. " Lightroom's AI Updates Recommended dialog, so this export was not started: run"
                .. " update_ai_settings on the photo, then call again"
        )
    end
end

local function matchesSettings(left, right)
    for key, value in pairs(left) do
        if key ~= "LR_initialSequenceNumber" and right[key] ~= value then return false end
    end
    return true
end

local function compatible(left, right)
    return left == right or (matchesSettings(left, right) and matchesSettings(right, left))
end

local function namedSettingsFor(plan, photo, index, total, items, stopping)
    local photoSettings, settingsError = plan.exportSettings, nil
    if plan.preset or plan.exportSettings.LR_renamingTokensOn then
        photoSettings, settingsError = settingsForPhoto(plan.exportSettings, photo, index, total)
    end
    if not photoSettings then error(settingsError, 0) end
    if plan.names then return plan.names:settle(photo, photoSettings, items, stopping) end
    return photoSettings
end

local function hdrHold(row, photo)
    local photoId = PhotoRecord.idOf(photo)
    if type(row) ~= "table" then return { reason = "its HDR mode was not read; nothing was exported" } end
    if row.remaining then return { remaining = true } end
    if row.not_found then return { reason = "it was not found when its HDR mode was read; nothing was exported" } end
    if row.photo_id ~= photoId then
        return { reason = "its HDR mode was read for photo " .. tostring(row.photo_id) .. "; nothing was exported" }
    end
    if row.failed then return { reason = "its HDR mode was not read: " .. tostring(row.failed) } end
    local mode = type(row.settings) == "table" and row.settings.HDREditMode or nil
    if mode == 1 then return nil end
    return {
        reason = "HDR output needs an HDR edit, and this photo has "
            .. (mode == nil and "no HDREditMode" or "HDREditMode " .. tostring(mode))
            .. ": Lightroom would write SDR content into an HDR file, so it was not exported; turn HDR editing on"
            .. " (HDREditMode 1) with set_develop_settings, or export it without HDR output",
    }
end

local function runExport(args, plan, context, run)
    local catalog = LrApplication.activeCatalog()

    local files, skipped, total, holds = {}, {}, 0, {}
    plan.files = files
    local destinationProblem
    local batch = PhotoBatch.run(context, catalog, {
        inputs = args.photo_ids,
        reserveSeconds = PHOTO_RESERVE_SECONDS,
        progress = "Exporting photos",
        held = function(entry) return holds[entry] or (destinationProblem and { reason = destinationProblem }) end,
        around = function(body, entries)
            local eligible = {}
            for _, entry in ipairs(entries) do
                local hold = plan.hdr and hdrHold(args.hdr_modes[entry.index], entry.photo)
                local check = overwriteCheck(plan, entry.photo)
                if hold then
                    holds[entry] = hold
                elseif check and check.reason then
                    holds[entry] = check
                else
                    eligible[#eligible + 1] = entry
                end
            end
            if #eligible == 0 then return body() end
            local ready, result = LrTasks.pcall(prepareDestination, context, catalog, plan, eligible, holds)
            if not ready then
                destinationProblem = Reply.messageOf(result)
                if #eligible == #entries then Reply.refuse(destinationProblem) end
                return body()
            end
            total = result
            if total > 1 or plan.exportSettings.LR_collisionHandling == "skip" then
                plan.names = ExportNames.new(plan.version)
            end
            return body()
        end,
        group = {
            limit = 10,
            prepare = function(item, index, items, stopping)
                if #items == 0 and index > 1 and plan.exportSettings.LR_collisionHandling == "overwrite" then
                    local ok, problem = LrTasks.pcall(checkedCatalog, catalog, plan.checkedFolders)
                    if not ok then
                        destinationProblem = Reply.messageOf(problem)
                        error(destinationProblem, 0)
                    end
                end
                item.warning = requireCurrentAISettings(item.photo)
                preparePhotoFolder(context, plan, item.photo)
                local settings, name = namedSettingsFor(plan, item.photo, index, total, items, stopping)
                if name and settings.LR_collisionHandling ~= "overwrite" and hasSequenceToken(settings) then
                    item.alone = LrFileUtils.exists(name.path)
                end
                item.settings, item.name = settings, name
            end,
            retain = function(item)
                if item.name then plan.names:retain(item.name) end
                if item.skipped then skipped[#skipped + 1] = PhotoRecord.idOf(item.photo) end
                if item.warning then context:warn(item.warning) end
                if item.smartPreview and not item.problem and not item.skipped then
                    context:warnWithData(
                        "Photo "
                            .. PhotoRecord.idOf(item.photo)
                            .. ": exported from a Smart Preview (original missing, up to 2560 pixels on the long edge)"
                    )
                end
            end,
            compatible = compatible,
            run = function(items, reserve) return renderSession(context, run, plan, items, reserve) end,
        },
    })

    local folders = plan.createdFolders or CatalogWrite.confirmFolders(context, plan.pendingFolders)
    local hasData = #files > 0 or #skipped > 0
    for _, folder in ipairs(folders) do
        context:warnWithData("New export folder: " .. folder)
    end

    Log.info(
        string.format(
            "Exported %d photos to: %s (skipped %d, failed %d, unknown %d)",
            #files,
            tostring(plan.destination),
            #skipped,
            #batch.failed,
            #batch.unknown
        )
    )

    local preset = plan.preset
    return Reply.parts({
        problem = destinationProblem,
        data = hasData and {
            files = files,
            skipped = #skipped > 0 and skipped or nil,
            destination = plan.destination,
            preset = preset and {
                name = preset.name,
                folder = preset.folder,
                scope = preset.scope,
                file = preset.file,
            } or nil,
        } or nil,
        failed = #batch.failed > 0 and batch.failed or nil,
        unknown = #batch.unknown > 0 and batch.unknown or nil,
        not_found = #batch.not_found > 0 and batch.not_found or nil,
        remaining = #batch.remaining > 0 and batch.remaining or nil,
        stop_cause = batch.stop_cause,
    })
end

local currentRun = nil

local function refuseWhileRunning(now)
    if not currentRun then return end
    local allowance = Contract.EXPORT_LOCK_STALE_SECONDS + (currentRun.size - 1) * PHOTO_RESERVE_SECONDS
    if now - currentRun.startedAt < allowance then
        Reply.refuse(currentRun.tool .. " is already running; wait for it to finish, then call again")
    end
end

local function withExportLock(tool, body)
    local now = LrDate.currentTime()
    refuseWhileRunning(now)
    local run = { startedAt = now, size = 1, tool = tool }
    currentRun = run
    local ok, result = LrTasks.pcall(body, run)
    if currentRun == run then currentRun = nil end
    if not ok then error(result, 0) end
    return result
end

function ExportHandler.exportPhotos(args, context)
    local prepared, plan = LrTasks.pcall(prepareExport, args)
    if not prepared then Reply.refuse(Reply.messageOf(plan)) end
    if plan.hdr and args.hdr_modes == nil then
        refuseWhileRunning(LrDate.currentTime())
        return { needs_hdr_modes = true }
    end
    return withExportLock("export_photos", function(run) return runExport(args, plan, context, run) end)
end

local detailRenders = 0

local function newDetailDirectory(context)
    detailRenders = detailRenders + 1
    local base = DetailFolders.base()
    local _, parent = CatalogWrite.createFolder(context, base)
    if LrFileUtils.exists(base) ~= "directory" then error("could not create render folder: " .. base, 0) end
    if parent then context.ledger:undone(parent.before, parent.after) end
    local directory = DetailFolders.child(base, detailRenders)
    local _, child = CatalogWrite.createFolder(context, directory)
    if not child then error("could not create a fresh render folder: " .. directory, 0) end
    context.ledger:deferFolderRemoval(child)
    return directory
end

local function detailSettings(directory)
    return {
        LR_format = RENDITION_FORMAT,
        LR_jpeg_quality = DETAIL_QUALITY,
        LR_export_colorSpace = Contract.DETAIL_RENDER.color_space,
        LR_size_doConstrain = false,
        LR_outputSharpeningOn = Contract.DETAIL_RENDER.output_sharpening ~= "off",
        LR_embeddedMetadataOption = "copyrightOnly",
        LR_removeLocationMetadata = true,
        LR_reimportExportedPhoto = false,
        LR_collisionHandling = "overwrite",
        LR_export_destinationType = "specificFolder",
        LR_export_destinationPathPrefix = directory,
        LR_export_useSubfolder = false,
    }
end

local function renditionSettings(directory, edge)
    local settings = detailSettings(directory)
    settings.LR_jpeg_quality = RENDITION_QUALITY
    settings.LR_size_doConstrain = true
    settings.LR_size_resizeType = "longEdge"
    settings.LR_size_units = "pixels"
    settings.LR_size_maxWidth = edge
    settings.LR_size_maxHeight = edge
    settings.LR_size_doNotEnlarge = true
    return settings
end

local RENDERING_KEYS = {
    "LR_jpeg_quality",
    "LR_export_colorSpace",
    "LR_size_doConstrain",
    "LR_outputSharpeningOn",
    "LR_removeLocationMetadata",
}

local function originalSettings(directory)
    local settings = detailSettings(directory)
    for _, key in ipairs(RENDERING_KEYS) do
        settings[key] = nil
    end
    settings.LR_format = "ORIGINAL"
    settings.LR_embeddedMetadataOption = "all"
    return settings
end

local function exportSettingsFor(directory, rendition)
    if rendition.format == "ORIGINAL" then return originalSettings(directory) end
    if rendition.long_edge then return renditionSettings(directory, rendition.long_edge) end
    return detailSettings(directory)
end

local function removeRendition(render, planned)
    if planned then
        local path = planned.destinationPath
        if not path then return end
        render.path = destinationPath(render.directory, path)
    end
    local paths = { [render.path] = true }
    if render.original then
        paths[LrPathUtils.replaceExtension(render.path, "acr")] = true
        paths[LrPathUtils.replaceExtension(render.path, "xmp")] = true
    end
    local files = {}
    for path in LrFileUtils.files(render.directory) do
        if paths[path] then files[#files + 1] = path end
    end
    for _, path in ipairs(files) do
        LrFileUtils.delete(path)
    end
end

function ExportHandler.discardRender(render) LrTasks.pcall(removeRendition, render) end

local function checkRenderAI(context, photo, temporary)
    local ready, issue = LrTasks.pcall(requireCurrentAISettings, photo, temporary)
    if ready and issue then context:warn(issue) end
    return ready, issue
end

local function renditionProblem(photo, rendition)
    local problem, smartPreview = sourceProblem(photo, rendition.format or RENDITION_FORMAT)
    if smartPreview and not rendition.long_edge then return FULL_RESOLUTION end
    return problem
end

local function renderFile(context, photo, run, rendition)
    local ready, directory = LrTasks.pcall(newDetailDirectory, context)
    if not ready then return nil, directory end
    local plan = { files = {}, destination = directory, fullResolution = not rendition.long_edge }
    local beforeExport = context.ledger:mark()
    local item = { photo = photo, settings = exportSettingsFor(directory, rendition) }
    local rendered, outcome = LrTasks.pcall(renderSession, context, run, plan, { item }, rendition.reserve)
    local render = { directory = directory, original = rendition.format == "ORIGINAL", afterFolder = beforeExport }
    if rendered and #plan.files == 1 and not item.problem then
        if item.smartPreview and not run.warnedPreview then
            context:warn("Photo " .. rendition.sourceId .. ": rendered from a Smart Preview (original missing)")
            run.warnedPreview = true
        end
        render.path = plan.files[1].path
        return render
    end
    if context.ledger:mark() > beforeExport and #item.renditions == 1 then
        LrTasks.pcall(removeRendition, render, item.renditions[1])
    end
    if rendered and outcome.finished == 0 then item.problem = "Too little time to export and finish cleanup" end
    return nil, not rendered and outcome or item.problem or "Lightroom rendered no file", beforeExport
end

local function sheetFileName(args, photo)
    if args.sheet then return photo:getFormattedMetadata("fileName") end
end

local function stoppedOf(context, photo)
    return function(problem, mark)
        local class, item =
            Reply.stoppedItem({ photo_id = PhotoRecord.idOf(photo) }, problem, context.ledger:since(mark))
        return Reply.parts({ [class] = { item } })
    end
end

local function sourceFor(args, context, serve)
    local photo = PhotoLookup.resolveOne(LrApplication.activeCatalog(), args.photo_id)
    if not photo then return Reply.parts({ not_found = { args.photo_id } }) end
    local ready, issue = checkRenderAI(context, photo)
    if not ready then return stoppedOf(context, photo)(issue, context.ledger:mark()) end
    return serve(photo)
end

local CLEANUP_RESERVE = Removal.CLEANUP_SECONDS + DevelopSession.VIEW_RESTORE.timeoutSeconds
local COPY_EXPORT_RESERVE = CLEANUP_RESERVE + PHOTO_RESERVE_SECONDS
local COPY_START_SECONDS = COPY_EXPORT_RESERVE + TemporaryCopy.SETTLE_SECONDS + VirtualCopies.RESERVE_SECONDS

local function temporaryRender(context, catalog, state, photo, args, run, development, reserve)
    local ledger = context.ledger
    local fileName = sheetFileName(args, photo)
    local beforeCopy = ledger:mark()
    local identity, copy =
        VirtualCopies.createOne(context, catalog, photo, state, "Lightroom Agent temporary render", reserve)
    if not copy then return Reply.parts({ remaining = { args.label or args.photo_id } }) end
    local createdAt = LrDate.currentTime()
    local photoId = PhotoRecord.idOf(photo)
    local beforeFolder, afterFolder
    local ok, value = LrTasks.pcall(function()
        TemporaryCopy.develop(context, catalog, copy, createdAt, development, state, COPY_EXPORT_RESERVE)
        beforeFolder = ledger:mark()
        local ready, issue = checkRenderAI(context, copy, true)
        if not ready then error(issue, 0) end
        local render, problem, folderEnd = renderFile(context, copy, run, {
            long_edge = args.long_edge,
            format = args.format,
            reserve = COPY_EXPORT_RESERVE,
            sourceId = photoId,
        })
        afterFolder = folderEnd
        if not render then error(problem, 0) end
        afterFolder = render.afterFolder
        return render.path
    end)
    local beforeRemoval = ledger:mark()
    local removed, problem, written = ledger:attempt(Removal.removeTemporary, context, catalog, state, copy, identity)
    local data = { photo_id = photoId, file_name = fileName, route = "temporary_copy", left_on_photo = {} }
    if ok then data.path = value end
    if removed then
        ledger:undone(beforeCopy, beforeFolder or beforeRemoval)
        if afterFolder then ledger:undone(afterFolder, beforeRemoval) end
        ledger:undone(beforeRemoval)
        if not ok then
            error(
                "Temporary copy " .. identity.copy_photo_id .. " was removed. Render failed: " .. Reply.messageOf(value),
                0
            )
        end
        return data
    end
    local class, reason = Reply.stopped(problem, written)
    local id = identity.copy_photo_id
    local detail = class == "failed" and "left in the catalog"
        or Reply.causeOf(problem) == Removal.CONFIRMED and "was removed"
        or "removal sent but not confirmed"
    local message = "Temporary copy " .. id .. " " .. detail .. ": " .. reason
    if not ok then
        message = message .. "; render failed: " .. Reply.messageOf(value)
        data.copy_photo_id = id
    end
    return Reply.parts({ data = data, [class] = { { photo_id = photoId, copy_photo_id = id, reason = message } } })
end

local function renderOnCopy(context, catalog, photo, args, develop, tool)
    local apply, longestStep = DevelopHandler.temporaryDevelopment(context, catalog, develop, PhotoRecord.idOf(photo))
    local development = { apply = apply, longest = longestStep }
    local reserve = longestStep + COPY_EXPORT_RESERVE + TemporaryCopy.SETTLE_SECONDS
    if context:stopping(longestStep + COPY_START_SECONDS) then
        return Reply.parts({ remaining = { args.label or args.photo_id } })
    end
    local problem = renditionProblem(photo, args)
    if problem then Reply.refuse(problem) end
    local ready, issue = checkRenderAI(context, photo)
    if not ready then error(issue, 0) end
    return withExportLock(tool, function(run)
        return DevelopSession.run(
            context,
            catalog,
            DevelopSession.VIEW_RESTORE,
            function(state) return temporaryRender(context, catalog, state, photo, args, run, development, reserve) end
        )
    end)
end

function ExportHandler.renderCopy(args, context)
    local catalog = LrApplication.activeCatalog()
    local photo = PhotoLookup.requireOne(catalog, args.photo_id)
    return renderOnCopy(context, catalog, photo, args, args.develop or {}, args.tool)
end

function ExportHandler.renderOriginalOnCopy(context, catalog, photo, tool)
    return renderOnCopy(context, catalog, photo, { photo_id = PhotoRecord.idOf(photo), format = "ORIGINAL" }, {}, tool)
end

local WARM_UP_SECONDS = DevelopSession.PHOTO_OPEN_SECONDS + DevelopSession.VIEW_RESTORE.timeoutSeconds

local function wholeFrameOf(photo)
    local cropped = photo:getRawMetadata("croppedDimensions")
    if type(cropped) ~= "table" or not cropped.width or not cropped.height then return nil end
    return { width = math.floor(cropped.width + 0.5), height = math.floor(cropped.height + 0.5) }
end

local function writtenRender(context, photo, jpeg)
    local directory = newDetailDirectory(context)
    local path = LrPathUtils.child(directory, PhotoRecord.idOf(photo) .. ".jpg")
    local beforeFile = context.ledger:mark()
    local file, problem = CatalogWrite.invoke(context, path, io.open, path, "wb")
    if file then
        local written, writeProblem = file:write(jpeg)
        local closed, closeProblem = file:close()
        if written and closed then
            context.ledger:undone(beforeFile)
            return path
        end
        problem = not written and writeProblem or closeProblem
        LrTasks.pcall(LrFileUtils.delete, path)
    end
    if not LrFileUtils.exists(path) then context.ledger:undone(beforeFile) end
    error("Could not write the render " .. path .. ": " .. tostring(problem), 0)
end

local NO_FRAME = "Lightroom reported no cropped dimensions for this photo"

function ExportHandler.renderFrame(args)
    local photo = PhotoLookup.requireOne(LrApplication.activeCatalog(), args.photo_id)
    local frame = wholeFrameOf(photo)
    if not frame then Reply.refuse(NO_FRAME) end
    return { photo_id = PhotoRecord.idOf(photo), width = frame.width, height = frame.height }
end

local function privateWholeFrame(context, photo)
    local frame = wholeFrameOf(photo)
    if not frame then return nil, NO_FRAME end
    local rendered, reason = PreviewHandler.privateJpeg(photo, math.max(frame.width, frame.height), DETAIL_QUALITY)
    if not rendered then return nil, reason end
    if rendered.width ~= frame.width or rendered.height ~= frame.height then
        return nil,
            string.format(
                "Lightroom's negative rendered %dx%d, not the whole %dx%d frame",
                rendered.width,
                rendered.height,
                frame.width,
                frame.height
            )
    end
    return {
        photo_id = PhotoRecord.idOf(photo),
        path = writtenRender(context, photo, rendered.jpeg),
        route = "private",
        left_on_photo = {},
        width = rendered.width,
        height = rendered.height,
    }
end

function ExportHandler.renderSaved(args, context)
    local function remaining() return Reply.parts({ remaining = { args.label or args.photo_id } }) end
    if context:stopping(WARM_UP_SECONDS) then return remaining() end
    return sourceFor(args, context, function(photo)
        local photoId = PhotoRecord.idOf(photo)
        local wholeFrame = not args.long_edge
        local problem = wholeFrame and renditionProblem(photo, args)
        if problem then return stoppedOf(context, photo)(problem, context.ledger:mark()) end
        local fileName = sheetFileName(args, photo)
        if args.develop and args.develop.settings and WhiteBalance.derivedMode(args.develop.settings) then
            return { photo_id = photoId, needs_copy = true }
        end
        local warned = {}
        local function private()
            local data, reason
            if wholeFrame then
                data, reason = context:timed("render", "photo " .. photoId, privateWholeFrame, context, photo)
            else
                data, reason = context:timed(
                    "render",
                    "photo " .. photoId,
                    PreviewHandler.privateRender,
                    photo,
                    args.long_edge,
                    RENDITION_QUALITY,
                    args.develop
                )
            end
            if data then
                data.label = args.label
                data.file_name = fileName
                return data
            end
            local warning = reason and "Private render unavailable: " .. reason or PrivateNegative.DEFAULT_FILL_WARNING
            if not warned[warning] then
                warned[warning] = true
                context:warn(warning)
            end
        end
        local data = private()
        if not data and not args.develop then
            if context:stopping(WARM_UP_SECONDS + COPY_START_SECONDS) then return remaining() end
            DevelopSession.refuseWhileCropping()
            data = DevelopSession.withPhoto(context, LrApplication.activeCatalog(), photo, private)
        end
        return data or { photo_id = photoId, needs_copy = true }
    end)
end

function ExportHandler.privateImage(context, photo)
    local ready, issue = checkRenderAI(context, photo)
    if not ready then error(issue, 0) end
    local problem, smartPreview = sourceProblem(photo, RENDITION_FORMAT)
    if problem then error(problem, 0) end
    local rendered, reason = context:timed(
        "render",
        "photo " .. PhotoRecord.idOf(photo),
        PreviewHandler.privateJpeg,
        photo,
        Contract.INTERNAL_RENDITION_EDGE,
        RENDITION_QUALITY
    )
    if not rendered then
        error(
            "Lightroom held no final-quality image of the photo open in Develop" .. (reason and ": " .. reason or ""),
            0
        )
    end
    return rendered.jpeg, smartPreview
end

function ExportHandler.listExportPresets(args)
    local presets = ExportPresets.list(args.folder)
    return {
        presets = presets,
        count = #presets,
    }
end

local function prepareMetadataExport(args, catalog)
    local destination = PathForms.absolute(args.destination, "destination")
    local function checkDestination()
        local existing = LrFileUtils.exists(destination)
        if existing == "directory" then error("destination is a directory: " .. destination) end
        if existing and args.overwrite ~= true then
            error("destination already exists: " .. destination .. " (pass overwrite: true to replace it)")
        end
        return existing
    end
    checkDestination()

    local photos = {}
    local missingIds = {}
    if args.photo_ids then
        local entries
        entries, missingIds = PhotoLookup.resolveDistinct(catalog, args.photo_ids)
        for i, entry in ipairs(entries) do
            photos[i] = entry.photo
        end
    else
        photos = catalog:getTargetPhotos() or {}
        if #photos > Contract.MAX_BULK_PHOTO_IDS then
            error(
                string.format(
                    "%d photos are selected (or in the filmstrip); export at most %d "
                        .. "at a time by selecting fewer or passing photo_ids",
                    #photos,
                    Contract.MAX_BULK_PHOTO_IDS
                )
            )
        end
    end

    if #photos == 0 and #missingIds == 0 then error("No photos found to export metadata for") end
    return { destination = destination, photos = photos, missingIds = missingIds, checkDestination = checkDestination }
end

function ExportHandler.exportPhotoMetadata(args, context)
    local catalog = LrApplication.activeCatalog()
    local prepared, plan = LrTasks.pcall(prepareMetadataExport, args, catalog)
    if not prepared then Reply.refuse(Reply.messageOf(plan)) end
    local destination, photos, missingIds, checkDestination =
        plan.destination, plan.photos, plan.missingIds, plan.checkDestination
    if #photos == 0 then return Reply.parts({ not_found = missingIds }) end

    local records = PhotoRecord.rows(catalog, photos)

    local text = JSON:encode({ version = Contract.METADATA_FILE_VERSION, count = #records, photos = records })
    local checked, existedBefore = LrTasks.pcall(checkDestination)
    if not checked then Reply.refuse(Reply.messageOf(existedBefore)) end
    local parent = LrPathUtils.parent(destination)
    if parent then CatalogWrite.createFolder(context, parent) end

    local beforeFile = context.ledger:mark()
    local file, openError = CatalogWrite.invoke(context, destination, io.open, destination, "w")
    if not file then
        if not existedBefore and not LrFileUtils.exists(destination) then context.ledger:undone(beforeFile) end
        error("Could not write " .. destination .. ": " .. tostring(openError))
    end
    local written, writeError = file:write(text)
    local closed, closeError = file:close()
    if not written or not closed then
        if not existedBefore then
            LrFileUtils.delete(destination)
            if not LrFileUtils.exists(destination) then context.ledger:undone(beforeFile) end
        end
        error(
            "Could not write " .. destination .. " (the file may be incomplete): " .. tostring(writeError or closeError)
        )
    end

    Log.info(string.format("Exported metadata for %d photos to: %s", #records, destination))

    return Reply.parts({
        data = { exported = #records, destination = destination },
        not_found = #missingIds > 0 and missingIds or nil,
    })
end

return ExportHandler
