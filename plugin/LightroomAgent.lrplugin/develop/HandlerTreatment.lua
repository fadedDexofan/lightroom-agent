local LrApplication = import "LrApplication"

local PluginLoader = require "PluginLoader"
local CatalogWrite = PluginLoader.load "catalog/CatalogWrite"
local DevelopBatch = PluginLoader.load "develop/DevelopBatch"
local DevelopReadBack = PluginLoader.load "develop/DevelopReadBack"
local DevelopSession = PluginLoader.load "develop/DevelopSession"
local PhotoRecord = PluginLoader.load "catalog/PhotoRecord"
local ProfileLook = PluginLoader.load "profiles/ProfileLook"
local SettingsChanges = PluginLoader.load "develop/SettingsChanges"

local Handler = {}
local RESERVE_SECONDS = 30
local SETTLE_SECONDS = 5

local TREATMENTS = {
    color = { command = "color", grayscale = false },
    black_and_white = { command = "grayscale", grayscale = true },
}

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
    local reading
    local changed = DevelopSession.waitFor(function()
        reading = DevelopReadBack.readIn(catalog, photo)
        return SettingsChanges.grayscale(reading) == wanted.grayscale
    end, SETTLE_SECONDS)
    return changed, reading
end

local function convert(context, catalog, photo, state, name, removals)
    local wanted = TREATMENTS[name]
    local before = DevelopReadBack.readIn(catalog, photo)
    DevelopSession.requireAlone(catalog, photo, state)
    local changed, after = dispatchAndRead(context, catalog, photo, wanted)
    if not changed then
        changed, after = dispatchAndRead(context, catalog, photo, wanted)
    end
    if not changed then
        error(
            "Lightroom did not change the treatment after two dispatches; ConvertToGrayscale reads "
                .. tostring(SettingsChanges.grayscale(after)),
            0
        )
    end
    local removal = SettingsChanges.removed(before, after, PhotoRecord.idOf(photo))
    removals[#removals + 1] = removal
    return {
        treatment = name,
        convert_to_grayscale = SettingsChanges.grayscale(after),
        profile = { before = ProfileLook.nameOf(before.settings), after = ProfileLook.nameOf(after.settings) },
        removed = removal and removal.keys,
    }
end

function Handler.set(args, context)
    local catalog = LrApplication.activeCatalog()
    local removals = {}
    return DevelopBatch.run(context, catalog, {
        inputs = args.photo_ids,
        progress = "Setting treatment",
        restoreView = true,
        reserveSeconds = RESERVE_SECONDS,
        each = function(photo, state) return convert(context, catalog, photo, state, args.treatment, removals) end,
        dataOf = function(results)
            SettingsChanges.warnRemoved(context, removals)
            return { results = results }
        end,
    })
end

return Handler
