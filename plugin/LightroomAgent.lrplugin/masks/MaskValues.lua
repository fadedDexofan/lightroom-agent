local PluginLoader = require "PluginLoader"
local Contract = PluginLoader.load "Contract"
local GuardedMaskWrite = PluginLoader.load "masks/GuardedMaskWrite"
local GuardedSettingsWrite = PluginLoader.load "develop/GuardedSettingsWrite"
local JsonValue = PluginLoader.load "shared/JsonValue"
local LocalSliders = PluginLoader.load "masks/LocalSliders"
local MaskAddressing = PluginLoader.load "masks/MaskAddressing"
local MaskCurves = PluginLoader.load "masks/MaskCurves"
local MaskFields = PluginLoader.load "masks/MaskFields"
local MaskPointColors = PluginLoader.load "masks/MaskPointColors"
local PointColor = PluginLoader.load "develop/PointColor"
local Reply = PluginLoader.load "shared/Reply"

local MaskValues = {}

local SLIDERS_STEP = "Set Mask Adjustments"
local CURVES_STEP = "Set Mask Curves"
local SWATCH_STEPS = {
    add = "Add Point Color Swatch",
    update = "Update Point Color Swatch",
    delete = "Delete Point Color Swatch",
    clear = "Clear Point Color Swatches",
}
local COLORS_KEY = "LocalPointColors"
local UNORDERED_RANGE_CONSEQUENCE = "Lightroom drops every swatch of a mask that holds such a range"
local VARIANCE_KEY = "LocalColorVariance"

local DECODERS = {
    adjustments = function(entry)
        local adjustments = {}
        for _, slider in ipairs(LocalSliders.list) do
            local stored = entry[slider.stored]
            adjustments[slider.name] = stored == nil and LocalSliders.neutralOf(slider)
                or LocalSliders.valueOf(slider, stored)
        end
        return adjustments
    end,
    curves = function(entry, values)
        local curves = {}
        for _, channel in ipairs(MaskCurves.channels) do
            local points = MaskCurves.ofEntry(entry, channel)
            curves[channel.name] = points or MaskFields.unreadable(values, "curves." .. channel.name)
        end
        return curves
    end,
    swatches = function(entry, values)
        local read = MaskPointColors.fromStored(entry[COLORS_KEY], entry[VARIANCE_KEY])
        if read.swatches then return PointColor.indexed(read.swatches) end
        local index = read.unreadableIndex
        local missing = MaskFields.unreadable(values, index and ("swatches[" .. index .. "]") or "swatches")
        values.swatch_count = read.count or missing
        return nil
    end,
}
local ALL_KINDS = { "adjustments", "curves", "swatches" }

local function decode(entry, kinds)
    local values = {}
    for _, kind in ipairs(kinds) do
        values[kind] = DECODERS[kind](entry, values)
    end
    return values
end

