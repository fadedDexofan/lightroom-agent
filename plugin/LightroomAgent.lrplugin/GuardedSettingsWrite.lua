local LrTasks = import "LrTasks"

local CatalogWrite = require "CatalogWrite"
local DevelopReadBack = require "DevelopReadBack"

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

local function pollUntil(catalog, photo, part, seconds, problemsOf)
    local waited = 0
    while true do
        local actual = GuardedSettingsWrite.read(catalog, photo, part)
        local problems = problemsOf(actual, waited)
        if #problems == 0 or waited >= seconds then return actual, problems end
        LrTasks.sleep(POLL_SECONDS)
        waited = waited + POLL_SECONDS
    end
end

function GuardedSettingsWrite.restore(context, catalog, photo, part, previous, from, to)
    to = to or context.ledger:mark()
    local beforeRestore = context.ledger:mark()
    local wrote, writeError = LrTasks.pcall(
        CatalogWrite.developSettings,
        context,
        catalog,
        photo,
        part.restoreTitle,
        function() return part.restoreOf(deepClone(previous)) end
    )
    if not wrote then return false, tostring(writeError) end
    local read, actual, problems = LrTasks.pcall(
        pollUntil,
        catalog,
        photo,
        part,
        part.restoreSeconds,
        function(current, waited) return part.restoreProblems(photo, previous, current, waited) end
    )
    if not read then return false, tostring(actual) end
    if #problems > 0 then return false, GuardedSettingsWrite.describeProblems(problems) end
    if not part.proves(previous) then return false, part.unproven end
    context.ledger:undone(from, to)
    context.ledger:undone(beforeRestore)
    return true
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
        result.problems = { "Lightroom rejected the write: " .. tostring(writeError) }
        return result
    end
    if payload == nil then
        result.actual, result.problems = previous, {}
        return result
    end
    local read, actual, problems = LrTasks.pcall(
        pollUntil,
        catalog,
        photo,
        part,
        part.readBackSeconds,
        function(current) return spec.mismatches(payload, current) end
    )
    if not read then
        result.problems = { "the " .. part.noun .. " could not be read back: " .. tostring(actual) }
        return result
    end
    result.actual, result.problems = actual, problems
    return result
end

return GuardedSettingsWrite
