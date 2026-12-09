local LrApplication = import "LrApplication"
local LrDevelopController = import "LrDevelopController"
local LrTasks = import "LrTasks"

local PluginLoader = require "PluginLoader"
local CatalogWrite = PluginLoader.load "catalog/CatalogWrite"
local DevelopSession = PluginLoader.load "develop/DevelopSession"
local GuardedSettingsWrite = PluginLoader.load "develop/GuardedSettingsWrite"
local GuardedSpotWrite = PluginLoader.load "spots/GuardedSpotWrite"
local JSON = PluginLoader.load "shared/JSON"
local JsonValue = PluginLoader.load "shared/JsonValue"
local PhotoLookup = PluginLoader.load "catalog/PhotoLookup"
local RemoveTool = PluginLoader.load "spots/RemoveTool"
local Reply = PluginLoader.load "shared/Reply"

local HandlerSpots = {}

local copy = GuardedSettingsWrite.deepClone
local maskIdOf = RemoveTool.maskIdOf

local function listed(spots)
    local result = {}
    for index, params in ipairs(spots) do
        local spotId = maskIdOf(params)
        result[index] = { spot_id = spotId ~= nil and tostring(spotId) or JSON.null, params = JsonValue.of(params) }
    end
    return result
end

local function requireSpotId(spotId)
    if spotId == nil then
        Reply.refuse(
            "spot_id is null: Lightroom has not processed this spot yet, so it has no id to address it by; open the"
                .. " photo in Develop, which processes it, then call list_spots again"
        )
    end
end

local function photoOf(args)
    local catalog = LrApplication.activeCatalog()
    return catalog, PhotoLookup.requireOne(catalog, args.photo_ids[1])
end

local function inDevelop(context, catalog, photo, body)
    local result = DevelopSession.withPhoto(context, catalog, photo, function() return body(catalog, photo) end)
    result.photo_id = tostring(photo.localIdentifier)
    return result
end

local function withSelected(context, catalog, photo, spotId, body)
    return RemoveTool.withSpots(context, catalog, photo, function(spots)
        RemoveTool.selectSpot(RemoveTool.requireListedOnce(spots, spotId), spotId)
        return body(spots)
    end)
end

