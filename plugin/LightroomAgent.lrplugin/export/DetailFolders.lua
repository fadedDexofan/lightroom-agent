local LrDate = import "LrDate"
local LrFileUtils = import "LrFileUtils"
local LrPathUtils = import "LrPathUtils"

local PluginLoader = require "PluginLoader"
local Contract = PluginLoader.load "Contract"

local DetailFolders = {}

local NAME = "^([1-9]%d%d%d%d%d%d%d%d%d%d%d+)%-[1-9]%d*$"

local function nowMs() return math.floor(LrDate.currentTime() * 1000) end

local function baseIn(temp) return LrPathUtils.child(temp, Contract.DETAIL_RENDER_FOLDER) end

function DetailFolders.base() return baseIn(LrPathUtils.getStandardFilePath("temp")) end

function DetailFolders.child(base, render) return LrPathUtils.child(base, string.format("%d-%d", nowMs(), render)) end

local function remove(folder) return LrFileUtils.delete(folder) and LrFileUtils.exists(folder) == false end

function DetailFolders.removeStale()
    local temp = LrPathUtils.getStandardFilePath("temp")
    local base = baseIn(temp)
    if LrFileUtils.exists(base) ~= "directory" then return {}, {} end
    local resolvedBase = LrFileUtils.resolveAllAliases(base)
    if resolvedBase ~= baseIn(LrFileUtils.resolveAllAliases(temp)) then return {}, {} end
    local now = nowMs()
    local stale = {}
    for entry in LrFileUtils.directoryEntries(base) do
        local leaf = LrPathUtils.leafName(entry)
        local startedMs = leaf:match(NAME)
        if
            startedMs
            and now - tonumber(startedMs) > Contract.DETAIL_RENDER_STALE_MS
            and LrFileUtils.exists(entry) == "directory"
            and LrFileUtils.resolveAllAliases(entry) == LrPathUtils.child(resolvedBase, leaf)
        then
            stale[#stale + 1] = entry
        end
    end
    local removed, left = {}, {}
    for _, folder in ipairs(stale) do
        local list = remove(folder) and removed or left
        list[#list + 1] = folder
    end
    return removed, left
end

return DetailFolders
