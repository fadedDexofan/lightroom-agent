local PluginLoader = require "PluginLoader"
local LocalSliders = PluginLoader.load "masks/LocalSliders"
local MaskTypes = PluginLoader.load "masks/MaskTypes"
local PhotoRecord = PluginLoader.load "catalog/PhotoRecord"
local Reply = PluginLoader.load "shared/Reply"

local MaskAddressing = {}

function MaskAddressing.findMask(entries, maskId)
    for index, entry in ipairs(entries) do
        if entry.CorrectionID ~= nil and tostring(entry.CorrectionID) == tostring(maskId) then return index, entry end
    end
    return nil
end

function MaskAddressing.findTool(entries, toolId)
    for entryIndex, entry in ipairs(entries) do
        for componentIndex, component in ipairs(entry.CorrectionMasks or {}) do
            if component.MaskID ~= nil and tostring(component.MaskID) == tostring(toolId) then
                return entryIndex, componentIndex, component
            end
        end
    end
    return nil
end

local function maskIdsOf(entries)
    local ids = {}
    for _, entry in ipairs(entries) do
        if entry.CorrectionID ~= nil then ids[#ids + 1] = tostring(entry.CorrectionID) end
    end
    return ids
end

local function toolIdsOf(entries)
    local ids = {}
    for _, entry in ipairs(entries) do
        for _, component in ipairs(entry.CorrectionMasks or {}) do
            if component.MaskID ~= nil then ids[#ids + 1] = tostring(component.MaskID) end
        end
    end
    return ids
end

local MASKS = {
    field = "masks",
    one = "Mask",
    many = "Masks",
    saved = "saved masks",
    idsOf = maskIdsOf,
    find = MaskAddressing.findMask,
}
local TOOLS = {
    field = "tools",
    one = "Tool",
    many = "Tools",
    saved = "saved tools",
    idsOf = toolIdsOf,
    find = MaskAddressing.findTool,
}

local function unknownClause(kind, photo, entries, unknown)
    local saved = kind.idsOf(entries)
    return string.format(
        "%s %s %s not in the saved settings of photo %s (%s: %s)",
        #unknown == 1 and kind.one or kind.many,
        table.concat(unknown, ", "),
        #unknown == 1 and "is" or "are",
        PhotoRecord.idOf(photo),
        kind.saved,
        #saved > 0 and table.concat(saved, ", ") or "none"
    )
end

local function refuse(clauses)
    Reply.refuse(table.concat(clauses, "; ") .. "; a mask made in Develop in the last few seconds may not be saved yet")
end

function MaskAddressing.require(addresses)
    local clauses = {}
    for _, address in ipairs(addresses) do
        for _, kind in ipairs({ MASKS, TOOLS }) do
            local unknown = {}
            for _, id in ipairs(address[kind.field] or {}) do
                if kind.find(address.entries, id) == nil then unknown[#unknown + 1] = tostring(id) end
            end
            if #unknown > 0 then
                clauses[#clauses + 1] = unknownClause(kind, address.photo, address.entries, unknown)
            end
        end
    end
    if #clauses > 0 then refuse(clauses) end
end

function MaskAddressing.mask(photo, entries, maskId)
    local index, entry = MaskAddressing.findMask(entries, maskId)
    if index == nil then refuse({ unknownClause(MASKS, photo, entries, { tostring(maskId) }) }) end
    return index, entry
end

function MaskAddressing.tool(photo, entries, toolId)
    local entryIndex, componentIndex, component = MaskAddressing.findTool(entries, toolId)
    if entryIndex == nil then refuse({ unknownClause(TOOLS, photo, entries, { tostring(toolId) }) }) end
    return entryIndex, componentIndex, component
end

function MaskAddressing.newMask(name, component, adjustments)
    local entry = MaskTypes.newCorrection(name, { component })
    LocalSliders.store(entry, adjustments)
    return entry
end

function MaskAddressing.place(photo, entries, component, request)
    if request.maskId == nil then
        entries[#entries + 1] =
            MaskAddressing.newMask(request.name or component.MaskName, component, request.adjustments)
        return { entry = #entries, component = 1 }
    end
    local index, entry = MaskAddressing.mask(photo, entries, request.maskId)
    entry.CorrectionMasks[#entry.CorrectionMasks + 1] = component
    return { entry = index, component = #entry.CorrectionMasks }
end

return MaskAddressing
