local LrApplication = import "LrApplication"
local LrDevelopController = import "LrDevelopController"
local LrTasks = import "LrTasks"

local PluginLoader = require "PluginLoader"
local CatalogWrite = PluginLoader.load "catalog/CatalogWrite"
local DevelopSession = PluginLoader.load "develop/DevelopSession"
local GuardedSettingsWrite = PluginLoader.load "develop/GuardedSettingsWrite"
local GuardedSpotWrite = PluginLoader.load "spots/GuardedSpotWrite"
local HandlerExport = PluginLoader.load "export/HandlerExport"
local JsonValue = PluginLoader.load "shared/JsonValue"
local MaskSelection = PluginLoader.load "masks/MaskSelection"
local PhotoLookup = PluginLoader.load "catalog/PhotoLookup"
local Reply = PluginLoader.load "shared/Reply"

local HandlerSpots = {}

local copy = GuardedSettingsWrite.deepClone

local function readSpots()
    local spots = LrDevelopController.getAllSpots()
    if type(spots) ~= "table" then error("Lightroom could not read the spots") end
    return copy(spots)
end

local function indexed(spots)
    local result = {}
    for index, params in ipairs(spots) do
        result[index] = { index = index, params = JsonValue.of(params) }
    end
    return result
end

local function requireIndex(index, count)
    if index > count then
        Reply.refuse(
            string.format(
                "Spot index %s is invalid; valid range: %s",
                tostring(index),
                count == 0 and "empty (no spots)" or "1.." .. tostring(count)
            )
        )
    end
end

local function withPhoto(context, args, body)
    local catalog = LrApplication.activeCatalog()
    local photo = PhotoLookup.requireOne(catalog, args.photo_ids[1])
    local result = DevelopSession.withPhoto(context, catalog, photo, function() return body(catalog, photo) end)
    result.photo_id = tostring(photo.localIdentifier)
    return result
end

