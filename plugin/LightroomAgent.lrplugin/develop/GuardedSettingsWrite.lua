local LrTasks = import "LrTasks"

local PluginLoader = require "PluginLoader"
local CatalogWrite = PluginLoader.load "catalog/CatalogWrite"
local DevelopReadBack = PluginLoader.load "develop/DevelopReadBack"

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

function GuardedSettingsWrite.read(catalog, photo, part)
    local settings
    catalog:withReadAccessDo(function() settings = DevelopReadBack.saved(photo) end)
    return part.read(settings), settings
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

function GuardedSettingsWrite.restore(context, catalog, photo, part, previous)
    local mark = context.ledger:mark()
    local write = part.restoresNatively and part.restoresNatively(previous) and CatalogWrite.nativeDevelopSettings
        or CatalogWrite.developSettings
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
    local previous, payload, sent, settings
    local mark = context.ledger:mark()
    local wrote, writeError = LrTasks.pcall(
        CatalogWrite.developSettings,
        context,
        catalog,
        photo,
        spec.description,
        function()
            settings = DevelopReadBack.saved(photo)
            previous = part.read(settings)
            payload = spec.build(deepClone(previous), settings)
            if payload == nil then return nil end
            sent = true
            return deepClone(payload)
        end
    )
    if not wrote and not sent then error(writeError, 0) end
    local result = { previous = previous, settings = settings, mark = mark }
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
    if spec.trigger then
        local triggered, problem = LrTasks.pcall(spec.trigger)
        if triggered then
            result.triggerProblem = problem
        else
            result.triggerProblem = tostring(problem)
        end
    end
    local read, actual, problems, readSettings =
        LrTasks.pcall(pollUntil, catalog, photo, part, GuardedSettingsWrite.read, part.readBackSeconds, spec.mismatches)
    if not read then
        result.problems = { "the " .. part.noun .. " could not be read back: " .. tostring(actual) }
    else
        result.actual, result.problems, result.readSettings = actual, problems, readSettings
    end
    if #result.problems > 0 and result.triggerProblem then table.insert(result.problems, 1, result.triggerProblem) end
    return result
end

return GuardedSettingsWrite
