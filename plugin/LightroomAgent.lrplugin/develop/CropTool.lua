local LrDate = import "LrDate"
local LrDevelopController = import "LrDevelopController"
local LrTasks = import "LrTasks"

local PluginLoader = require "PluginLoader"
local Contract = PluginLoader.load "Contract"
local CatalogWrite = PluginLoader.load "catalog/CatalogWrite"
local DevelopReadBack = PluginLoader.load "develop/DevelopReadBack"
local DevelopSession = PluginLoader.load "develop/DevelopSession"
local JSON = PluginLoader.load "shared/JSON"
local PhotoRecord = PluginLoader.load "catalog/PhotoRecord"
local SettingsChanges = PluginLoader.load "develop/SettingsChanges"
local Reply = PluginLoader.load "shared/Reply"

local CropTool = {}

local CROP_TOOL = DevelopSession.CROP_TOOL
local CLOSED_TOOL = "loupe"
local LANDING_SECONDS = Contract.CROP_CLOSE_SECONDS.landing
local STEADY_SECONDS = Contract.CROP_CLOSE_SECONDS.steady
local LIMIT_SECONDS = Contract.CROP_CLOSE_SECONDS.limit
local POLL_SECONDS = 0.25
local CONFIRM_SECONDS = 2
local REPLY_SECONDS = DevelopReadBack.REPLY_SECONDS

local function cropKey(key) return type(key) == "string" and key:match("^Crop") end
local function compare(before, after) return SettingsChanges.compare(before, after, { scope = cropKey }) end

local function describe(reading)
    local crop = reading:only(cropKey)
    local keys = {}
    for key in pairs(crop) do
        keys[#keys + 1] = key
    end
    table.sort(keys)
    for index, key in ipairs(keys) do
        keys[index] = key .. " " .. tostring(crop[key])
    end
    if #keys == 0 then return "no crop keys" end
    return table.concat(keys, ", ")
end

local function openTool()
    local _, tool = DevelopSession.openTool()
    return tool
end

local function recordCrop(context, photo, recorded)
    local id = PhotoRecord.idOf(photo)
    if recorded[id] then return end
    recorded[id] = true
    recorded[#recorded + 1] = id
    CatalogWrite.recordPending(context, "the crop of photo " .. id)
end

local function cropsNamed(ids)
    if #ids == 1 then return "the crop of photo " .. ids[1] end
    return "the crops of photos " .. table.concat(ids, ", ", 1, #ids - 1) .. " and " .. ids[#ids]
end

local function switchSince(context, catalog, photo, recorded)
    local tool, active = openTool(), catalog:getTargetPhoto()
    if tool == CROP_TOOL and active == photo then return nil end
    if active then recordCrop(context, active, recorded) end
    return { tool = tool, active = active }
end

local function switchWarning(photo, switch, recorded)
    return string.format(
        "Develop's crop tool was not closed: photo %s was active with the crop tool when its crop was read,"
            .. " and photo %s with the %s tool is now; %s may have been saved",
        PhotoRecord.idOf(photo),
        switch.active and PhotoRecord.idOf(switch.active) or "none",
        tostring(switch.tool),
        cropsNamed(recorded)
    )
end

local function closed(tool) return type(tool) == "string" and tool ~= CROP_TOOL end

local function settledCrop(photo, closedAt)
    LrTasks.sleep(math.max(0, closedAt + LANDING_SECONDS - LrDate.currentTime()))
    local latest
    local held = DevelopSession.heldFor(
        function(left, right) return SettingsChanges.unchanged(compare(left, right)) end
    )
    local settled = DevelopSession.waitFor(function()
        latest = DevelopReadBack.read(photo)
        return held(latest) >= STEADY_SECONDS
    end, closedAt + LIMIT_SECONDS - LrDate.currentTime(), POLL_SECONDS)
    return settled, latest
end

local function unsettled(id) return { photo_id = id, crop_changed = JSON.null } end

function CropTool.close(context, catalog, reserveSeconds)
    local photo = openTool() == CROP_TOOL and catalog:getTargetPhoto() or nil
    local recorded = {}
    if photo == nil then
        DevelopSession.commitPendingEdits()
        return nil
    end
    local id = PhotoRecord.idOf(photo)
    if context:stopping(reserveSeconds + CONFIRM_SECONDS + LIMIT_SECONDS + REPLY_SECONDS) then
        recordCrop(context, photo, recorded)
        DevelopSession.commitPendingEdits()
        switchSince(context, catalog, photo, recorded)
        context:warn(
            string.format(
                "Develop's crop tool was left open on photo %s: the call was cancelled or too little time was left"
                    .. " to close it, and the commit of pending edits may have saved %s",
                id,
                cropsNamed(recorded)
            )
        )
        return nil
    end
    local before = DevelopReadBack.read(photo)
    local mark = context.ledger:mark()
    recordCrop(context, photo, recorded)
    local switched = switchSince(context, catalog, photo, recorded)
    DevelopSession.commitPendingEdits()
    switched = switchSince(context, catalog, photo, recorded) or switched
    if switched then
        context:warn(switchWarning(photo, switched, recorded))
        return nil
    end
    LrDevelopController.selectTool(CLOSED_TOOL)
    if not DevelopSession.waitFor(function() return closed(openTool()) end, CONFIRM_SECONDS) then
        context:warn(
            "Lightroom did not confirm that Develop's crop tool closed on photo "
                .. id
                .. "; its crop may have been saved: read its crop before relying on it"
        )
        return unsettled(id)
    end
    local written = context.ledger:mark()
    local read, settled, after = LrTasks.pcall(settledCrop, photo, LrDate.currentTime())
    if not read then
        context:warn(
            string.format(
                "The crop of photo %s could not be read after closing Develop's crop tool: %s;"
                    .. " read its crop before relying on it",
                id,
                Reply.messageOf(settled)
            )
        )
        return unsettled(id)
    end
    local result = compare(before, after)
    local problem = SettingsChanges.unverified(result)
    if problem then
        context:warn("The crop of photo " .. id .. " could not be confirmed: " .. problem)
        return unsettled(id)
    end
    local crops = "before " .. describe(before) .. "; after " .. describe(after)
    if not settled then
        context:warn(
            string.format(
                "The crop of photo %s did not settle within %d s after closing Develop's crop tool: %s;"
                    .. " read its crop before relying on it",
                id,
                LIMIT_SECONDS,
                crops
            )
        )
        return unsettled(id)
    end
    if SettingsChanges.unchanged(result) then
        context.ledger:undone(mark, written)
        return { photo_id = id, crop_changed = false }
    end
    context:warn("Closing Develop's crop tool changed the crop of photo " .. id .. ": " .. crops)
    return { photo_id = id, crop_changed = true }
end

function CropTool.warnWithoutData(context, result)
    if result.crop_changed == false then
        context:warn("Develop's crop tool was closed on photo " .. result.photo_id .. "; its crop did not change")
    end
end

return CropTool
