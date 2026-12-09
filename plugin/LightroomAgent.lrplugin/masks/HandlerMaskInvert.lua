local LrApplication = import "LrApplication"
local LrDevelopController = import "LrDevelopController"
local LrTasks = import "LrTasks"

local PluginLoader = require "PluginLoader"
local CatalogWrite = PluginLoader.load "catalog/CatalogWrite"
local PhotoLookup = PluginLoader.load "catalog/PhotoLookup"
local DevelopSession = PluginLoader.load "develop/DevelopSession"
local JsonValue = PluginLoader.load "shared/JsonValue"
local Log = PluginLoader.load "shared/Log"
local MaskSelection = PluginLoader.load "masks/MaskSelection"
local MaskValues = PluginLoader.load "masks/MaskValues"
local Reply = PluginLoader.load "shared/Reply"

local MaskInvertHandler = {}

local INVERSION_VISIBLE_TIMEOUT_SECONDS = 5
local MODE_IN_PLACE = "in_place"
local MODE_COPY = "copy"

local function describeMask(mask)
    local tools = {}
    for _, tool in ipairs(mask.Tools or {}) do
        tools[#tools + 1] = { id = tool.ID, inverted = tool.Inverted == true }
    end
    return { id = mask.ID, name = mask.Name, tools = tools }
end

local function callInvertFunction(context, catalog, photo, name, maskId)
    LrDevelopController.goToMasking()
    local ok, result = LrTasks.pcall(CatalogWrite.develop, context, catalog, photo, name, maskId)
    DevelopSession.rethrowSwitch(result)
    if not ok then error("Lightroom could not run " .. name .. " on mask " .. maskId .. ": " .. tostring(result), 0) end
    if result == false then error("Lightroom refused " .. name .. " on mask " .. maskId, 0) end
end

local function invertInPlace(context, catalog, photo, photoId, maskId)
    local before = MaskSelection.requireMask(MaskSelection.readMasks(catalog, photo), maskId, photoId)

    callInvertFunction(context, catalog, photo, "invertMask", maskId)

    local after
    local changed = DevelopSession.waitFor(function()
        after = MaskSelection.findMask(MaskSelection.readMasksBack(catalog, photo), maskId)
        return after ~= nil and not JsonValue.equal(after, before)
    end, INVERSION_VISIBLE_TIMEOUT_SECONDS)
    if not changed then
        error(
            "Lightroom did not report mask "
                .. maskId
                .. " on photo "
                .. photoId
                .. " as changed after invertMask, so whether it is inverted is unknown; read it with list_masks"
                .. " before calling invert_mask again, which would flip it back",
            0
        )
    end
    return {
        mode = MODE_IN_PLACE,
        mask_id = maskId,
        mask = describeMask(after),
    }
end

local INCOMPLETE_LIST = "Lightroom's mask list could not be read or did not list every mask on the photo"

local function noteNewMasks(newMasks, masks)
    local listed = {}
    for _, mask in ipairs(MaskSelection.masksNotIn(masks, newMasks.knownIds)) do
        listed[#listed + 1] = mask.ID
        if not newMasks.isSeen[mask.ID] then
            newMasks.isSeen[mask.ID] = true
            newMasks.seen[#newMasks.seen + 1] = mask.ID
        end
    end
    return listed
end

local function readMaskList(catalog, photo, newMasks)
    local masks = MaskSelection.readMasksBack(catalog, photo)
    if masks then noteNewMasks(newMasks, masks) end
    return masks
end

local function requireOnlyNewMask(photoId, maskId, newMasks)
    if #newMasks.seen == 1 then return end
    error(
        "Lightroom created "
            .. #newMasks.seen
            .. " new masks on photo "
            .. photoId
            .. " while copying mask "
            .. maskId
            .. "; cannot tell which is the copy ("
            .. table.concat(newMasks.seen, ", ")
            .. ")",
        0
    )
end

local function waitForNewMasks(catalog, photo, newMasks, enough)
    local listed
    DevelopSession.waitFor(function()
        local masks, complete = MaskSelection.readMasksAndCompleteness(catalog, photo, newMasks.knownIds)
        local ids = masks and noteNewMasks(newMasks, masks)
        listed = complete and ids or nil
        return listed ~= nil and enough(listed)
    end, INVERSION_VISIBLE_TIMEOUT_SECONDS)
    return listed
end

local function requireCopyAlone(catalog, photo, photoId, maskId, newMasks, copyId)
    local listed = waitForNewMasks(catalog, photo, newMasks, function(ids) return #ids > 0 end)
    requireOnlyNewMask(photoId, maskId, newMasks)
    if listed == nil then error(INCOMPLETE_LIST, 0) end
    if #listed == 0 then error("Lightroom does not list the new mask " .. copyId, 0) end
end

local function requireNoNewMasks(catalog, photo, newMasks)
    local remaining = waitForNewMasks(catalog, photo, newMasks, function(ids) return #ids == 0 end)
    if remaining == nil then error(INCOMPLETE_LIST, 0) end
    if #remaining > 0 then
        error("after the deletion Lightroom still lists new masks: " .. table.concat(remaining, ", "), 0)
    end
end

local function removeCopy(context, catalog, photo, photoId, maskId, newMasks, copyId)
    requireCopyAlone(catalog, photo, photoId, maskId, newMasks, copyId)
    local deleted, deletionError =
        LrTasks.pcall(CatalogWrite.restoreDevelop, context, catalog, photo, "deleteMask", copyId)
    DevelopSession.rethrowSwitch(deletionError)
    local confirmed, problem = LrTasks.pcall(requireNoNewMasks, catalog, photo, newMasks)
    if confirmed then return end
    if deleted then error(problem, 0) end
    error(Reply.messageOf(problem) .. "; deleteMask reported: " .. Reply.messageOf(deletionError), 0)
end

local function stopWithCopyLeft(failure, problem)
    error(
        failure
            .. "; "
            .. Reply.messageOf(problem)
            .. "; the copy may still be on the photo: call list_masks before retrying",
        0
    )
end

local function duplicateInverted(context, catalog, photo, photoId, maskId, masksBefore)
    local original = MaskSelection.findMask(masksBefore, maskId)
    local newMasks = { knownIds = MaskSelection.idSet(masksBefore), seen = {}, isSeen = {} }

    callInvertFunction(context, catalog, photo, "duplicateAndInvertMask", maskId)

    local masksAfter
    local copyAppeared = DevelopSession.waitFor(function()
        masksAfter = readMaskList(catalog, photo, newMasks)
        return #newMasks.seen > 0
    end, INVERSION_VISIBLE_TIMEOUT_SECONDS)
    if not copyAppeared then
        error("Lightroom did not create an inverted copy of mask " .. maskId .. " on photo " .. photoId, 0)
    end
    local copyId = newMasks.seen[1]
    local alone, notAlone = LrTasks.pcall(requireOnlyNewMask, photoId, maskId, newMasks)
    if not alone then stopWithCopyLeft("Nothing more was written", notAlone) end

    local originalAfter = MaskSelection.findMask(masksAfter, maskId)
    local sourceChange
    if not originalAfter then
        sourceChange = string.format(
            "Lightroom no longer lists the source mask %s on photo %s after making the" .. " inverted copy",
            maskId,
            photoId
        )
    elseif not JsonValue.equal(originalAfter, original) then
        sourceChange = string.format(
            "Lightroom changed the source mask %s on photo %s while making the inverted" .. " copy",
            maskId,
            photoId
        )
    end
    if sourceChange then context:warn(sourceChange .. "; read the masks with list_masks before editing it") end

    local copied, copyError = LrTasks.pcall(MaskValues.waitUntilSaved, catalog, photo, copyId, "the inverted copy")
    if copied then
        alone, notAlone = LrTasks.pcall(requireCopyAlone, catalog, photo, photoId, maskId, newMasks, copyId)
        if not alone then stopWithCopyLeft("Nothing was written to the new mask " .. copyId, notAlone) end
        copied, copyError = LrTasks.pcall(MaskValues.copy, context, catalog, photo, maskId, copyId)
    end
    if not copied then
        local failure = string.format(
            "The adjustments of mask %s could not be copied to its inverted copy %s (%s)",
            maskId,
            copyId,
            Reply.messageOf(copyError)
        )
        local removed, problem = LrTasks.pcall(removeCopy, context, catalog, photo, photoId, maskId, newMasks, copyId)
        if not removed then stopWithCopyLeft(failure, problem) end
        if sourceChange then
            error(
                failure
                    .. "; the copy was removed, but "
                    .. sourceChange
                    .. ": read the masks with list_masks"
                    .. " before retrying",
                0
            )
        end
        error(failure .. "; the copy was removed: read the masks with list_masks before retrying", 0)
    end

    local copy = MaskSelection.findMask(DevelopSession.untilSwitch(readMaskList, catalog, photo, newMasks), copyId)
    return {
        mode = MODE_COPY,
        source_mask_id = maskId,
        mask_id = copyId,
        mask = copy and describeMask(copy) or nil,
    }
end

local function invertAsCopy(context, catalog, photo, photoId, maskId)
    MaskValues.requireSaved(catalog, photo, maskId)
    local masksBefore = MaskSelection.readMasks(catalog, photo)
    MaskSelection.requireMask(masksBefore, maskId, photoId)
    local previousTool
    local ok, result = LrTasks.pcall(MaskSelection.keepingSelection, function()
        previousTool = MaskSelection.openMaskingTool()
        return duplicateInverted(context, catalog, photo, photoId, maskId, masksBefore)
    end)
    MaskSelection.restoreTool(previousTool)
    if not ok then error(result, 0) end
    return result
end

function MaskInvertHandler.invertMask(args, context)
    local maskId = args.mask_id
    local mode = args.mode

    local catalog = LrApplication.activeCatalog()

    local photo = PhotoLookup.requireOne(catalog, args.photo_ids[1])

    local photoId = tostring(photo.localIdentifier)

    local result = DevelopSession.withPhoto(context, catalog, photo, function()
        if mode == MODE_COPY then return invertAsCopy(context, catalog, photo, photoId, maskId) end
        return invertInPlace(context, catalog, photo, photoId, maskId)
    end)

    Log.info(string.format("Inverted mask %s on photo %s (%s) -> %s", maskId, photoId, mode, result.mask_id))

    result.photo_id = photoId
    return result
end

return MaskInvertHandler
