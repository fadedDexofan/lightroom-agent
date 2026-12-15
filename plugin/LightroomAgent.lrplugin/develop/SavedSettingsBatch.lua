local LrTasks = import "LrTasks"

local PluginLoader = require "PluginLoader"
local Contract = PluginLoader.load "Contract"
local DevelopReadBack = PluginLoader.load "develop/DevelopReadBack"
local JSON = PluginLoader.load "shared/JSON"
local PhotoBatch = PluginLoader.load "catalog/PhotoBatch"
local PhotoRecord = PluginLoader.load "catalog/PhotoRecord"
local Reply = PluginLoader.load "shared/Reply"

local SavedSettingsBatch = {}

local MAX_DATA_BYTES = Contract.SAVED_SETTINGS_DATA_BYTES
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
            local row = operation.project(DevelopReadBack.readIn(catalog, photo))
            local reserve = SavedSettingsBatch.REPLY_RESERVE_SECONDS
            if row.unavailable and not context:stopping(reserve + RETRY_SECONDS) then
                LrTasks.sleep(RETRY_SECONDS)
                if not context:stopping(reserve) then
                    row = operation.project(DevelopReadBack.readIn(catalog, photo))
                end
            end
            row.photo_id = PhotoRecord.idOf(photo)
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
