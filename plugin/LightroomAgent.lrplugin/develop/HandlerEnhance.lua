local LrApplication = import "LrApplication"
local LrDevelopController = import "LrDevelopController"

local PluginLoader = require "PluginLoader"
local CatalogWrite = PluginLoader.load "catalog/CatalogWrite"
local Contract = PluginLoader.load "Contract"
local DevelopReadBack = PluginLoader.load "develop/DevelopReadBack"
local DevelopSession = PluginLoader.load "develop/DevelopSession"
local PhotoLookup = PluginLoader.load "catalog/PhotoLookup"
local PhotoRecord = PluginLoader.load "catalog/PhotoRecord"
local Reply = PluginLoader.load "shared/Reply"

local HandlerEnhance = {}

local AFTER_ADMISSION_SECONDS = DevelopReadBack.REPLY_SECONDS + DevelopSession.VIEW_RESTORE.timeoutSeconds

local MODES = {
    { name = "raw_details", panel = "rawDetails" },
    { name = "super_resolution", panel = "superRes" },
    { name = "denoise", panel = "denoise" },
}

local PANEL_NAMES = {}
for _, mode in ipairs(MODES) do
    PANEL_NAMES[mode.name] = mode.panel
end

local function filterOf(settings)
    local found
    for _, filter in ipairs(DevelopReadBack.filtersOf(settings)) do
        if type(filter) == "table" and filter.Name == "Enhance" then found = filter end
    end
    return found
end

local function digestOf(filter) return filter and tostring(filter.CompressedSettings or "") end

local function savedOf(catalog, photo)
    local filter, cropped
    catalog:withReadAccessDo(function()
        filter = filterOf(DevelopReadBack.read(photo).settings)
        cropped = photo:getRawMetadata("croppedDimensions")
    end)
    return filter, cropped
end

function HandlerEnhance.savedDigest(catalog, photo) return digestOf((savedOf(catalog, photo))) end

function HandlerEnhance.readPanel(catalog, photo)
    return DevelopSession.readBack(catalog, photo, LrDevelopController.getEnhancePanelState)
end

local function sample(catalog, photo)
    local panel = HandlerEnhance.readPanel(catalog, photo)
    local filter, cropped = savedOf(catalog, photo)
    return { panel = panel, filter = filter, cropped = cropped }
end

local function anyModeOn(panel)
    for _, mode in ipairs(MODES) do
        if panel[mode.panel .. "State"] == true then return true end
    end
    return false
end

function HandlerEnhance.panelEnabling(context, catalog, photo, mode)
    local admitted = DevelopSession.admitPanel(context, photo, {
        name = "Enhance",
        afterSeconds = AFTER_ADMISSION_SECONDS,
        sample = function() return sample(catalog, photo) end,
        agrees = function(read) return anyModeOn(read.panel) == (read.filter ~= nil) end,
        enabled = function(read) return read.panel[mode .. "Enabled"] == true end,
    })
    return admitted.panel, admitted
end

local function stateOf(read)
    local modes = {}
    for _, mode in ipairs(MODES) do
        modes[mode.name] = read.panel[mode.panel .. "State"] == true
    end
    return {
        modes = modes,
        cropped_dimensions = {
            width = math.floor(read.cropped.width + 0.5),
            height = math.floor(read.cropped.height + 0.5),
        },
    }
end

local function doubled(before, after)
    return math.abs(after.width - 2 * before.width) < 1 and math.abs(after.height - 2 * before.height) < 1
end

local function confirms(args, before, now)
    local stateKey = PANEL_NAMES[args.mode] .. "State"
    if now.panel == nil or now.panel[stateKey] ~= args.on then return false end
    if (now.filter ~= nil) ~= anyModeOn(now.panel) then return false end
    if args.mode == "super_resolution" and (before.panel[stateKey] == true) ~= args.on then
        if args.on then return doubled(before.cropped, now.cropped) end
        return doubled(now.cropped, before.cropped)
    end
    return true
end

local function onOff(value) return value and "on" or "off" end

local function unsettled(args, now)
    return string.format(
        "Lightroom did not finish turning %s %s within %d s: the panel shows it %s and the saved settings hold %s"
            .. " Enhance filter; it may still finish, so check the photo before calling again",
        args.mode,
        onOff(args.on),
        Contract.ENHANCE_SETTLE_WAIT_SECONDS,
        now.panel and onOff(now.panel[PANEL_NAMES[args.mode] .. "State"] == true) or "unreported",
        now.filter and "an" or "no"
    )
end

function HandlerEnhance.set(args, context)
    DevelopSession.requireFunctions(
        "enhance_photo",
        "LrDevelopController",
        LrDevelopController,
        { "getEnhancePanelState", "setEnhance" }
    )
    local catalog = LrApplication.activeCatalog()
    local photo = PhotoLookup.requireOne(catalog, args.photo_ids[1])
    local panelName = PANEL_NAMES[args.mode]
    return DevelopSession.withPhoto(context, catalog, photo, function()
        local panel, before = HandlerEnhance.panelEnabling(context, catalog, photo, panelName)
        local reply = {
            photo_id = PhotoRecord.idOf(photo),
            mode = args.mode,
            on = args.on,
            before = stateOf(before),
        }
        if not panel[panelName .. "Enabled"] then
            Reply.refuse(
                string.format(
                    "%s is not enabled for this photo; Lightroom says: %s",
                    args.mode,
                    tostring(panel[panelName .. "InfoText"])
                )
            )
        end
        if not args.on and before.filter == nil and HandlerEnhance.savedDigest(catalog, photo) == nil then
            reply.after = reply.before
            return reply
        end
        DevelopSession.requireRoomFor(
            context,
            "setEnhance",
            Contract.ENHANCE_SETTLE_WAIT_SECONDS,
            AFTER_ADMISSION_SECONDS
        )
        CatalogWrite.develop(context, catalog, photo, "setEnhance", panelName, args.on)
        local now
        local settled = DevelopSession.waitFor(function()
            now = sample(catalog, photo)
            return confirms(args, before, now)
        end, Contract.ENHANCE_SETTLE_WAIT_SECONDS)
        if not settled then error(unsettled(args, now), 0) end
        reply.after = stateOf(now)
        return reply
    end)
end

return HandlerEnhance
