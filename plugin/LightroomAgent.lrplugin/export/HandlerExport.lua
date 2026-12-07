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
local JSON = PluginLoader.load "shared/JSON"
local CatalogFolders = PluginLoader.load "catalog/CatalogFolders"
local PathForms = PluginLoader.load "shared/PathForms"
local PhotoBatch = PluginLoader.load "catalog/PhotoBatch"
local PhotoLookup = PluginLoader.load "catalog/PhotoLookup"
local Log = PluginLoader.load "shared/Log"
local ExportNames = PluginLoader.load "export/ExportNames"
local ExportOutput = PluginLoader.load "export/ExportOutput"
local ExportPresets = PluginLoader.load "export/ExportPresets"
local PhotoRecord = PluginLoader.load "catalog/PhotoRecord"
local Reply = PluginLoader.load "shared/Reply"

local ExportHandler = {}

-- Lightroom's default collision handling is "ask", which opens a modal
-- ("The following files already exist") and blocks the export task until a
-- human clicks. Over the bridge that hangs the request until the server
-- timeout and queues every later request behind it, so re-exporting the same
-- photo to the same folder wedged the plugin. Never prompt.
local COLLISION_HANDLING = {
    rename = "rename",
    overwrite = "overwrite",
    skip = "skip",
}
local DEFAULT_COLLISION_HANDLING = "rename"
local DEFAULT_JPEG_QUALITY = 90
-- Lightroom's largest exported edge; leaves an edge nobody limited unconstrained.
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

local function refuseOverwriteIntoCatalogFolders(catalog, photos, exportSettings, fixedFolder)
    local known = CatalogFolders.of(catalog)
    for _, photo in ipairs(photos) do
        local folder = exportFolderOf(photo, exportSettings, fixedFolder)
        if folder and isCatalogFolder(known, folder) then
            error(
                string.format(
                    "on_existing overwrite would export into %s, a folder of this catalog, and could"
                        .. " replace a cataloged photo's file; choose a folder outside the catalog or on_existing rename"
                        .. " or skip",
                    folder
                ),
                0
            )
        end
        if fixedFolder then return end
    end
end

-- Lightroom's jpeg_quality is 0-1; the tool's quality is 0-100.
local function jpegQuality(quality) return quality / 100 end

-- Export settings when no preset is given: the tool's own defaults.
local function defaultSettings(args)
    local format = ExportOutput.session(args.format)
    local settings = { LR_format = format }
    if not ExportOutput.refusesQuality(format) then
        settings.LR_jpeg_quality = jpegQuality(args.quality or DEFAULT_JPEG_QUALITY)
    end
    if format == "TIFF" then settings.LR_tiff_compressionMethod = "compressionMethod_LZW" end
    return settings
end

local function fillDefaultColorSpace(settings)
    if settings.LR_format == "JPEG" and settings.LR_export_colorSpace == nil and not ExportOutput.isHdr(settings) then
        settings.LR_export_colorSpace = "sRGB"
    end
end

-- Export settings from a saved preset, with only the arguments the caller
-- passed layered on top: the preset's sharpening, renaming, metadata and
-- watermark settings survive a quality or size override.
local function presetSettings(preset, args)
    local settings = preset.settings
    if args.format ~= nil then settings.LR_format = ExportOutput.session(args.format) end
    if args.quality ~= nil then
        settings.LR_jpeg_quality = jpegQuality(args.quality)
        -- Lightroom ignores the quality while a file size limit is on.
        settings.LR_jpeg_useLimitSize = false
    end
    return settings
end

-- width and height limit each edge in pixels. 'wh' is the only resize type that
-- reads them that way: 'longEdge' ignores width and treats height as the long
-- edge. A preset's other edge survives only if it already means the same thing.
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

-- Lightroom's export session ignores size_percentage and truncates
-- size_megapixels to a whole number (0.5 writes no file), so these sizes are
-- turned into a long edge for each photo.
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

