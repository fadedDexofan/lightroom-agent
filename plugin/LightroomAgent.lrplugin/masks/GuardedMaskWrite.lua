local LrUUID = import "LrUUID"

local PluginLoader = require "PluginLoader"
local AIMaskData = PluginLoader.load "masks/AIMaskData"
local BrushStrokes = PluginLoader.load "masks/BrushStrokes"
local CatalogWrite = PluginLoader.load "catalog/CatalogWrite"
local GuardedSettingsWrite = PluginLoader.load "develop/GuardedSettingsWrite"
local LocalSliders = PluginLoader.load "masks/LocalSliders"
local Reply = PluginLoader.load "shared/Reply"
local Log = PluginLoader.load "shared/Log"
local DecimalText = PluginLoader.load "shared/DecimalText"
local JsonValue = PluginLoader.load "shared/JsonValue"
local MaskTypes = PluginLoader.load "masks/MaskTypes"
local MaskWriteAdmission = PluginLoader.load "masks/MaskWriteAdmission"

local GuardedMaskWrite = {}

local READ_BACK_TIMEOUT_SECONDS = 3
GuardedMaskWrite.RESERVE_SECONDS = 2 * (CatalogWrite.WAIT_SECONDS + READ_BACK_TIMEOUT_SECONDS)

local PAINT_WHAT = BrushStrokes.PAINT_WHAT
local LOCAL_ADJUSTMENT_PREFIX = "Local"

local IDS = { CorrectionID = true, MaskID = true }

local function anyValue() return true end
local function isText(value) return type(value) == "string" end
local function isFalse(value) return value == false end
local function agreesWithInversion(value, holder)
    return holder.What == MaskTypes.RADIAL_GRADIENT and value == (holder.MaskInverted ~= true)
end
local function outsideAI(value, holder) return isText(value) and holder.What ~= AIMaskData.KIND end
local SAMPLED_RANGE_TYPES = { [2] = true, [-1] = true }
local function sampledRange(value, holder) return isText(value) and SAMPLED_RANGE_TYPES[holder.Type] == true end

local OWNED = { entry = { CorrectionReferenceX = true, CorrectionReferenceY = true } }

local FILLS = {
    entry = {
        CorrectionSyncID = anyValue,
        CorrectionReferenceX = anyValue,
        CorrectionReferenceY = anyValue,
        LocalCurveRefineSaturation = anyValue,
    },
    component = { MaskSyncID = outsideAI, Flipped = agreesWithInversion },
    paint = { MaskID = isText, MaskSyncID = isText },
    range = { Invert = isFalse, LuminanceDepthSampleInfo = sampledRange },
}

local RANGE_TABLE = "CorrectionRangeMask"
local COMPONENT_PREFIX = "Mask/"

