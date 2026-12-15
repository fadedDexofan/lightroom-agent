local LrApplication = import "LrApplication"
local LrDate = import "LrDate"
local LrDevelopController = import "LrDevelopController"
local LrFileUtils = import "LrFileUtils"
local LrPathUtils = import "LrPathUtils"
local LrStringUtils = import "LrStringUtils"
local LrTasks = import "LrTasks"

local PluginLoader = require "PluginLoader"
local AIMaskData = PluginLoader.load "masks/AIMaskData"
local CatalogWrite = PluginLoader.load "catalog/CatalogWrite"
local Contract = PluginLoader.load "Contract"
local PathForms = PluginLoader.load "shared/PathForms"
local PhotoBatch = PluginLoader.load "catalog/PhotoBatch"
local PhotoLookup = PluginLoader.load "catalog/PhotoLookup"
local PhotoRecord = PluginLoader.load "catalog/PhotoRecord"
local ProfileChoice = PluginLoader.load "profiles/ProfileChoice"
local ProfileLook = PluginLoader.load "profiles/ProfileLook"
local SettingsPaste = PluginLoader.load "develop/SettingsPaste"
local DevelopBatch = PluginLoader.load "develop/DevelopBatch"
local DevelopCurves = PluginLoader.load "develop/DevelopCurves"
local DevelopReadBack = PluginLoader.load "develop/DevelopReadBack"
local DevelopSession = PluginLoader.load "develop/DevelopSession"
local AIMaskCompute = PluginLoader.load "masks/AIMaskCompute"
local GuardedMaskWrite = PluginLoader.load "masks/GuardedMaskWrite"
local HandlerEnhance = PluginLoader.load "develop/HandlerEnhance"
local HandlerSnapshots = PluginLoader.load "develop/HandlerSnapshots"
local ImageFrame = PluginLoader.load "develop/ImageFrame"
local LensProfile = PluginLoader.load "develop/LensProfile"
local Log = PluginLoader.load "shared/Log"
local MaskWriteAdmission = PluginLoader.load "masks/MaskWriteAdmission"
local Paging = PluginLoader.load "catalog/Paging"
local PresetMasks = PluginLoader.load "masks/PresetMasks"
local JSON = PluginLoader.load "shared/JSON"
local JsonValue = PluginLoader.load "shared/JsonValue"
local Reply = PluginLoader.load "shared/Reply"
local SettingsChanges = PluginLoader.load "develop/SettingsChanges"
local UprightMode = PluginLoader.load "develop/UprightMode"
local WhiteBalance = PluginLoader.load "develop/WhiteBalance"

local DevelopHandler = {}

local SETTINGS_BATCH_SECONDS = Contract.SETTINGS_BATCH_SECONDS

local function lensReserve(written) return LensProfile.mayResolve(written) and SETTINGS_BATCH_SECONDS.lensProfile or 0 end

local function settingsReserve(mode, rest)
    local lens = lensReserve(rest)
    if not mode then return SETTINGS_BATCH_SECONDS.oneGate + lens end
    return (next(rest) and SETTINGS_BATCH_SECONDS.threeGates or SETTINGS_BATCH_SECONDS.twoGates) + lens
end

local function maskReserve(gates, computesAIMasks)
    return gates * CatalogWrite.WAIT_SECONDS + (computesAIMasks and Contract.AI_MASK_COMPUTE_WAIT_SECONDS or 0)
end

local STYLE_KEYS = {}
for _, key in ipairs(Contract.DEVELOP_KEYS) do
    if key.style then STYLE_KEYS[key.name] = true end
end

local function callPresetMethod(preset, methodName)
    local method = preset and preset[methodName]
    if type(method) ~= "function" then return nil end
    local ok, value = pcall(method, preset)
    if not ok then return nil end
    return value
end

local function presetEntry(preset, folder, scope)
    return {
        preset = preset,
        name = callPresetMethod(preset, "getName"),
        folder = folder,
        scope = scope,
        uuid = callPresetMethod(preset, "getUuid"),
        file = callPresetMethod(preset, "getFile"),
    }
end

local function allDevelopPresetEntries()
    local entries = {}
    for _, folder in ipairs(LrApplication.developPresetFolders()) do
        for _, preset in ipairs(folder:getDevelopPresets()) do
            table.insert(entries, presetEntry(preset, folder:getName(), "lightroom"))
        end
    end

    for _, preset in ipairs(LrApplication.getDevelopPresetsForPlugin(_PLUGIN) or {}) do
        table.insert(entries, presetEntry(preset, "Plugin Develop Presets", "plugin"))
    end

    return entries
end

local function presetSummary(entry)
    return {
        name = entry.name,
        folder = entry.folder,
        scope = entry.scope,
        uuid = entry.uuid,
        file = entry.file,
    }
end

local function sharesOneUuid(matches)
    local uuid = matches[1].uuid
    if uuid == nil then return false end
    for index = 2, #matches do
        if matches[index].uuid ~= uuid then return false end
    end
    return true
end

local function findPreset(args)
    local matches = {}
    for _, entry in ipairs(allDevelopPresetEntries()) do
        local uuidMatches = args.preset_uuid == nil or entry.uuid == args.preset_uuid
        local nameMatches = args.preset_name == nil or entry.name == args.preset_name
        local folderMatches = args.preset_folder == nil or entry.folder == args.preset_folder
        local scopeMatches = args.preset_scope == nil or entry.scope == args.preset_scope
        if uuidMatches and nameMatches and folderMatches and scopeMatches then table.insert(matches, entry) end
    end
    if #matches == 0 then Reply.refuse("Preset not found") end
    if #matches > 1 and args.preset_uuid == nil and not sharesOneUuid(matches) then
        Reply.refuse("Preset selector is ambiguous; provide preset_uuid or preset_folder")
    end
    return matches[1]
end

local REPLY_MAX_ENTRIES = 2000

local function cloneSerializable(value, depth, seen, maxEntries)
    local valueType = type(value)
    if valueType == "number" or valueType == "string" or valueType == "boolean" then return value, true end
    if valueType ~= "table" or depth >= 8 or seen[value] then return nil, false end

    seen[value] = true
    local out = {}
    local count = 0
    for key, item in pairs(value) do
        if type(key) ~= "string" and type(key) ~= "number" then
            seen[value] = nil
            return nil, false
        end
        count = count + 1
        if maxEntries and count > maxEntries then
            seen[value] = nil
            return nil, false
        end
        local cloned, supported = cloneSerializable(item, depth + 1, seen, maxEntries)
        if not supported then
            seen[value] = nil
            return nil, false
        end
        out[key] = cloned
    end
    seen[value] = nil
    return out, true
end

local function serializableSettings(settings, maxEntries)
    local normalized, supported = cloneSerializable(settings, 0, {}, maxEntries)
    if not supported then Reply.refuse("Preset settings contain unsupported nested values") end
    return normalized
end

local function normalizedPresetSettings(preset, maxEntries)
    local settings = callPresetMethod(preset, "getSetting")
    if type(settings) ~= "table" then Reply.refuse("Preset settings are unavailable") end
    return serializableSettings(settings, maxEntries)
end

local VOLATILE_SETTING_KEYS = {
    CorrectionID = true,
    MaskID = true,
}

local function withoutVolatileIds(value)
    if type(value) ~= "table" then return value end
    local out = {}
    for key, item in pairs(value) do
        if not VOLATILE_SETTING_KEYS[key] then out[key] = withoutVolatileIds(item) end
    end
    return out
end

local function comparable(key, value)
    if key == "MaskGroupBasedCorrections" then value = GuardedMaskWrite.withoutOwned(value) end
    return withoutVolatileIds(value)
end

local ASCII_PUNCTUATION = "!\"#$%&'()*+,-./:;<=>?@[\\]^_`{|}~"

local function isPunctuationOnly(token)
    for index = 1, #token do
        if not ASCII_PUNCTUATION:find(token:sub(index, index), 1, true) then return false end
    end
    return true
end

