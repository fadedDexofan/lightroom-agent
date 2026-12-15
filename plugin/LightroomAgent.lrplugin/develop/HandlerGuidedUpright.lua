local LrApplication = import "LrApplication"
local LrFileUtils = import "LrFileUtils"
local LrTasks = import "LrTasks"

local PluginLoader = require "PluginLoader"
local CatalogWrite = PluginLoader.load "catalog/CatalogWrite"
local Contract = PluginLoader.load "Contract"
local DecimalText = PluginLoader.load "shared/DecimalText"
local DevelopReadBack = PluginLoader.load "develop/DevelopReadBack"
local DevelopSession = PluginLoader.load "develop/DevelopSession"
local HandlerExport = PluginLoader.load "export/HandlerExport"
local ImageFrame = PluginLoader.load "develop/ImageFrame"
local LensProfile = PluginLoader.load "develop/LensProfile"
local PhotoLookup = PluginLoader.load "catalog/PhotoLookup"
local PhotoRecord = PluginLoader.load "catalog/PhotoRecord"
local Reply = PluginLoader.load "shared/Reply"
local SettingsChanges = PluginLoader.load "develop/SettingsChanges"
local UprightMode = PluginLoader.load "develop/UprightMode"

local Handler = {}

local MODE = UprightMode.KEY
local GUIDE_COUNT = UprightMode.GUIDE_COUNT
local GUIDE_PREFIX = UprightMode.GUIDE_PREFIX
local GUIDE_PLACES = 9
local GUIDE_TOLERANCE = 1e-4
local TRANSFORM = "UprightTransform_5"
local IDENTITY = { 1, 0, 0, 0, 1, 0, 0, 0, 1 }
local MATRIX_TOLERANCE = 1e-7

local ADMITTED_WARPS = {}
for _, warp in ipairs(Contract.WARP_NEUTRALS) do
    ADMITTED_WARPS[warp.key] = warp.guidedUpright == "admitted"
end
local RESET_KEYS = { "CropAngle", "PerspectiveVertical" }

local GUIDES_TITLE = "Write Guided Upright guides"
local RESTORE_TITLE = "Restore geometry before Guided Upright"

local GUIDES_SETTLE_SECONDS = 1.5
local RESTORE_SECONDS = CatalogWrite.WAIT_SECONDS
    + 2 * DevelopReadBack.WRITE_SETTLE_SECONDS
    + DevelopReadBack.REPLY_SECONDS
    + DevelopSession.VIEW_RESTORE.timeoutSeconds
local RESERVE_SECONDS = CatalogWrite.WAIT_SECONDS
    + GUIDES_SETTLE_SECONDS
    + DevelopReadBack.WRITE_SETTLE_SECONDS
    + HandlerExport.PHOTO_RESERVE_SECONDS
    + RESTORE_SECONDS
local NAMED_CHANGES = 10
local EXPORTS = Contract.GUIDED_UPRIGHT_EXPORTS

local READ_FIRST = ": read the photo before retrying"

local JPEG_START, JPEG_END = "\255\216", "\255\217"
local MARKER, SCAN, COMMENT, FIRST_APP, LAST_APP = 0xFF, 0xDA, 0xFE, 0xE0, 0xEF