-- Each photo gets its own session so a batch can be cancelled between photos,
-- so what Lightroom would count across one session is set for each photo here.
-- Returns nil and a reason when the photo's size cannot be worked out.
local function settingsForPhoto(baseSettings, photo, index, total)
    local settings = {}
    for key, value in pairs(baseSettings) do
        settings[key] = value
    end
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

ExportHandler.PHOTO_RESERVE_SECONDS = 60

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

    -- Every argument is checked before the folder is created, so a rejected
    -- call leaves nothing behind.
    local collisionHandling = args.on_existing or DEFAULT_COLLISION_HANDLING

    local supplied = {}
    for key, value in pairs(preset and preset.settings or {}) do
        supplied[key] = value
    end
    local exportSettings = preset and presetSettings(preset, args) or defaultSettings(args)
    applySizeLimit(exportSettings, args)
    for key, value in pairs(ExportPresets.sessionSettings(args.settings or {})) do
        exportSettings[key] = value
    end
    if not preset then fillDefaultColorSpace(exportSettings) end
    local problem = ExportOutput.complete(exportSettings, args, supplied)
    if problem then error(problem, 0) end
    exportSettings.LR_collisionHandling = COLLISION_HANDLING[collisionHandling]
    -- Opening another application would leave it waiting for a user.
    exportSettings.LR_export_postProcessing = "doNothing"
    exportSettings.LR_reimportExportedPhoto = false

    return {
        requestedDestination = destination,
        preset = preset,
        exportSettings = exportSettings,
        collisionHandling = collisionHandling,
        hdr = ExportOutput.isHdr(exportSettings),
    }
end

local function prepareDestination(context, catalog, plan, entries)
    local exportSettings, collisionHandling, destination =
        plan.exportSettings, plan.collisionHandling, plan.requestedDestination
    local photos = {}
    for index, entry in ipairs(entries) do
        photos[index] = entry.photo
    end

    local presetFolder
    if not destination and exportSettings.LR_export_destinationType == "specificFolder" then
        presetFolder = ExportPresets.specificFolderPath(
            exportSettings.LR_export_destinationPathPrefix,
            exportSettings.LR_export_useSubfolder,
            exportSettings.LR_export_destinationPathSuffix
        )
    end

    local exportFolder = destination or presetFolder
    if collisionHandling == "overwrite" then
        refuseOverwriteIntoCatalogFolders(catalog, photos, exportSettings, exportFolder)
    end
    if exportFolder then
        -- Lightroom refuses a missing folder with its own error, in the UI
        -- language; create it as export_photo_metadata and export_develop_preset do.
        local existing = LrFileUtils.exists(exportFolder)
        if existing == false then
            CatalogWrite.createFolder(context, exportFolder)
            if LrFileUtils.exists(exportFolder) ~= "directory" then
                error("could not create destination folder: " .. exportFolder)
            end
        elseif existing ~= "directory" then
            error("destination is not a directory: " .. exportFolder)
        end
    end

    -- destinationType=specificFolder makes LR honour
    -- LR_export_destinationPathPrefix; sourceFolder ignores it and
    -- writes next to the original. Without a destination argument the
    -- preset's own destination (type, folder, subfolder) is kept.
    if destination then
        exportSettings.LR_export_destinationType = "specificFolder"
        exportSettings.LR_export_destinationPathPrefix = destination
        exportSettings.LR_export_useSubfolder = false
    else
        destination = presetFolder or exportSettings.LR_export_destinationType
    end
    plan.destination = destination
end

ExportHandler.LEFT_BY_EXPORT = { "one Export history step", "the exported mark" }