local function queryTokens(query)
    local tokens = {}
    for token in LrStringUtils.lower(query):gmatch("%S+") do
        if not isPunctuationOnly(token) then tokens[#tokens + 1] = token end
    end
    if #tokens == 0 then
        Reply.refuse(
            "The query "
                .. string.format("%q", query)
                .. " has no word to search: it holds only ASCII punctuation"
                .. " and spaces; leave query out to list every preset"
        )
    end
    return tokens
end

local function presetMatches(entry, tokens)
    local text = LrStringUtils.lower(tostring(entry.folder or "") .. " " .. (entry.name or ""))
    for _, token in ipairs(tokens) do
        if not text:find(token, 1, true) then return false end
    end
    return true
end

function DevelopHandler.listDevelopPresets(args)
    local tokens = args.query and queryTokens(args.query)
    local window = Paging.window(args)
    local count = 0
    local out = {}
    for _, entry in ipairs(allDevelopPresetEntries()) do
        if (not args.folder or entry.folder == args.folder) and (not tokens or presetMatches(entry, tokens)) then
            count = count + 1
            if window:holds(count) then
                table.insert(out, {
                    name = entry.name,
                    folder = entry.folder,
                    scope = entry.scope,
                    uuid = entry.uuid,
                })
            end
        end
    end
    local page = window:over(count)

    Log.info(string.format("Listed %d develop presets", #out))

    return {
        presets = out,
        count = page.count,
        has_more = page.has_more,
    }
end

function DevelopHandler.getDevelopPreset(args)
    local entry = findPreset(args)
    local settings = normalizedPresetSettings(entry.preset, REPLY_MAX_ENTRIES)
    local result = presetSummary(entry)
    result.settings = settings
    result.setting_count = #JsonValue.sortedKeys(settings)
    return result
end

function DevelopHandler.compareDevelopPresets(args)
    local base = findPreset(args.base)
    local candidate = findPreset(args.candidate)
    local baseSettings = normalizedPresetSettings(base.preset, REPLY_MAX_ENTRIES)
    local candidateSettings = normalizedPresetSettings(candidate.preset, REPLY_MAX_ENTRIES)
    local keys = {}
    for key, _ in pairs(baseSettings) do
        keys[key] = true
    end
    for key, _ in pairs(candidateSettings) do
        keys[key] = true
    end

    local keyList = {}
    for key, _ in pairs(keys) do
        table.insert(keyList, key)
    end
    table.sort(keyList)

    local changes = {}
    for _, key in ipairs(keyList) do
        local before = comparable(key, baseSettings[key])
        local after = comparable(key, candidateSettings[key])
        if not JsonValue.equal(before, after) then
            local change = {
                key = key,
                before_present = baseSettings[key] ~= nil,
                after_present = candidateSettings[key] ~= nil,
            }
            if before ~= nil then change.before = before end
            if after ~= nil then change.after = after end
            table.insert(changes, change)
        end
    end

    return {
        base = presetSummary(base),
        candidate = presetSummary(candidate),
        changes = changes,
        changed_count = #changes,
    }
end

local function settingsOfSource(args)
    local catalog = LrApplication.activeCatalog()
    local photo = PhotoLookup.requireOne(catalog, args.photo_ids[1])
    local keys = args.settings or {}
    local sourceSettings = DevelopReadBack.readIn(catalog, photo):require(keys)
    UprightMode.refuseWithoutGuides(sourceSettings, keys, ": leave " .. UprightMode.KEY .. " out")

    local captured = {}
    for _, key in ipairs(keys) do
        local value = DevelopCurves.read(sourceSettings, key)
        if value == nil then Reply.refuse("Source photo has no develop setting: " .. key) end
        captured[key] = value
    end
    local mode = WhiteBalance.takeMode(captured)
    if mode then captured.WhiteBalance = mode end
    if args.masks then captured.MaskGroupBasedCorrections = PresetMasks.capture(sourceSettings) end
    return captured
end

function DevelopHandler.createDevelopPreset(args, context)
    for _, entry in ipairs(allDevelopPresetEntries()) do
        if entry.scope == "plugin" and entry.name == args.preset_name then
            Reply.refuse("Plugin preset already exists; use a versioned preset_name")
        end
    end

    if args.values then WhiteBalance.derivedMode(args.values) end
    local requested = args.values and DevelopReadBack.withLabel(args.values, args.values) or settingsOfSource(args)
    local presetSettings = DevelopCurves.forWrite(requested)
    serializableSettings(presetSettings)

    local preset = CatalogWrite.invoke(
        context,
        "the plugin preset " .. args.preset_name,
        LrApplication.addDevelopPresetForPlugin,
        _PLUGIN,
        args.preset_name,
        presetSettings
    )
    if not preset then error("Lightroom did not create the plugin preset") end
    local saved = normalizedPresetSettings(preset)
    local unconfirmed = {}
    for _, key in ipairs(JsonValue.sortedKeys(requested)) do
        local value = DevelopCurves.read(saved, key)
        if value == nil or SettingsChanges.adjusted(key, requested[key], value) then
            unconfirmed[#unconfirmed + 1] = key
        end
    end
    if #unconfirmed > 0 then
        Reply.refuse("Lightroom did not confirm the preset settings: " .. table.concat(unconfirmed, ", "))
    end
    local entry = presetEntry(preset, "Plugin Develop Presets", "plugin")
    local result = presetSummary(entry)
    result.visible_in_develop = false
    result.message = "Created plugin-managed Develop preset checkpoint"
    Log.info("Created plugin preset " .. args.preset_name)
    return result
end

local function requireLeafFilename(filename)
    if filename == "." or filename == ".." or LrPathUtils.leafName(filename) ~= filename then
        Reply.refuse("filename must be a leaf filename without path separators")
    end
end

function DevelopHandler.exportDevelopPreset(args, context)
    local entry = findPreset(args)
    local source = entry.file
    if type(source) ~= "string" or source == "" or LrFileUtils.exists(source) ~= "file" then
        Reply.refuse("Preset has no exportable backing file")
    end

    local sourceExtension = LrPathUtils.extension(source)
    if type(sourceExtension) ~= "string" or sourceExtension == "" then
        Reply.refuse("Preset backing file has no extension")
    end
    local filename = args.filename or LrPathUtils.leafName(source)
    requireLeafFilename(filename)
    local requestedExtension = LrPathUtils.extension(filename)
    if requestedExtension == "" then
        filename = filename .. "." .. sourceExtension
    elseif requestedExtension:lower() ~= sourceExtension:lower() then
        Reply.refuse("filename extension must match preset backing file: ." .. sourceExtension)
    end

    local destinationDir = PathForms.absolute(args.destination_dir, "destination_dir")
    CatalogWrite.createFolder(context, destinationDir)
    if LrFileUtils.exists(destinationDir) ~= "directory" then Reply.refuse("destination_dir is not a directory") end

    local destination = LrPathUtils.child(destinationDir, filename)
    if LrFileUtils.exists(destination) then Reply.refuse("destination preset already exists; choose a new filename") end
    CatalogWrite.copyFile(context, source, destination)

    local result = presetSummary(entry)
    result.destination = destination
    result.message = "Exported Develop preset without overwriting existing files"
    Log.info(string.format("Exported preset %s to %s", tostring(entry.name), destination))
    return result
end

local containsAIMasks = AIMaskData.containsAIMasks
local withoutComputedAIMaskData = AIMaskData.withoutComputedData

local PRESET_AI_MASKS = "the preset's AI masks"

local APPLY_PRESET = "Apply Develop Preset"

local function applyPreset(context, catalog, selectedPreset, photo, reserved, admit, stage)
    local held, admitted, lens
    CatalogWrite.run(context, catalog, APPLY_PRESET, function()
        stage.entered = true
        local reading = DevelopReadBack.read(photo)
        local settings = reading.settings
        local current = normalizedPresetSettings(selectedPreset.preset)
        if not JsonValue.equal(withoutVolatileIds(current), withoutVolatileIds(reserved)) then
            Reply.refuse(
                string.format(
                    "Preset %s changed while photo %s waited for the catalog, so nothing was applied to it; call again",
                    tostring(selectedPreset.name),
                    PhotoRecord.idOf(photo)
                )
            )
        end
        held = settings.MaskGroupBasedCorrections or {}
        if admit then
            admitted = admit(photo, settings, current.MaskGroupBasedCorrections)
            stage.admitted(admitted)
        end
        lens = select(2, LensProfile.planWrite(current, function() return reading end))
        stage.sent = true
        if selectedPreset.scope == "plugin" then
            CatalogWrite.call(context, photo, "applyDevelopPreset", selectedPreset.preset, _PLUGIN)
        else
            CatalogWrite.call(context, photo, "applyDevelopPreset", selectedPreset.preset)
        end
    end)
    return held, admitted, lens
end

local DRY_RUN = Contract.DRY_RUN_LIMITS

local function isCharacterStart(byte) return byte < 0x80 or byte >= 0xC0 end

local function characterCount(text)
    local count = 0
    for position = 1, #text do
        if isCharacterStart(text:byte(position)) then count = count + 1 end
    end
    return count
end

local function characterPrefix(text, characters)
    local count = 0
    for position = 1, #text do
        if isCharacterStart(text:byte(position)) then
            if count == characters then return text:sub(1, position - 1) end
            count = count + 1
        end
    end
    return text
end

local function previewValue(value)
    if type(value) == "table" then
        local count = 0
        for _ in pairs(value) do
            count = count + 1
        end
        return { type = "table", entries = count }
    end
    if type(value) == "string" then
        local length = characterCount(value)
        if length > DRY_RUN.string_characters then
            return { type = "string", length = length, prefix = characterPrefix(value, DRY_RUN.string_characters) }
        end
    end
    return value
end

local function previewPlan(settings, masks, mode)
    local planned = {}
    for key, value in pairs(settings) do
        planned[key] = value
    end
    if mode then planned.WhiteBalance = mode end
    if masks then planned.MaskGroupBasedCorrections = masks end
    return {
        keys = JsonValue.sortedKeys(planned),
        values = DevelopReadBack.fromValues(planned),
        masks = masks ~= nil,
        mode = mode,
    }
end

local function appendedBytes(list, item) return #JSON:encode(item) + (#list > 0 and 1 or 0) end

local function listing(result)
    local used = result.profiles_left and #"[]" or 0
    local balances, groups = {}, {}
    return function(photoId, target)
        local row = target.profileLeft and { photo_id = photoId, reason = target.profileLeft }
        local balance = target.whiteBalance
        local groupKey = balance and balance.disposition .. (balance.reason or "")
        local group = groupKey and groups[groupKey]
        local opened = balance
            and not group
            and { disposition = balance.disposition, reason = balance.reason, photo_ids = { photoId } }
        local bytes = row and appendedBytes(result.profiles_left, row) or 0
        local unavailable = target.unavailable
        if unavailable then
            bytes = bytes + appendedBytes(result.unavailable or {}, unavailable) + (result.unavailable and 0 or #"[]")
        end
        if group then bytes = bytes + appendedBytes(group.photo_ids, photoId) end
        if opened then bytes = bytes + appendedBytes(balances, opened) + (#balances == 0 and #"[]" or 0) end
        if used + bytes > DRY_RUN.listed_bytes then return false end
        used = used + bytes
        if unavailable then
            result.unavailable = result.unavailable or {}
            result.unavailable[#result.unavailable + 1] = unavailable
        end
        if row then result.profiles_left[#result.profiles_left + 1] = row end
        if group then group.photo_ids[#group.photo_ids + 1] = photoId end
        if opened then
            groups[groupKey] = opened
            balances[#balances + 1] = opened
            result.white_balance = balances
        end
        return true
    end
end

local function previewDevelopSettings(context, catalog, entries, resolved, targetOf, lists, declaredPresetOnly)
    local result = {
        dry_run = true,
        targets = 0,
        changed_targets = 0,
        missing = {},
        missing_count = 0,
        missing_indices = {},
        missing_truncated = false,
        details = {},
        detail_limit = DRY_RUN.detail_targets,
        detail_truncated = false,
        setting_totals = {},
        profiles_left = lists.profiles_left,
    }
    if declaredPresetOnly then
        result.preview_scope = "readable_declared_preset_settings"
        result.unknown_current_totals = {}
        result.unknown_effects = { "SDK-generated values, including GrainSeed", "Preset bookkeeping" }
    end
    local remaining, list = {}, listing(result)
    local detailBytes, missingBytes = 0, 0
    local function countTarget(entry, reading, target)
        local current = reading.settings
        local plan = target.plan
        result.targets = result.targets + 1
        local function previewRead(settings, key)
            local value = settings[key]
            if key == "MaskGroupBasedCorrections" then
                if plan.masks and value == nil then return {} end
                value = withoutComputedAIMaskData({ MaskGroupBasedCorrections = value }).MaskGroupBasedCorrections
            end
            return comparable(key, value)
        end
        local comparison = SettingsChanges.compare(reading, plan.values, { scope = plan.keys, values = previewRead })
        local changes = {}
        for _, change in ipairs(comparison.changes) do
            changes[change.key] = true
        end
        local detail = { id = tostring(entry.id), changes = {} }
        if plan.mode then detail.derived_on_write = { "Temperature", "Tint" } end
        local changed = plan.mode ~= nil or target.whiteBalance ~= nil and target.whiteBalance.disposition == "pasted"
        for _, key in ipairs(plan.keys) do
            if declaredPresetOnly and reading:state(key) ~= "settled" then
                result.unknown_current_totals[key] = (result.unknown_current_totals[key] or 0) + 1
            elseif changes[key] then
                changed = true
                result.setting_totals[key] = (result.setting_totals[key] or 0) + 1
                detail.changes[#detail.changes + 1] = {
                    key = key,
                    before_present = current[key] ~= nil,
                    after_present = plan.values:state(key) == "settled",
                    before = previewValue(previewRead(current, key)),
                    after = previewValue(previewRead(plan.values.settings, key)),
                }
            end
        end
        if target.change then
            changed = true
            result.setting_totals[target.change.key] = (result.setting_totals[target.change.key] or 0) + 1
            detail.changes[#detail.changes + 1] = target.change
        end
        if changed then result.changed_targets = result.changed_targets + 1 end
        local bytes = #result.details < DRY_RUN.detail_targets and #JSON:encode(detail)
        if bytes and detailBytes + bytes <= DRY_RUN.detail_bytes then
            result.details[#result.details + 1] = detail
            detailBytes = detailBytes + bytes
        else
            result.detail_truncated = true
        end
    end
    for index, entry in ipairs(resolved) do
        if not entry.photo then
            result.missing_count = result.missing_count + 1
            result.missing_indices[#result.missing_indices + 1] = index
            local id = tostring(entry.id)
            local bytes = #JSON:encode(id)
            if not result.missing_truncated and missingBytes + bytes <= DRY_RUN.missing_bytes then
                result.missing[#result.missing + 1] = id
                missingBytes = missingBytes + bytes
            else
                result.missing_truncated = true
            end
        end
    end
    for _, entry in ipairs(entries) do
        local reading = DevelopReadBack.readIn(catalog, entry.photo)
        local target = targetOf(entry.photo, reading)
        local names = DevelopReadBack.unavailableNames(reading, target.scope or target.plan.keys)
        local photoId = PhotoRecord.idOf(entry.photo)
        target.unavailable = #names > 0 and { photo_id = photoId, keys = names } or nil
        if list(photoId, target) then
            countTarget(entry, reading, target)
        else
            remaining[#remaining + 1] = entry.id
        end
    end
    while #result.details > 0 and #JSON:encode(result) > DRY_RUN.data_bytes do
        table.remove(result.details)
        result.detail_truncated = true
    end
    while #result.missing > 0 and #JSON:encode(result) > DRY_RUN.data_bytes do
        table.remove(result.missing)
        result.missing_truncated = true
    end
    if result.unavailable then
        context:warn("Unavailable settings were not compared. See unavailable for each photo.")
    end
    return result, remaining
end

function DevelopHandler.resolvePreset(args)
    local selected = findPreset(args)
    return selected, normalizedPresetSettings(selected.preset)
end

local function presetOperation(context, catalog, selectedPreset, presetSettings, replaceMasks, sourcePhotoId)
    local aiPreset = containsAIMasks(presetSettings)
    local replacesMasks = selectedPreset.scope == "plugin" and PresetMasks.carried(presetSettings)
    local computes = aiPreset or replacesMasks
    local admit = replacesMasks
        and function(photo, settings, presetMasks)
            return PresetMasks.admit(catalog, photo, settings, presetMasks, replaceMasks)
        end

    local function settle(photo, held, admitted, entry)
        if admitted then
            PresetMasks.requireApplied(catalog, photo, admitted.masks)
            entry.replaced = PresetMasks.replacedText(admitted.replaced, true)
        end
        if not computes then return end
        local baseline = DevelopReadBack.readIn(catalog, photo)
        local computed, notComputed = LrTasks.pcall(
            AIMaskCompute.run,
            context,
            catalog,
            photo,
            { subject = PRESET_AI_MASKS, before = held, replaces = replacesMasks, baseline = baseline }
        )
        if not computed then
            error(Reply.messageOf(notComputed) .. "; check the photo's AI masks in Develop before writing to it", 0)
        end
    end

    local function applyOne(photo)
        local before = DevelopReadBack.readIn(catalog, photo)
        local stage, replaced = {}, nil
        local warningPhotoId = sourcePhotoId or PhotoRecord.idOf(photo)
        local written = DevelopReadBack.attempt(context, photo, presetSettings, before, function(entry)
            stage.admitted = function(admitted)
                replaced = admitted.replaced
                entry.replaced = PresetMasks.replacedText(admitted.replaced, false)
            end
            local held, admitted, lens =
                applyPreset(context, catalog, selectedPreset, photo, presetSettings, admit, stage)
            local resolution = LensProfile.resolve(context, catalog, photo, lens, APPLY_PRESET)
            entry.warningOf = function(reading)
                return LensProfile.warning(presetSettings, reading, warningPhotoId, resolution)
            end
            settle(photo, held, admitted, entry)
        end)
        if written.error and stage.entered and not stage.sent then error(written.error, 0) end
        return { written = written, replaced = replaced }
    end

    local preflight = admit
        and function(photo)
            admit(photo, DevelopReadBack.readIn(catalog, photo).settings, presetSettings.MaskGroupBasedCorrections)
        end
    local reserve = SETTINGS_BATCH_SECONDS.oneGate
        + maskReserve(computes and 1 or 0, computes)
        + lensReserve(presetSettings)
    return {
        apply = applyOne,
        reserve = reserve,
        ai = aiPreset,
        preflight = preflight,
    }
end

function DevelopHandler.applyDevelopPreset(args, context)
    local selectedPreset, presetSettings = DevelopHandler.resolvePreset(args)
    local catalog = LrApplication.activeCatalog()
    if args.dry_run then
        local entries, _, resolved = PhotoLookup.resolveDistinct(catalog, args.photo_ids)
        local target = { plan = previewPlan(presetSettings) }
        local preview, remaining = previewDevelopSettings(
            context,
            catalog,
            entries,
            resolved,
            function() return target end,
            {},
            true
        )
        if #remaining > 0 then return Reply.parts({ data = preview, remaining = remaining }) end
        return preview
    end
    local operation = presetOperation(context, catalog, selectedPreset, presetSettings, args.replace_masks)
    local batch = PhotoBatch.run(context, catalog, {
        inputs = args.photo_ids,
        reserveSeconds = operation.reserve,
        progress = "Applying develop preset",
        each = operation.apply,
        confirm = DevelopReadBack.confirm(context, catalog),
    })
    local applied = #batch.results
    local aiUpdated = operation.ai and applied or 0
    Log.info(
        string.format(
            "Applied preset %s to %d photos (AI masks recomputed: %d)",
            selectedPreset.name,
            applied,
            aiUpdated
        )
    )
    return PhotoBatch.reply(batch, function(results)
        local replacedMasks = {}
        for _, result in ipairs(results) do
            if result.replaced and #result.replaced > 0 then
                replacedMasks[#replacedMasks + 1] =
                    { photo_id = PhotoRecord.idOf(result.written.photo), masks = result.replaced }
            end
        end
        return {
            applied = applied,
            preset = selectedPreset.name,
            folder = selectedPreset.folder,
            scope = selectedPreset.scope,
            uuid = selectedPreset.uuid,
            ai_updated = aiUpdated,
            replaced_masks = #replacedMasks > 0 and replacedMasks or nil,
        }
    end)
end

function DevelopHandler.profileChoices(args)
    local catalog = LrApplication.activeCatalog()
    local photo = PhotoLookup.requireOne(catalog, args.photo_ids[1])
    local facts
    catalog:withReadAccessDo(function() facts = ProfileChoice.photoOf(photo, DevelopReadBack.read(photo).settings) end)
    return ProfileChoice.choices(args.profiles, facts)
end

local function profilePhoto(context, catalog, photo, args)
    local before, chosen
    local amount = args.amount and args.amount / 100
    CatalogWrite.developSettings(
        context,
        catalog,
        photo,
        args.candidates and "Set Profile" or "Set Profile Amount",
        function()
            before = DevelopReadBack.read(photo)
            if args.candidates then
                chosen = ProfileChoice.pick(args.candidates, args.bases, ProfileChoice.photoOf(photo, before.settings))
                return chosen.settings
            end
            return { Look = ProfileLook.withAmount(ProfileLook.requireAmountTarget(before.settings), amount) }
        end
    )
    local after = DevelopReadBack.readAfterWrite(context, catalog, photo)
    if chosen then
        ProfileLook.requireNamed(before, after, chosen.settings)
    else
        ProfileLook.requireAmount(before, after, amount)
    end
    local removal = SettingsChanges.removed(before, after, PhotoRecord.idOf(photo))
    SettingsChanges.warn(context, SettingsChanges.availability(before, after), PhotoRecord.idOf(photo))
    local answer = ProfileLook.answer(after.settings)
    answer.removed = removal and removal.keys
    return answer, removal
end

function DevelopHandler.setProfile(args, context)
    local catalog = LrApplication.activeCatalog()
    local removals = {}
    local batch = PhotoBatch.run(context, catalog, {
        inputs = args.photo_ids,
        progress = "Setting profiles",
        reserveSeconds = SETTINGS_BATCH_SECONDS.oneGate + DevelopReadBack.WRITE_SETTLE_SECONDS,
        each = function(photo)
            local answer, removal = profilePhoto(context, catalog, photo, args)
            removals[#removals + 1] = removal
            return answer
        end,
    })
    SettingsChanges.warnRemoved(context, removals)
    return PhotoBatch.reply(batch, function(results) return { results = results } end)
end

local function copyMasks(context, catalog, photo, masks, aiMasks, requested)
    local write = { description = "Copy Develop Settings", build = function() return masks end }
    if not aiMasks then return GuardedMaskWrite.apply(context, catalog, photo, write).previous end
    write.subject = "the copied AI masks"
    write.replaces = true
    write.ownKeys = requested
    local computed = AIMaskCompute.run(context, catalog, photo, write)
    return computed.previous, computed.refresh
end

local function replaceMasks(context, catalog, photo, target, masks, aiMasks, processVersion, requested)
    if processVersion ~= nil and processVersion ~= target.processVersion then
        GuardedMaskWrite.precheck(catalog, photo, masks, processVersion)
        CatalogWrite.developSettings(
            context,
            catalog,
            photo,
            "Set Process Version " .. tostring(processVersion),
            function() return { ProcessVersion = processVersion } end
        )
    end
    return copyMasks(context, catalog, photo, masks, aiMasks, requested)
end

local function identitiesOf(catalog, photos)
    local raw = catalog:batchGetRawMetadata(photos, { "fileFormat" }) or {}
    local formatted = catalog:batchGetFormattedMetadata(photos, { "cameraMake", "cameraModel", "lens" }) or {}
    return function(photo, settings)
        local facts = formatted[photo] or {}
        return {
            kind = (raw[photo] or {}).fileFormat,
            camera = ProfileLook.camera(facts.cameraMake, facts.cameraModel),
            lens = PhotoRecord.nonEmptyText(facts.lens),
            settings = settings,
        }
    end
end

local function copyKeys(context, catalog, photo, settings, payload, masks, aiMasks, inGate)
    local existing = settings.MaskGroupBasedCorrections
    local target = {
        processVersion = settings.ProcessVersion,
        maskCount = type(existing) == "table" and #existing or 0,
    }
    local previous, refreshed
    if masks and (#masks > 0 or target.maskCount > 0) then
        local masked
        masked, previous, refreshed = LrTasks.pcall(
            replaceMasks,
            context,
            catalog,
            photo,
            target,
            masks,
            aiMasks,
            payload.rest.ProcessVersion,
            payload.requested
        )
        if not masked then error("the masks could not be copied: " .. Reply.messageOf(previous), 0) end
    end
    local compare = payload.mode and WhiteBalance.writeMode(context, catalog, photo, payload.mode)
    local refusal, lens, resolution
    if next(payload.rest) then
        CatalogWrite.developSettings(context, catalog, photo, "Copy Develop Settings", function()
            local reading, written
            local function readingOf()
                reading = reading or DevelopReadBack.read(photo)
                return reading
            end
            refusal, written = inGate(readingOf)
            if written then
                written, lens = LensProfile.planWrite(written, readingOf)
            end
            return written
        end)
        resolution = LensProfile.resolve(context, catalog, photo, lens, "Copy Develop Settings")
    end
    return masks and #masks == 0 and previous and #previous > 0 and #previous or nil,
        refreshed or { changes = {} },
        refusal,
        compare,
        resolution
end

local function masksOf(settings)
    local masks = settings.MaskGroupBasedCorrections
    return type(masks) == "table" and masks or {}
end

local FULL_COPY_SKIPS = { orientation = true, FilterList = true, MaskGroupBasedCorrections = true }

local LENS_IDENTITY = LensProfile.IDENTITY

local function derivedByCopy(written, resulting, key, resolution)
    return LensProfile.derivedBy(written, key, resolution) or UprightMode.isDerived(key, resulting)
end

local function copiedSettings(sourceSettings, names, skip)
    local copied, absent = {}, {}
    if names then
        local named = {}
        for _, key in ipairs(names) do
            named[key] = true
            if key ~= Contract.PROFILE_UNIT and not skip(key) then
                copied[key] = DevelopCurves.read(sourceSettings, key)
                if copied[key] == nil then absent[#absent + 1] = key end
            end
        end
        copied = DevelopReadBack.withLabel(copied, named)
    else
        for key, value in pairs(sourceSettings) do
            if
                not FULL_COPY_SKIPS[key]
                and not UprightMode.isTransform(key)
                and not ProfileLook.inFamily(key)
                and not skip(key)
            then
                copied[key] = value
            end
        end
    end
    return copied, absent
end

local function copyPayload(sourceSettings, names, masks, skip)
    local rest, absent = copiedSettings(sourceSettings, names, skip)
    local mode = WhiteBalance.takeMode(rest)
    local requested = DevelopReadBack.writtenKeys(DevelopCurves.forWrite(rest))
    if mode then
        for _, key in ipairs(WhiteBalance.KEYS) do
            requested[key] = true
        end
    end
    if masks then requested.MaskGroupBasedCorrections = true end
    return {
        rest = rest,
        mode = mode,
        absent = absent,
        requested = requested,
        empty = not mode and masks == nil and next(rest) == nil,
    }
end

local function maskRefusal(catalog, photo, settings, masks, processVersion)
    if not masks or (#masks == 0 and #masksOf(settings) == 0) then return nil end
    local admitted, problem =
        LrTasks.pcall(GuardedMaskWrite.precheck, catalog, photo, masks, processVersion or settings.ProcessVersion)
    if admitted then return nil end
    return "the masks could not be copied: " .. Reply.messageOf(problem)
end

local function absentText(keys, photoIds)
    return "the source has no "
        .. table.concat(keys, ", ")
        .. ", so it was not copied"
        .. (photoIds and " to photo " .. table.concat(photoIds, ", ") or "")
end

local function absentProblemOf(whole, withoutBalance, ordinaryIds, allOrdinary)
    if allOrdinary then return #whole.absent > 0 and absentText(whole.absent) or nil end
    local problems, family = {}, {}
    for _, key in ipairs(whole.absent) do
        if WhiteBalance.inFamily(key) then family[#family + 1] = key end
    end
    if #withoutBalance.absent > 0 then problems[#problems + 1] = absentText(withoutBalance.absent) end
    if #family > 0 and #ordinaryIds > 0 then problems[#problems + 1] = absentText(family, ordinaryIds) end
    return #problems > 0 and table.concat(problems, "; ") or nil
end

local function leftRows(results, unit)
    local rows = {}
    for _, result in ipairs(results) do
        local reason = result.left and result.left[unit]
        if reason then rows[#rows + 1] = { photo_id = result.photo_id, reason = reason } end
    end
    return rows
end

local COPY_UNITS = { ProfileLook.UNIT, WhiteBalance.UNIT }

function DevelopHandler.copyDevelopSettings(args, context)
    local catalog = LrApplication.activeCatalog()
    local source = PhotoLookup.requireOne(catalog, args.source_photo_id)
    local sourceReading = DevelopReadBack.readIn(catalog, source)
    local sourceSettings = args.settings and sourceReading:require(args.settings) or sourceReading:settled()
    local balanceProblem = sourceReading:problem(WhiteBalance.KEYS)

    local named = args.settings ~= nil
    local profileUnit = not named
    for _, key in ipairs(args.settings or {}) do
        if key == Contract.PROFILE_UNIT then profileUnit = true end
        if balanceProblem and WhiteBalance.inFamily(key) then Reply.refuse(balanceProblem) end
    end
    UprightMode.refuseWithoutGuides(
        sourceSettings,
        args.settings or {},
        ", so Lightroom would compute no correction: use apply_guided_upright on each photo, or leave "
            .. UprightMode.KEY
            .. " out"
    )
    local masks = not named and masksOf(withoutComputedAIMaskData(sourceSettings)) or nil
    local guided = not named and UprightMode.isGuided(sourceSettings)
    local lensKeys, transforms = {}, {}
    if not named then
        for _, key in ipairs(JsonValue.sortedKeys(sourceSettings)) do
            if LENS_IDENTITY[key] then lensKeys[#lensKeys + 1] = key end
            if UprightMode.isTransform(key) then transforms[#transforms + 1] = key end
        end
        if #transforms > 0 then
            context:warn(
                "A full copy leaves out the source's "
                    .. table.concat(transforms, ", ")
                    .. ": Upright transforms belong to the source frame"
            )
        end
        for _, key in ipairs(DevelopReadBack.unavailableNames(sourceReading)) do
            if not WhiteBalance.inFamily(key) then
                context:warn("A full copy left out the unavailable source setting " .. key)
            end
        end
        local filterNames = {}
        for _, filter in ipairs(DevelopReadBack.filtersOf(sourceSettings)) do
            filterNames[#filterNames + 1] = type(filter) == "table" and tostring(filter.Name) or "unnamed"
        end
        if #filterNames > 0 then
            context:warn(
                "A full copy leaves out the source's FilterList ("
                    .. table.concat(filterNames, ", ")
                    .. "): Lightroom computes those results for each image, so each target keeps its own"
            )
        end
    end
    if masks and #masks > 0 then
        local safe, reason = LrTasks.pcall(
            MaskWriteAdmission.requireAdmitted,
            MaskWriteAdmission.status(catalog),
            sourceSettings.ProcessVersion,
            "masks"
        )
        if not safe then
            Reply.refuse(
                "The source's masks cannot be copied: "
                    .. Reply.messageOf(reason)
                    .. " Name the settings to copy with settings to leave masks out."
            )
        end
    end

    local function payloads(omitLens)
        local function skip(key)
            return omitLens and LENS_IDENTITY[key] or guided and (key == UprightMode.KEY or UprightMode.isGuide(key))
        end
        return {
            whole = copyPayload(sourceSettings, args.settings, masks, skip),
            withoutBalance = copyPayload(
                sourceSettings,
                args.settings,
                masks,
                function(key) return skip(key) or WhiteBalance.inFamily(key) end
            ),
        }
    end
    local all = payloads(false)
    local identityOf, sourceIdentity, absentProblem
    local whiteBalance, planned = {}, {}
    local function prepare(entries)
        local photos = { source }
        for _, entry in ipairs(entries) do
            photos[#photos + 1] = entry.photo
        end
        identityOf = identitiesOf(catalog, photos)
        sourceIdentity = identityOf(source, sourceSettings)
        if #entries == 0 then return end
        local ordinary, ordinaryIds = {}, {}
        local otherLens, skipped, guidedTargets = nil, {}, {}
        for _, entry in ipairs(entries) do
            if guided then guidedTargets[#guidedTargets + 1] = PhotoRecord.idOf(entry.photo) end
            local identity = identityOf(entry.photo)
            local lens = identity.lens
            if #lensKeys > 0 and (not lens or lens ~= sourceIdentity.lens) then
                otherLens = otherLens or payloads(true)
                skipped[#skipped + 1] = PhotoRecord.idOf(entry.photo)
                planned[entry.photo] = otherLens
            else
                planned[entry.photo] = all
            end
            local decision = WhiteBalance.decide(sourceIdentity.kind, identity.kind, args.settings)
            if balanceProblem and not named then decision = { disposition = "left", reason = balanceProblem } end
            whiteBalance[entry.photo] = decision
            if decision.disposition == "ordinary" then
                ordinary[#ordinary + 1] = entry.photo
                ordinaryIds[#ordinaryIds + 1] = PhotoRecord.idOf(entry.photo)
            end
        end
        if guided then
            context:warn(
                "A full copy leaves out Guided Upright (PerspectiveUpright and guides). Run apply_guided_upright on photo "
                    .. table.concat(guidedTargets, ", ")
            )
        end
        if #skipped > 0 then
            context:warn(
                "A full copy leaves out the source's "
                    .. table.concat(lensKeys, ", ")
                    .. " for photo "
                    .. table.concat(skipped, ", ")
                    .. ": the lenses differ or a lens is unknown"
            )
        end
        local whole, withoutBalance = all.whole, all.withoutBalance
        local allOrdinary = #ordinary == #entries
        if whole.empty and not profileUnit then
            local nothing = "source has no " .. table.concat(whole.absent, ", ") .. ": nothing to copy"
            if allOrdinary then Reply.refuse("The " .. nothing) end
            for _, photo in ipairs(ordinary) do
                whiteBalance[photo] = { disposition = "refused", reason = "the " .. nothing }
            end
            ordinaryIds = {}
        end
        absentProblem = absentProblemOf(whole, withoutBalance, ordinaryIds, allOrdinary)
    end
    local function profileLeftOf(photo, settings)
        return profileUnit and ProfileLook.leftReason(sourceIdentity, identityOf(photo, settings)) or nil
    end
    local function balanceRefusal(photo, payload, readingOf)
        local kind = identityOf(photo).kind
        if
            not named and (payload == planned[photo].withoutBalance or kind ~= "DNG" and sourceIdentity.kind ~= "DNG")
        then
            return nil
        end
        return WhiteBalance.refusal(kind, readingOf().settings, payload.rest)
    end
    local function balancePlan(photo, reading)
        local whole, withoutBalance = planned[photo].whole, planned[photo].withoutBalance
        local decision = whiteBalance[photo]
        if decision.disposition ~= "ordinary" then return decision, withoutBalance end
        local ok, refusal = LrTasks.pcall(balanceRefusal, photo, whole, function() return reading end)
        if not ok then return { disposition = "refused", reason = Reply.messageOf(refusal) }, withoutBalance end
        if refusal then return { disposition = named and "refused" or "left", reason = refusal }, withoutBalance end
        return decision, whole
    end
    local function pasteUnit(decision, profileLeft, settings)
        if decision.disposition == "pasted" then return WhiteBalance.UNIT end
        if profileUnit and not profileLeft and not ProfileLook.sameProfile(sourceSettings, settings) then
            return ProfileLook.UNIT
        end
    end
    if args.dry_run then
        local entries, _, resolved = PhotoLookup.resolveDistinct(catalog, args.photo_ids)
        prepare(entries)
        if absentProblem then context:warn(absentProblem) end
        if not named and balanceProblem then
            context:warn("A full copy leaves the white balance on each target. " .. balanceProblem)
        end
        local unwritten = previewPlan({})
        local preview, remaining = previewDevelopSettings(context, catalog, entries, resolved, function(photo, reading)
            local current = reading.settings
            local decision, payload = balancePlan(photo, reading)
            local refusal = decision.disposition == "pasted"
                and maskRefusal(catalog, photo, current, masks, payload.rest.ProcessVersion)
            if refusal then decision = { disposition = "refused", reason = refusal } end
            if decision.disposition == "refused" then return { plan = unwritten, whiteBalance = decision } end
            local target = {
                plan = previewPlan(DevelopCurves.forWrite(payload.rest, reading, sourceReading), masks, payload.mode),
                profileLeft = profileLeftOf(photo, current),
                whiteBalance = decision.disposition ~= "ordinary" and decision or nil,
            }
            local unit = pasteUnit(decision, target.profileLeft, current)
            target.scope = DevelopReadBack.writeScope(payload.requested, unit and unit.requiredKeys)
            if unit == ProfileLook.UNIT then
                target.change = {
                    key = "profile",
                    before = previewValue(ProfileLook.nameOf(current)),
                    after = previewValue(ProfileLook.nameOf(sourceSettings)),
                }
            end
            return target
        end, { profiles_left = profileUnit and {} or nil })
        return Reply.parts({ data = preview, remaining = remaining })
    end
    local paste = SettingsPaste.from(context, catalog, source, sourceSettings)
    local aiMasks = masks ~= nil and containsAIMasks({ MaskGroupBasedCorrections = masks })
    local changedNothing = {}

    local function copyOne(photo)
        if whiteBalance[photo].disposition == "refused" then Reply.refuse(whiteBalance[photo].reason) end
        local photoId = PhotoRecord.idOf(photo)
        local before = DevelopReadBack.readIn(catalog, photo)
        local settings = before.settings
        local decision, payload = balancePlan(photo, before)
        if decision.disposition == "refused" then Reply.refuse(decision.reason) end
        local target = identityOf(photo)
        target.reading = before
        local left = {
            [ProfileLook.UNIT] = profileLeftOf(photo, settings),
            [WhiteBalance.UNIT] = decision.reason,
        }
        local unit = pasteUnit(decision, left[ProfileLook.UNIT], settings)
        local refusal = unit and maskRefusal(catalog, photo, settings, masks, payload.rest.ProcessVersion)
        if refusal then Reply.refuse(refusal) end
        local written, decided = DevelopReadBack.attempt(context, photo, {}, before, function(entry)
            local result = unit and SettingsPaste.onto(paste, photo, target, unit) or {}
            if result.reason then
                if unit.refusesUnpasted(result, named) then
                    return { refused = result.reason .. ", so nothing was written to the photo" }
                end
                left[unit] = result.reason
            end
            if result.changedNothing then changedNothing[#changedNothing + 1] = photoId end
            if payload.empty and not result.reading then
                local profileLeft = left[ProfileLook.UNIT]
                if profileLeft then return { refused = "the profile was left: " .. profileLeft } end
                return { unchanged = true }
            end
            entry.settings = payload.rest
            entry.pastedKeys = result.requiredKeys
            entry.unchanged = payload.empty and result.changedNothing
            local refresh, compareMode, resolution = { changes = {} }, nil, nil
            if not payload.empty then
                local refused
                entry.masksRemoved, refresh, refused, compareMode, resolution = copyKeys(
                    context,
                    catalog,
                    photo,
                    settings,
                    payload,
                    masks,
                    aiMasks,
                    function(readingOf)
                        local problem = balanceRefusal(photo, payload, readingOf)
                        if problem then return problem end
                        entry.settings = DevelopCurves.carriesCurve(payload.rest)
                                and DevelopCurves.forWrite(payload.rest, readingOf(), sourceReading)
                            or payload.rest
                        return nil, entry.settings
                    end
                )
                if refused then return { refused = refused } end
                entry.warningOf = function(reading)
                    return LensProfile.warning(entry.settings, reading, photoId, resolution)
                end
            end
            local refreshed = {}
            for _, change in ipairs(refresh.changes) do
                refreshed[change.key] = true
            end
            local baseline = result.reading or before
            entry.compare = function(stored, removable)
                local function derived(key) return derivedByCopy(entry.settings, stored, key, resolution) end
                local removes = removable and removable.named or {}
                local function removed(key) return removes[key] and stored:state(key) == "absent" end
                local function permitted(key)
                    return payload.requested[key] or refreshed[key] or derived(key) or removed(key)
                end
                local problems = {}
                for _, problem in ipairs({
                    ProfileLook.finalProblem(baseline, stored, permitted, entry.unchanged) or false,
                    AIMaskCompute.changedSinceRefresh(refresh, stored, derived) or false,
                    compareMode and compareMode(stored) or false,
                }) do
                    if problem then problems[#problems + 1] = problem end
                end
                if #problems > 0 then return table.concat(problems, "; ") end
            end
            return {}
        end)
        if decided and decided.refused then Reply.refuse(decided.refused) end
        if decided and decided.unchanged then return { unchanged = true } end
        return { written = written, unchanged = written.unchanged, left = left }
    end

    local batch = PhotoBatch.run(context, catalog, {
        inputs = args.photo_ids,
        reserveSeconds = function(_, entry)
            local plan = planned[entry.photo]
            local payload = whiteBalance[entry.photo].disposition == "ordinary" and plan.whole or plan.withoutBalance
            local maskGates = masks == nil and 0 or aiMasks and 3 or 2
            return settingsReserve(payload.mode, payload.rest) + maskReserve(maskGates, aiMasks)
        end,
        progress = "Copying develop settings",
        around = function(body, entries)
            prepare(entries)
            return body()
        end,
        each = copyOne,
        confirm = DevelopReadBack.confirm(context, catalog),
    })
    local leftOn, problems = {}, {}
    for _, unit in ipairs(COPY_UNITS) do
        local rows, texts = leftRows(batch.results, unit), {}
        for index, row in ipairs(rows) do
            texts[index] = "photo " .. row.photo_id .. ": " .. row.reason
            if not named then context:warn("A full copy left the " .. unit.name .. " of " .. texts[index]) end
        end
        if #rows > 0 then
            leftOn[unit] = rows
            if named then
                problems[#problems + 1] = "the " .. unit.name .. " was left on " .. table.concat(texts, "; ")
            end
        end
    end
    problems[#problems + 1] = absentProblem
    SettingsPaste.warnOfClipboard(paste)
    if #changedNothing > 0 then context:warn(WhiteBalance.changedNothingText(changedNothing)) end

    local copied, unchanged, computed, masksRemoved = 0, {}, {}, {}
    for _, result in ipairs(batch.results) do
        if result.unchanged then
            unchanged[#unchanged + 1] = result.photo_id
        else
            copied = copied + 1
            computed[#computed + 1] = result.photo_id
            if result.written.masksRemoved then
                masksRemoved[#masksRemoved + 1] = { photo_id = result.photo_id, count = result.written.masksRemoved }
            end
        end
    end
    Log.info(string.format("Copied develop settings from %s to %d photos", args.source_photo_id, copied))
    return PhotoBatch.reply(
        batch,
        function()
            return {
                copied = copied,
                unchanged = #unchanged > 0 and unchanged or nil,
                computed = aiMasks and computed or nil,
                masks_removed = #masksRemoved > 0 and masksRemoved or nil,
                profiles_left = leftOn[ProfileLook.UNIT],
                white_balance_left = leftOn[WhiteBalance.UNIT],
            }
        end,
        { problem = #problems > 0 and table.concat(problems, "; ") or nil }
    )
end

local styleMatchSerial = 0

function DevelopHandler.matchPhotoStyle(args, context)
    local catalog = LrApplication.activeCatalog()
    local source = PhotoLookup.requireOne(catalog, args.reference_photo_id)
    local settings, grayscale, referenceReading

    local function readReference()
        local style = {}
        catalog:withReadAccessDo(function()
            referenceReading = DevelopReadBack.read(source)
            local reference = referenceReading:require(function(key) return STYLE_KEYS[key] end)
            grayscale = reference.ConvertToGrayscale == true
            for key in pairs(STYLE_KEYS) do
                style[key] = DevelopCurves.read(reference, key)
            end
        end)
        settings = style
    end

    local function matchOne(photo)
        local current = DevelopReadBack.readIn(catalog, photo)
        if (current.settings.ConvertToGrayscale == true) ~= grayscale then
            Reply.refuse("treatment differs from the reference; convert it with set_treatment, then match")
        end
        local photoId = PhotoRecord.idOf(photo)
        local comparison = SettingsChanges.compare(
            current,
            DevelopReadBack.fromValues(settings),
            { scope = JsonValue.sortedKeys(settings), values = DevelopCurves.read }
        )
        local changed = comparison.changeCount
        if comparison.unavailableCount > 0 then
            context:warn("Photo " .. photoId .. ": " .. SettingsChanges.unverified(comparison))
        end
        styleMatchSerial = styleMatchSerial + 1
        local name = string.format(
            "Style match from %s at %.3f #%d",
            PhotoRecord.idOf(source),
            LrDate.currentTime(),
            styleMatchSerial
        )
        local snapshot
        local written = DevelopReadBack.attempt(context, photo, settings, current, function(entry)
            snapshot = HandlerSnapshots.createVerified(context, catalog, photo, name, false)
            entry.kept = "the style was not confirmed stored and recovery snapshot "
                .. tostring(snapshot.name)
                .. " was kept"
            CatalogWrite.developSettings(context, catalog, photo, "Match Photo Style", function()
                entry.settings = DevelopCurves.forWrite(settings, DevelopReadBack.read(photo), referenceReading)
                return entry.settings
            end)
        end)
        return { written = written, match = { photo_id = photoId, snapshot = snapshot, settings_changed = changed } }
    end

    local batch = PhotoBatch.run(context, catalog, {
        inputs = args.photo_ids,
        reserveSeconds = SETTINGS_BATCH_SECONDS.twoGates,
        progress = "Matching photo style",
        around = function(body, entries)
            for _, entry in ipairs(entries) do
                if entry.photo.localIdentifier == source.localIdentifier then
                    Reply.refuse("Reference photo must not appear in photo_ids")
                end
            end
            readReference()
            return body()
        end,
        each = matchOne,
        confirm = DevelopReadBack.confirm(context, catalog),
    })
    return PhotoBatch.reply(batch, function(results)
        local matched = {}
        for index, result in ipairs(results) do
            matched[index] = result.match
        end
        return { reference_id = PhotoRecord.idOf(source), matched = #matched, results = matched }
    end)
end

local READ_BACK_PER_PHOTO_SECONDS = 0.1

function DevelopHandler.checkCompanions(settings, companions)
    for _, companion in ipairs(companions or {}) do
        if settings[companion.key] ~= companion.value then
            Reply.refuse(companion.key .. " changed after the development was checked. Request the render again.")
        end
    end
end

function DevelopHandler.settingsPlan(requested)
    local mode = WhiteBalance.derivedMode(requested)
    local settings = DevelopReadBack.withLabel(requested, requested)
    local function writtenOn(target)
        local written = DevelopCurves.forWrite(settings, target)
        if mode then written.WhiteBalance = nil end
        return written
    end
    return {
        settings = settings,
        writtenOn = writtenOn,
        mode = mode,
        reserve = settingsReserve(mode, writtenOn()),
    }
end

local function writeSettings(context, catalog, photo, plan, companions, sourcePhotoId)
    local settings = plan.settings
    local warningPhotoId = sourcePhotoId or PhotoRecord.idOf(photo)
    local before, compare, lens
    local from = context.ledger:mark()
    local function check(reading)
        DevelopHandler.checkCompanions(reading.settings, companions)
        before = before or reading
    end
    if plan.mode then compare = WhiteBalance.writeMode(context, catalog, photo, plan.mode, check) end
    if next(plan.writtenOn()) then
        CatalogWrite.developSettings(context, catalog, photo, "Set Develop Settings", function()
            local reading
            if plan.cropBasis then
                local frame
                frame, reading = ImageFrame.confirmInGate(
                    plan.cropBasis,
                    photo,
                    function(current, read) return ImageFrame.cropBasis(current, read, plan.cropBasis.relative_to) end
                )
                if frame.warning then context:warn(frame.warning) end
            else
                reading = DevelopReadBack.read(photo)
            end
            check(reading)
            local written = plan.writtenOn(reading)
            local refusal = WhiteBalance.refusal(photo:getRawMetadata("fileFormat"), reading.settings, written)
            if refusal then Reply.refuse(refusal) end
            written, lens = LensProfile.planWrite(written, function() return reading end)
            return written
        end)
    end
    local resolution = LensProfile.resolve(context, catalog, photo, lens, "Set Develop Settings")
    Log.info(string.format("Set develop settings on photo %s", PhotoRecord.idOf(photo)))
    local entry = DevelopReadBack.entry(photo, settings, before, from, context.ledger:mark())
    entry.compare = compare
    entry.warningOf = function(reading) return LensProfile.warning(settings, reading, warningPhotoId, resolution) end
    return entry
end

function DevelopHandler.setDevelopSettings(args, context)
    local catalog = LrApplication.activeCatalog()
    local photo = PhotoLookup.requireOne(catalog, args.photo_id)
    local plan = DevelopHandler.settingsPlan(args.settings)
    plan.cropBasis = args.crop_basis
    local written = writeSettings(context, catalog, photo, plan)
    local checked = DevelopReadBack.check(context, catalog, { written })
    local failed, unknown = DevelopReadBack.classify(checked)
    local report = DevelopReadBack.report(checked, { photo_id = checked[1].photo_id, settings = checked[1].stored })
    return Reply.parts({
        data = report.data,
        failed = failed,
        unknown = unknown,
        warnings = report.warnings,
        problem = report.problem,
    })
end

function DevelopHandler.setDevelopSettingsBatch(args, context)
    local catalog = LrApplication.activeCatalog()
    local items, inputs, plans = args.photos, {}, {}
    for index, item in ipairs(items) do
        inputs[index] = item.photo_id
        if item.settings then plans[index] = DevelopHandler.settingsPlan(item.settings) end
    end
    return DevelopBatch.run(context, catalog, {
        inputs = inputs,
        progress = "Writing develop settings",
        duplicates = "refuse",
        reserveSeconds = function(started, entry)
            return plans[entry.index].reserve + READ_BACK_PER_PHOTO_SECONDS * (started + 1)
        end,
        held = function(entry)
            local item = items[entry.index]
            if item.remaining then return { remaining = true } end
            if item.refused then return { reason = item.refused } end
        end,
        each = function(photo, _, entry)
            return { written = writeSettings(context, catalog, photo, plans[entry.index]) }
        end,
        confirm = DevelopReadBack.confirm(context, catalog),
        dataOf = function(results)
            local rows = {}
            for index, result in ipairs(results) do
                rows[index] = { photo_id = result.photo_id, settings = result.stored }
            end
            return { results = rows }
        end,
    })
end

local DENOISE_CONFIRM_TIMEOUT_SECONDS = 1.5
local DENOISE_SAVE_TIMEOUT_SECONDS = 5
local DENOISE_LAST_PHOTO_AND_RESTORE_SECONDS = 60

local waitFor = DevelopSession.waitFor

local function waitForSavedChange(catalog, photo, before)
    return waitFor(function()
        local now = HandlerEnhance.savedDigest(catalog, photo)
        return now ~= nil and now ~= before
    end, DENOISE_SAVE_TIMEOUT_SECONDS)
end

local function waitForPanel(catalog, photo, shows)
    return waitFor(function()
        local now = HandlerEnhance.readPanel(catalog, photo)
        return now ~= nil and shows(now)
    end, DENOISE_CONFIRM_TIMEOUT_SECONDS)
end

local function revertAmount(context, catalog, photo, amount)
    local problems = {}
    local called, problem =
        LrTasks.pcall(CatalogWrite.restoreDevelop, context, catalog, photo, "changeDenoiseAmount", amount)
    if not called then problems[#problems + 1] = "changing the amount back reported: " .. Reply.messageOf(problem) end
    local read, shown = LrTasks.pcall(
        waitForPanel,
        catalog,
        photo,
        function(now) return now.denoiseAmount == amount end
    )
    if not read and not DevelopSession.isSwitch(shown) then
        problems[#problems + 1] = "reading the panel after it reported: " .. Reply.messageOf(shown)
    end
    return read and shown, #problems > 0 and table.concat(problems, "; ") or nil
end

local function denoisePhoto(context, catalog, photo, amount)
    local panel = HandlerEnhance.panelEnabling(context, catalog, photo, "denoise")
    local digestBefore = HandlerEnhance.savedDigest(catalog, photo)
    local hasDenoise = digestBefore ~= nil
    if not panel.denoiseEnabled then
        Reply.refuse("Denoise is not available for this photo")
    elseif hasDenoise and panel.denoiseState and panel.denoiseAmount == amount then
        return { status = "unchanged" }
    end

    local change = hasDenoise and panel.denoiseState and true or false
    if change then
        CatalogWrite.develop(context, catalog, photo, "changeDenoiseAmount", amount)
    else
        CatalogWrite.develop(context, catalog, photo, "setEnhance", "denoise", true, amount)
    end
    if not waitForPanel(catalog, photo, function(now) return now.denoiseState and now.denoiseAmount == amount end) then
        error("the Develop panel did not show the new amount; check this photo", 0)
    end
    if not waitForSavedChange(catalog, photo, digestBefore) then
        local reverted, revertProblem
        if change then
            reverted, revertProblem = revertAmount(context, catalog, photo, panel.denoiseAmount)
        end
        if reverted then
            error(
                string.format(
                    "Lightroom did not confirm saving the Denoise change in time; the panel shows the"
                        .. " previous amount %s again, but Lightroom may still save either amount: read this photo's Denoise"
                        .. " state before retrying",
                    tostring(panel.denoiseAmount)
                ),
                0
            )
        end
        error(
            "Lightroom did not confirm saving the Denoise change in time and may have saved it since;"
                .. " read this photo's Denoise state before retrying"
                .. (revertProblem and "; " .. revertProblem or ""),
            0
        )
    end
    return {
        status = change and "amount_changed" or "applied",
        previous_amount = change and panel.denoiseAmount or nil,
    }
end

function DevelopHandler.applyDenoise(args, context)
    local amount = args.amount
    DevelopSession.requireFunctions(
        "apply_denoise",
        "LrDevelopController",
        LrDevelopController,
        { "getEnhancePanelState", "setEnhance", "changeDenoiseAmount" }
    )

    local catalog = LrApplication.activeCatalog()
    local reply = DevelopBatch.run(context, catalog, {
        inputs = args.photo_ids,
        progress = "Applying Denoise",
        restoreView = args.restore_selection ~= false,
        reserveSeconds = DENOISE_LAST_PHOTO_AND_RESTORE_SECONDS,
        each = function(photo, state)
            DevelopSession.openPhoto(context, catalog, photo, state)
            return denoisePhoto(context, catalog, photo, amount)
        end,
    })
    if reply.data then context:warn("Denoise runs in Lightroom's background; the Activity Center shows progress.") end
    return reply
end

local PROCESS_VERSION_PHOTO_AND_RESTORE_SECONDS = 60

local PROCESS_VERSION_RANKS = {}
for rank, version in ipairs(Contract.PROCESS_VERSIONS) do
    PROCESS_VERSION_RANKS[version] = rank
end

local function refuseMaskedDowngrade(catalog, photo)
    local masks = DevelopReadBack.readIn(catalog, photo).settings.MaskGroupBasedCorrections
    if masks and next(masks) ~= nil then
        Reply.refuse(
            "Process-version downgrades are refused on photos with masks;"
                .. " keep the current version to preserve mask editing"
        )
    end
end

local function changeProcessVersion(context, catalog, photo, version, state)
    DevelopSession.openPhoto(context, catalog, photo, state)
    local previous = LrDevelopController.getProcessVersion()
    if not PROCESS_VERSION_RANKS[previous] then Reply.refuse("Lightroom returned an unknown process version") end
    if previous == version then return { status = "unchanged", previous_version = previous, new_version = previous } end
    if PROCESS_VERSION_RANKS[version] < PROCESS_VERSION_RANKS[previous] then refuseMaskedDowngrade(catalog, photo) end
    CatalogWrite.develop(context, catalog, photo, "setProcessVersion", version)
    local current
    local confirmed = DevelopSession.waitFor(function()
        current = DevelopSession.readBack(catalog, photo, LrDevelopController.getProcessVersion)
        return current == version
    end, 5)
    if not confirmed then
        error("Lightroom did not confirm " .. version .. "; the photo reads " .. (current or "unreadable"), 0)
    end
    return { status = "changed", previous_version = previous, new_version = version }
end

function DevelopHandler.setProcessVersion(args, context)
    local catalog = LrApplication.activeCatalog()
    return DevelopBatch.run(context, catalog, {
        inputs = args.photo_ids,
        progress = "Setting process version",
        restoreView = args.restore_selection ~= false,
        reserveSeconds = PROCESS_VERSION_PHOTO_AND_RESTORE_SECONDS,
        each = function(photo, state) return changeProcessVersion(context, catalog, photo, args.version, state) end,
    })
end

local AUTO_TONE_KEYS = {
    "Exposure2012",
    "Contrast2012",
    "Highlights2012",
    "Shadows2012",
    "Whites2012",
    "Blacks2012",
    "Vibrance",
    "Saturation",
}
local AUTO_PHOTO_AND_RESTORE_SECONDS = 60
local AUTO_SETTLE_TIMEOUT_SECONDS = Contract.AUTO_CHANGE_WAIT_SECONDS
local AUTO_STEADY_SECONDS = 1

local function autoOperation(context, catalog, photo, name, keys, controllerFunction, unchangedText)
    local before, pending
    waitFor(function()
        before = DevelopReadBack.readIn(catalog, photo)
        pending = before:problem(keys)
        return not pending
    end, AUTO_SETTLE_TIMEOUT_SECONDS)
    if pending then Reply.refuse(pending) end
    CatalogWrite.develop(context, catalog, photo, controllerFunction)
    DevelopSession.commitPendingEdits()
    local latest
    local function same(left, right)
        return SettingsChanges.unchanged(SettingsChanges.compare(left, right, { scope = keys }))
    end
    local held = DevelopSession.heldFor(same)
    local settled = context:timed("settle", name, waitFor, function()
        latest = DevelopSession.readBack(catalog, photo, DevelopReadBack.readIn, catalog, photo)
        pending = latest:problem(keys)
        return held(latest) >= AUTO_STEADY_SECONDS and not pending and not same(before, latest)
    end, AUTO_SETTLE_TIMEOUT_SECONDS)
    if settled then return end
    if pending then error(pending, 0) end
    if same(before, latest) then error(string.format(unchangedText, name, AUTO_SETTLE_TIMEOUT_SECONDS), 0) end
    error("Auto settings did not settle; check this photo before retrying", 0)
end

local TONE_UNCHANGED = "%s was requested but Lightroom made no change within %d s: the tone may already equal its"
    .. " Auto result, or the write may still land"
local WHITE_BALANCE_UNCHANGED = "%s was requested but no slider changed within %d s. The values may already match Auto"
    .. " or the write may still land. Read this photo's settings before writing to it"

local function autoPhoto(context, catalog, photo, args)
    local result = { status = "applied" }
    if args.tone then
        local unchanged = args.temporary and TONE_UNCHANGED
            or TONE_UNCHANGED .. "; read this photo's settings to judge before writing to it"
        autoOperation(context, catalog, photo, "Auto Tone", AUTO_TONE_KEYS, "setAutoTone", unchanged)
        result.tone = "applied"
    end
    if args.white_balance then
        autoOperation(
            context,
            catalog,
            photo,
            "Auto White Balance",
            WhiteBalance.SLIDER_KEYS,
            "setAutoWhiteBalance",
            WHITE_BALANCE_UNCHANGED
        )
        result.white_balance = "applied"
    end
    return result
end

function DevelopHandler.applyAutoAdjustments(args, context)
    local catalog = LrApplication.activeCatalog()
    return DevelopBatch.run(context, catalog, {
        inputs = args.photo_ids,
        progress = "Applying Auto settings",
        restoreView = true,
        reserveSeconds = AUTO_PHOTO_AND_RESTORE_SECONDS,
        each = function(photo, state)
            DevelopSession.openPhoto(context, catalog, photo, state)
            return autoPhoto(context, catalog, photo, args)
        end,
    })
end

local function confirmTemporary(context, catalog, written)
    local verdict = DevelopReadBack.confirm(context, catalog)({ { written = written } })
    local issue = verdict.failed[1] or verdict.unknown[1]
    if issue then Reply.refuse(issue.reason) end
    local report = verdict.report()
    for _, warning in ipairs(report.warnings or {}) do
        context:warn(warning)
    end
    if report.problem then Reply.refuse(report.problem) end
end

function DevelopHandler.temporaryDevelopment(context, catalog, develop, sourcePhotoId)
    local plan = develop.settings and DevelopHandler.settingsPlan(develop.settings)
    local preset
    if develop.preset then
        local selected, settings = DevelopHandler.resolvePreset(develop.preset)
        preset = presetOperation(context, catalog, selected, settings, "temporary_copy", sourcePhotoId)
    end
    local steps = {}
    if develop.profile then
        steps[#steps + 1] = {
            reserve = CatalogWrite.WAIT_SECONDS + DevelopReadBack.WRITE_SETTLE_SECONDS,
            run = function(photo)
                if preset and preset.preflight then preset.preflight(photo) end
                local _, removal = profilePhoto(context, catalog, photo, develop.profile)
                SettingsChanges.warnRemoved(context, { removal })
            end,
        }
    end
    if preset then
        steps[#steps + 1] = {
            reserve = preset.reserve,
            run = function(photo) confirmTemporary(context, catalog, preset.apply(photo).written) end,
        }
    end
    if plan then
        steps[#steps + 1] = {
            reserve = plan.reserve,
            run = function(photo)
                local written = writeSettings(context, catalog, photo, plan, develop.companions, sourcePhotoId)
                confirmTemporary(context, catalog, written)
            end,
        }
    end
    if develop.auto_tone then
        steps[#steps + 1] = {
            reserve = AUTO_PHOTO_AND_RESTORE_SECONDS,
            run = function(photo, state)
                DevelopSession.openPhoto(context, catalog, photo, state)
                autoPhoto(context, catalog, photo, { tone = true, temporary = true })
            end,
        }
    end
    local longest = 0
    for _, step in ipairs(steps) do
        longest = math.max(longest, step.reserve)
    end
    local function apply(photo, state, held)
        for _, step in ipairs(steps) do
            if context:timeLeft() < step.reserve + held then
                Reply.refuse("Too little time to continue development, export the copy and finish cleanup")
            end
            step.run(photo, state)
        end
    end
    return apply, longest
end

local RESET_PHOTO_AND_RESTORE_SECONDS = 60
local RESET_LANDING_WAIT_SECONDS = Contract.RESET_LANDING_WAIT_SECONDS

local function resetPhoto(context, catalog, photo)
    local before = DevelopReadBack.readIn(catalog, photo)
    CatalogWrite.develop(context, catalog, photo, "resetAllDevelopAdjustments")
    DevelopSession.commitPendingEdits()
    context:timed("settle", "reset", LrTasks.sleep, RESET_LANDING_WAIT_SECONDS)
    local changed, problem = DevelopReadBack.changedEdits(before, DevelopReadBack.readIn(catalog, photo))
    if not changed then
        if problem then error(problem, 0) end
        error(
            string.format(
                "no edit a reset clears (develop sliders, crop, Upright, profile, masks, spots, Enhance)"
                    .. " changed in the saved settings %d s after the reset: the photo may have had nothing to reset, since an"
                    .. " unedited photo reads the same before and after, or Lightroom may not have reset it; read the photo before"
                    .. " retrying",
                RESET_LANDING_WAIT_SECONDS
            ),
            0
        )
    end
    return { status = "reset" }
end

function DevelopHandler.resetDevelopAdjustments(args, context)
    local catalog = LrApplication.activeCatalog()
    return DevelopBatch.run(context, catalog, {
        inputs = args.photo_ids,
        progress = "Resetting develop settings",
        restoreView = true,
        reserveSeconds = RESET_PHOTO_AND_RESTORE_SECONDS,
        each = function(photo, state)
            DevelopSession.openPhoto(context, catalog, photo, state)
            return resetPhoto(context, catalog, photo)
        end,
    })
end

return DevelopHandler
