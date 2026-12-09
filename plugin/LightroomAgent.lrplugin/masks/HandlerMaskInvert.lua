local LrApplication = import "LrApplication"
local LrUUID = import "LrUUID"

local PluginLoader = require "PluginLoader"
local AIMaskData = PluginLoader.load "masks/AIMaskData"
local AiMaskParts = PluginLoader.load "masks/AiMaskParts"
local BrushStrokes = PluginLoader.load "masks/BrushStrokes"
local GradientGeometry = PluginLoader.load "masks/GradientGeometry"
local GuardedMaskWrite = PluginLoader.load "masks/GuardedMaskWrite"
local JsonValue = PluginLoader.load "shared/JsonValue"
local Log = PluginLoader.load "shared/Log"
local MaskAddressing = PluginLoader.load "masks/MaskAddressing"
local MaskTypes = PluginLoader.load "masks/MaskTypes"
local PhotoLookup = PluginLoader.load "catalog/PhotoLookup"
local RangeMaskGeometry = PluginLoader.load "masks/RangeMaskGeometry"
local Reply = PluginLoader.load "shared/Reply"

local MaskInvertHandler = {}

local MODE_COPY = "copy"
local COPY_STEP = "Duplicate and Invert Mask"
local IN_PLACE_STEP = "Invert Mask"
local COPY_SUFFIX = " Inverted"
local MAX_COMPONENTS = 2
local STRENGTH_OF_BLEND = { [0] = 1, [1] = 0 }
local ADD_BLEND = 0
local COMPARED_FIELDS = { "MaskActive", "MaskBlendMode", "MaskValue" }

local RECORDED_SHAPES = "invert_mask writes only the shapes whose inversion Lightroom was seen to store:"
    .. " one gradient, radial gradient, brush, luminance or color range, Subject, Sky, Background,"
    .. " People part or Landscape category, or two of them where the second is an active add,"
    .. " subtract or intersect or an inactive add, each with or without its Invert check"

local function unrecordedKind(component)
    if MaskTypes.nameOf(component) ~= nil or AiMaskParts.partOf(component) ~= nil then return nil end
    if component.What == AIMaskData.KIND then return "an AI selection of a kind not recorded" end
    if BrushStrokes.isBrush(component) or GradientGeometry.shapeOf(component) ~= nil then return nil end
    local range = RangeMaskGeometry.kindOf(component)
    if range == RangeMaskGeometry.DEPTH then return "a depth range" end
    if range ~= nil then return nil end
    return "a component of kind " .. tostring(component.What)
end

local function unrecordedForm(component, position)
    local strength = STRENGTH_OF_BLEND[component.MaskBlendMode]
    if strength == nil then
        return string.format("its %s component has blend mode %s", position, tostring(component.MaskBlendMode))
    end
    if component.MaskValue ~= strength then
        return string.format("its %s component has strength %s", position, tostring(component.MaskValue))
    end
    local operation = MaskTypes.operationOf(component)
    if position == "first" and component.MaskActive == false then return "its first component is inactive" end
    if position == "first" and operation ~= MaskTypes.ADD then return "its first component " .. operation .. "s" end
    if component.MaskActive == false and component.MaskBlendMode ~= ADD_BLEND then
        return "its second component is an inactive " .. operation
    end
    return nil
end

local function unrecordedShape(components)
    if type(components) ~= "table" or #components == 0 then return "it has no components" end
    if #components > MAX_COMPONENTS then return string.format("it has %d components", #components) end
    for index, component in ipairs(components) do
        local kind = unrecordedKind(component)
        if kind ~= nil then return "it holds " .. kind end
        local form = unrecordedForm(component, index == 1 and "first" or "second")
        if form ~= nil then return form end
    end
    return nil
end

local function requireRecorded(photoId, maskId, entry)
    local problem = unrecordedShape(entry.CorrectionMasks)
    if problem == nil then return end
    Reply.refuse(string.format("%s; mask %s on photo %s is not one: %s", RECORDED_SHAPES, maskId, photoId, problem))
end

local function describeMask(entry)
    local tools = {}
    for _, component in ipairs(entry.CorrectionMasks) do
        tools[#tools + 1] = {
            id = component.MaskID,
            operation = MaskTypes.operationOf(component),
            inverted = MaskTypes.invertedOf(component),
        }
    end
    return { id = entry.CorrectionID, name = entry.CorrectionName, tools = tools }
end

local function newSyncId() return (LrUUID.generateUUID():upper():gsub("-", "")) end

local function shareSyncIds(source)
    for _, component in ipairs(source.CorrectionMasks) do
        if component.MaskSyncID == nil then component.MaskSyncID = newSyncId() end
    end
end

local function withRangeDefaults(expectedSource, source)
    if source == nil then return nil end
    local read = GuardedMaskWrite.deepClone(source)
    for index, wanted in ipairs(expectedSource.CorrectionMasks) do
        local range = type(read.CorrectionMasks) == "table" and read.CorrectionMasks[index]
        range = type(range) == "table" and range.CorrectionRangeMask
        if
            type(wanted.CorrectionRangeMask) == "table"
            and wanted.CorrectionRangeMask.Invert == nil
            and type(range) == "table"
            and range.Invert == false
        then
            range.Invert = nil
        end
    end
    return read
