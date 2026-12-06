local LrTasks = import "LrTasks"

local PluginLoader = require "PluginLoader"
local AIMaskCompute = PluginLoader.load "masks/AIMaskCompute"
local CatalogWrite = PluginLoader.load "catalog/CatalogWrite"
local Contract = PluginLoader.load "Contract"
local DevelopReadBack = PluginLoader.load "develop/DevelopReadBack"
local GuardedSettingsWrite = PluginLoader.load "develop/GuardedSettingsWrite"
local HandlerExport = PluginLoader.load "export/HandlerExport"
local ImageFrame = PluginLoader.load "develop/ImageFrame"
local JsonValue = PluginLoader.load "shared/JsonValue"
local MaskWriteAdmission = PluginLoader.load "masks/MaskWriteAdmission"
local Reply = PluginLoader.load "shared/Reply"

local GuardedSpotWrite = {}

local LANDING_SECONDS = 10
local RESTORE_SECONDS = 5
local RESERVE_SECONDS = CatalogWrite.WAIT_SECONDS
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
local NOT_KEPT = "Lightroom does not show the new spot after the write"
local NOT_LANDED = "Lightroom has not processed the new spot"
local READ_FIRST = "read list_spots before writing to this photo"
local IN_PLACE = "the spot is in place"
local LEFT_BY_EXPORT = table.concat(HandlerExport.LEFT_BY_EXPORT, " and ")

local function isEmptyPair(pair) return next(pair.RetouchAreas or {}) == nil and next(pair.RetouchInfo or {}) == nil end

local function spotPair(settings)
    return { RetouchAreas = deepClone(settings.RetouchAreas), RetouchInfo = deepClone(settings.RetouchInfo) }
end

