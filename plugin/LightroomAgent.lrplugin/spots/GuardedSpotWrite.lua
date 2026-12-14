local LrDate = import "LrDate"
local LrDevelopController = import "LrDevelopController"
local LrTasks = import "LrTasks"

local PluginLoader = require "PluginLoader"
local AIMaskCompute = PluginLoader.load "masks/AIMaskCompute"
local BrushStrokes = PluginLoader.load "masks/BrushStrokes"
local CatalogWrite = PluginLoader.load "catalog/CatalogWrite"
local Contract = PluginLoader.load "Contract"
local DevelopReadBack = PluginLoader.load "develop/DevelopReadBack"
local DevelopSession = PluginLoader.load "develop/DevelopSession"
local GuardedSettingsWrite = PluginLoader.load "develop/GuardedSettingsWrite"
local ImageFrame = PluginLoader.load "develop/ImageFrame"
local JsonValue = PluginLoader.load "shared/JsonValue"
local MaskWriteAdmission = PluginLoader.load "masks/MaskWriteAdmission"
local RemoveTool = PluginLoader.load "spots/RemoveTool"
local Reply = PluginLoader.load "shared/Reply"
local SettingsChanges = PluginLoader.load "develop/SettingsChanges"
local SpotFormats = PluginLoader.load "spots/SpotFormats"

local GuardedSpotWrite = {}

local LANDING_SECONDS = 10
local RESTORE_SECONDS = 5
local RESERVE_SECONDS = CatalogWrite.WAIT_SECONDS
    + LANDING_SECONDS
    + CatalogWrite.WAIT_SECONDS
    + Contract.AI_MASK_COMPUTE_WAIT_SECONDS
    + Contract.AI_MASK_COMPUTE_WAIT_SECONDS
    + CatalogWrite.WAIT_SECONDS
    + RESTORE_SECONDS
    + DevelopReadBack.REPLY_SECONDS
local GENERATIVE_SECONDS = Contract.GENERATIVE_REMOVE_SECONDS
local SELECTION_SECONDS = 5
local SELECTION_STEADY_SECONDS = 1
local CONVERSION_POLL_SECONDS = 0.25

local deepClone = GuardedSettingsWrite.deepClone
local closeEnough = GuardedSettingsWrite.closeEnough
local describeProblems = GuardedSettingsWrite.describeProblems
local maskIdOf = RemoveTool.maskIdOf

local KEYS = { RetouchAreas = true, RetouchInfo = true }
local NOT_KEPT = "Lightroom does not show the new spot after the write"
local NOT_LANDED = "Lightroom has not processed the new spot"
local READ_FIRST = "read list_spots before writing to this photo"
local FREEZE =
    "Do not write to this photo until Lightroom has finished: a write while it computes can freeze Lightroom."
local SOURCE_POSITION_TYPES = { heal = true, clone = true }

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
        if sample.reading == nil then
            error("the photo's AI settings do not read current (" .. sample.detail .. ")", 0)
        end
        return spotPair(sample.reading.settings), sample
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

local function derivedMatches(entry, derived)
    local ellipse = SpotFormats.firstMaskOf(entry)
    return type(ellipse.X) == "number"
        and type(ellipse.Y) == "number"
        and type(derived) == "table"
        and derived.spotType == entry.SpotType
        and type(derived.centerX) == "number"
        and type(derived.centerY) == "number"
        and type(derived.radius) == "number"
        and closeEnough(ellipse.X, derived.centerX)
        and closeEnough(ellipse.Y, derived.centerY)
        and closeEnough(ellipse.SizeX, derived.radius)
end

local function ownsDerivedRow(shape) return shape == "circle" end