end

local function copyProblem(expected, expectedSource, actual)
    local copy, source
    for _, entry in ipairs(actual) do
        if entry.CorrectionID == expected.CorrectionID then copy = entry end
        if entry.CorrectionID == expectedSource.CorrectionID then source = entry end
    end
    if copy == nil or #copy.CorrectionMasks ~= #expected.CorrectionMasks then
        return "the inverted copy " .. tostring(expected.CorrectionID) .. " did not read back with its components"
    end
    local differing = {}
    for _, path in ipairs(JsonValue.differences(expectedSource, withRangeDefaults(expectedSource, source))) do
        differing[#differing + 1] = "the source mask changed at " .. path
    end
    for index, wanted in ipairs(expected.CorrectionMasks) do
        local found = copy.CorrectionMasks[index]
        local fields = {}
        for _, key in ipairs(COMPARED_FIELDS) do
            fields[#fields + 1] = key
        end
        if wanted.What == AIMaskData.KIND then
            for key in pairs(wanted) do
                if AIMaskData.isComputed(key) and key ~= "MaskSyncID" then fields[#fields + 1] = key end
            end
            fields[#fields + 1] = "ErrorReason"
        end
        for _, key in ipairs(fields) do
            if not JsonValue.equal(wanted[key], found[key]) then
                differing[#differing + 1] = string.format(
                    "tool %d %s: wrote %s, read back %s",
                    index,
                    key,
                    tostring(wanted[key]),
                    tostring(found[key])
                )
            end
        end
        if MaskTypes.invertedOf(found) ~= MaskTypes.invertedOf(wanted) or not MaskTypes.inversionsAgree(found) then
            differing[#differing + 1] = string.format(
                "tool %d inversion: wrote MaskInverted %s, read back MaskInverted %s with Flipped %s",
                index,
                tostring(wanted.MaskInverted),
                tostring(found.MaskInverted),
                tostring(found.Flipped)
            )
        end
        local shared = expectedSource.CorrectionMasks[index].MaskSyncID
        if type(found.MaskSyncID) ~= "string" or found.MaskSyncID == "" or found.MaskSyncID ~= shared then
            differing[#differing + 1] = string.format(
                "tool %d MaskSyncID: read back %s, not the source's %s",
                index,
                tostring(found.MaskSyncID),
                tostring(shared)
            )
        end
    end
    if #differing == 0 then return nil end
    table.sort(differing)
    return "the inverted copy "
        .. tostring(expected.CorrectionID)
        .. " read back otherwise: "
        .. table.concat(differing, "; ")
end

local function invertedCopyOf(source)
    local copy = GuardedMaskWrite.deepClone(source)
    copy.CorrectionID = nil
    copy.CorrectionSyncID = nil
    if type(source.CorrectionName) == "string" then copy.CorrectionName = source.CorrectionName .. COPY_SUFFIX end
    for _, component in ipairs(copy.CorrectionMasks) do
        component.MaskID = nil
    end
    MaskTypes.invertWhole(copy.CorrectionMasks)
    return copy
end

local function invertAsCopy(context, catalog, photo, photoId, maskId)
    local copy, expectedSource
    local written = GuardedMaskWrite.apply(context, catalog, photo, {
        description = COPY_STEP,
        build = function(entries)
            local _, source = MaskAddressing.mask(photo, entries, maskId)
            requireRecorded(photoId, maskId, source)
            shareSyncIds(source)
            expectedSource = GuardedMaskWrite.deepClone(source)
            copy = invertedCopyOf(source)
            entries[#entries + 1] = copy
            return entries
        end,
        readBackProblem = function(actual) return copyProblem(copy, expectedSource, actual) end,
    })
    local _, confirmed = GuardedMaskWrite.findCorrection(written.entries, copy.CorrectionID)
    return { mode = MODE_COPY, source_mask_id = maskId, mask_id = copy.CorrectionID, mask = describeMask(confirmed) }
end

local function invertInPlace(context, catalog, photo, photoId, maskId)
    local index
    local written = GuardedMaskWrite.submit(context, catalog, photo, {
        description = IN_PLACE_STEP,
        build = function(entries)
            local entry
            index, entry = MaskAddressing.mask(photo, entries, maskId)
            requireRecorded(photoId, maskId, entry)
            MaskTypes.invertWhole(entry.CorrectionMasks)
            return entries
        end,
        mismatches = function(expected, actual) return JsonValue.differences(expected, actual) end,
    })
    return { mode = "in_place", mask_id = maskId, mask = describeMask(written.entries[index]) }
end

function MaskInvertHandler.invertMask(args, context)
    local maskId = tostring(args.mask_id)
    local catalog = LrApplication.activeCatalog()
    local photo = PhotoLookup.requireOne(catalog, args.photo_ids[1])
    local photoId = tostring(photo.localIdentifier)

    local invert = args.mode == MODE_COPY and invertAsCopy or invertInPlace
    local result = invert(context, catalog, photo, photoId, maskId)

    Log.info(string.format("Inverted mask %s on photo %s (%s) -> %s", maskId, photoId, args.mode, result.mask_id))

    result.photo_id = photoId
    return result
end

return MaskInvertHandler