local function withSelected(context, catalog, photo, index, body)
    local previousTool = MaskSelection.selectableTool(LrDevelopController.getSelectedTool())
    local previousIndex
    if previousTool == "dust" then previousIndex = LrDevelopController.getSelectedSpotIndex() end
    local ok, result = LrTasks.pcall(function()
        if previousTool ~= "dust" then
            LrDevelopController.goToRemove()
            if not DevelopSession.waitFor(function() return LrDevelopController.getSelectedTool() == "dust" end, 5) then
                Reply.refuse("Lightroom did not open Remove")
            end
        end
        local spots = DevelopSession.readBack(catalog, photo, readSpots)
        requireIndex(index, #spots)
        local selected, message = LrDevelopController.setSelectedSpotIndex(index)
        if selected ~= true or LrDevelopController.getSelectedSpotIndex() ~= index then
            Reply.refuse(
                string.format("Could not select spot %d; valid range: 1..%d (%s)", index, #spots, tostring(message))
            )
        end
        return body(spots)
    end)
    local restored, restoreError = LrTasks.pcall(function()
        if previousTool == "dust" and previousIndex then
            local count = #readSpots()
            if previousIndex <= count then LrDevelopController.setSelectedSpotIndex(previousIndex) end
        elseif previousTool ~= "dust" then
            LrDevelopController.selectTool(previousTool)
            if
                not DevelopSession.waitFor(
                    function()
                        return MaskSelection.selectableTool(LrDevelopController.getSelectedTool()) == previousTool
                    end,
                    5
                )
            then
                error("Lightroom did not restore tool " .. tostring(previousTool))
            end
        end
    end)
    local restoreProblem = not restored and ("Could not restore Remove tool state: " .. Reply.messageOf(restoreError))
    if not ok then
        if not restoreProblem then error(result, 0) end
        error(Reply.messageOf(result) .. "; " .. restoreProblem, 0)
    end
    if restoreProblem then context:warn(restoreProblem) end
    return result
end

function HandlerSpots.list(args, context)
    return withPhoto(context, args, function()
        local spots = readSpots()
        return { count = #spots, spots = indexed(spots) }
    end)
end

local function problemWithOtherSpots(catalog, photo, before, index)
    local after = DevelopSession.readBack(catalog, photo, readSpots)
    if #after ~= #before then return "Lightroom changed the spot count" end
    for otherIndex, spot in ipairs(before) do
        if otherIndex ~= index and not JsonValue.equal(spot, after[otherIndex]) then
            return "Lightroom changed another spot"
        end
    end
    return nil
end

function HandlerSpots.update(args, context)
    local params = args.params
    return withPhoto(context, args, function(catalog, photo)
        local function readSelected()
            return DevelopSession.readBack(catalog, photo, LrDevelopController.getSelectedSpotParams)
        end
        local function showsOpacity(current) return type(current) == "table" and current.Opacity == params.Opacity end

        return withSelected(context, catalog, photo, args.index, function(before)
            local original = copy(LrDevelopController.getSelectedSpotParams())
            if type(original) ~= "table" or original.SpotType ~= "heal" or type(original.Opacity) ~= "number" then
                Reply.refuse("Opacity editing is supported only for Heal spots with readable parameters")
            end
            if original.Opacity == params.Opacity then
                return { index = args.index, changed = false, params = original }
            end
            local desired = copy(original)
            desired.Opacity = params.Opacity
            local ok, err = LrTasks.pcall(function()
                CatalogWrite.develop(context, catalog, photo, "setSelectedSpotParams", desired)
                if not DevelopSession.waitFor(function() return showsOpacity(readSelected()) end, 5) then
                    error("Lightroom did not keep Opacity")
                end
            end)
            if ok then
                local problems = {}
                local read, last = LrTasks.pcall(function()
                    problems[1] = problemWithOtherSpots(catalog, photo, before, args.index)
                    return readSelected()
                end)
                if not read then problems[#problems + 1] = Reply.messageOf(last) end
                if read and not showsOpacity(last) then
                    problems[#problems + 1] = "Lightroom no longer shows the requested Opacity, so the Opacity write"
                        .. " was not confirmed and nothing was written back"
                elseif #problems > 0 then
                    problems[#problems] = problems[#problems]
                        .. " after the Opacity write landed, so nothing was written back"
                end
                if #problems > 0 then error(table.concat(problems, "; ") .. "; list_spots to inspect", 0) end
                return { index = args.index, changed = true, params = JsonValue.of(last) }
            end
            DevelopSession.rethrowSwitch(err)
            local problem
            local rolledBack, confirmed = LrTasks.pcall(function()
                if LrDevelopController.setSelectedSpotIndex(args.index) ~= true then
                    error("Original spot is no longer selectable")
                end
                CatalogWrite.develop(context, catalog, photo, "setSelectedSpotParams", original)
                if not DevelopSession.waitFor(function() return JsonValue.equal(readSelected(), original) end, 5) then
                    return false
                end
                problem = problemWithOtherSpots(catalog, photo, before, args.index)
                return true
            end)
            if not (rolledBack and confirmed) then
                error(Reply.messageOf(err) .. "; rollback not confirmed; list_spots to inspect", 0)
            end
            if problem then
                error(
                    Reply.messageOf(err)
                        .. "; original parameters restored, but "
                        .. problem
                        .. "; list_spots to inspect",
                    0
                )
            end
            error(Reply.messageOf(err) .. "; original parameters restored", 0)
        end)
    end)
end

function HandlerSpots.delete(args, context)
    return withPhoto(context, args, function(catalog, photo)
        return withSelected(context, catalog, photo, args.index, function(before)
            CatalogWrite.develop(context, catalog, photo, "deleteSelectedSpot")
            local after
            if
                not DevelopSession.waitFor(function()
                    after = DevelopSession.readBack(catalog, photo, readSpots)
                    return #after == #before - 1
                end, 5)
            then
                error("Lightroom did not delete the spot; list_spots to inspect")
            end
            local expected = copy(before)
            table.remove(expected, args.index)
            if not JsonValue.equal(expected, after) then
                error("Other spots changed during deletion; list_spots to inspect")
            end
            return { deleted_index = args.index, count = #after, spots = indexed(after) }
        end)
    end)
end

local DEFAULT_OPACITY = 1
local DEFAULT_HEAL_FEATHER = 0.2

local function displayedPoint(frame, x, y)
    local u, v = frame.toDisplayed(x, y)
    return { x = u, y = v }
end

local function create(args, context, run)
    local catalog = LrApplication.activeCatalog()
    local photo = PhotoLookup.requireOne(catalog, args.photo_ids[1])
    local created = GuardedSpotWrite.create(context, catalog, photo, {
        type = args.type,
        position = args.position,
        size = args.size,
        opacity = args.opacity or DEFAULT_OPACITY,
        feather = args.type == "heal" and (args.feather or DEFAULT_HEAL_FEATHER) or nil,
        source = args.source,
    }, run)
    local frame, entry = created.frame, created.entry
    local ellipse = entry.Masks[1]
    if frame.warning then context:warn(frame.warning) end
    return {
        photo_id = tostring(photo.localIdentifier),
        index = created.index,
        type = args.type,
        position = displayedPoint(frame, ellipse.X, ellipse.Y),
        size = ellipse.SizeX / frame.longEdgeToStored(1),
        opacity = entry.Opacity,
        feather = entry.Feather,
        source = entry.SpotType == "heal" and displayedPoint(frame, entry.SourceX, entry.OffsetY) or nil,
        params = JsonValue.of(entry),
        ai_settings_updated = created.ai_settings_updated,
        left_on_photo = created.exported and HandlerExport.LEFT_BY_EXPORT or nil,
    }
end

function HandlerSpots.create(args, context)
    return HandlerExport.withExportLock("create_spot", function(run) return create(args, context, run) end)
end

return HandlerSpots
