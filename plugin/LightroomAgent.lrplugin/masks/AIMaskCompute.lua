local LrTasks = import "LrTasks"

local PluginLoader = require "PluginLoader"
local AIMaskData = PluginLoader.load "masks/AIMaskData"
local Contract = PluginLoader.load "Contract"
local CatalogWrite = PluginLoader.load "catalog/CatalogWrite"
local DevelopReadBack = PluginLoader.load "develop/DevelopReadBack"
local GuardedMaskWrite = PluginLoader.load "masks/GuardedMaskWrite"
local Reply = PluginLoader.load "shared/Reply"
local SettingsChanges = PluginLoader.load "develop/SettingsChanges"

local AIMaskCompute = {}

-- applyDevelopSettings has no AI flag and the applyDevelopPreset one reportedly
-- reopens the modal-dialog lockup, so recompute in a second write transaction
-- (same-transaction calls do not see the new settings).
local function updateAISettings(context, catalog, photo)
    local entered, raised = false, nil
    local _, gateError = LrTasks.pcall(CatalogWrite.run, context, catalog, "Update AI Settings", function()
        entered = true
        local ok, err = LrTasks.pcall(CatalogWrite.call, context, photo, "updateAISettings")
        if not ok then raised = err end
    end)
    if not entered then return { error = gateError } end
    return { entered = true, error = raised }
end

local function entriesById(entries)
    local byId = {}
    for _, entry in ipairs(entries) do
        if entry.CorrectionID ~= nil then byId[tostring(entry.CorrectionID)] = entry end
    end
    return byId
end

local POLL_SECONDS = 0.1

local function idOf(entry) return entry.CorrectionID ~= nil and tostring(entry.CorrectionID) or nil end

local function errorReasonOf(entry)
    for _, component in ipairs(entry.CorrectionMasks or {}) do
        if (component.ErrorReason or 0) ~= 0 then return component.ErrorReason end
    end
    return nil
end

local function anyPending(entries)
    for _, entry in ipairs(entries) do
        if AIMaskData.uncomputed(entry) then return true end
    end
    return false
end

function AIMaskCompute.freshness(photo)
    if photo.needsUpdateAISettings == nil then
        return "unanswered", "this Lightroom offers no needsUpdateAISettings on the photo"
    end
    local asked, answer = LrTasks.pcall(function() return photo:needsUpdateAISettings() end)
    if not asked then return "raised", Reply.messageOf(answer) end
    if answer == true then return "outdated" end
    if answer == false then return "current" end
    return "unanswered", "needsUpdateAISettings answered " .. tostring(answer) .. ", neither true nor false"
end

function AIMaskCompute.waitFor(settledNow)
    local done, value = settledNow()
    local waited = 0
    while not done and waited < Contract.AI_MASK_COMPUTE_WAIT_SECONDS do
        LrTasks.sleep(POLL_SECONDS)
        waited = waited + POLL_SECONDS
        done, value = settledNow()
    end
    return done, value
end

function AIMaskCompute.settle(context, catalog, photo, settledNow)
    local compute = updateAISettings(context, catalog, photo)
    if not compute.entered then return compute end
    compute.settled, compute.value = AIMaskCompute.waitFor(settledNow)
    return compute
end

local MAX_NAMED_KEYS = 10

AIMaskCompute.MASK_KEYS = { MaskGroupBasedCorrections = true }

function AIMaskCompute.changesBetween(settings, now, excluded)
    return SettingsChanges.between(settings, now, function(key) return excluded[key] == true end)
end

function AIMaskCompute.changesSince(catalog, photo, settings, excluded)
    local now
    catalog:withReadAccessDo(function() now = DevelopReadBack.saved(photo) end)
    return AIMaskCompute.changesBetween(settings, now, excluded)
end

local function requireSettled(context, compute, photoId, computeError, unsettled, waitFor)
    if not compute.settled then
        error(
            string.format(
                "%s%s, so nothing more was written to it. Do not write to this photo until %s: a write while"
                    .. " Lightroom still computes can freeze Lightroom.",
                computeError and computeError .. "; " or "",
                unsettled,
                waitFor
            ),
            0
        )
    end
    if computeError then
        context:warn(
            string.format(
                "Photo %s: %s; nothing on the photo was still computing afterwards, so the call judged"
                    .. " the photo as it stands",
                photoId,
                computeError
            )
        )
    end
end

function AIMaskCompute.pending(settings) return anyPending(settings.MaskGroupBasedCorrections or {}) end

function AIMaskCompute.sample(catalog, photo)
    local state, detail = AIMaskCompute.freshness(photo)
    if state ~= "current" and state ~= "outdated" then return { state = state, detail = detail } end
    local settings
    catalog:withReadAccessDo(function() settings = DevelopReadBack.saved(photo) end)
    local pending = AIMaskCompute.pending(settings)
    return { state = state, settings = settings, pending = pending, settled = state == "current" and not pending }
end

