local LrApplication = import "LrApplication"

local PluginLoader = require "PluginLoader"
local PhotoLookup = PluginLoader.load "catalog/PhotoLookup"
local AIMaskCompute = PluginLoader.load "masks/AIMaskCompute"
local AIMaskData = PluginLoader.load "masks/AIMaskData"
local AiMaskParts = PluginLoader.load "masks/AiMaskParts"
local Log = PluginLoader.load "shared/Log"

local AiMaskHandler = {}

local stateOf = AIMaskData.computeState

local function labelOf(request, index) return request.specs[index].name end

local function listNames(request, fresh, wantedState)
    local names = {}
    for index, entry in ipairs(fresh) do
        if stateOf(entry) == wantedState then names[#names + 1] = labelOf(request, index) end
    end
    return table.concat(names, ", ")
end

local function missingMessage(request, photoId, fresh)
    local missing = listNames(request, fresh, "failed")
    if request.kind == "people" then
        return string.format("Lightroom found no %s on any person in photo %s", missing, photoId)
    end
    return string.format("Lightroom found no %s in photo %s", missing, photoId)
end

local function appendEntries(entries, request)
    for _, spec in ipairs(request.specs) do
        entries[#entries + 1] = AiMaskParts.newEntry(spec, request)
    end
    return entries
end

local function resultFor(photoId, request, fresh)
    local masks = {}
    for index, entry in ipairs(fresh) do
        masks[index] = {
            mask_id = tostring(entry.CorrectionID),
            [request.kind == "people" and "part" or "category"] = labelOf(request, index),
        }
    end
    local result = {
        photo_id = photoId,
        type = request.kind,
        mask_id = masks[1].mask_id,
        masks = masks,
    }
    return result
end

local function createAiMasks(context, args, request)
    local catalog = LrApplication.activeCatalog()
    local photo = PhotoLookup.requireOne(catalog, args.photo_ids[1])
    local photoId = tostring(photo.localIdentifier)

    local fresh = AIMaskCompute.run(context, catalog, photo, {
        description = "Create AI masks",
        subject = "the " .. request.kind .. " masks",
        expected = #request.specs,
        build = function(entries) return appendEntries(entries, request) end,
        nothingFound = function(own) return missingMessage(request, photoId, own) end,
    }).own

    local result = resultFor(photoId, request, fresh)
    Log.info(string.format("Created %d %s mask(s) on photo %s", #fresh, request.kind, photoId))
    return result
end

function AiMaskHandler.createMask(args, context)
    local request
    if args.type == "people" then
        request = AiMaskParts.parsePeople(args)
    else
        request = AiMaskParts.parseLandscape(args)
    end
    return createAiMasks(context, args, request)
end

return AiMaskHandler
