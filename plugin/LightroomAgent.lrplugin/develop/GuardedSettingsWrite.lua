local LrTasks = import "LrTasks"

local PluginLoader = require "PluginLoader"
local CatalogWrite = PluginLoader.load "catalog/CatalogWrite"
local DevelopReadBack = PluginLoader.load "develop/DevelopReadBack"
local DevelopSession = PluginLoader.load "develop/DevelopSession"

local GuardedSettingsWrite = {}

local POLL_SECONDS = 0.1
local TOLERANCE = 1e-5
local MAX_REPORTED_PROBLEMS = 6

local function deepClone(value)
    if type(value) ~= "table" then return value end
    local copy = {}
    for key, item in pairs(value) do
        copy[key] = deepClone(item)
    end
    return copy
end

GuardedSettingsWrite.deepClone = deepClone

function GuardedSettingsWrite.closeEnough(left, right)
    return math.abs(left - right) <= TOLERANCE * math.max(1, math.abs(left))
end

function GuardedSettingsWrite.sameLeaf(expected, actual)
    if type(expected) == "number" and type(actual) == "number" then
        return GuardedSettingsWrite.closeEnough(expected, actual)
    end
    return expected == actual
end

function GuardedSettingsWrite.describeProblems(problems)
    local shown = {}
    for index = 1, math.min(#problems, MAX_REPORTED_PROBLEMS) do
        shown[index] = problems[index]
    end
    local text = table.concat(shown, "; ")
    if #problems > MAX_REPORTED_PROBLEMS then
        text = text .. string.format("; and %d more", #problems - MAX_REPORTED_PROBLEMS)
    end
    return text
end

local function settingsFor(reading, part)
    if part.requiredKeys then reading:require(part.requiredKeys) end
    return reading.settings
end

function GuardedSettingsWrite.read(catalog, photo, part)
    local reading = DevelopReadBack.readIn(catalog, photo)
    return part.read(settingsFor(reading, part)), reading
end

local function readOnce(catalog, photo, part, read)
    if not part.rereadsUnreadable then return true, read(catalog, photo, part) end
    return LrTasks.pcall(read, catalog, photo, part)
end

local function pollUntil(catalog, photo, part, read, seconds, problemsOf)
    local waited, lastSample = 0, nil
    while true do
        local readable, actual, sample = readOnce(catalog, photo, part, read)
        local problems, final
        if readable then
            lastSample = sample
            problems, final = problemsOf(actual, sample)
        else
            actual, problems = nil, { "the " .. part.noun .. " could not be read back: " .. tostring(actual) }
        end
        if #problems == 0 or final or waited >= seconds then return actual, problems, lastSample end
        LrTasks.sleep(POLL_SECONDS)
        waited = waited + POLL_SECONDS
    end
end

function GuardedSettingsWrite.readBack(catalog, photo, part, problemsOf, requirePhoto)
    if part.settleSeconds then LrTasks.sleep(part.settleSeconds) end
    local read = GuardedSettingsWrite.read
    if requirePhoto then
        read = function(...)
            return DevelopSession.readBackWith(requirePhoto, catalog, photo, GuardedSettingsWrite.read, ...)
        end
    end
    return pollUntil(catalog, photo, part, read, part.readBackSeconds, problemsOf)
end

function GuardedSettingsWrite.restore(context, catalog, photo, part, previous)
    local mark = context.ledger:mark()
    local write = part.restoresNatively and part.restoresNatively(previous) and CatalogWrite.restoreNativeSettings
        or CatalogWrite.restoreSettings
    local wrote, writeError = LrTasks.pcall(
        write,
        context,
        catalog,
        photo,
        part.restoreTitle,
        function() return part.restoreOf(deepClone(previous)) end
    )
    if not wrote then return { problem = tostring(writeError) } end
    local read, actual, problems, sample = LrTasks.pcall(
        pollUntil,
        catalog,
        photo,
        part,
        part.restoreRead,
        part.restoreSeconds,
        function(current, sampled) return part.restoreProblems(previous, current, sampled) end
    )
    if not read then return { problem = tostring(actual) } end
    if #problems > 0 then return { problem = GuardedSettingsWrite.describeProblems(problems), sample = sample } end
    return { proven = true, mark = mark, sample = sample }
end

function GuardedSettingsWrite.submit(context, catalog, photo, part, spec)
    local previous, payload, sent, reading
    if spec.requirePhoto then spec.requirePhoto(catalog, photo, spec.description) end
    local mark = context.ledger:mark()
    local wrote, writeError = LrTasks.pcall(spec.write, context, catalog, photo, spec.description, function()
        reading = DevelopReadBack.read(photo)
        local settings = settingsFor(reading, part)
        previous = part.read(settings)
        payload = spec.build(deepClone(previous), settings, reading)
        if payload == nil then return nil end
        sent = true
        return deepClone(payload)
    end)
    if not wrote and not sent then error(writeError, 0) end
    if not wrote and #context.ledger:since(mark) > 0 then
        error(
            string.format(
                "Lightroom raised after %s was submitted, so the %s may have changed: %s",
                spec.description,
                part.noun,
                tostring(writeError)
            ),
            0
        )
    end
    local result = { previous = previous, reading = reading, mark = mark }
    if not wrote then
        result.rejected = true
        result.problems = { "Lightroom rejected the write: " .. tostring(writeError) }
        return result
    end
    if payload == nil then
        result.actual, result.problems = previous, {}
        return result
    end
    result.written = context.ledger:mark()
    local read, actual, problems =
        LrTasks.pcall(GuardedSettingsWrite.readBack, catalog, photo, part, spec.mismatches, spec.requirePhoto)
    if not read then
        DevelopSession.rethrowSwitch(actual)
        result.problems = { "the " .. part.noun .. " could not be read back: " .. tostring(actual) }
    else
        result.actual, result.problems = actual, problems
    end
    return result
end

return GuardedSettingsWrite
