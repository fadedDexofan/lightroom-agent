local LrTasks = import "LrTasks"

local PluginLoader = require "PluginLoader"
local Contract = PluginLoader.load "Contract"
local DevelopReadBack = PluginLoader.load "develop/DevelopReadBack"
local JSON = PluginLoader.load "shared/JSON"
local PhotoBatch = PluginLoader.load "catalog/PhotoBatch"
local Reply = PluginLoader.load "shared/Reply"

local SavedSettingsBatch = {}

local MAX_DATA_BYTES = 1000000
local RETRY_SECONDS = 0.25
SavedSettingsBatch.REPLY_RESERVE_SECONDS = Contract.SAVED_SETTINGS_REPLY_RESERVE_SECONDS

function SavedSettingsBatch.run(context, catalog, operation)
    local function dataOf(rows) return { [operation.field] = rows } end
    local wrapper = #JSON:encode(dataOf({}))
    local bytes = wrapper - 1
    local batch = PhotoBatch.run(context, catalog, {
        inputs = operation.inputs,
        reserveSeconds = SavedSettingsBatch.REPLY_RESERVE_SECONDS,
        each = function(photo)
            local settings, problem = DevelopReadBack.sampleIn(catalog, photo)
            if problem then
                local reserve = SavedSettingsBatch.REPLY_RESERVE_SECONDS
                if context:stopping(reserve + RETRY_SECONDS) then error(problem, 0) end
                LrTasks.sleep(RETRY_SECONDS)
                if context:stopping(reserve) then error(problem, 0) end
                settings = DevelopReadBack.savedIn(catalog, photo)
            end
            local row = operation.project(settings)
            row.photo_id = tostring(photo.localIdentifier)
            local size = #JSON:encode(row)
            if wrapper + size > MAX_DATA_BYTES then
                Reply.refuse(string.format(operation.tooLarge, wrapper + size, MAX_DATA_BYTES))
            end
            bytes = bytes + size + 1
            return row
        end,
        fits = function() return bytes <= MAX_DATA_BYTES end,
    })
    return PhotoBatch.reply(batch, dataOf)
end

return SavedSettingsBatch
