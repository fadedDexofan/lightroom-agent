local LrTasks = import "LrTasks"

local AIMaskCompute = require "AIMaskCompute"
local CatalogWrite = require "CatalogWrite"
local Contract = require "Contract"
local DevelopReadBack = require "DevelopReadBack"
local GuardedSettingsWrite = require "GuardedSettingsWrite"
local HandlerExport = require "HandlerExport"
local ImageFrame = require "ImageFrame"
local JsonValue = require "JsonValue"
local MaskWriteAdmission = require "MaskWriteAdmission"
local Reply = require "Reply"

local GuardedSpotWrite = {}

local LANDING_SECONDS = 10
local RESTORE_SECONDS = 5
local RESERVE_SECONDS = CatalogWrite.WAIT_SECONDS
    + HandlerExport.PHOTO_RESERVE_SECONDS
    + LANDING_SECONDS
    + CatalogWrite.WAIT_SECONDS
    + Contract.AI_MASK_COMPUTE_WAIT_SECONDS
    + CatalogWrite.WAIT_SECONDS
    + RESTORE_SECONDS
    + DevelopReadBack.REPLY_SECONDS

local deepClone = GuardedSettingsWrite.deepClone
local closeEnough = GuardedSettingsWrite.closeEnough
local describeProblems = GuardedSettingsWrite.describeProblems

local SERVED = { RAW = { heal = true, remove = true }, JPG = { heal = true } }
local KEYS = { RetouchAreas = true, RetouchInfo = true }
local TITLES = { heal = "Create Heal Spot", remove = "Create Remove Spot" }
local NOT_LANDED = "Lightroom has not processed the new spot"
local READ_FIRST = "read list_spots before writing to this photo"
local SECOND_SPOT = "the spot is in place, and calling again would add a second spot"
local LEFT_BY_EXPORT = table.concat(HandlerExport.LEFT_BY_EXPORT, " and ")

local function isEmptyPair(pair) return next(pair.RetouchAreas or {}) == nil and next(pair.RetouchInfo or {}) == nil end