function HandlerSpots.list(args, context)
    local catalog, photo = photoOf(args)
    return inDevelop(context, catalog, photo, function()
        local spots = RemoveTool.readSpots()
        return { count = #spots, spots = listed(spots) }
    end)
end

local function survivorProblems(expected, after)
    if #after ~= #expected then
        return { string.format("Lightroom shows %d spots where %d were expected", #after, #expected) }
    end
    local problems = {}
    for index, spot in ipairs(expected) do
        local spotId = maskIdOf(spot)
        local name = spotId ~= nil and "spot_id " .. tostring(spotId)
            or "the spot without a spot_id at position " .. index
        if maskIdOf(after[index]) ~= spotId then
            problems[#problems + 1] = name .. " is no longer at its place"
        elseif not JsonValue.equal(spot, after[index]) then
            problems[#problems + 1] = "Lightroom changed " .. name
        end
    end
    return problems
end

local function othersBesides(spots, spotId, replacement)
    local others = {}
    for _, spot in ipairs(spots) do
        if maskIdOf(spot) == spotId then
            if replacement then others[#others + 1] = replacement end
        else
            others[#others + 1] = spot
        end
    end
    return others
end

local function sameNumber(expected, actual)
    if type(expected) == "number" and type(actual) == "number" then
        return GuardedSettingsWrite.closeEnough(expected, actual)
    end
    return expected == actual
end

local function shows(target, opacity) return type(target) == "table" and sameNumber(opacity, target.Opacity) end

local function listedTarget(catalog, photo, spotId)
    local list = DevelopSession.readBack(catalog, photo, RemoveTool.readSpots)
    local found
    for _, spot in ipairs(list) do
        if maskIdOf(spot) == spotId then
            if found then return list, nil end
            found = spot
        end
    end
    return list, found
end

local function updateInDevelop(context, catalog, photo, spotId, params)
    local function targetShows(opacity)
        local _, target = listedTarget(catalog, photo, spotId)
        return shows(target, opacity)
    end

    return withSelected(context, catalog, photo, spotId, function(before)
        local original = copy(LrDevelopController.getSelectedSpotParams())
        if maskIdOf(original) ~= spotId then
            Reply.refuse(
                string.format(
                    "Develop's selected spot shows MaskID %s, not %s, so nothing was sent",
                    tostring(maskIdOf(original)),
                    spotId
                )
            )
        end
        if type(original) ~= "table" or original.SpotType ~= "heal" or type(original.Opacity) ~= "number" then
            Reply.refuse("Opacity editing is supported only for Heal spots with readable parameters")
        end
        if original.Opacity == params.Opacity then
            return { spot_id = spotId, changed = false, params = JsonValue.of(original) }
        end
        local desired = copy(original)
        desired.Opacity = params.Opacity
        local beforeWrite = context.ledger:mark()
        local ok, err = LrTasks.pcall(function()
            RemoveTool.requireSelected(catalog, photo, spotId, "setSelectedSpotParams")
            CatalogWrite.develop(context, catalog, photo, "setSelectedSpotParams", desired)
            if not DevelopSession.waitFor(function() return targetShows(params.Opacity) end, 5) then
                error("Lightroom did not keep Opacity")
            end
        end)
        if ok then
            local problems = {}
            local read, list, last = LrTasks.pcall(listedTarget, catalog, photo, spotId)
            if read then
                local others = survivorProblems(othersBesides(before, spotId), othersBesides(list, spotId))
                if #others > 0 then problems[1] = table.concat(others, "; ") end
            else
                problems[1] = Reply.messageOf(list)
            end
            if read and last == nil then
                problems[#problems + 1] = "Lightroom no longer lists spot_id "
                    .. spotId
                    .. " exactly once, so the Opacity write was not confirmed and nothing was written back"
            elseif read and not shows(last, params.Opacity) then
                problems[#problems + 1] = "Lightroom no longer shows the requested Opacity, so the Opacity write"
                    .. " was not confirmed and nothing was written back"
            elseif #problems > 0 then
                problems[#problems] = problems[#problems]
                    .. " after the Opacity write landed, so nothing was written back"
            end
            if #problems > 0 then error(table.concat(problems, "; ") .. "; list_spots to inspect", 0) end
            return { spot_id = spotId, changed = true, params = JsonValue.of(last) }
        end
        if not context.ledger:controllerWroteSince(beforeWrite) then error(err, 0) end
        DevelopSession.rethrowSwitch(err)
        local originalListed = before[RemoveTool.requireListedOnce(before, spotId)]
        local problem
        local rolledBack, confirmed = LrTasks.pcall(function()
            local list = DevelopSession.readBack(catalog, photo, RemoveTool.readSpots)
            RemoveTool.selectSpot(RemoveTool.requireListedOnce(list, spotId), spotId)
            RemoveTool.requireSelected(catalog, photo, spotId, "the rollback")
            CatalogWrite.restoreDevelop(context, catalog, photo, "setSelectedSpotParams", original)
            local function restoredIn(target)
                return target ~= nil and #JsonValue.differences(originalListed, target, sameNumber) == 0
            end
            if
                not DevelopSession.waitFor(function()
                    local _, target = listedTarget(catalog, photo, spotId)
                    return restoredIn(target)
                end, 5)
            then
                return false
            end
            local final, target = listedTarget(catalog, photo, spotId)
            if not restoredIn(target) then return false end
            local others = survivorProblems(othersBesides(before, spotId), othersBesides(final, spotId))
            if #others > 0 then problem = table.concat(others, "; ") end
            return true
        end)
        if not rolledBack then
            error(
                Reply.messageOf(err)
                    .. "; rollback not confirmed ("
                    .. Reply.messageOf(confirmed)
                    .. "); list_spots to inspect",
                0
            )
        end
        if not confirmed then
            error(
                Reply.messageOf(err)
                    .. "; rollback not confirmed: Lightroom's spot list does not show spot_id "
                    .. spotId
                    .. " once with its parameters from before the call; list_spots to inspect",
                0
            )
        end
        if problem then
            error(
                Reply.messageOf(err) .. "; original parameters restored, but " .. problem .. "; list_spots to inspect",
                0
            )
        end
        error(Reply.messageOf(err) .. "; original parameters restored", 0)
    end)
end

local function deleteInDevelop(context, catalog, photo, spotId)
    return withSelected(context, catalog, photo, spotId, function(before)
        RemoveTool.requireSelected(catalog, photo, spotId, "deleteSelectedSpot")
        CatalogWrite.develop(context, catalog, photo, "deleteSelectedSpot")
        local after
        if
            not DevelopSession.waitFor(function()
                after = DevelopSession.readBack(catalog, photo, RemoveTool.readSpots)
                return #after == #before - 1
            end, 5)
        then
            error("Lightroom did not delete the spot; list_spots to inspect")
        end
        local problems = survivorProblems(othersBesides(before, spotId), after)
        if #problems > 0 then
            error("Other spots changed during deletion (" .. table.concat(problems, "; ") .. "); list_spots to inspect")
        end
        return { deleted_spot_id = spotId, count = #after, spots = listed(after) }
    end)
end

HandlerSpots.drivesDevelop = { create = function(args) return args.generative == true end }

function HandlerSpots.update(args, context)
    local spotId = args.spot_id
    requireSpotId(spotId)
    local catalog, photo = photoOf(args)
    if not GuardedSpotWrite.editsSavedSettings(catalog, photo) then
        return inDevelop(
            context,
            catalog,
            photo,
            function() return updateInDevelop(context, catalog, photo, spotId, args.params) end
        )
    end
    local edited = GuardedSpotWrite.edit(context, catalog, photo, spotId, { opacity = args.params.Opacity })
    return {
        photo_id = tostring(photo.localIdentifier),
        spot_id = spotId,
        changed = edited.changed,
        params = JsonValue.of(edited.changed and edited.spots[edited.index] or edited.target),
    }
end

function HandlerSpots.delete(args, context)
    local spotId = args.spot_id
    requireSpotId(spotId)
    local catalog, photo = photoOf(args)
    if not GuardedSpotWrite.editsSavedSettings(catalog, photo) then
        return inDevelop(
            context,
            catalog,
            photo,
            function() return deleteInDevelop(context, catalog, photo, spotId) end
        )
    end
    local edited = GuardedSpotWrite.edit(context, catalog, photo, spotId, { delete = true })
    return {
        photo_id = tostring(photo.localIdentifier),
        deleted_spot_id = spotId,
        count = #edited.spots,
        spots = listed(edited.spots),
    }
end

local DEFAULT_OPACITY = 1
local DEFAULT_HEAL_FEATHER = 0.2

local function displayedPoint(frame, x, y)
    local u, v = frame.toDisplayed(x, y)
    return { x = u, y = v }
end

function HandlerSpots.create(args, context)
    local catalog = LrApplication.activeCatalog()
    local photo = PhotoLookup.requireOne(catalog, args.photo_ids[1])
    local created = GuardedSpotWrite.create(context, catalog, photo, {
        type = args.type,
        position = args.position,
        size = args.size,
        opacity = args.opacity or DEFAULT_OPACITY,
        feather = args.type == "heal" and (args.feather or DEFAULT_HEAL_FEATHER) or nil,
        source = args.source,
        generative = args.generative == true,
    })
    local frame, entry = created.frame, created.entry
    local ellipse = entry.Masks[1]
    if frame.warning then context:warn(frame.warning) end
    return {
        photo_id = tostring(photo.localIdentifier),
        spot_id = tostring(maskIdOf(entry)),
        type = args.type,
        position = displayedPoint(frame, ellipse.X, ellipse.Y),
        size = ellipse.SizeX / frame.longEdgeToStored(1),
        opacity = entry.Opacity,
        feather = entry.Feather,
        source = GuardedSpotWrite.hasSourcePosition(entry) and displayedPoint(frame, entry.SourceX, entry.OffsetY)
            or nil,
        params = JsonValue.of(entry),
        ai_settings_updated = created.ai_settings_updated,
        generative = created.generative,
    }
end

return HandlerSpots
