local PluginLoader = require "PluginLoader"
local AIMaskData = PluginLoader.load "masks/AIMaskData"
local AiMaskParts = PluginLoader.load "masks/AiMaskParts"
local GuardedMaskWrite = PluginLoader.load "masks/GuardedMaskWrite"
local GuardedSettingsWrite = PluginLoader.load "develop/GuardedSettingsWrite"
local MaskWriteAdmission = PluginLoader.load "masks/MaskWriteAdmission"
local PhotoRecord = PluginLoader.load "catalog/PhotoRecord"
local Reply = PluginLoader.load "shared/Reply"

local PresetMasks = {}

local TEMPLATE_IDENTITY_KEY = "MaskSyncID"

local function maskLabel(index, name) return string.format('mask %d ("%s")', index, tostring(name)) end

local function requireCategories(entries)
    local unknown = {}
    for index, entry in ipairs(entries) do
        for componentIndex, component in ipairs(entry.CorrectionMasks) do
            if component.What == AIMaskData.KIND and not AiMaskParts.recognised(component) then
                unknown[#unknown + 1] = string.format(
                    "tool %d of %s (MaskSubType %s and MaskSubCategoryID %s)",
                    componentIndex,
                    maskLabel(index, entry.CorrectionName),
                    tostring(component.MaskSubType),
                    tostring(component.MaskSubCategoryID)
                )
            end
        end
    end
    if #unknown > 0 then
        Reply.refuse(
            "The source photo holds AI selections a preset does not carry: "
                .. table.concat(unknown, ", ")
                .. ". A preset carries Subject, Sky, Background, People parts and Landscape categories, which name"
                .. " what to select on any photo; an object scribble or a person instance describes a place in the"
                .. " source photo. No preset was written"
        )
    end
end

local function seedOf(component)
    local seed = {}
    for key, value in pairs(component) do
        local donorData = key == "MaskID"
            or (component.What == AIMaskData.KIND and key ~= TEMPLATE_IDENTITY_KEY and AIMaskData.isComputed(key))
        if not donorData then seed[key] = value end
    end
    return seed
end

local function seedsOf(entries)
    local seeds = {}
    for index, entry in ipairs(entries) do
        local seed = {}
        for key, value in pairs(entry) do
            if key ~= "CorrectionID" then seed[key] = value end
        end
        seed.CorrectionMasks = {}
        for componentIndex, component in ipairs(entry.CorrectionMasks) do
            seed.CorrectionMasks[componentIndex] = seedOf(component)
        end
        seeds[index] = seed
    end
    return seeds
end

local function requireFormat(problems, whose)
    if #problems > 0 then
        Reply.refuse(
            whose
                .. " masks are outside the format this tool was tested with, so nothing was written: "
                .. GuardedSettingsWrite.describeProblems(problems)
        )
    end
end

local function listed(masks)
    local labels = {}
    for index, mask in ipairs(masks) do
        labels[index] = mask.mask_id and string.format('%s ("%s")', mask.mask_id, tostring(mask.name))
            or maskLabel(index, mask.name)
    end
    return table.concat(labels, ", ")
end

function PresetMasks.capture(settings)
    local entries = settings.MaskGroupBasedCorrections or {}
    if #entries == 0 then Reply.refuse("The source photo has no masks to save") end
    requireFormat(GuardedMaskWrite.formatProblems(entries), "The source photo's")
    requireCategories(entries)
    return seedsOf(entries)
end

function PresetMasks.carried(presetSettings)
    local masks = presetSettings.MaskGroupBasedCorrections
    return type(masks) == "table" and #masks > 0
end

function PresetMasks.admit(catalog, photo, settings, presetMasks, replacement)
    requireFormat(GuardedMaskWrite.constructionProblems(presetMasks), "The preset's")
    MaskWriteAdmission.requireAdmitted(MaskWriteAdmission.status(catalog), settings.ProcessVersion, "masks")
    local replaced = {}
    for index, entry in ipairs(settings.MaskGroupBasedCorrections or {}) do
        replaced[index] = { mask_id = entry.CorrectionID, name = entry.CorrectionName }
    end
    if #replaced > 0 and replacement ~= true then
        if replacement == "temporary_copy" then
            Reply.refuse("A temporary development cannot replace inherited masks. Choose a preset without masks.")
        end
        Reply.refuse(
            string.format(
                "Photo %s holds masks %s, and this preset replaces every mask on the photo: pass replace_masks: true"
                    .. " to replace them",
                PhotoRecord.idOf(photo),
                listed(replaced)
            )
        )
    end
    return { replaced = replaced, masks = seedsOf(presetMasks) }
end

function PresetMasks.requireApplied(catalog, photo, masks)
    local _, problems = GuardedMaskWrite.readBack(
        catalog,
        photo,
        function(actual) return GuardedMaskWrite.constructionMismatches(masks, actual) end
    )
    if #problems > 0 then
        error(
            string.format(
                "Lightroom's masks on photo %s after the preset differ from the preset's, and nothing was restored: %s;"
                    .. " check the photo's masks in Develop before writing to it",
                PhotoRecord.idOf(photo),
                GuardedSettingsWrite.describeProblems(problems)
            ),
            0
        )
    end
end

function PresetMasks.replacedText(replaced, confirmed)
    if #replaced == 0 then return nil end
    return (confirmed and "the preset replaced the photo's masks " or "the preset may have replaced the photo's masks ")
        .. listed(replaced)
end

return PresetMasks