local function derivedRowOwners(areas, targetIndex)
    local owners, targetRow = {}, nil
    for index, entry in ipairs(areas or {}) do
        if ownsDerivedRow(SpotFormats.shapeOf(entry)) then
            owners[#owners + 1] = entry
            if index == targetIndex then targetRow = #owners end
        end
    end
    return owners, targetRow
end

local function compareWritten(expected, actual, path, problems)
    for key, value in pairs(expected) do
        local where = type(key) == "number" and path .. "[" .. key .. "]" or path .. "." .. key
        local got = actual[key]
        if key == "Dabs" then
            if not JsonValue.equal(value, got) then problems[#problems + 1] = where .. ": changed after the write" end
        elseif type(value) == "table" then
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

local function listed(list, item)
    for _, value in ipairs(list) do
        if value == item then return true end
    end
    return false
end

local function sameEarlier(key)
    return function(previous, index, entry) return JsonValue.equal(previous[key][index], entry) end
end

local EXACT = { RetouchAreas = sameEarlier("RetouchAreas"), RetouchInfo = sameEarlier("RetouchInfo") }

local CONVERTED = {
    RetouchAreas = EXACT.RetouchAreas,
    RetouchInfo = function(previous, index, row)
        if row == nil or EXACT.RetouchInfo(previous, index, row) then return true end
        local owner = derivedRowOwners(previous.RetouchAreas)[index]
        return owner ~= nil and derivedMatches(owner, row)
    end,
}

local function earlierChange(key, index, before, after)
    local text = string.format("Lightroom changed the earlier %s[%d]", key, index)
    local comparison = SettingsChanges.compare(
        DevelopReadBack.fromValues(before),
        DevelopReadBack.fromValues(type(after) == "table" and after or {})
    )
    if comparison.changeCount == 0 then return text end
    return text .. ": " .. SettingsChanges.listed(comparison.changes)
end

local function earlierProblems(state, actual, keeps)
    local problems = {}
    for _, key in ipairs({ "RetouchAreas", "RetouchInfo" }) do
        local now = actual[key] or {}
        for index, entry in ipairs(state.previous[key] or {}) do
            if not keeps[key](state.previous, index, now[index]) then
                local problem = earlierChange(key, index, entry, now[index])
                problems[#problems + 1] = problem
                if not listed(state.earlier, problem) then state.earlier[#state.earlier + 1] = problem end
            end
        end
    end
    return problems
end

local function kept(state, actual)
    local problems = earlierProblems(state, actual, EXACT)
    local new = newSpotOf(state.previous, actual)
    if new then
        compareWritten(state.entry, new, "new spot", problems)
    else
        problems[#problems + 1] = NOT_KEPT
    end
    return problems
end

local function processedSpotOf(previous, actual)
    local new = newSpotOf(previous, actual)
    local shape = SpotFormats.shapeOf(new)
    if not shape or maskIdOf(new) == nil then return nil end
    local derived, before = actual.RetouchInfo or {}, #(previous.RetouchInfo or {})
    if not ownsDerivedRow(shape) then return #derived == before and new or nil end
    if #derived == before + 1 and derivedMatches(new, derived[#derived]) then return new end
    return nil
end

local function judged(state, actual)
    local problems = earlierProblems(state, actual, EXACT)
    local new = processedSpotOf(state.previous, actual)
    if not new then
        problems[#problems + 1] = NOT_LANDED
        return problems, false
    end
    compareWritten(state.entry, new, "new spot", problems)
    return problems, true
end

function GuardedSpotWrite.hasSourcePosition(entry) return SOURCE_POSITION_TYPES[entry.SpotType] == true end

local function spotName(index, entry)
    local maskId = maskIdOf(entry)
    if maskId ~= nil then return "spot_id " .. tostring(maskId) end
    return "the spot without a spot_id at position " .. index
end

local function spotNames(areas, chosen)
    local names = {}
    for index, entry in ipairs(areas) do
        if chosen(entry) then names[#names + 1] = spotName(index, entry) end
    end
    return names
end

local function autoSourced(entry)
    return GuardedSpotWrite.hasSourcePosition(entry) and entry.SourceState == "sourceAutoComputed"
end

local function computed(entry) return type(entry.pm_patch) == "string" and entry.pm_patch ~= "" end

local function ellipse(stored)
    return {
        What = SpotFormats.ELLIPSE,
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
    if request.stroke then return BrushStrokes.storedPath(frame, request.stroke, "stroke", "size") end
    local x, y = frame.toStored(request.position.x, request.position.y)
    local stored = { x = x, y = y, size = frame.longEdgeToStored(request.size) }
    if request.source then
        stored.sourceX, stored.sourceY = frame.toStored(request.source.x, request.source.y)
    end
    return stored
end

local function holdsDerivedRowsAlone(spots)
    return next(spots.RetouchAreas or {}) == nil and next(spots.RetouchInfo or {}) ~= nil
end

local function requireAdmissible(route, spots, settings)
    if settings.RemoveAreas ~= nil then
        Reply.refuse("The photo holds object-aware Remove areas (RemoveAreas), which create_spot does not handle")
    end
    local automatic = route.write == CatalogWrite.nativeDevelopSettings
            and spotNames(spots.RetouchAreas or {}, autoSourced)
        or {}
    if #automatic > 0 then
        Reply.refuse(
            "The photo holds spots with an automatic source ("
                .. table.concat(automatic, ", ")
                .. "), and the native write used for a Heal or Remove stroke made Lightroom Classic 16.0.1"
                .. " recompute such a source. Add a circular Remove or use Lightroom's Remove tool"
        )
    end
    if holdsDerivedRowsAlone(spots) then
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

local function requireTime(context, route, request)
    local conversion = request.generative and SELECTION_SECONDS + GENERATIVE_SECONDS + RemoveTool.AFTER_COMMAND_SECONDS
        or 0
    if context:timeLeft() < route.reserveSeconds + conversion then
        Reply.refuse("too little time is left to create the spot and restore the photo's spots if it fails")
    end
end

local function removeEntry(request, stored)
    local mask, method
    if request.stroke then
        mask = {
            What = BrushStrokes.PAINT_WHAT,
            MaskActive = true,
            MaskInverted = false,
            MaskValue = 1,
            Radius = stored.radius,
            Flow = 1,
            CenterWeight = 1,
            Dabs = BrushStrokes.dabsAlong(stored),
        }
    else
        mask, method = ellipse(stored), "poisson"
    end
    return {
        SpotType = "heal_patchmatch",
        Method = method,
        SourceState = "sourceAutoComputed",
        Opacity = request.opacity,
        Seed = 0,
        Masks = { mask },
    }
end

local function removeRoute(write)
    return {
        title = "Create Remove Spot",
        reserveSeconds = RESERVE_SECONDS,
        write = write,
        afterWrite = kept,
        entry = removeEntry,
    }
end

local ROUTES = {
    heal = {
        title = "Create Heal Spot",
        reserveSeconds = RESERVE_SECONDS + Contract.AI_MASK_COMPUTE_WAIT_SECONDS,
        write = CatalogWrite.nativeDevelopSettings,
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
    stroke = removeRoute(CatalogWrite.nativeDevelopSettings),
    remove = removeRoute(CatalogWrite.developSettings),
}

local function stopText(...)
    local parts = {}
    for index = 1, select("#", ...) do
        local part = select(index, ...)
        if part then parts[#parts + 1] = part end
    end
    return table.concat(parts, "; ")
end

local function reasonOf(state, lead, problems)
    local others = {}
    for _, problem in ipairs(problems) do
        if not listed(state.earlier, problem) then others[#others + 1] = problem end
    end
    return stopText(
        #others > 0 and lead .. " (" .. describeProblems(others) .. ")" or lead,
        #state.earlier > 0 and table.concat(state.earlier, "; ") or nil
    )
end

local function unreadableText(state) return state.unreadable and " (" .. state.unreadable .. ")" or "" end

local function readSample(catalog, photo, state)
    local read, sample = LrTasks.pcall(AIMaskCompute.sample, catalog, photo)
    if not read then sample = { detail = Reply.messageOf(sample) } end
    if sample.detail then state.unreadable = sample.detail end
    if sample.reading then earlierProblems(state, SPOTS.read(sample.reading.settings), EXACT) end
    return sample
end

local function requireNothingComputing(catalog, photo, state, reason)
    local ready = AIMaskCompute.waitFor(function()
        local read, spots, reading = LrTasks.pcall(GuardedSettingsWrite.read, catalog, photo, SPOTS)
        if not read then
            state.unreadable = Reply.messageOf(spots)
            return false
        end
        earlierProblems(state, spots, EXACT)
        return not AIMaskCompute.pending(reading.settings)
    end)
    if not ready then
        error(
            stopText(
                reason,
                string.format(
                    "an AI mask on photo %s was still computing, or the photo could not be read, %d s later%s, so"
                        .. " its spots were not written back. %s",
                    tostring(photo.localIdentifier),
                    Contract.AI_MASK_COMPUTE_WAIT_SECONDS,
                    unreadableText(state),
                    FREEZE
                ),
                READ_FIRST
            ),
            0
        )
    end
end

local function changedText(state, changes)
    if state.computed then return AIMaskCompute.changedMoreText(changes) end
    return AIMaskCompute.changedByText("Lightroom", changes)
end

local function earlierSpots(areas)
    local names = spotNames(areas, function() return true end)
    if #names == 0 then return "the photo's earlier spot lists" end
    return "the photo's earlier spots (" .. table.concat(names, ", ") .. ")"
end

local function restoreAndStop(context, catalog, photo, state, reason, collateral)
    requireNothingComputing(catalog, photo, state, reason)
    local restored = GuardedSettingsWrite.restore(context, catalog, photo, SPOTS, state.previous)
    local changed = collateral
    if restored.sample then
        changed = AIMaskCompute.changesBetween(state.written.reading, restored.sample.reading, KEYS)
    end
    local changedPart = changed and SettingsChanges.unverified(changed)
    if changed and changed.changeCount > 0 then
        changedPart = stopText(changedText(state, changed.changes), changedPart)
    end
    if not isEmptyPair(state.previous) then
        local earlier = earlierSpots(state.previous.RetouchAreas or {})
        error(
            stopText(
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
                reason,
                "the photo could not be confirmed restored to no spots: " .. restored.problem,
                changedPart,
                READ_FIRST
            ),
            0
        )
    end
    if changedPart then
        error(stopText(reason, "the photo was restored to no spots, but " .. changedPart, READ_FIRST), 0)
    end
    context.ledger:undone(state.written.mark, state.written.written)
    context.ledger:undone(restored.mark)
    if state.computeMark then context.ledger:undone(state.computeMark) end
    Reply.refuse(stopText(reason, "the photo was restored to no spots"))
end

local function stillComputing(state, photo, after)
    return reasonOf(
        state,
        string.format(
            "The AI settings of photo %s did not read current, or an AI mask was still computing, %d s after"
                .. " %s%s, so nothing more was written to it. %s",
            tostring(photo.localIdentifier),
            Contract.AI_MASK_COMPUTE_WAIT_SECONDS,
            after,
            unreadableText(state),
            FREEZE
        ),
        {}
    )
end

local function sampled(catalog, photo, state)
    local sample = readSample(catalog, photo, state)
    return sample.settled == true, sample
end

local function settledProblems(request, state, spots)
    local problems, landed = judged(state, spots)
    if landed then
        local final = newSpotOf(state.previous, spots)
        if state.maskId and tostring(maskIdOf(final)) ~= state.maskId then
            problems[#problems + 1] = "the new spot's id changed after the write"
        end
        if request.type == "remove" and not computed(final) then
            problems[#problems + 1] = "Lightroom gave the new Remove no patch"
        end
    end
    return problems
end

local function confirmed(context, catalog, photo, request, state, reading, reason)
    local spots = SPOTS.read(reading.settings)
    local collateral = AIMaskCompute.changesBetween(state.written.reading, reading, KEYS)
    local problems = settledProblems(request, state, spots)
    if #problems > 0 or #state.earlier > 0 then
        restoreAndStop(context, catalog, photo, state, reasonOf(state, reason, problems), collateral)
    end
    return spots, collateral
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
            reasonOf(state, "Lightroom could not compute the new spot: " .. Reply.messageOf(settled.error), {})
        )
    end
    if not settled.settled then error(stillComputing(state, photo, "Update AI Settings"), 0) end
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
    return confirmed(
        context,
        catalog,
        photo,
        request,
        state,
        settled.value.reading,
        "The new spot was not confirmed after Update AI Settings"
    )
end

local function settleHeal(context, catalog, photo, request, state)
    local _, sample = AIMaskCompute.waitFor(function()
        local now = readSample(catalog, photo, state)
        return now.state ~= nil and (now.state ~= "current" or now.settled), now
    end)
    if sample.state == "outdated" then return true, compute(context, catalog, photo, request, state) end
    if sample.state == "current" then
        if not sample.settled then error(stillComputing(state, photo, "the Heal"), 0) end
        return false,
            confirmed(
                context,
                catalog,
                photo,
                request,
                state,
                sample.reading,
                "The new spot was not confirmed after Lightroom reported the photo current"
            )
    end
    error(
        reasonOf(
            state,
            "Lightroom could not report whether the new Heal left this photo's AI settings out of date ("
                .. sample.detail
                .. "), so Update AI Settings was not run; read the photo before writing to it",
            {}
        ),
        0
    )
end

local function awaitSelected(catalog, photo, maskId)
    local selected, since, shown
    local held = DevelopSession.waitFor(function()
        selected = maskIdOf(DevelopSession.readBack(catalog, photo, LrDevelopController.getSelectedSpotParams))
        shown = shown or selected == maskId
        if selected ~= maskId then
            since = nil
            return false
        end
        local now = LrDate.currentTime()
        since = since or now
        return now - since >= SELECTION_STEADY_SECONDS
    end, SELECTION_SECONDS)
    if held then return end
    if shown then
        Reply.refuse(
            string.format(
                "Develop did not keep the spot with MaskID %s selected for %d s within %d s",
                maskId,
                SELECTION_STEADY_SECONDS,
                SELECTION_SECONDS
            )
        )
    end
    Reply.refuse(string.format("Develop's selected spot shows MaskID %s, not %s", tostring(selected), maskId))
end

local function conversionProblems(state, maskId, patch, spots)
    local problems = earlierProblems(state, spots, CONVERTED)
    local converted = newSpotOf(state.previous, spots)
    if maskIdOf(converted) ~= maskId then
        problems[#problems + 1] = "Lightroom does not show the spot after the earlier spots"
        return problems
    end
    if converted.fill_method ~= "firefly" then
        problems[#problems + 1] = "its fill_method reads " .. tostring(converted.fill_method)
    end
    if not computed(converted) or converted.pm_patch == patch then
        problems[#problems + 1] = "its patch has not changed"
    end
    return problems
end

local function savedStateOf(spots, maskId)
    if spots == nil then return "no saved read succeeded, so the spot's state is not known" end
    for index, entry in ipairs(spots.RetouchAreas or {}) do
        if maskIdOf(entry) == maskId then
            return string.format(
                "the last saved read shows the spot with MaskID %s at index %d with fill_method %s",
                maskId,
                index,
                tostring(entry.fill_method)
            )
        end
    end
    return "the last saved read shows no spot with MaskID " .. maskId
end

local function awaitConversion(catalog, photo, state, maskId, patch, sendError)
    local problems, spots = {}, nil
    local converted = DevelopSession.waitFor(function()
        local read, now = LrTasks.pcall(GuardedSettingsWrite.read, catalog, photo, SPOTS)
        if not read then
            state.unreadable = Reply.messageOf(now)
            return false
        end
        spots = now
        problems = conversionProblems(state, maskId, patch, spots)
        return #problems == 0
    end, GENERATIVE_SECONDS, CONVERSION_POLL_SECONDS)
    if converted and #state.earlier == 0 then return spots end
    error(
        stopText(
            reasonOf(
                state,
                string.format(
                    "The generative conversion of the confirmed Remove spot %s was sent, but Lightroom did not show it"
                        .. " converted, with the earlier spots unchanged, within %d s%s",
                    maskId,
                    GENERATIVE_SECONDS,
                    unreadableText(state)
                ),
                problems
            ),
            sendError and "setSelectedSpotType raised: " .. sendError,
            savedStateOf(spots, maskId),
            "no restore was attempted",
            READ_FIRST
        ),
        0
    )
end

local function convert(context, catalog, photo, state, spots)
    local spot = newSpotOf(state.previous, spots)
    local maskId = maskIdOf(spot)
    local mark = context.ledger:mark()
    local function dispatched() return context.ledger:controllerWroteSince(mark) end
    local ok, result = LrTasks.pcall(DevelopSession.withPhoto, context, catalog, photo, function()
        return RemoveTool.withSpots(context, catalog, photo, function(list)
            local index = RemoveTool.requireListedOnce(list, maskId)
            RemoveTool.selectSpot(index, maskId, "manualRemove")
            awaitSelected(catalog, photo, maskId)
            DevelopSession.requireRoomFor(
                context,
                "the generative conversion",
                GENERATIVE_SECONDS,
                RemoveTool.AFTER_COMMAND_SECONDS
            )
            local sent, sendError = LrTasks.pcall(
                CatalogWrite.develop,
                context,
                catalog,
                photo,
                "setSelectedSpotType",
                "heal_patchmatch",
                true
            )
            if not (sent or dispatched()) then error(sendError, 0) end
            return awaitConversion(
                catalog,
                photo,
                state,
                maskId,
                spot.pm_patch,
                not sent and Reply.messageOf(sendError)
            )
        end)
    end)
    if ok then return { converted = true }, result end
    if not dispatched() then return { converted = false, reason = Reply.messageOf(result) }, spots end
    error(result, 0)
end

function GuardedSpotWrite.create(context, catalog, photo, request)
    local photoId = tostring(photo.localIdentifier)
    local route = ROUTES[request.stroke and "stroke" or request.type]
    SpotFormats.requireServed(catalog, photo, request)
    local previousSpots, reading = GuardedSettingsWrite.read(catalog, photo, SPOTS)
    requireAdmissible(route, previousSpots, reading.settings)
    requireCurrent(photo)
    requireTime(context, route, request)
    local planned = storedOf(ImageFrame.forPhoto(catalog, photo), request)
    local admission = MaskWriteAdmission.status(catalog)
    local state = { earlier = {} }
    state.written = GuardedSettingsWrite.submit(context, catalog, photo, SPOTS, {
        description = route.title,
        write = route.write,
        build = function(previous, settings)
            requireAdmissible(route, previous, settings)
            state.previous = previous
            MaskWriteAdmission.requireAdmitted(
                admission,
                settings.ProcessVersion,
                request.stroke and "strokes" or "spots"
            )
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
        mismatches = function(actual) return route.afterWrite(state, actual) end,
    })
    if state.written.rejected then Reply.refuse(state.written.problems[1]) end
    if #state.written.problems > 0 then
        restoreAndStop(
            context,
            catalog,
            photo,
            state,
            reasonOf(state, "The new spot was not confirmed", state.written.problems)
        )
    end
    local writtenId = maskIdOf(newSpotOf(state.previous, state.written.actual))
    state.maskId = writtenId ~= nil and tostring(writtenId) or nil
    local updated, spots, collateral
    if request.type == "remove" then
        updated, spots, collateral = true, compute(context, catalog, photo, request, state)
    else
        updated, spots, collateral = settleHeal(context, catalog, photo, request, state)
    end
    SettingsChanges.warn(context, collateral, photoId)
    if collateral.changeCount > 0 then
        context:warn("Photo " .. photoId .. ": " .. changedText(state, collateral.changes))
    end
    local generative
    if request.generative then
        generative, spots = convert(context, catalog, photo, state, spots)
    end
    return {
        frame = state.frame,
        entry = newSpotOf(state.previous, spots),
        ai_settings_updated = updated,
        generative = generative,
    }
end

local EDIT_SETTLE_SECONDS = 1.5
local EDIT_READ_BACK_SECONDS = 2.5
local EDIT_RESERVE_SECONDS = CatalogWrite.WAIT_SECONDS
    + EDIT_SETTLE_SECONDS
    + EDIT_READ_BACK_SECONDS
    + DevelopReadBack.REPLY_SECONDS

local EDITED = {
    noun = "spots",
    settleSeconds = EDIT_SETTLE_SECONDS,
    readBackSeconds = EDIT_READ_BACK_SECONDS,
    rereadsUnreadable = true,
    read = spotPair,
}

local function requireNoDerivedRowsAlone(spots)
    if holdsDerivedRowsAlone(spots) then
        Reply.refuse(
            "The photo holds derived spot rows (RetouchInfo) but no spots (RetouchAreas): writing spots beside such"
                .. " rows made Lightroom Classic 16.0.1 rebuild spots from RetouchInfo, so the spot tools write"
                .. " nothing to it"
        )
    end
end

function GuardedSpotWrite.editsSavedSettings(catalog, photo)
    local spots, reading = GuardedSettingsWrite.read(catalog, photo, SPOTS)
    requireNoDerivedRowsAlone(spots)
    return reading.settings.RemoveAreas == nil
end

local function requireSavedOnce(areas, spotId)
    local indices = {}
    for index, entry in ipairs(areas) do
        if maskIdOf(entry) == spotId then indices[#indices + 1] = index end
    end
    if #indices == 0 then
        Reply.refuse(string.format("The photo has no spot with spot_id %s; read list_spots for its spots", spotId))
    end
    if #indices > 1 then
        Reply.refuse(
            string.format(
                "The photo's saved spots hold spot_id %s %d times, so it names no single spot",
                spotId,
                #indices
            )
        )
    end
    return indices[1]
end

local function editedPair(previous, index, change)
    local areas = deepClone(previous.RetouchAreas)
    local target = areas[index]
    if change.opacity ~= nil then
        if target.SpotType ~= "heal" or type(target.Opacity) ~= "number" then
            Reply.refuse("Opacity editing is supported only for Heal spots with readable parameters")
        end
        if target.Opacity == change.opacity then return nil end
        target.Opacity = change.opacity
        return { RetouchAreas = areas }
    end
    table.remove(areas, index)
    local info = previous.RetouchInfo or {}
    local owners, row = derivedRowOwners(previous.RetouchAreas, index)
    local ownRow = row ~= nil and #info == #owners and derivedMatches(target, info[row])
    if next(info) ~= nil and not ownRow and (row ~= nil or #areas == 0) then
        Reply.refuse(
            "The photo's derived spot rows (RetouchInfo) do not match its spots, so the row of spot_id "
                .. tostring(maskIdOf(target))
                .. " cannot be told apart and nothing was written; open the photo in Develop, then call list_spots"
        )
    end
    if #areas == 0 then return { RetouchAreas = {}, RetouchInfo = {} } end
    if not ownRow then return { RetouchAreas = areas } end
    local rows = deepClone(info)
    table.remove(rows, row)
    return { RetouchAreas = areas, RetouchInfo = rows }
end

local function sameOpacity(expected, actual, path)
    if path == "Opacity" then return GuardedSettingsWrite.sameLeaf(expected, actual) end
    return expected == actual
end

function GuardedSpotWrite.listProblems(key, expected, actual, sameLeafAt, nameOf)
    local wanted, got = expected or {}, actual or {}
    if #wanted ~= #got then return { string.format("%s holds %d entries, not %d", key, #got, #wanted) } end
    nameOf = nameOf or spotName
    local problems = {}
    for index, entry in ipairs(wanted) do
        local paths = JsonValue.differences(entry, got[index], sameLeafAt and sameLeafAt(index))
        if #paths > 0 then
            problems[#problems + 1] =
                string.format("%s reads differently at %s", nameOf(index, entry), table.concat(paths, ", "))
        end
    end
    return problems
end

local function editProblems(expected, actual, edited)
    local function sameLeafAt(index) return index == edited and sameOpacity or nil end
    local problems =
        GuardedSpotWrite.listProblems("RetouchAreas", expected.RetouchAreas, actual.RetouchAreas, sameLeafAt)
    for _, problem in
        ipairs(
            GuardedSpotWrite.listProblems(
                "RetouchInfo",
                expected.RetouchInfo,
                actual.RetouchInfo,
                nil,
                function(index) return string.format("RetouchInfo[%d]", index) end
            )
        )
    do
        problems[#problems + 1] = problem
    end
    return problems
end

function GuardedSpotWrite.edit(context, catalog, photo, spotId, change)
    if context:timeLeft() < EDIT_RESERVE_SECONDS then
        Reply.refuse("too little time is left to write the spot and read it back")
    end
    local state = {}
    local written = GuardedSettingsWrite.submit(context, catalog, photo, EDITED, {
        description = change.opacity ~= nil and "Spot Opacity" or "Delete Spot",
        write = CatalogWrite.developSettings,
        build = function(previous, settings)
            if settings.RemoveAreas ~= nil then
                Reply.refuse(
                    "The photo came to hold object-aware Remove areas (RemoveAreas) while the call waited for the"
                        .. " catalog; call again"
                )
            end
            state.index = requireSavedOnce(previous.RetouchAreas or {}, spotId)
            local payload = editedPair(previous, state.index, change)
            if payload then
                state.expected = {
                    RetouchAreas = payload.RetouchAreas,
                    RetouchInfo = payload.RetouchInfo or previous.RetouchInfo,
                }
            end
            return payload
        end,
        mismatches = function(actual)
            return editProblems(state.expected, actual, change.opacity ~= nil and state.index or nil)
        end,
    })
    if written.rejected then Reply.refuse(written.problems[1]) end
    if #written.problems > 0 then
        error(
            stopText(
                "Lightroom did not show the spot write as sent (" .. describeProblems(written.problems) .. ")",
                "nothing was written back",
                READ_FIRST
            ),
            0
        )
    end
    return {
        changed = state.expected ~= nil,
        target = written.previous.RetouchAreas[state.index],
        spots = written.actual.RetouchAreas or {},
        index = state.index,
    }
end

return GuardedSpotWrite