local SPOTS = {
    noun = "spots",
    readBackSeconds = LANDING_SECONDS,
    restoreSeconds = RESTORE_SECONDS,
    rereadsUnreadable = true,
    restoreTitle = "Restore Spots",
    read = function(settings)
        return { RetouchAreas = deepClone(settings.RetouchAreas), RetouchInfo = deepClone(settings.RetouchInfo) }
    end,
    restoreOf = function(previous)
        return { RetouchAreas = previous.RetouchAreas or {}, RetouchInfo = previous.RetouchInfo or {} }
    end,
    restoreProblems = function(photo, previous, actual)
        local problems = {}
        local state, detail = AIMaskCompute.freshness(photo)
        if state ~= "current" then
            problems[1] = "the photo's AI settings do not read current" .. (detail and " (" .. detail .. ")" or "")
        end
        if isEmptyPair(previous) then
            if actual.RetouchAreas ~= nil or actual.RetouchInfo ~= nil then
                problems[#problems + 1] = "Lightroom still shows a spot list where the photo had none"
            end
        else
            for _, path in ipairs(JsonValue.differences(previous, actual)) do
                problems[#problems + 1] = "the restored spots differ at " .. path
            end
        end
        return problems
    end,
    proves = isEmptyPair,
    unproven = "they read back exactly and the photo's AI settings read current, but no read shows that"
        .. " Lightroom has finished with a restored spot list",
}

local function ellipseOf(entry)
    local masks = type(entry) == "table" and entry.Masks
    return type(masks) == "table" and type(masks[1]) == "table" and masks[1] or nil
end

local function maskIds(areas)
    local ids = {}
    for _, entry in ipairs(areas) do
        for _, mask in ipairs(type(entry.Masks) == "table" and entry.Masks or {}) do
            if type(mask) == "table" and mask.MaskID ~= nil then ids[tostring(mask.MaskID)] = true end
        end
    end
    return ids
end

local function requireSettled(previous)
    local areas, derived = previous.RetouchAreas or {}, previous.RetouchInfo or {}
    for index, entry in ipairs(areas) do
        for _, mask in ipairs(type(entry.Masks) == "table" and entry.Masks or {}) do
            if type(mask) == "table" and mask.MaskID == nil then
                Reply.refuse(
                    string.format(
                        "spot %d has no id yet; Lightroom names a spot a few seconds after it is written; call again"
                            .. " in a few seconds",
                        index
                    )
                )
            end
        end
    end
    for index, entry in ipairs(areas) do
        local first = ellipseOf(entry)
        if
            not (
                first
                and first.What == "Mask/Ellipse"
                and type(first.SizeX) == "number"
                and type(first.SizeY) == "number"
                and closeEnough(first.SizeX, first.SizeY)
            )
        then
            Reply.refuse(
                string.format(
                    "spot %d is a brushed, object-aware or non-circular spot, which create_spot does not handle:"
                        .. " Lightroom keeps no derived entry for it",
                    index
                )
            )
        end
    end
    if #derived ~= #areas then
        Reply.refuse(
            string.format(
                "Lightroom's saved spots are not settled yet (derived entries: %d, spots: %d); it derives them"
                    .. " a few seconds after a spot is made; call again in a few seconds",
                #derived,
                #areas
            )
        )
    end
    for index, entry in ipairs(areas) do
        if type(derived[index]) ~= "table" or derived[index].spotType ~= entry.SpotType then
            Reply.refuse(
                string.format(
                    "Lightroom has not derived the saved form of spot %d yet, as it does a few seconds after a spot"
                        .. " is made; call again in a few seconds",
                    index
                )
            )
        end
    end
end

local function newIndexOf(previousAreas, areas)
    local known, found = maskIds(previousAreas), nil
    for index, entry in ipairs(areas) do
        local ellipse = ellipseOf(entry)
        if ellipse and ellipse.MaskID ~= nil and not known[tostring(ellipse.MaskID)] then
            if found then return nil end
            found = index
        end
    end
    return found
end

local function derivedMatches(entry, derived)
    local ellipse = ellipseOf(entry)
    return type(derived) == "table"
        and derived.spotType == entry.SpotType
        and type(derived.centerX) == "number"
        and type(derived.centerY) == "number"
        and type(derived.radius) == "number"
        and closeEnough(ellipse.X, derived.centerX)
        and closeEnough(ellipse.Y, derived.centerY)
        and closeEnough(ellipse.SizeX, derived.radius)
end

local function compareWritten(expected, actual, path, problems)
    for key, value in pairs(expected) do
        local where = type(key) == "number" and path .. "[" .. key .. "]" or path .. "." .. key
        local got = actual[key]
        if type(value) == "table" then
            if type(got) == "table" then
                compareWritten(value, got, where, problems)
            else
                problems[#problems + 1] = where .. ": lost after the write"
            end
        elseif
            (type(value) == "number" and not (type(got) == "number" and closeEnough(value, got)))
            or (type(value) ~= "number" and got ~= value)
        then
            problems[#problems + 1] = where .. ": wrote " .. tostring(value) .. ", read back " .. tostring(got)
        end
    end
end

local function judged(previousAreas, written, actual)
    local areas, derived = actual.RetouchAreas or {}, actual.RetouchInfo or {}
    local index = newIndexOf(previousAreas, areas)
    if
        index == nil
        or #areas ~= #previousAreas + 1
        or #derived ~= #areas
        or not derivedMatches(areas[index], derived[index])
    then
        return { NOT_LANDED }
    end
    local problems, position = {}, 0
    for at, entry in ipairs(areas) do
        if at ~= index then
            position = position + 1
            for _, path in ipairs(JsonValue.differences(previousAreas[position], entry)) do
                problems[#problems + 1] =
                    string.format("spot %d, left alone by this call, changed at %s", position, path)
            end
        end
    end
    compareWritten(written, areas[index], "new spot", problems)
    return problems, index
end

function GuardedSpotWrite.computed(entry) return type(entry.pm_patch) == "string" and entry.pm_patch ~= "" end

local function ellipse(stored)
    return {
        What = "Mask/Ellipse",
        MaskActive = true,
        MaskBlendMode = 0,
        MaskInverted = false,
        MaskValue = 1,
        X = stored.x,
        Y = stored.y,
        SizeX = stored.size,
        SizeY = stored.size,
        Alpha = 0,
        CenterValue = 1,
        PerimeterValue = 0,
    }
end

local ENTRIES = {
    heal = function(request, stored)
        return {
            SpotType = "heal",
            Method = "gaussian",
            SourceState = "sourceSetExplicitly",
            SourceX = stored.sourceX,
            OffsetY = stored.sourceY,
            Opacity = request.opacity,
            Feather = request.feather,
            Seed = 0,
            Masks = { ellipse(stored) },
        }
    end,
    remove = function(request, stored)
        return {
            SpotType = "heal_patchmatch",
            Method = "poisson",
            SourceState = "sourceAutoComputed",
            Opacity = request.opacity,
            Seed = 0,
            Masks = { ellipse(stored) },
        }
    end,
}

local function storedOf(frame, request)
    local x, y = frame.toStored(request.position.x, request.position.y)
    local stored = { x = x, y = y, size = frame.longEdgeToStored(request.size) }
    if request.source then
        stored.sourceX, stored.sourceY = frame.toStored(request.source.x, request.source.y)
    end
    return stored
end

local function requireServed(catalog, photo, kind)
    local format
    catalog:withReadAccessDo(function() format = photo:getRawMetadata("fileFormat") end)
    if not (SERVED[format] and SERVED[format][kind]) then
        Reply.refuse(
            string.format(
                "A %s spot on a photo of format %s was not tested; create_spot writes a Heal on camera raw and"
                    .. " JPEG photos and a Remove on camera raw photos",
                kind,
                tostring(format)
            )
        )
    end
end

local function requireCurrent(photo)
    local state, detail = AIMaskCompute.freshness(photo)
    if state == "outdated" then
        Reply.refuse(
            "This photo's AI settings are already out of date: run update_ai_settings on the photo, then call again"
        )
    end
    if state ~= "current" then
        Reply.refuse(
            "Lightroom could not report whether this photo's AI settings are out of date ("
                .. detail
                .. "), and create_spot needs that answer to tell a computed result from a stale one"
        )
    end
end

local function requireTime(context)
    if context:timeLeft() < RESERVE_SECONDS then
        Reply.refuse("too little time is left to create the spot and restore the photo's spots if it fails")
    end
end

local function render(context, photo, run, state)
    state.render = {}
    local rendition, problem, _, stage = HandlerExport.render(context, photo, run, Contract.INTERNAL_RENDITION_EDGE)
    if rendition then
        state.render.exported = true
        HandlerExport.discardRender(context, rendition)
        return nil
    end
    state.render.stage = stage
    return Reply.messageOf(problem)
end

local function exportText(state)
    local rendered = state.render or {}
    if rendered.exported then return "the render left " .. LEFT_BY_EXPORT .. " on the photo" end
    if rendered.stage == "attempted" then return "the export that was started may have left " .. LEFT_BY_EXPORT end
    return nil
end

local function stopText(state, ...)
    local parts = {}
    for index = 1, select("#", ...) do
        local part = select(index, ...)
        if part then parts[#parts + 1] = part end
    end
    local export = exportText(state)
    if export then parts[#parts + 1] = export end
    return table.concat(parts, "; ")
end

local function changedText(state, changes)
    if state.computed then return AIMaskCompute.changedMoreText(changes) end
    return AIMaskCompute.changedByText("Lightroom", changes)
end

local function restoreAndStop(context, catalog, photo, state, reason, collateral)
    local restored = GuardedSettingsWrite.restore(context, catalog, photo, SPOTS, state.written.previous)
    if not restored.proven then
        error(
            stopText(
                state,
                reason,
                "the previous spots could not be confirmed restored: " .. restored.problem,
                collateral and #collateral > 0 and changedText(state, collateral) or nil,
                READ_FIRST
            ),
            0
        )
    end
    local read, changed = LrTasks.pcall(AIMaskCompute.changesSince, catalog, photo, state.written.settings, KEYS)
    if not read then
        error(
            stopText(
                state,
                reason,
                "the previous spots were restored, but the photo's other settings could not be read to confirm"
                    .. " that nothing else changed: "
                    .. Reply.messageOf(changed),
                collateral and #collateral > 0 and changedText(state, collateral) or nil,
                READ_FIRST
            ),
            0
        )
    end
    if #changed > 0 then
        error(
            stopText(state, reason, "the previous spots were restored, but " .. changedText(state, changed), READ_FIRST),
            0
        )
    end
    context.ledger:undone(state.written.mark, state.written.written)
    context.ledger:undone(restored.mark)
    if state.computeMark then context.ledger:undone(state.computeMark) end
    Reply.refuse(stopText(state, reason, "the previous spots were restored"))
end

local function sampled(catalog, photo, state)
    local read, sample = LrTasks.pcall(AIMaskCompute.sample, catalog, photo)
    if not read then sample = { detail = Reply.messageOf(sample) } end
    if sample.detail then state.unreadable = sample.detail end
    return sample.settled == true, sample
end

local function needsCompute(photo, kind, state)
    if kind == "remove" then return true end
    local freshness, detail = AIMaskCompute.freshness(photo)
    if freshness == "outdated" then return true end
    if freshness == "current" then return false end
    error(
        stopText(
            state,
            "Lightroom could not report whether the new Heal left this photo's AI settings out of date ("
                .. detail
                .. "), so Update AI Settings was not run; read the photo before writing to it"
        ),
        0
    )
end

local function compute(context, catalog, photo, request, state)
    local photoId = tostring(photo.localIdentifier)
    state.computeMark = context.ledger:mark()
    local settled = AIMaskCompute.settle(context, catalog, photo, function() return sampled(catalog, photo, state) end)
    state.computed = settled.entered
    if not settled.entered then
        restoreAndStop(
            context,
            catalog,
            photo,
            state,
            "Lightroom could not compute the new spot: " .. Reply.messageOf(settled.error)
        )
    end
    if not settled.settled then
        error(
            stopText(
                state,
                string.format(
                    "The AI settings of photo %s did not read current, or an AI mask was still computing, %d s after"
                        .. " Update AI Settings%s, so nothing more was written to it. Do not write to this photo"
                        .. " until Lightroom has finished: a write while it computes can freeze Lightroom.",
                    photoId,
                    Contract.AI_MASK_COMPUTE_WAIT_SECONDS,
                    state.unreadable and " (" .. state.unreadable .. ")" or ""
                )
            ),
            0
        )
    end
    if settled.error then
        context:warn(
            string.format(
                "Photo %s: Update AI Settings raised (%s); the photo read current afterwards, so the call judged it"
                    .. " as it stands",
                photoId,
                Reply.messageOf(settled.error)
            )
        )
    end
    local spots = SPOTS.read(settled.value.settings)
    local collateral = AIMaskCompute.changesBetween(state.written.settings, settled.value.settings, KEYS)
    local problems, index = judged(state.previousAreas, state.entry, spots)
    local final = index and spots.RetouchAreas[index]
    if final and tostring(ellipseOf(final).MaskID) ~= state.maskId then
        problems[#problems + 1] = "the new spot's id changed while Lightroom computed"
    end
    if final and request.type == "remove" and not GuardedSpotWrite.computed(final) then
        problems[#problems + 1] = "Lightroom gave the new Remove no patch"
    end
    if #problems > 0 then
        restoreAndStop(
            context,
            catalog,
            photo,
            state,
            "The new spot was not confirmed after Update AI Settings (" .. describeProblems(problems) .. ")",
            collateral
        )
    end
    return spots, index, collateral
end

local function warnOfTrigger(context, photoId, state)
    local problem = state.written.triggerProblem
    if not problem then return end
    local stage = state.render and state.render.stage
    if stage == "refused" then
        context:warn(
            string.format(
                "Photo %s: the render was refused because the photo read out of date; Lightroom had processed the"
                    .. " spot anyway: %s",
                photoId,
                SECOND_SPOT
            )
        )
    elseif stage == "attempted" then
        context:warn(
            string.format(
                "Photo %s: an export was started to make Lightroom process the spot (%s); it may have left %s; %s",
                photoId,
                problem,
                LEFT_BY_EXPORT,
                SECOND_SPOT
            )
        )
    else
        context:warn(
            string.format(
                "Photo %s: the render meant to make Lightroom process the spot did not run (%s); Lightroom had"
                    .. " processed it anyway: %s",
                photoId,
                problem,
                SECOND_SPOT
            )
        )
    end
end

function GuardedSpotWrite.create(context, catalog, photo, request, run)
    local photoId = tostring(photo.localIdentifier)
    requireServed(catalog, photo, request.type)
    requireCurrent(photo)
    requireTime(context)
    local planned = storedOf(ImageFrame.forPhoto(catalog, photo), request)
    local admission = MaskWriteAdmission.status(catalog)
    local state = {}
    state.written = GuardedSettingsWrite.submit(context, catalog, photo, SPOTS, {
        description = TITLES[request.type],
        build = function(previous, settings)
            if settings.RemoveAreas ~= nil then
                Reply.refuse(
                    "The photo holds object-aware Remove areas (RemoveAreas), which create_spot does not handle"
                )
            end
            requireSettled(previous)
            local areas = previous.RetouchAreas or {}
            MaskWriteAdmission.requireAdmitted(admission, settings.ProcessVersion, "spots")
            state.frame = ImageFrame.of(ImageFrame.readInGate(photo))
            local stored = storedOf(state.frame, request)
            if not JsonValue.equal(planned, stored) then
                Reply.refuse(
                    "The photo's crop or orientation changed while the call waited for the catalog; read the"
                        .. " position from a fresh preview"
                )
            end
            state.previousAreas = deepClone(areas)
            state.entry = ENTRIES[request.type](request, stored)
            areas[#areas + 1] = state.entry
            return { RetouchAreas = areas }
        end,
        trigger = function() return render(context, photo, run, state) end,
        mismatches = function(actual)
            local problems, index = judged(state.previousAreas, state.entry, actual)
            return problems, index ~= nil
        end,
    })
    if state.written.rejected then Reply.refuse(state.written.problems[1]) end
    if #state.written.problems > 0 then
        restoreAndStop(
            context,
            catalog,
            photo,
            state,
            "The new spot was not confirmed (" .. describeProblems(state.written.problems) .. ")"
        )
    end
    local spots = state.written.actual
    local index = newIndexOf(state.previousAreas, spots.RetouchAreas)
    state.maskId = tostring(ellipseOf(spots.RetouchAreas[index]).MaskID)
    local collateral
    local updated = needsCompute(photo, request.type, state)
    if updated then
        spots, index, collateral = compute(context, catalog, photo, request, state)
    else
        collateral = AIMaskCompute.changesBetween(state.written.settings, state.written.readSettings, KEYS)
    end
    if #collateral > 0 then context:warn("Photo " .. photoId .. ": " .. changedText(state, collateral)) end
    warnOfTrigger(context, photoId, state)
    return {
        frame = state.frame,
        entry = spots.RetouchAreas[index],
        index = index,
        count = #spots.RetouchAreas,
        ai_settings_updated = updated,
        exported = state.render ~= nil and state.render.exported == true,
    }
end

return GuardedSpotWrite