local function currentNow(catalog, photo)
    local sampled = AIMaskCompute.sample(catalog, photo)
    if sampled.settings == nil then
        error(
            string.format(
                "Could not ask Lightroom whether the AI settings of photo %s are out of date: %s",
                tostring(photo.localIdentifier),
                sampled.detail
            ),
            0
        )
    end
    return sampled.settled, sampled.settings
end

function AIMaskCompute.update(context, catalog, photo)
    local photoId = tostring(photo.localIdentifier)
    local current, before = currentNow(catalog, photo)
    if current then return false end
    local compute = AIMaskCompute.settle(context, catalog, photo, function() return currentNow(catalog, photo) end)
    local computeError = compute.error
        and "Lightroom could not update the AI settings of photo "
            .. photoId
            .. ": "
            .. Reply.messageOf(compute.error)
    if not compute.entered then error(computeError, 0) end
    requireSettled(
        context,
        compute,
        photoId,
        computeError,
        string.format(
            "Photo %s still reads out of date or has an AI mask computing %d s after Update AI Settings",
            photoId,
            Contract.AI_MASK_COMPUTE_WAIT_SECONDS
        ),
        "Lightroom has finished computing"
    )
    local changes = SettingsChanges.between(before, compute.value)
    if #changes > 0 then
        context:warn(string.format("Photo %s: Update AI Settings changed %s", photoId, SettingsChanges.listed(changes)))
    end
    return true
end

function AIMaskCompute.changedByText(changer, changes)
    return changer
        .. " also changed "
        .. SettingsChanges.listed(changes, MAX_NAMED_KEYS)
        .. " on the photo, which is not rolled back"
end

function AIMaskCompute.changedMoreText(changes) return AIMaskCompute.changedByText("Update AI Settings", changes) end

function AIMaskCompute.restoreAndRefuse(context, catalog, photo, write, reason)
    if not write.restore() then error(reason .. "; " .. write.unconfirmed, 0) end
    if #context.ledger:since(write.to) > 0 then
        local changed = AIMaskCompute.changesSince(catalog, photo, write.settings, AIMaskCompute.MASK_KEYS)
        if #changed > 0 then
            error(reason .. "; " .. write.removed .. ", but " .. AIMaskCompute.changedMoreText(changed), 0)
        end
        context.ledger:undone(write.to)
    end
    Reply.refuse(reason .. "; " .. write.removed)
end

local function aiComponentsById(entry)
    local byId = {}
    for index, component in ipairs(entry.CorrectionMasks or {}) do
        if component.What == AIMaskData.KIND then
            byId[component.MaskID ~= nil and tostring(component.MaskID) or ("#" .. index)] = component
        end
    end
    return byId
end

local function changedByRecompute(previous, entry)
    local now = aiComponentsById(entry)
    for maskId, held in pairs(aiComponentsById(previous)) do
        local component = now[maskId]
        if
            AIMaskData.componentState(held) == "computed"
            and component ~= nil
            and (
                AIMaskData.componentState(component) == "failed"
                or component[AIMaskData.COMPUTATION_MARKER_KEY] ~= held[AIMaskData.COMPUTATION_MARKER_KEY]
            )
        then
            return true
        end
    end
    return false
end

local function warnAboutExisting(context, photoId, before, after)
    local beforeById = entriesById(before)
    for _, entry in ipairs(before) do
        local reason = AIMaskData.computeState(entry) == "failed" and errorReasonOf(entry)
        if reason then
            context:warn(
                string.format(
                    "Photo %s: mask %s was already failed (%s) before this call",
                    photoId,
                    idOf(entry),
                    AIMaskData.errorReasonText(reason)
                )
            )
        end
    end
    for _, entry in ipairs(after) do
        local previous = beforeById[idOf(entry) or ""]
        if previous and changedByRecompute(previous, entry) then
            context:warn(
                string.format(
                    "Photo %s: Lightroom's photo-wide AI recompute changed mask %s; check it",
                    photoId,
                    idOf(entry)
                )
            )
        end
    end
end