local function kindsOf(change)
    local kinds = {}
    if change.adjustments then kinds[#kinds + 1] = "adjustments" end
    if change.curves then kinds[#kinds + 1] = "curves" end
    if change.swatch then kinds[#kinds + 1] = "swatches" end
    return kinds
end

function MaskValues.read(catalog, photo, maskId, kinds)
    local _, entry = MaskAddressing.mask(photo, GuardedMaskWrite.readEntries(catalog, photo), maskId)
    return decode(entry, kinds or ALL_KINDS)
end

function MaskValues.adjustmentsOf(entry, requested)
    local all, picked = DECODERS.adjustments(entry), {}
    for name in pairs(requested) do
        picked[name] = all[name]
    end
    return picked
end

local function sliderEdit(slider, value)
    local stored = LocalSliders.storedOf(slider, value)
    local fields = { { key = slider.stored, value = stored } }
    return {
        name = slider.name,
        fieldsFor = function() return fields end,
        holds = function(entry)
            local current = entry[slider.stored]
            if current == nil then current = LocalSliders.storedNeutralOf(slider.stored) end
            return JsonValue.equal(current, stored)
        end,
        describe = function(field, actual)
            if type(actual) ~= "number" then return nil end
            return string.format(
                "%s: wrote %s, Lightroom stored %s",
                slider.name,
                tostring(LocalSliders.valueOf(slider, field.value)),
                tostring(LocalSliders.valueOf(slider, actual))
            )
        end,
    }
end

local function pointsText(strings) return type(strings) == "table" and table.concat(strings, " ") or "nothing" end

local function curveEdit(channel, points)
    local fields = { { key = channel.stored, value = MaskCurves.toStored(points) }, { key = channel.extended } }
    return {
        name = channel.name .. " curve",
        fieldsFor = function() return fields end,
        holds = function(entry) return JsonValue.equal(MaskCurves.ofEntry(entry, channel), points) end,
        describe = function(field, actual)
            if field.key ~= channel.stored then return nil end
            return string.format(
                "%s curve: wrote %s, Lightroom stored %s",
                channel.name,
                pointsText(field.value),
                pointsText(actual)
            )
        end,
    }
end

local function requireSwatch(maskId, index, count)
    if index > count then
        Reply.refuse(
            string.format("No swatch at index %d on mask %s (the mask has %d)", index, tostring(maskId), count)
        )
    end
end

local function swatchCountText(value) return type(value) == "table" and (#value .. " entries") or "nothing" end

local function describeSwatchList(field, actual)
    return string.format(
        "Point Color %s: wrote %s, Lightroom stored %s",
        field.key,
        swatchCountText(field.value),
        swatchCountText(actual)
    )
end

local function requireSwatchLists(entry)
    local read = MaskPointColors.fromStored(entry[COLORS_KEY], entry[VARIANCE_KEY])
    if not read.swatches and not read.unreadableIndex then
        Reply.refuse("Lightroom stored unreadable Point Color lists")
    end
    return read
end

local function requireReadableSwatches(entry)
    local read = requireSwatchLists(entry)
    if read.unreadableIndex then
        Reply.refuse("Lightroom stored an unreadable Point Color swatch at index " .. read.unreadableIndex)
    end
    return read.swatches
end

local function copySwatchLists(entry)
    local colors, variances = {}, {}
    for position, text in ipairs(entry[COLORS_KEY] or {}) do
        colors[position] = text
        variances[position] = MaskPointColors.storedVariance(entry[VARIANCE_KEY], position)
    end
    return colors, variances
end

local function swatchFields(colors, variances)
    return { { key = COLORS_KEY, value = colors }, { key = VARIANCE_KEY, value = variances } }
end

local function swatchUpdate(maskId, swatch)
    local index, patch = swatch.index, swatch.fields
    local function storedOf(current)
        local merged = PointColor.merge(current, patch)
        PointColor.requireOrderedRanges(merged, index, UNORDERED_RANGE_CONSEQUENCE)
        return MaskPointColors.toStored(merged)
    end
    return {
        name = "Point Color swatch " .. index,
        fieldsFor = function(entry)
            local colors, variances = copySwatchLists(entry)
            local current = requireReadableSwatches(entry)[index]
            colors[index], variances[index] = storedOf(current)
            return swatchFields(colors, variances)
        end,
        holds = function(entry)
            local swatches = requireReadableSwatches(entry)
            requireSwatch(maskId, index, #swatches)
            local color, variance = storedOf(swatches[index])
            return JsonValue.equal(swatches[index], MaskPointColors.fromStored({ color }, { variance }).swatches[1])
        end,
        describe = function(field, actual)
            return string.format(
                "Point Color swatch %d: wrote %s, Lightroom stored %s",
                index,
                tostring(field.value[index]),
                type(actual) == "table" and tostring(actual[index]) or "nothing"
            )
        end,
    }
end

local function swatchDelete(maskId, swatch)
    local index = swatch.index
    return {
        name = "the deletion of Point Color swatch " .. index,
        fieldsFor = function(entry)
            local colors, variances = copySwatchLists(entry)
            table.remove(colors, index)
            table.remove(variances, index)
            if #colors == 0 then return swatchFields() end
            return swatchFields(colors, variances)
        end,
        holds = function(entry)
            requireSwatch(maskId, index, requireSwatchLists(entry).count)
            return false
        end,
        describe = describeSwatchList,
    }
end

local function swatchesClear()
    return {
        name = "clearing the Point Color swatches",
        fieldsFor = function() return swatchFields() end,
        holds = function(entry)
            requireSwatchLists(entry)
            return entry[COLORS_KEY] == nil and entry[VARIANCE_KEY] == nil
        end,
        describe = describeSwatchList,
    }
end

local function swatchAdd(maskId, swatch)
    local added = PointColor.newSwatch(swatch.fields)
    return {
        name = "the new Point Color swatch",
        fieldsFor = function(entry)
            local colors, variances = copySwatchLists(entry)
            colors[#colors + 1], variances[#variances + 1] = MaskPointColors.toStored(added)
            return swatchFields(colors, variances)
        end,
        holds = function(entry)
            local swatches = requireReadableSwatches(entry)
            if #swatches >= Contract.POINT_COLOR.max_swatches then
                Reply.refuse(
                    string.format(
                        "Mask %s already holds %d Point Color swatches, the most Lightroom allows",
                        tostring(maskId),
                        Contract.POINT_COLOR.max_swatches
                    )
                )
            end
            PointColor.requireNewSource(
                swatches,
                added,
                "Mask " .. tostring(maskId),
                Contract.STORED_MASK_DECIMAL_PLACES
            )
            return false
        end,
        describe = describeSwatchList,
    }
end

local SWATCH_EDITS = { add = swatchAdd, update = swatchUpdate, delete = swatchDelete, clear = swatchesClear }

local function editsOf(maskId, change)
    local edits = {}
    for _, slider in ipairs(LocalSliders.list) do
        local value = change.adjustments and change.adjustments[slider.name]
        if value ~= nil then edits[#edits + 1] = sliderEdit(slider, value) end
    end
    for _, channel in ipairs(MaskCurves.channels) do
        local points = change.curves and change.curves[channel.name]
        if points ~= nil then edits[#edits + 1] = curveEdit(channel, points) end
    end
    if change.swatch then edits[#edits + 1] = SWATCH_EDITS[change.swatch.action](maskId, change.swatch) end
    return edits
end

local function historyStepOf(change)
    if change.swatch then return SWATCH_STEPS[change.swatch.action] end
    if change.curves then return CURVES_STEP end
    return SLIDERS_STEP
end

local function pending(entry, edits)
    local differing = {}
    for _, edit in ipairs(edits) do
        if not edit.holds(entry) then differing[#differing + 1] = edit end
    end
    return differing
end

local function planned(entry, edits)
    local plan = {}
    for _, edit in ipairs(edits) do
        plan[#plan + 1] = { name = edit.name, describe = edit.describe, fields = edit.fieldsFor(entry) }
    end
    return plan
end

local function apply(entry, plan)
    for _, step in ipairs(plan) do
        for _, field in ipairs(step.fields) do
            entry[field.key] = field.value
        end
    end
end

local function keysOf(plan)
    local keys = {}
    for _, step in ipairs(plan) do
        for _, field in ipairs(step.fields) do
            keys[#keys + 1] = field.key
        end
    end
    return keys
end

local function mismatchesOf(index, plan)
    local byPath = {}
    for _, step in ipairs(plan) do
        for _, field in ipairs(step.fields) do
            byPath[tostring(index) .. "." .. field.key] = { step = step, field = field }
        end
    end
    return function(expected, actual)
        local mismatches, described = {}, {}
        for _, path in ipairs(GuardedMaskWrite.differences(expected, actual)) do
            local fieldPath = path:match("^(%d+%.[^.]+)")
            local named = fieldPath and byPath[fieldPath]
            local text = named
                and named.step.describe(named.field, type(actual[index]) == "table" and actual[index][named.field.key])
            if text == nil then
                mismatches[#mismatches + 1] = path .. " changed"
            elseif not described[fieldPath] then
                described[fieldPath] = true
                mismatches[#mismatches + 1] = text
            end
        end
        return mismatches
    end
end

local function submitEdits(context, catalog, photo, maskId, description, kinds, edits)
    local index, before, plan
    local submitted = GuardedMaskWrite.submit(context, catalog, photo, {
        description = description,
        unchanged = function(entries)
            local _, current = MaskAddressing.mask(photo, entries, maskId)
            return #pending(current, edits) == 0
        end,
        build = function(snapshot)
            local entry
            index, entry = MaskAddressing.mask(photo, snapshot, maskId)
            before = GuardedSettingsWrite.deepClone(entry)
            plan = planned(entry, pending(entry, edits))
            if #plan == 0 then return nil end
            apply(entry, plan)
            entry.CorrectionActive = true
            return snapshot
        end,
        mismatches = function(expected, actual) return mismatchesOf(index, plan)(expected, actual) end,
    })
    if plan == nil then
        local _, current = MaskAddressing.mask(photo, submitted.entries, maskId)
        local values = decode(current, kinds)
        return { before = values, after = values, written = {} }
    end
    if #plan > 0 and before.CorrectionActive == false then
        context:warn(
            string.format(
                "mask %s was hidden (CorrectionActive false); this write showed it again, as"
                    .. " Lightroom's own sliders do",
                tostring(maskId)
            )
        )
    end
    return {
        before = decode(before, kinds),
        after = decode(submitted.entries[index], kinds),
        written = keysOf(plan),
    }
end

function MaskValues.write(context, catalog, photo, maskId, change)
    return submitEdits(context, catalog, photo, maskId, historyStepOf(change), kindsOf(change), editsOf(maskId, change))
end

local NAMES = { adjustments = LocalSliders.list, curves = MaskCurves.channels }

function MaskValues.changes(result, kind, requested, field)
    local values, changed, unchanged = {}, {}, {}
    for _, named in ipairs(NAMES[kind]) do
        local name = named.name
        if requested[name] ~= nil then
            local from, to = result.before[kind][name], result.after[kind][name]
            values[name] = to
            if JsonValue.equal(from, to) then
                unchanged[#unchanged + 1] = name
            else
                changed[#changed + 1] = { [field] = name, from = from, to = to }
            end
        end
    end
    return values, changed, unchanged
end

return MaskValues