local function imageDataOf(content)
    local comparable = type(content) == "string"
        and content:sub(1, #JPEG_START) == JPEG_START
        and content:sub(-#JPEG_END) == JPEG_END
    local kept, position = {}, #JPEG_START + 1
    while comparable do
        local prefix, kind, high, low = content:byte(position, position + 3)
        if prefix ~= MARKER or low == nil then break end
        if kind == SCAN then
            kept[#kept + 1] = content:sub(position)
            return table.concat(kept)
        end
        local following = position + 2 + high * 256 + low
        if kind ~= COMMENT and (kind < FIRST_APP or kind > LAST_APP) then
            kept[#kept + 1] = content:sub(position, following - 1)
        end
        position = following
    end
    error("Lightroom's rendition cannot be compared: it is not a complete JPEG", 0)
end

local function renderedImage(context, photo, run)
    local render, problem = HandlerExport.render(context, photo, run, { long_edge = Contract.INTERNAL_RENDITION_EDGE })
    if not render then error(problem, 0) end
    local read, content = LrTasks.pcall(LrFileUtils.readFile, render.path)
    HandlerExport.discardRender(render)
    if not read then error(content, 0) end
    return imageDataOf(content)
end

local function requireMappable(settings)
    local active = {}
    for _, warp in ipairs(ImageFrame.activeWarps(settings)) do
        if not ADMITTED_WARPS[warp.key] then active[#active + 1] = warp.key .. " " .. tostring(warp.value) end
    end
    local constrained = settings.CropConstrainToWarp
    if constrained ~= nil and constrained ~= false and constrained ~= 0 then
        active[#active + 1] = "CropConstrainToWarp " .. tostring(constrained)
    end
    local corrected, distortionScale = LensProfile.correctsDistortion(settings)
    if corrected then
        local scale = distortionScale == nil and "not stored" or tostring(distortionScale)
        active[#active + 1] = "LensProfileEnable on with LensProfileDistortionScale " .. scale
    end
    if #active > 0 then
        Reply.refuse(
            "Guided Upright cannot map guides from the preview to the photo with "
                .. table.concat(active, ", ")
                .. ": set these to neutral, then read the guides from a fresh preview"
        )
    end
end

local function storedGuides(frame, guides)
    local stored = { [GUIDE_COUNT] = #guides }
    for index, guide in ipairs(guides) do
        local numbers = {}
        for _, point in ipairs({ guide.start, guide["end"] }) do
            for _, value in ipairs({ frame.toStored(point.x, point.y) }) do
                numbers[#numbers + 1] = DecimalText.fixed(value, GUIDE_PLACES)
            end
        end
        stored[GUIDE_PREFIX .. (index - 1)] = table.concat(numbers, ",")
    end
    return stored
end

local function numbersOf(value)
    local numbers = {}
    for text in (tostring(value) .. ","):gmatch("([^,]*),") do
        local number = DecimalText.parse(text)
        if number == nil or number ~= number or math.abs(number) == math.huge then return nil end
        numbers[#numbers + 1] = number
    end
    return numbers
end

local function sameNumbers(left, right, tolerance)
    if left == nil or right == nil or #left ~= #right then return false end
    for index, value in ipairs(left) do
        if math.abs(value - right[index]) > tolerance then return false end
    end
    return true
end

local function requireComputed(settings, guides)
    if not UprightMode.isGuided(settings) then
        error("Lightroom stores " .. MODE .. " " .. tostring(settings[MODE]), 0)
    end
    for key, written in pairs(guides) do
        if not sameNumbers(numbersOf(written), numbersOf(settings[key]), GUIDE_TOLERANCE) then
            error(
                string.format("Lightroom stores %s %s (written %s)", key, tostring(settings[key]), tostring(written)),
                0
            )
        end
    end
    local transform = settings[TRANSFORM]
    if transform == nil then error("Lightroom computed no correction: " .. TRANSFORM .. " is absent", 0) end
    local matrix = numbersOf(transform)
    if matrix == nil or #matrix ~= #IDENTITY then
        error(string.format("Lightroom stores %s '%s', which is not nine numbers", TRANSFORM, tostring(transform)), 0)
    end
    if sameNumbers(matrix, IDENTITY, MATRIX_TOLERANCE) then
        error("Lightroom computed no correction: " .. TRANSFORM .. " is the identity matrix", 0)
    end
end

local function setMode(write, context, catalog, photo, mode)
    write(context, catalog, photo, "setValue", MODE, mode)
    DevelopSession.commitPendingEdits()
end

local function readBack(context, catalog, photo)
    return DevelopSession.readBack(catalog, photo, DevelopReadBack.readAfterWrite, context, catalog, photo)
end

local function heldAlready(previous, reading, guides)
    return LrTasks.pcall(requireComputed, previous.settings, guides)
        and sameNumbers(
            numbersOf(previous.settings[TRANSFORM]),
            numbersOf(reading.settings[TRANSFORM]),
            MATRIX_TOLERANCE
        )
end

local function confirmComputed(context, catalog, photo, run, guides, imageBefore, previous)
    local reading = readBack(context, catalog, photo)
    requireComputed(reading.settings, guides)
    local image = DevelopSession.readBack(catalog, photo, renderedImage, context, photo, run)
    if image == imageBefore then
        if not heldAlready(previous, reading, guides) then error("the rendered image did not change", 0) end
        context:warn(
            "Photo "
                .. PhotoRecord.idOf(photo)
                .. " already held these guides under Guided Upright, so its rendered image is unchanged"
        )
    end
    return reading
end

local function geometryKey(key)
    local name = tostring(key)
    return name:find("^Perspective") or name:find("^Crop") or name:find("^Upright")
end

local function geometryToRestore(previous)
    previous:require(geometryKey)
    local geometry = previous:only(function(key)
        local name = tostring(key)
        return name:find("^Perspective") and name ~= MODE or UprightMode.isGuide(key)
    end)
    for key, value in pairs(ImageFrame.storedCrop(previous.settings)) do
        geometry[key] = value
    end
    geometry[GUIDE_COUNT] = previous.settings[GUIDE_COUNT] or 0
    return geometry
end

local function restoreGeometry(context, catalog, photo, previous, payload)
    if context:timeLeft() < RESTORE_SECONDS then error("too little time is left to restore it", 0) end
    setMode(CatalogWrite.restoreDevelop, context, catalog, photo, previous.settings[MODE] or UprightMode.OFF)
    readBack(context, catalog, photo)
    DevelopSession.requireActive(catalog, photo, "the previous geometry was written")
    CatalogWrite.restoreSettings(context, catalog, photo, RESTORE_TITLE, function() return payload end)
    local reading = readBack(context, catalog, photo)
    local inactive = not UprightMode.isGuided(previous.settings)
    local comparison = SettingsChanges.compare(
        previous,
        reading,
        { scope = geometryKey, skip = function(key) return inactive and key == TRANSFORM end }
    )
    if comparison.unavailableCount > 0 then error(SettingsChanges.unverified(comparison), 0) end
    if comparison.changeCount > 0 then
        error("Lightroom shows " .. SettingsChanges.listed(comparison.changes, NAMED_CHANGES), 0)
    end
    local leftover = inactive
        and reading:state(TRANSFORM) == "settled"
        and SettingsChanges.compare(previous, reading, { scope = { TRANSFORM } }).changeCount > 0
    return leftover and "; " .. TRANSFORM .. " keeps the value this call left, inactive under the previous mode" or ""
end

local function stopRestored(context, catalog, photo, previous, payload, problem)
    local reason = Reply.messageOf(problem)
    if DevelopSession.isSwitch(problem) then
        error(reason .. "; the previous geometry was not restored" .. READ_FIRST, 0)
    end
    local mark = context.ledger:mark()
    local restored, result = LrTasks.pcall(restoreGeometry, context, catalog, photo, previous, payload)
    if restored then error(reason .. "; the previous geometry was restored and read back" .. result, 0) end
    local written = context.ledger:since(mark)
    error(
        string.format(
            "%s; the previous geometry was not confirmed: %s (restore writes made: %s)%s",
            reason,
            Reply.messageOf(result),
            #written > 0 and table.concat(written, ", ") or "none",
            READ_FIRST
        ),
        0
    )
end

local function resetsOf(previous, reading)
    local resets = {}
    local result = SettingsChanges.compare(previous, reading, { scope = RESET_KEYS })
    if result.unavailableCount > 0 then error(SettingsChanges.unverified(result), 0) end
    for _, change in ipairs(result.changes) do
        local key = change.key
        if previous:state(key) == "settled" then
            resets[#resets + 1] = { key = key, was = previous.settings[key], now = reading.settings[key] }
        end
    end
    return #resets > 0 and resets or nil
end

local function described(photo, previous, reading)
    local settings = reading.settings
    local guides = {}
    for index = 1, settings[GUIDE_COUNT] do
        guides[index] = settings[GUIDE_PREFIX .. (index - 1)]
    end
    return {
        photo_id = PhotoRecord.idOf(photo),
        stored_guides = guides,
        upright_transform = settings[TRANSFORM],
        crop = ImageFrame.storedCrop(settings),
        reset = resetsOf(previous, reading),
        left_on_photo = HandlerExport.LEFT_BY_EXPORT,
        exports = EXPORTS,
    }
end

local function requireTime(context)
    if context:timeLeft() < RESERVE_SECONDS then
        Reply.refuse("too little time is left to apply Guided Upright and restore the photo if it fails")
    end
end

local function applyGuides(context, catalog, photo, run, map, guides)
    if context:isCanceled() then Reply.refuse("the call was cancelled before the guides were written") end
    requireTime(context)
    local imageBefore = renderedImage(context, photo, run)
    requireTime(context)
    local previous, frame, payload
    DevelopSession.requireActive(catalog, photo, "the guides were written")
    CatalogWrite.developSettings(context, catalog, photo, GUIDES_TITLE, function()
        frame, previous = ImageFrame.confirmInGate(guides, photo, map)
        payload = geometryToRestore(previous)
        return guides
    end)
    if frame.warning then context:warn(frame.warning) end
    LrTasks.sleep(GUIDES_SETTLE_SECONDS)
    local set, result = LrTasks.pcall(setMode, CatalogWrite.develop, context, catalog, photo, UprightMode.GUIDED)
    if not set and DevelopSession.isSwitch(result) then
        error(Reply.messageOf(result) .. "; the guides stay stored and the Upright mode is unchanged" .. READ_FIRST, 0)
    end
    if set then
        set, result = LrTasks.pcall(confirmComputed, context, catalog, photo, run, guides, imageBefore, previous)
    end
    if not set then stopRestored(context, catalog, photo, previous, payload, result) end
    return described(photo, previous, result)
end

function Handler.apply(args, context)
    local catalog = LrApplication.activeCatalog()
    local photo = PhotoLookup.requireOne(catalog, args.photo_ids[1])
    local function map(frame, read)
        requireMappable(read.settings)
        return storedGuides(frame, args.guides)
    end
    local source = ImageFrame.read(catalog, photo)
    local guides = map(ImageFrame.of(source), source)
    return HandlerExport.withExportLock(context.title, function(run)
        return DevelopSession.withPhoto(
            context,
            catalog,
            photo,
            function() return applyGuides(context, catalog, photo, run, map, guides) end
        )
    end)
end

return Handler
