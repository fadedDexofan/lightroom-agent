local LrApplication = import "LrApplication"

local AIMaskCompute = require "AIMaskCompute"
local CatalogWrite = require "CatalogWrite"
local Contract = require "Contract"
local DevelopReadBack = require "DevelopReadBack"
local PhotoBatch = require "PhotoBatch"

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
