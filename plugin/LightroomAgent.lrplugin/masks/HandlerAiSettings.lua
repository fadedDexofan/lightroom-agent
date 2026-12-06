local LrApplication = import "LrApplication"

local PluginLoader = require "PluginLoader"
local AIMaskCompute = PluginLoader.load "masks/AIMaskCompute"
local CatalogWrite = PluginLoader.load "catalog/CatalogWrite"
local Contract = PluginLoader.load "Contract"
local DevelopReadBack = PluginLoader.load "develop/DevelopReadBack"
local PhotoBatch = PluginLoader.load "catalog/PhotoBatch"

local Handler = {}

local RESERVE_SECONDS = CatalogWrite.WAIT_SECONDS
    + Contract.AI_MASK_COMPUTE_WAIT_SECONDS
    + DevelopReadBack.REPLY_SECONDS

function Handler.updateAISettings(args, context)
    local catalog = LrApplication.activeCatalog()
    local batch = PhotoBatch.run(context, catalog, {
        inputs = args.photo_ids,
        reserveSeconds = RESERVE_SECONDS,
        progress = "Updating AI settings",
        each = function(photo) return { updated = AIMaskCompute.update(context, catalog, photo) } end,
    })
    return PhotoBatch.reply(batch, function(results) return { results = results } end)
end

return Handler
