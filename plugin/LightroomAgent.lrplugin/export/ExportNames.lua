local LrExportSession = import "LrExportSession"
local LrPathUtils = import "LrPathUtils"

local PluginLoader = require "PluginLoader"
local PathForms = PluginLoader.load "shared/PathForms"
local PhotoRecord = PluginLoader.load "catalog/PhotoRecord"
local Reply = PluginLoader.load "shared/Reply"

local ExportNames = {}
ExportNames.__index = ExportNames

local FILE_NAME = "{{image_name}}"
local COPY_NAME = "{{copy_name}}"
local SEPARATOR = "_"

function ExportNames.new() return setmetatable({ claimed = {} }, ExportNames) end

local function with(settings, changes)
    local changed = {}
    for _, layer in ipairs({ settings, changes }) do
        for key, value in pairs(layer) do
            changed[key] = value
        end
    end
    return changed
end

local function candidateOf(photo, settings)
    local session = LrExportSession {
        photosToExport = { photo },
        exportSettings = with(settings, { LR_collisionHandling = "overwrite" }),
    }
    local paths, count = {}, 0
    for _, rendition in session:renditions() do
        count = count + 1
        paths[count] = rendition.destinationPath
    end
    if count ~= 1 or not PhotoRecord.nonEmptyText(paths[1]) then
        Reply.refuse("Lightroom gave no single file path for this photo, so it was not exported")
    end
    return paths[1]
end

local function suffixesOf(photo)
    local id = tostring(photo.localIdentifier)
    if PhotoRecord.nonEmptyText(photo:getFormattedMetadata("copyName")) then return { COPY_NAME, id } end
    return { id }
end

local function folderKey(path) return PathForms.fileKey(LrPathUtils.parent(path)) end

local function claim(claimed, path)
    local key = PathForms.fileKey(path)
    if claimed[key] then return false end
    claimed[key] = true
    return true
end

function ExportNames:settle(photo, settings)
    local own = candidateOf(photo, settings)
    if claim(self.claimed, own) then return settings end
    local template = settings.LR_renamingTokensOn and settings.LR_tokens or FILE_NAME
    for _, suffix in ipairs(suffixesOf(photo)) do
        local suffixed = with(settings, { LR_renamingTokensOn = true, LR_tokens = template .. SEPARATOR .. suffix })
        local path = candidateOf(photo, suffixed)
        if folderKey(path) ~= folderKey(own) then
            Reply.refuse("A suffix would move this photo's file to another folder, so it was not exported")
        end
        if claim(self.claimed, path) then return suffixed end
    end
    Reply.refuse(
        "Other photos of this call already have this photo's file name, even with its photo id added,"
            .. " so it was not exported"
    )
end

return ExportNames