local function renderSession(context, exportSession, plan, photoId, files)
    CatalogWrite.invoke(
        context,
        "Export photo " .. photoId .. " (" .. table.concat(ExportHandler.LEFT_BY_EXPORT, " and ") .. ")",
        function() exportSession:doExportOnCurrentTask() end
    )
    local outcome = { failures = {} }
    local renditionCount = 0
    for _, rendition in exportSession:renditions() do
        renditionCount = renditionCount + 1
        local rendered, pathOrMessage = rendition:waitForRender()
        if rendered and LrFileUtils.exists(pathOrMessage) then
            local file = { photo_id = photoId, path = pathOrMessage }
            files[#files + 1] = file
            local relative = plan.destination and PathForms.relative(plan.destination, pathOrMessage)
            if relative then file.path = LrPathUtils.child(plan.destination, relative) end
        else
            outcome.failures[#outcome.failures + 1] = rendered and "Lightroom wrote no file" or tostring(pathOrMessage)
        end
    end
    if renditionCount == 0 then
        if plan.collisionHandling == "skip" then
            outcome.skipped = true
        else
            outcome.failures[#outcome.failures + 1] = "Lightroom rendered no file"
        end
    end
    return outcome
end

local function requireCurrentAISettings(context, photo)
    local state, detail = AIMaskCompute.freshness(photo)
    if state == "raised" then
        context:warn(
            string.format(
                "Could not check whether the AI settings of photo %s are out of date, so its export was not stopped: %s",
                tostring(photo.localIdentifier),
                detail
            )
        )
    elseif state == "outdated" then
        Reply.refuse(
            "Lightroom reports that this photo's AI settings are out of date. Exporting it could wait on"
                .. " Lightroom's AI Updates Recommended dialog, so this export was not started: run"
                .. " update_ai_settings on the photo, then call again"
        )
    end
end

local function exporterFor(context, photo)
    requireCurrentAISettings(context, photo)
    return function(plan, exportSettings, files)
        local exportSession = LrExportSession {
            photosToExport = { photo },
            exportSettings = exportSettings,
        }
        return renderSession(context, exportSession, plan, tostring(photo.localIdentifier), files)
    end
end

local function namedSettingsFor(plan, photo, index, total)
    local photoSettings, settingsError = plan.exportSettings, nil
    if plan.preset or plan.exportSettings.LR_renamingTokensOn then
        photoSettings, settingsError = settingsForPhoto(plan.exportSettings, photo, index, total)
    end
    if not photoSettings then error(settingsError, 0) end
    if plan.names then photoSettings = plan.names:settle(photo, photoSettings) end
    return photoSettings
end

local function hdrHold(row, photo)
    local photoId = tostring(photo.localIdentifier)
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

    -- Never hold read access across the export: doExportOnCurrentTask() can
    -- run for minutes on a large batch, and holding it for that span blocks
    -- every other handler (list_collections, get_selected_photos, ...) and on
    -- macOS wedged the bridge until a manual restart (issue #128).
    -- LrExportSession acquires its own catalog access during rendering.
    local files, skipped, started, total, holds = {}, {}, 0, 0, {}
    local destinationProblem, heldRows = nil, { failed = {}, remaining = {} }
    local batch = PhotoBatch.run(context, catalog, {
        inputs = args.photo_ids,
        reserveSeconds = ExportHandler.PHOTO_RESERVE_SECONDS,
        progress = "Exporting photos",
        held = plan.hdr and function(entry) return holds[entry] end or nil,
        around = function(body, entries)
            local eligible = entries
            if plan.hdr then
                eligible = {}
                for _, entry in ipairs(entries) do
                    holds[entry] = hdrHold(args.hdr_modes[entry.index], entry.photo)
                    if not holds[entry] then eligible[#eligible + 1] = entry end
                end
                if #eligible == 0 then return body() end
            end
            local ready, problem = LrTasks.pcall(prepareDestination, context, catalog, plan, eligible)
            if not ready then
                if #eligible == #entries then Reply.refuse(Reply.messageOf(problem)) end
                destinationProblem = Reply.messageOf(problem)
                for _, entry in ipairs(entries) do
                    local hold = holds[entry]
                    if hold and hold.remaining then
                        heldRows.remaining[#heldRows.remaining + 1] = entry.id
                    else
                        heldRows.failed[#heldRows.failed + 1] = {
                            photo_id = tostring(entry.photo.localIdentifier),
                            reason = hold and hold.reason or destinationProblem,
                        }
                    end
                end
                return
            end
            total = #eligible
            if total > 1 then plan.names = ExportNames.new() end
            return body()
        end,
        each = function(photo)
            run.lastPhotoAt = LrDate.currentTime()
            started = started + 1
            local export = exporterFor(context, photo)
            local outcome = export(plan, namedSettingsFor(plan, photo, started, total), files)
            if outcome.skipped then skipped[#skipped + 1] = tostring(photo.localIdentifier) end
            if #outcome.failures > 0 then error(table.concat(outcome.failures, "; "), 0) end
            return {}
        end,
    })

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

    if destinationProblem then
        return Reply.parts({
            problem = destinationProblem,
            failed = #heldRows.failed > 0 and heldRows.failed or nil,
            not_found = #batch.not_found > 0 and batch.not_found or nil,
            remaining = #heldRows.remaining > 0 and heldRows.remaining or nil,
        })
    end
    local preset = plan.preset
    return Reply.parts({
        data = (#files > 0 or #skipped > 0) and {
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
    })
end

-- Parallel export sessions wrote no file at all (6 calls, empty folder, LrC 15.6).
local currentRun = nil
-- An export session can hang without an error and never return. Without a limit
-- that one call would refuse every later export until the plug-in reloads.
local STALE_PHOTO_SECONDS = 300

local function refuseWhileRunning(now)
    if currentRun and now - currentRun.lastPhotoAt < STALE_PHOTO_SECONDS then
        Reply.refuse(currentRun.tool .. " is already running; wait for it to finish, then call again")
    end
end

function ExportHandler.withExportLock(tool, body)
    local now = LrDate.currentTime()
    refuseWhileRunning(now)
    local run = { lastPhotoAt = now, tool = tool }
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
    return ExportHandler.withExportLock("export_photos", function(run) return runExport(args, plan, context, run) end)
end

local detailRenders = 0

local function removeDirectory(directory)
    for file in LrFileUtils.files(directory) do
        LrFileUtils.delete(file)
    end
    LrFileUtils.delete(directory)
end

local function newDetailDirectory()
    detailRenders = detailRenders + 1
    local base = LrPathUtils.child(LrPathUtils.getStandardFilePath("temp"), Contract.DETAIL_RENDER_FOLDER)
    local startedMs = math.floor(LrDate.currentTime() * 1000)
    if LrFileUtils.exists(base) == "directory" then
        for entry in LrFileUtils.directoryEntries(base) do
            local entryStartedMs = tonumber(LrPathUtils.leafName(entry):match("^(%d+)%-%d+$"))
            if entryStartedMs and startedMs - entryStartedMs >= STALE_PHOTO_SECONDS * 1000 then
                removeDirectory(entry)
            end
        end
    end
    return LrPathUtils.child(base, string.format("%d-%d", startedMs, detailRenders))
end

local function detailSettings(directory)
    return {
        LR_format = "JPEG",
        LR_jpeg_quality = 1,
        LR_export_colorSpace = "sRGB",
        LR_size_doConstrain = false,
        LR_outputSharpeningOn = false,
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
    settings.LR_jpeg_quality = Contract.RENDITION_JPEG_QUALITY / 100
    settings.LR_size_doConstrain = true
    settings.LR_size_resizeType = "longEdge"
    settings.LR_size_units = "pixels"
    settings.LR_size_maxWidth = edge
    settings.LR_size_maxHeight = edge
    settings.LR_size_doNotEnlarge = true
    return settings
end

local function discard(context, render)
    if LrFileUtils.exists(render.directory) == "directory" then removeDirectory(render.directory) end
    if render.created ~= render.directory and LrFileUtils.exists(render.created) == "directory" then
        LrFileUtils.delete(render.created)
    end
    local removed = not LrFileUtils.exists(render.created)
    if removed then context.ledger:undone(render.beforeFolder, render.afterFolder) end
    return removed
end

function ExportHandler.discardRender(context, render)
    local discarded, removed = LrTasks.pcall(discard, context, render)
    if discarded and removed then return end
    context:warn(
        "Could not remove the render folder "
            .. render.created
            .. (discarded and "" or " (" .. Reply.messageOf(removed) .. ")")
    )
end

function ExportHandler.render(context, photo, run, longEdge)
    local beforeFolder = context.ledger:mark()
    local ready, export = LrTasks.pcall(exporterFor, context, photo)
    if not ready then return nil, export, beforeFolder, "refused" end
    local render = { directory = newDetailDirectory(), beforeFolder = beforeFolder }
    render.created = CatalogWrite.createFolder(context, render.directory) or render.directory
    render.afterFolder = context.ledger:mark()
    run.lastPhotoAt = LrDate.currentTime()
    local exportSettings = longEdge and renditionSettings(render.directory, longEdge)
        or detailSettings(render.directory)
    local plan = { collisionHandling = "overwrite" }
    local files = {}
    local beforeExport = context.ledger:mark()
    local rendered, outcome = LrTasks.pcall(export, plan, exportSettings, files)
    if rendered and #files == 1 and #outcome.failures == 0 then
        render.path = files[1].path
        return render
    end
    ExportHandler.discardRender(context, render)
    return nil,
        not rendered and outcome or outcome.failures[1] or "Lightroom rendered no file",
        render.beforeFolder,
        context.ledger:mark() > beforeExport and "attempted" or "prepared"
end

function ExportHandler.renderSource(args, context)
    return ExportHandler.withExportLock(args.tool, function(run)
        local photo = PhotoLookup.resolveOne(LrApplication.activeCatalog(), args.photo_id)
        if not photo then return Reply.parts({ not_found = { args.photo_id } }) end
        local photoId = tostring(photo.localIdentifier)
        local render, problem, mark = ExportHandler.render(context, photo, run, args.long_edge)
        if not render then
            local class, reason = Reply.stopped(problem, context.ledger:since(mark))
            return Reply.parts({ [class] = { { photo_id = photoId, reason = reason } } })
        end
        return {
            photo_id = photoId,
            path = render.path,
            source = "export",
            left_on_photo = ExportHandler.LEFT_BY_EXPORT,
        }
    end)
end

-- Lists the export presets saved on disk, including ones that cannot run over
-- the bridge (other export services) with the reason, so a failed lookup in
-- export_photos can be explained.
function ExportHandler.listExportPresets(args)
    local presets = ExportPresets.list(args.folder)
    return {
        presets = presets,
        count = #presets,
    }
end

local function prepareMetadataExport(args, catalog)
    local destination = PathForms.absolute(args.destination, "destination")
    -- Refuse to replace a file unless asked, like export_photos: the path can
    -- come from text an attacker controls (a caption), and any .json the
    -- Lightroom process can write would otherwise be clobbered.
    local function checkDestination()
        local existing = LrFileUtils.exists(destination)
        if existing == "directory" then error("destination is a directory: " .. destination) end
        if existing and args.overwrite ~= true then
            error("destination already exists: " .. destination .. " (pass overwrite: true to replace it)")
        end
        return existing
    end
    checkDestination()

    -- Both lookups run OUTSIDE the read gate: getTargetPhotos() yields to the
    -- UI thread and deadlocks inside it on Windows (#124/#134).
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
        -- Same cap as an explicit photo_ids list. The selection has none of its own:
        -- with nothing selected getTargetPhotos() is the whole filmstrip, which can
        -- outlast the server timeout and hold the read gate throughout.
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

    -- Encoded before the file is opened, so an encoding error leaves nothing
    -- behind, and checked again: a file may have appeared while photos were read.
    local text = JSON:encode({ version = 3, count = #records, photos = records })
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
        -- A partial file this call created would make every retry fail with
        -- "already exists"; one it replaced was given up by overwrite: true.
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