local function ownOf(spec, existing, after)
    local own, components = {}, {}
    if spec.target then
        local _, held = GuardedMaskWrite.findCorrection(existing, spec.target)
        local _, entry = GuardedMaskWrite.findCorrection(after, spec.target)
        local known = aiComponentsById(held)
        if entry then
            own[1] = entry
            for maskId, component in pairs(aiComponentsById(entry)) do
                if known[maskId] == nil then components[#components + 1] = component end
            end
        end
        return own, components
    end
    local beforeById = entriesById(existing)
    for _, entry in ipairs(after) do
        if beforeById[idOf(entry) or ""] == nil then
            own[#own + 1] = entry
            for _, component in pairs(aiComponentsById(entry)) do
                components[#components + 1] = component
            end
        end
    end
    return own, components
end

local function foundNothing(components)
    for _, component in ipairs(components) do
        if not AIMaskData.foundNothing(component) then return false end
    end
    return true
end

local function labelOf(id, name, otherwise)
    if id == nil then return name and '"' .. name .. '"' or otherwise end
    return tostring(id) .. (name and " (" .. name .. ")" or "")
end

local function warnFoundNothing(context, spec, after, own, photoId)
    local owned = {}
    for _, entry in ipairs(own) do
        owned[entry] = true
    end
    local empty, emptyTools = { named = {}, unnamed = {} }, { named = {}, unnamed = {} }
    local function add(lists, id, label)
        local list = id == nil and lists.unnamed or lists.named
        list[#list + 1] = label
    end
    for index, entry in ipairs(after) do
        if owned[entry] and AIMaskData.computeState(entry) == "failed" then
            local mask = labelOf(
                entry.CorrectionID,
                entry.CorrectionName,
                string.format("the mask at position %d in list_masks", #after - index + 1)
            )
            if foundNothing(entry.CorrectionMasks) then
                add(empty, entry.CorrectionID, mask)
            else
                for _, component in ipairs(entry.CorrectionMasks) do
                    if AIMaskData.foundNothing(component) then
                        add(
                            emptyTools,
                            component.MaskID,
                            labelOf(component.MaskID, component.MaskName, "an unnamed tool") .. " in mask " .. mask
                        )
                    end
                end
            end
        end
    end
    local function warn(list, text)
        if #list > 0 then context:warn(string.format(text, photoId, spec.subject, table.concat(list, ", "))) end
    end
    local masksText = "Photo %s: Lightroom found nothing for %s %s; they stay as empty masks"
    local toolsText = "Photo %s: Lightroom found nothing for tools of %s: %s; the other tools of those masks stay"
    local once = GuardedMaskWrite.firstUnnamed(after)
            and " once Lightroom has given every mask and tool on the photo an id"
        or ""
    warn(empty.named, masksText .. ", which delete_masks removes by mask id" .. once)
    warn(empty.unnamed, masksText)
    warn(emptyTools.named, toolsText .. ", and delete_masks removes the failed ones by these tool_ids" .. once)
    warn(emptyTools.unnamed, toolsText)
end

local function failureText(spec, own, failedComponents, photoId)
    local names, reasons = {}, {}
    for _, component in ipairs(failedComponents) do
        local name = tostring(component.MaskName or component.MaskID or "an unnamed component")
        names[#names + 1] = name
        reasons[#reasons + 1] = name .. ": " .. AIMaskData.errorReasonText(component.ErrorReason)
    end
    if not foundNothing(failedComponents) then
        return string.format(
            "Lightroom could not compute %s on photo %s (%s)",
            spec.subject,
            photoId,
            table.concat(reasons, "; ")
        )
    end
    if spec.nothingFound then return spec.nothingFound(own) end
    return string.format(
        "Lightroom found nothing for %s on photo %s (%s)",
        spec.subject,
        photoId,
        table.concat(names, ", ")
    )
end

function AIMaskCompute.run(context, catalog, photo, spec)
    local photoId = tostring(photo.localIdentifier)
    local previous = spec.before
    local write
    if spec.build then
        local from = context.ledger:mark()
        local applied =
            GuardedMaskWrite.apply(context, catalog, photo, { description = spec.description, build = spec.build })
        previous = applied.previous
        local to = context.ledger:mark()
        write = {
            settings = applied.settings,
            to = to,
            removed = "the new masks were removed",
            unconfirmed = "the new masks could not be confirmed removed, check the photo's masks in Develop",
            restore = function() return GuardedMaskWrite.restore(context, catalog, photo, previous, from, to) end,
        }
    end
    local function fail(reason)
        if write then AIMaskCompute.restoreAndRefuse(context, catalog, photo, write, reason) end
        error(reason, 0)
    end
    local compute = AIMaskCompute.settle(context, catalog, photo, function()
        local entries = GuardedMaskWrite.readEntries(catalog, photo)
        return not anyPending(entries), entries
    end)
    local computeError = compute.error
        and "Lightroom could not compute " .. spec.subject .. ": " .. Reply.messageOf(compute.error)
    if not compute.entered then fail(computeError) end
    requireSettled(
        context,
        compute,
        photoId,
        computeError,
        string.format(
            "Lightroom has not finished computing the AI masks of photo %s within %d s",
            photoId,
            Contract.AI_MASK_COMPUTE_WAIT_SECONDS
        ),
        "its masks show in Develop"
    )
    local after = compute.value
    local existing = spec.replaces and {} or previous
    local own, components = ownOf(spec, existing, after)
    local kept = spec.target and #components or #own
    if spec.expected and kept ~= spec.expected then
        fail(string.format("Lightroom kept %d of the %d requested masks on photo %s", kept, spec.expected, photoId))
    end
    local failedOwn = {}
    for _, component in ipairs(components) do
        if AIMaskData.componentState(component) == "failed" then failedOwn[#failedOwn + 1] = component end
    end
    if #failedOwn > 0 then
        if write or not foundNothing(failedOwn) then fail(failureText(spec, own, failedOwn, photoId)) end
        warnFoundNothing(context, spec, after, own, photoId)
    end
    warnAboutExisting(context, photoId, existing, after)
    return { own = own, components = components, previous = previous, settings = write and write.settings }
end

return AIMaskCompute
