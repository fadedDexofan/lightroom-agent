local LrFileUtils = import "LrFileUtils"
local LrExportSession = import "LrExportSession"
local LrPathUtils = import "LrPathUtils"

local PluginLoader = require "PluginLoader"
local ExportPresets = PluginLoader.load "export/ExportPresets"
local PathForms = PluginLoader.load "shared/PathForms"
local PhotoRecord = PluginLoader.load "catalog/PhotoRecord"
local Reply = PluginLoader.load "shared/Reply"

local ExportNames = {}
ExportNames.__index = ExportNames

local FILE_NAME = "{{image_name}}"
local COPY_NAME = "{{copy_name}}"
local SEPARATOR = "_"

function ExportNames.new(version) return setmetatable({ claimed = {}, version = version }, ExportNames) end

local function candidateOf(photo, settings)
    local session = LrExportSession {
        photosToExport = { photo },
        exportSettings = ExportPresets.layered(settings, { LR_collisionHandling = "overwrite" }),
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

local function suffixed(photo, settings, suffix, folder)
    local template = settings.LR_renamingTokensOn and settings.LR_tokens or FILE_NAME
    local renamed = ExportPresets.layered(settings, { LR_renamingTokensOn = true, LR_tokens = template .. suffix })
    local path = candidateOf(photo, renamed)
    if folderKey(path) ~= folder then
        Reply.refuse("A suffix would move this photo's file to another folder, so it was not exported")
    end
    return renamed, path
end

function ExportNames:claimedByCall(items, key)
    if self.claimed[key] then return true end
    for _, item in ipairs(items) do
        if item.name.key == key or item.name.base == key then return true end
    end
    return false
end

function ExportNames:retain(name)
    self.claimed[name.base] = true
    self.claimed[name.key] = true
end

function ExportNames:settle(photo, settings, items, stopping)
    local path = candidateOf(photo, settings)
    local key = PathForms.fileKey(path)
    local effective = settings
    local taken = self:claimedByCall(items, key)
    if taken then
        local folder = folderKey(path)
        for _, suffix in ipairs(suffixesOf(photo)) do
            effective, path = suffixed(photo, settings, SEPARATOR .. suffix, folder)
            key = PathForms.fileKey(path)
            taken = self:claimedByCall(items, key)
            if not taken then break end
        end
    end
    local base = key
    if self.version then
        local tried, number = {}, 1
        local folder, original = folderKey(path), effective
        while taken or LrFileUtils.exists(path) do
            if stopping() then return nil end
            tried[key] = true
            number = number + 1
            effective, path = suffixed(photo, original, "-v" .. number, folder)
            key = PathForms.fileKey(path)
            if tried[key] then Reply.refuse("Lightroom repeated a versioned file name") end
            taken = self:claimedByCall(items, key)
        end
    elseif taken then
        Reply.refuse(
            "Other photos of this call already have this photo's file name, even with its photo id added,"
                .. " so it was not exported"
        )
    end
    return effective, { path = path, key = key, base = base }
end

return ExportNames
