local LrApplication = import "LrApplication"

local PluginLoader = require "PluginLoader"
local CatalogWrite = PluginLoader.load "catalog/CatalogWrite"
local DevelopBatch = PluginLoader.load "develop/DevelopBatch"
local DevelopReadBack = PluginLoader.load "develop/DevelopReadBack"
local DevelopSession = PluginLoader.load "develop/DevelopSession"
local ProfileLook = PluginLoader.load "profiles/ProfileLook"

local Handler = {}
local RESERVE_SECONDS = 30
local SETTLE_SECONDS = 5

local TREATMENTS = {
    color = { command = "color", grayscale = false },
    black_and_white = { command = "grayscale", grayscale = true },
}

local function readSettings(catalog, photo)
    local settings
    catalog:withReadAccessDo(function() settings = DevelopReadBack.saved(photo) end)
    return settings
end

local function dispatchAndRead(context, catalog, photo, wanted)
    CatalogWrite.invokeAlone(
        context,
        catalog,
        photo,
        "quickDevelopSetTreatment",
        photo.quickDevelopSetTreatment,
        photo,
        wanted.command
    )
    local settings
    local changed = DevelopSession.waitFor(function()
        settings = readSettings(catalog, photo)
        return settings.ConvertToGrayscale == wanted.grayscale
    end, SETTLE_SECONDS)
    return changed, settings
end

local function convert(context, catalog, photo, state, name)
    local wanted = TREATMENTS[name]
    local before = ProfileLook.nameOf(readSettings(catalog, photo))
    DevelopSession.requireAlone(catalog, photo, state)
    local changed, settings = dispatchAndRead(context, catalog, photo, wanted)
    if not changed then
        changed, settings = dispatchAndRead(context, catalog, photo, wanted)
    end
    if not changed then
        error(
            "Lightroom did not change the treatment after two dispatches; ConvertToGrayscale reads "
                .. tostring(settings.ConvertToGrayscale),
            0
        )
    end
    return {
        treatment = name,
        convert_to_grayscale = settings.ConvertToGrayscale,
        profile = { before = before, after = ProfileLook.nameOf(settings) },
    }
end

function Handler.set(args, context)
    local catalog = LrApplication.activeCatalog()
    return DevelopBatch.run(context, catalog, {
        inputs = args.photo_ids,
        progress = "Setting treatment",
        restoreView = true,
        reserveSeconds = RESERVE_SECONDS,
        each = function(photo, state) return convert(context, catalog, photo, state, args.treatment) end,
    })
end

return Handler
