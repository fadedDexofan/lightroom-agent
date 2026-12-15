local PluginLoader = require "PluginLoader"
local PhotoId = PluginLoader.load "catalog/PhotoId"

local PhotoStack = {}

local RAW_KEYS =
    { "isInStackInFolder", "stackPositionInFolder", "stackInFolderIsCollapsed", "topOfStackInFolderContainingPhoto" }

function PhotoStack.withRawKeys(keys)
    local all = {}
    for _, key in ipairs(keys) do
        all[#all + 1] = key
    end
    for _, key in ipairs(RAW_KEYS) do
        all[#all + 1] = key
    end
    return all
end

function PhotoStack.of(raw, members)
    if not raw.isInStackInFolder then return nil end
    local stack = {
        position = raw.stackPositionInFolder,
        is_collapsed = raw.stackInFolderIsCollapsed == true,
        top_photo_id = PhotoId.of(raw.topOfStackInFolderContainingPhoto),
    }
    if members and #members > 0 then
        stack.member_photo_ids = {}
        for i, member in ipairs(members) do
            stack.member_photo_ids[i] = PhotoId.of(member)
        end
    end
    return stack
end

function PhotoStack.isCollapsedTop(stack) return stack ~= nil and stack.is_collapsed and stack.position == 1 end

return PhotoStack