local function placeOf(holder, holderName)
    if holderName == RANGE_TABLE then return "range" end
    if holder.What == "Correction" then return "entry" end
    if holder.What == PAINT_WHAT then return "paint" end
    if type(holder.What) == "string" and holder.What:sub(1, #COMPONENT_PREFIX) == COMPONENT_PREFIX then
        return "component"
    end
    return nil
end

local function isOwned(name, holder, holderName)
    local fields = OWNED[placeOf(holder, holderName)]
    return fields ~= nil and fields[name] == true
end

local function isFill(name, value, holder, holderName)
    local fields = FILLS[placeOf(holder, holderName)]
    local rule = fields and fields[name]
    return rule ~= nil and rule(value, holder)
end

local ABSENT_MEANS = { CorrectionActive = true, MaskActive = true }

local function storedAs(name, value)
    if value == nil then return ABSENT_MEANS[name] end
    return value
end

local ENTRY_REQUIRED_FIELDS = { What = "string", CorrectionID = "string", CorrectionMasks = "table" }
local ENTRY_OPTIONAL_FIELDS = {
    CorrectionName = "string",
    CorrectionActive = "boolean",
    CorrectionAmount = "number",
    MainCurve = "table",
    RedCurve = "table",
    GreenCurve = "table",
    BlueCurve = "table",
}

local COMPONENT_OPTIONAL_FIELDS = {
    MaskValue = "number",
    MaskID = "string",
    MaskActive = "boolean",
    MaskInverted = "boolean",
    MaskBlendMode = "number",
    MaskName = "string",
}

local COMPONENT_SCHEMAS = {
    ["Mask/Gradient"] = {
        required = { What = "string", ZeroX = "number", ZeroY = "number", FullX = "number", FullY = "number" },
        optional = {},
    },
    ["Mask/CircularGradient"] = {
        required = {
            What = "string",
            Top = "number",
            Left = "number",
            Bottom = "number",
            Right = "number",
            Angle = "number",
            Feather = "number",
            Midpoint = "number",
            Roundness = "number",
            Version = "number",
        },
        optional = {},
    },
    ["Mask/Aggregate"] = {
        required = { What = "string", Masks = "table" },
        optional = {},
    },
    ["Mask/Paint"] = {
        required = {
            What = "string",
            Dabs = "table",
            Radius = "number",
            Flow = "number",
            CenterWeight = "number",
        },
        optional = {},
    },
    ["Mask/RangeMask"] = {
        required = { What = "string", CorrectionRangeMask = "table" },
        optional = {},
    },
}

local RANGE_OPTIONAL_FIELDS = { Version = "number", SampleType = "number", Invert = "boolean" }
local RANGE_TYPE_FIELDS = {
    [1] = { ColorAmount = "number", PointModels = "table" },
    [2] = { LumRange = "string" },
    [-1] = { DepthRange = "string" },
}
local RANGE_TYPE_COLOR = 1

local deepClone = GuardedSettingsWrite.deepClone
local closeEnough = GuardedSettingsWrite.closeEnough
local describeProblems = GuardedSettingsWrite.describeProblems

local function hasType(value, expected)
    if expected == "number" then
        return type(value) == "number" and value == value and value ~= math.huge and value ~= -math.huge
    end
    return type(value) == expected
end

local function addProblem(problems, text) problems[#problems + 1] = text end

local function checkFields(item, required, optional, isAllowedExtra, where, problems, before, holderName)
    local function unchanged(name) return before ~= nil and JsonValue.equal(item[name], before[name]) end
    for name, expected in pairs(required) do
        local value = item[name]
        if not unchanged(name) then
            if value == nil then
                addProblem(problems, where .. ": missing " .. name)
            elseif not hasType(value, expected) then
                addProblem(problems, where .. ": " .. name .. " must be a " .. expected)
            end
        end
    end
    for name, value in pairs(item) do
        if required[name] == nil and not unchanged(name) then
            local expected = optional[name]
            if expected ~= nil then
                if not hasType(value, expected) then
                    addProblem(problems, where .. ": " .. name .. " must be a " .. expected)
                end
            elseif not isFill(name, value, item, holderName) and not isAllowedExtra(name) then
                addProblem(problems, where .. ": unexpected field " .. tostring(name))
            end
        end
    end
end

local function never() return false end

local function isLocalAdjustment(name)
    return type(name) == "string" and name:sub(1, #LOCAL_ADJUSTMENT_PREFIX) == LOCAL_ADJUSTMENT_PREFIX
end

local function validateRange(range, where, problems)
    if type(range) ~= "table" then
        addProblem(problems, where .. ": CorrectionRangeMask must be a table")
        return
    end
    local typeFields = RANGE_TYPE_FIELDS[range.Type]
    if typeFields == nil then
        addProblem(
            problems,
            where
                .. ": unsupported range Type "
                .. tostring(range.Type)
                .. " (only luminance 2, color 1 and depth -1 are supported)"
        )
        return
    end
    local required = { Type = "number" }
    for name, expected in pairs(typeFields) do
        required[name] = expected
    end
    checkFields(range, required, RANGE_OPTIONAL_FIELDS, never, where, problems, nil, RANGE_TABLE)
    if range.Type == RANGE_TYPE_COLOR and type(range.PointModels) == "table" then
        if #range.PointModels ~= 1 then
            addProblem(problems, where .. ": a color range needs exactly one PointModels entry")
        elseif type(range.PointModels[1]) ~= "string" then
            addProblem(problems, where .. ": PointModels entry must be a string")
        end
    end
end

local function validateComponent(component, where, problems)
    if type(component) ~= "table" then
        addProblem(problems, where .. ": not a table")
        return
    end
    if component.What == AIMaskData.KIND then return end
    local schema = COMPONENT_SCHEMAS[component.What]
    if schema == nil then
        addProblem(problems, where .. ": unknown mask type " .. tostring(component.What))
        return
    end
    local optional = {}
    for name, expected in pairs(COMPONENT_OPTIONAL_FIELDS) do
        optional[name] = expected
    end
    for name, expected in pairs(schema.optional) do
        optional[name] = expected
    end
    checkFields(component, schema.required, optional, never, where, problems)
    if component.What == "Mask/Aggregate" and type(component.Masks) == "table" then
        for index, child in ipairs(component.Masks) do
            validateComponent(child, where .. ".Masks[" .. index .. "]", problems)
        end
    elseif component.What == "Mask/RangeMask" then
        validateRange(component.CorrectionRangeMask, where, problems)
    end
end

local function heldComponent(component, before)
    for _, held in
        ipairs(type(before) == "table" and type(before.CorrectionMasks) == "table" and before.CorrectionMasks or {})
    do
        if JsonValue.equal(held, component) then return true end
    end
    return false
end

local function validateEntry(entry, where, problems, before)
    if type(entry) ~= "table" or entry.What ~= "Correction" then
        addProblem(problems, where .. ": not a Correction")
        return
    end
    checkFields(entry, ENTRY_REQUIRED_FIELDS, ENTRY_OPTIONAL_FIELDS, isLocalAdjustment, where, problems, before)
    if type(entry.CorrectionMasks) ~= "table" then return end
    if #entry.CorrectionMasks == 0 then
        addProblem(problems, where .. ": no mask components")
        return
    end
    for index, component in ipairs(entry.CorrectionMasks) do
        if not heldComponent(component, before) then
            validateComponent(component, where .. ".CorrectionMasks[" .. index .. "]", problems)
        end
    end
end

local function problemsOf(entries, label)
    local problems = {}
    for index, entry in ipairs(entries) do
        validateEntry(entry, label .. " " .. index, problems)
    end
    table.sort(problems)
    return problems
end

function GuardedMaskWrite.formatProblems(entries) return problemsOf(entries, "existing mask") end

local function newId() return LrUUID.generateUUID():upper() end

function GuardedMaskWrite.firstUnnamed(entries)
    for index, entry in ipairs(entries) do
        local mask = string.format('mask %d ("%s")', index, tostring(entry.CorrectionName))
        local unnamed = entry.CorrectionID == nil and mask or nil
        for _, component in ipairs(type(entry.CorrectionMasks) == "table" and entry.CorrectionMasks or {}) do
            if unnamed == nil and type(component) == "table" and component.MaskID == nil then
                unnamed = "a tool of " .. mask
            end
        end
        if unnamed ~= nil then return unnamed end
    end
    return nil
end

local function requireNamed(entries)
    local unnamed = GuardedMaskWrite.firstUnnamed(entries)
    if unnamed ~= nil then
        Reply.refuse(unnamed .. " has no id yet; Lightroom names a mask a few seconds after it is written; call again")
    end
end

function GuardedMaskWrite.nameAdded(proposed)
    for _, entry in ipairs(proposed) do
        if type(entry) == "table" then
            if entry.CorrectionID == nil then entry.CorrectionID = newId() end
            for _, component in ipairs(type(entry.CorrectionMasks) == "table" and entry.CorrectionMasks or {}) do
                if type(component) == "table" and component.MaskID == nil then component.MaskID = newId() end
            end
        end
    end
end

function GuardedMaskWrite.constructionProblems(entries)
    local proposed = deepClone(entries)
    GuardedMaskWrite.nameAdded(proposed)
    return problemsOf(proposed, "mask")
end

local function plannedEntries(read, proposed)
    local byId, plan = {}, {}
    for _, entry in ipairs(read) do
        byId[tostring(entry.CorrectionID)] = entry
    end
    for index, entry in ipairs(proposed) do
        local before = byId[tostring(entry.CorrectionID)]
        plan[index] = { preserved = before ~= nil and JsonValue.equal(before, entry), before = before }
    end
    return plan
end

local function planConstruction(before, proposed)
    GuardedMaskWrite.nameAdded(proposed)
    local plan = plannedEntries(before, proposed)
    local problems = {}
    for index, entry in ipairs(proposed) do
        if not plan[index].preserved then validateEntry(entry, "new mask " .. index, problems, plan[index].before) end
    end
    if #problems > 0 then
        table.sort(problems)
        Reply.refuse(
            "The requested mask change does not match the format this tool was tested with: "
                .. describeProblems(problems)
        )
    end
    return plan
end

local function isNumberList(text) return text:match("^[%d%.%-%s]+$") ~= nil end

local function sameNumberList(expected, actual)
    if not (isNumberList(expected) and isNumberList(actual)) then return false end
    local left, right = DecimalText.parseList(expected), DecimalText.parseList(actual)
    if not left or not right or #left == 0 or #left ~= #right then return false end
    for index = 1, #left do
        if not closeEnough(left[index], right[index]) then return false end
    end
    return true
end

local function compareDabs(expected, actual, where, problems)
    local written, read = BrushStrokes.positionsOf(expected), BrushStrokes.positionsOf(actual)
    if #written ~= #read then
        addProblem(problems, where .. ": dab count changed from " .. #written .. " to " .. #read)
        return
    end
    for index, dab in ipairs(written) do
        if #JsonValue.differences(dab, read[index], GuardedSettingsWrite.sameLeaf) > 0 then
            addProblem(problems, where .. ": dab " .. index .. " changed")
        end
    end
end

local function pathOf(parent, name)
    if type(name) == "number" then return parent .. "[" .. name .. "]" end
    return parent .. "." .. tostring(name)
end

local function isLocalAdjustmentOmittedAtDefault(name, expected, actual)
    return actual == nil
        and isLocalAdjustment(name)
        and type(expected) == "number"
        and closeEnough(expected, LocalSliders.storedNeutralOf(name))
end

local function compareValue(name, expected, actual, parent, problems, valueIsWritten)
    if name == "MaskValue" and not valueIsWritten then return end
    local where = pathOf(parent, name)
    if type(expected) == "table" then
        if type(actual) ~= "table" then
            addProblem(problems, where .. ": lost after the write")
            return
        end
        if #expected ~= #actual then
            addProblem(problems, where .. ": count changed from " .. #expected .. " to " .. #actual)
            return
        end
        for key, value in pairs(expected) do
            if key == "Dabs" and type(value) == "table" and type(actual[key]) == "table" then
                compareDabs(expected, actual, pathOf(where, key), problems)
            elseif
                not (expected.What == AIMaskData.KIND and AIMaskData.isComputed(key))
                and not isOwned(key, expected, name)
            then
                compareValue(
                    key,
                    value,
                    actual[key],
                    where,
                    problems,
                    expected.What == PAINT_WHAT or expected.What == AIMaskData.KIND
                )
            end
        end
        return
    end
    actual = storedAs(name, actual)
    local same
    if type(expected) == "number" then
        same = (type(actual) == "number" and closeEnough(expected, actual))
            or isLocalAdjustmentOmittedAtDefault(name, expected, actual)
    elseif type(expected) == "string" then
        same = actual == expected or (type(actual) == "string" and sameNumberList(expected, actual))
    elseif expected == false then
        same = actual == false or actual == nil
    else
        same = actual == expected
    end
    if not same then
        addProblem(problems, where .. ": wrote " .. tostring(expected) .. ", read back " .. tostring(actual))
    end
end

local function allowedAddition(name, value, holder, holderName)
    return isFill(name, value, holder, holderName)
        or IDS[name]
        or (ABSENT_MEANS[name] ~= nil and value == ABSENT_MEANS[name])
        or (ABSENT_MEANS[name] == nil and value == false)
        or (holder.What == AIMaskData.KIND and AIMaskData.isComputed(name))
        or (
            isLocalAdjustment(name)
            and type(value) == "number"
            and closeEnough(value, LocalSliders.storedNeutralOf(name))
        )
end

local function withoutFills(expected, actual, holderName)
    if type(expected) ~= "table" or type(actual) ~= "table" then return actual end
    local kept = {}
    for name, value in pairs(actual) do
        local wanted = expected[name]
        if wanted ~= nil and not isOwned(name, actual, holderName) then
            kept[name] = withoutFills(wanted, value, name)
        elseif wanted == nil and (type(name) ~= "string" or not isFill(name, value, actual, holderName)) then
            kept[name] = value
        end
    end
    return kept
end

function GuardedMaskWrite.withoutOwned(value, holderName)
    if type(value) ~= "table" then return value end
    local kept = {}
    for name, item in pairs(value) do
        if not isOwned(name, value, holderName) then kept[name] = GuardedMaskWrite.withoutOwned(item, name) end
    end
    return kept
end

function GuardedMaskWrite.differences(expected, actual)
    return JsonValue.differences(withoutFills(expected, expected), withoutFills(expected, actual))
end

local function mismatchesFor(plan)
    return function(expected, actual)
        local problems = {}
        if #expected ~= #actual then
            addProblem(problems, string.format("mask count changed: wrote %d, read back %d", #expected, #actual))
            return problems
        end
        for index, entry in ipairs(expected) do
            if plan[index] and plan[index].preserved then
                for _, path in ipairs(GuardedMaskWrite.differences(entry, actual[index])) do
                    addProblem(
                        problems,
                        string.format("masks[%d], left alone by this call, changed at %s", index, path)
                    )
                end
            else
                compareValue(index, entry, actual[index], "masks", problems)
            end
        end
        table.sort(problems)
        return problems
    end
end

local function additions(expected, actual, where, problems, holderName)
    for name, value in pairs(actual) do
        local wanted = expected[name]
        if wanted == nil then
            if not allowedAddition(name, value, actual, holderName) then
                addProblem(
                    problems,
                    pathOf(where, name)
                        .. ": read back "
                        .. (type(value) == "table" and "a table" or tostring(value))
                        .. ", which was not written"
                )
            end
        elseif type(wanted) == "table" and type(value) == "table" and name ~= "Dabs" then
            additions(wanted, value, pathOf(where, name), problems, name)
        end
    end
end

function GuardedMaskWrite.constructionMismatches(expected, actual)
    local problems = mismatchesFor({})(expected, actual)
    if #expected == #actual then
        for index, entry in ipairs(expected) do
            if type(actual[index]) == "table" then additions(entry, actual[index], pathOf("masks", index), problems) end
        end
    end
    table.sort(problems)
    return problems
end

local MASKS = {
    noun = "masks",
    readBackSeconds = READ_BACK_TIMEOUT_SECONDS,
    restoreSeconds = READ_BACK_TIMEOUT_SECONDS,
    restoreTitle = "Restore masks",
    read = function(settings) return deepClone(settings.MaskGroupBasedCorrections or {}) end,
    restoreOf = function(previous) return { MaskGroupBasedCorrections = previous } end,
    restoreRead = GuardedSettingsWrite.read,
    restoreProblems = function(previous, actual) return GuardedMaskWrite.differences(previous, actual) end,
}

function GuardedMaskWrite.readEntries(catalog, photo) return (GuardedSettingsWrite.read(catalog, photo, MASKS)) end

function GuardedMaskWrite.readBack(catalog, photo, mismatches)
    return GuardedSettingsWrite.readBack(catalog, photo, MASKS, mismatches)
end

function GuardedMaskWrite.inspect(catalog, photo)
    local entries, reading = GuardedSettingsWrite.read(catalog, photo, MASKS)
    return {
        process_version = reading.settings.ProcessVersion,
        mask_count = #entries,
        schema_problems = GuardedMaskWrite.formatProblems(entries),
    }
end

function GuardedMaskWrite.restore(context, catalog, photo, previous, from, to)
    to = to or context.ledger:mark()
    local restored = GuardedSettingsWrite.restore(context, catalog, photo, MASKS, previous)
    if not restored.proven then return false end
    context.ledger:undone(from, to)
    context.ledger:undone(restored.mark)
    return true
end

local function failAfterRollback(context, catalog, photo, previous, problems, mark)
    local restored = GuardedMaskWrite.restore(context, catalog, photo, previous, mark)
    local summary = describeProblems(problems)
    Log.warn(string.format("Guarded mask write failed (restored=%s): %s", tostring(restored), summary))
    if restored then
        Reply.refuse(
            "Lightroom did not keep the mask data that was written, so the photo's previous masks were"
                .. " restored: "
                .. summary
        )
    end
    error(
        "Lightroom did not keep the mask data that was written, and the previous masks could not be"
            .. " confirmed restored; check the photo's masks in Develop: "
            .. summary,
        0
    )
end

function GuardedMaskWrite.precheck(catalog, photo, proposed, processVersion)
    MaskWriteAdmission.requireAdmitted(MaskWriteAdmission.status(catalog), processVersion, "masks")
    local entries = GuardedMaskWrite.readEntries(catalog, photo)
    requireNamed(entries)
    planConstruction(entries, deepClone(proposed))
end

function GuardedMaskWrite.submit(context, catalog, photo, spec)
    if spec.unchanged then
        local current = GuardedMaskWrite.readEntries(catalog, photo)
        if spec.unchanged(current) then return { previous = current, entries = current } end
    end
    local proposed
    local written = GuardedSettingsWrite.submit(context, catalog, photo, MASKS, {
        description = spec.description,
        write = CatalogWrite.developSettings,
        requirePhoto = spec.requirePhoto,
        build = function(previous, settings)
            requireNamed(previous)
            proposed = spec.build(previous, settings)
            if proposed == nil then return nil end
            return { MaskGroupBasedCorrections = proposed }
        end,
        mismatches = function(actual) return spec.mismatches(proposed, actual) end,
    })
    if written.rejected then Reply.refuse(written.problems[1]) end
    if #written.problems > 0 then
        failAfterRollback(context, catalog, photo, written.previous, written.problems, written.mark)
    end
    return { previous = written.previous, entries = written.actual, reading = written.reading }
end

function GuardedMaskWrite.apply(context, catalog, photo, spec)
    local plan
    local admission = MaskWriteAdmission.status(catalog)
    return GuardedMaskWrite.submit(context, catalog, photo, {
        description = spec.description,
        requirePhoto = spec.requirePhoto,
        build = function(entries, settings)
            MaskWriteAdmission.requireAdmitted(admission, settings.ProcessVersion, "masks")
            local read = deepClone(entries)
            local proposed = spec.build(entries)
            if proposed == CatalogWrite.NOTHING then return nil end
            if type(proposed) ~= "table" then error("mask change produced no mask list", 0) end
            plan = planConstruction(read, proposed)
            return proposed
        end,
        mismatches = function(expected, actual)
            local problems = mismatchesFor(plan)(expected, actual)
            if #problems > 0 or not spec.readBackProblem then return problems end
            local problem, final = spec.readBackProblem(actual)
            return { problem }, final
        end,
    })
end

return GuardedMaskWrite