local SPOTS = {
    noun = "spots",
    readBackSeconds = LANDING_SECONDS,
    restoreSeconds = RESTORE_SECONDS,
    rereadsUnreadable = true,
    restoreTitle = "Restore Spots",
    read = spotPair,
    restoreOf = function(previous)
        return { RetouchAreas = previous.RetouchAreas or {}, RetouchInfo = previous.RetouchInfo or {} }
    end,
    restoresNatively = isEmptyPair,
    restoreRead = function(catalog, photo)
        local sample = AIMaskCompute.sample(catalog, photo)
        if sample.settings == nil then
            error("the photo's AI settings do not read current (" .. sample.detail .. ")", 0)
        end
        return spotPair(sample.settings), sample
    end,
    restoreProblems = function(previous, actual, sample)
        if not isEmptyPair(previous) then return JsonValue.differences(previous, actual) end
        local problems = {}
        if sample.state ~= "current" then
            problems[1] = "the photo's AI settings do not read current"
        elseif not sample.settled then
            problems[1] = "an AI mask is still computing"
        end
        if actual.RetouchAreas ~= nil or actual.RetouchInfo ~= nil then
            problems[#problems + 1] = "Lightroom still shows a spot list where the photo had none"
        end
        return problems
    end,
}

local function ellipseOf(entry)
    local masks = type(entry) == "table" and entry.Masks
    return type(masks) == "table" and type(masks[1]) == "table" and masks[1] or nil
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

local function newSpotOf(previous, actual)
    local areas = actual.RetouchAreas or {}
    local index = #(previous.RetouchAreas or {}) + 1
    if #areas ~= index then return nil end
    return areas[index]
end

local function writtenProblems(previous, written, actual, new)
    local problems = {}
    for _, key in ipairs({ "RetouchAreas", "RetouchInfo" }) do
        local now = actual[key] or {}
        for index, entry in ipairs(previous[key] or {}) do
            if not JsonValue.equal(entry, now[index]) then
                problems[#problems + 1] = string.format("Lightroom changed the earlier %s[%d]", key, index)
            end
        end
    end
    compareWritten(written, new, "new spot", problems)
    return problems
end

local function kept(previous, written, actual)
    local new = newSpotOf(previous, actual)
    if not new then return { NOT_KEPT } end
    return writtenProblems(previous, written, actual, new)
end

local function judged(previous, written, actual)
    local new = newSpotOf(previous, actual)
    local derived = actual.RetouchInfo or {}
    local ellipse = ellipseOf(new)
    if
        not (ellipse and ellipse.MaskID ~= nil)
        or #derived ~= #(previous.RetouchInfo or {}) + 1
        or not derivedMatches(new, derived[#derived])
    then
        return { NOT_LANDED }, false
    end
    return writtenProblems(previous, written, actual, new), true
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

local function requireAdmissible(route, spots, settings)
    if settings.RemoveAreas ~= nil then
        Reply.refuse("The photo holds object-aware Remove areas (RemoveAreas), which create_spot does not handle")
    end
    if route.spotless and not isEmptyPair(spots) then
        Reply.refuse(
            "The photo already holds spots, and create_spot writes a Heal only to a photo without spots: on"
                .. " Lightroom Classic 16.0.1 a Heal it wrote beside existing spots was not processed, so"
                .. " calling again does not help; add further Heal spots with Lightroom's Remove tool"
        )
    end
    if next(spots.RetouchAreas or {}) == nil and next(spots.RetouchInfo or {}) ~= nil then
        Reply.refuse(
            "The photo holds derived spot rows (RetouchInfo) but no spots (RetouchAreas): if the new spot failed,"
                .. " putting the photo back would write an empty RetouchAreas beside RetouchInfo, which made"
                .. " Lightroom Classic 16.0.1 rebuild spots from RetouchInfo, so create_spot writes nothing to it"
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

local function requireTime(context, route)
    if context:timeLeft() < route.reserveSeconds then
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

local ROUTES = {
    heal = {
        title = "Create Heal Spot",
        reserveSeconds = RESERVE_SECONDS + HandlerExport.PHOTO_RESERVE_SECONDS,
        spotless = true,
        trigger = render,
        afterWrite = judged,
        entry = function(request, stored)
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
    },
    remove = {
        title = "Create Remove Spot",
        reserveSeconds = RESERVE_SECONDS,
        afterWrite = kept,
        entry = function(request, stored)
            return {
                SpotType = "heal_patchmatch",
                Method = "poisson",
                SourceState = "sourceAutoComputed",
                Opacity = request.opacity,
                Seed = 0,
                Masks = { ellipse(stored) },
            }
        end,
    },
}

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

local function earlierSpots(areas)
    local names = {}
    for index, entry in ipairs(areas) do
        local shape = ellipseOf(entry)
        names[#names + 1] = shape and shape.MaskID ~= nil and index .. ": " .. tostring(shape.MaskID) or tostring(index)
    end
    if #names == 0 then return "the photo's earlier spot lists" end
    return "the photo's earlier spots (" .. table.concat(names, ", ") .. ")"
end

local function restoreAndStop(context, catalog, photo, state, reason, collateral)
    local restored = GuardedSettingsWrite.restore(context, catalog, photo, SPOTS, state.previous)
    local changed = collateral or {}
    if restored.sample then
        changed = AIMaskCompute.changesBetween(state.written.settings, restored.sample.settings, KEYS)
    end
    local changedPart = #changed > 0 and changedText(state, changed) or nil
    if not isEmptyPair(state.previous) then
        local earlier = earlierSpots(state.previous.RetouchAreas or {})
        error(
            stopText(
                state,
                reason,
                restored.proven
                        and earlier .. " were written back, but no read tells Lightroom's processed list from the echo of the write"
                    or earlier .. " could not be confirmed written back: " .. restored.problem,
                changedPart,
                READ_FIRST
            ),
            0
        )
    end
    if not restored.proven then
        error(
            stopText(
                state,
                reason,
                "the photo could not be confirmed restored to no spots: " .. restored.problem,
                changedPart,
                READ_FIRST
            ),
            0
        )
    end
    if changedPart then
        error(stopText(state, reason, "the photo was restored to no spots, but " .. changedPart, READ_FIRST), 0)
    end
    context.ledger:undone(state.written.mark, state.written.written)
    context.ledger:undone(restored.mark)
    if state.computeMark then context.ledger:undone(state.computeMark) end
    Reply.refuse(stopText(state, reason, "the photo was restored to no spots"))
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
    local problems, landed = judged(state.previous, state.entry, spots)
    if landed then
        local final = newSpotOf(state.previous, spots)
        if state.maskId and tostring(ellipseOf(final).MaskID) ~= state.maskId then
            problems[#problems + 1] = "the new spot's id changed while Lightroom computed"
        end
        if request.type == "remove" and not GuardedSpotWrite.computed(final) then
            problems[#problems + 1] = "Lightroom gave the new Remove no patch"
        end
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
    return spots, collateral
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
                IN_PLACE
            )
        )
    elseif stage == "attempted" then
        context:warn(
            string.format(
                "Photo %s: an export was started to make Lightroom process the spot (%s); it may have left %s; %s",
                photoId,
                problem,
                LEFT_BY_EXPORT,
                IN_PLACE
            )
        )
    else
        context:warn(
            string.format(
                "Photo %s: the render meant to make Lightroom process the spot did not run (%s); Lightroom had"
                    .. " processed it anyway: %s",
                photoId,
                problem,
                IN_PLACE
            )
        )
    end
end

function GuardedSpotWrite.create(context, catalog, photo, request, run)
    local photoId = tostring(photo.localIdentifier)
    local route = ROUTES[request.type]
    requireServed(catalog, photo, request.type)
    requireAdmissible(route, GuardedSettingsWrite.read(catalog, photo, SPOTS))
    requireCurrent(photo)
    requireTime(context, route)
    local planned = storedOf(ImageFrame.forPhoto(catalog, photo), request)
    local admission = MaskWriteAdmission.status(catalog)
    local state = {}
    state.written = GuardedSettingsWrite.submit(context, catalog, photo, SPOTS, {
        description = route.title,
        build = function(previous, settings)
            requireAdmissible(route, previous, settings)
            state.previous = previous
            MaskWriteAdmission.requireAdmitted(admission, settings.ProcessVersion, "spots")
            state.frame = ImageFrame.of(ImageFrame.readInGate(photo))
            local stored = storedOf(state.frame, request)
            if not JsonValue.equal(planned, stored) then
                Reply.refuse(
                    "The photo's crop or orientation changed while the call waited for the catalog; read the"
                        .. " position from a fresh preview"
                )
            end
            state.entry = route.entry(request, stored)
            local areas = deepClone(previous.RetouchAreas or {})
            areas[#areas + 1] = state.entry
            return { RetouchAreas = areas }
        end,
        trigger = route.trigger and function() return route.trigger(context, photo, run, state) end,
        mismatches = function(actual) return route.afterWrite(state.previous, state.entry, actual) end,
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
    local writtenId = ellipseOf(newSpotOf(state.previous, spots)).MaskID
    state.maskId = writtenId ~= nil and tostring(writtenId) or nil
    local collateral
    local updated = needsCompute(photo, request.type, state)
    if updated then
        spots, collateral = compute(context, catalog, photo, request, state)
    else
        collateral = AIMaskCompute.changesBetween(state.written.settings, state.written.readSettings, KEYS)
    end
    if #collateral > 0 then context:warn("Photo " .. photoId .. ": " .. changedText(state, collateral)) end
    warnOfTrigger(context, photoId, state)
    return {
        frame = state.frame,
        entry = newSpotOf(state.previous, spots),
        index = #(state.previous.RetouchAreas or {}) + 1,
        ai_settings_updated = updated,
        exported = state.render ~= nil and state.render.exported == true,
    }
end

return GuardedSpotWrite
