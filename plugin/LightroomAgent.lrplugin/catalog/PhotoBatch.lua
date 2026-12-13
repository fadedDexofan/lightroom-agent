local LrTasks = import "LrTasks"

local PluginLoader = require "PluginLoader"
local PhotoLookup = PluginLoader.load "catalog/PhotoLookup"
local Reply = PluginLoader.load "shared/Reply"

local PhotoBatch = {}

local function aliasesOf(resolved)
    local inputsOf, refusals = {}, {}
    for _, entry in ipairs(resolved) do
        if entry.photo then
            inputsOf[entry.photo] = inputsOf[entry.photo] or {}
            local inputs = inputsOf[entry.photo]
            inputs[#inputs + 1] = tostring(entry.id)
        end
    end
    for photo, inputs in pairs(inputsOf) do
        if #inputs > 1 then
            local listed = "listed twice, as " .. table.concat(inputs, " and ")
            refusals[photo] = {}
            for index, input in ipairs(inputs) do
                refusals[photo][index] = listed .. "; this is " .. input
            end
        end
    end
    return refusals
end

local function captionsOf(catalog, entries)
    local photos = {}
    for index, entry in ipairs(entries) do
        photos[index] = entry.photo
    end
    local read, formatted = LrTasks.pcall(
        function() return catalog:batchGetFormattedMetadata(photos, { "fileName" }) end
    )
    local captions = {}
    for _, photo in ipairs(photos) do
        local name = read and formatted and formatted[photo] and formatted[photo].fileName
        captions[photo] = name or tostring(photo.localIdentifier)
    end
    return captions
end

local function inInputOrder(items, positionOf)
    local arrival = {}
    for index, item in ipairs(items) do
        arrival[item] = index
    end
    table.sort(items, function(left, right)
        local leftAt, rightAt = positionOf[left.photo_id], positionOf[right.photo_id]
        if leftAt ~= rightAt then return leftAt < rightAt end
        return arrival[left] < arrival[right]
    end)
end

local function reserveFor(operation, started)
    if type(operation.reserveSeconds) == "function" then return operation.reserveSeconds(started) end
    return operation.reserveSeconds
end

local function groupReserve(operation, size) return operation.reserveSeconds + (size - 1) * 5 end

local function groupStep(context, operation, entries, at, started, blocked, finish)
    local group, items = operation.group, {}
    local stopCause
    local function stopping()
        local stop
        stop, stopCause = context:stopping(groupReserve(operation, #items + 1))
        return stop
    end
    for index = at, math.min(#entries, at + group.limit - 1) do
        local entry = entries[index]
        if index > at and (entry.index ~= entries[at].index + #items or blocked(entry)) then break end
        if stopping() then break end
        local item = { photo = entry.photo }
        local ok, problem = LrTasks.pcall(group.prepare, item, started + #items + 1, items, stopping)
        if not ok then
            if #items > 0 then break end
            group.retain(item)
            finish(entry, false, problem, {})
            return 1
        end
        if not item.settings then break end
        if #items > 0 and not group.compatible(items[1].settings, item.settings) then break end
        items[#items + 1] = item
    end
    if #items == 0 then return 0, true, stopCause end
    local ok, result, written = context.ledger:attempt(group.run, items, groupReserve(operation, #items))
    if ok and not result then return 0 end
    if not ok and #written == 0 then
        local stop, cause = context:stopping(operation.reserveSeconds)
        if stop then return 0, true, cause end
    end
    for offset, item in ipairs(items) do
        local entry = entries[at + offset - 1]
        group.retain(item)
        if ok and not item.problem then
            finish(entry, true, {})
        else
            finish(entry, false, item.problem or result, item.written or {})
        end
    end
    return #items
end

function PhotoBatch.run(context, catalog, operation)
    local entries, notFound, resolved = PhotoLookup.resolveDistinct(catalog, operation.inputs)
    for index, entry in ipairs(resolved) do
        entry.index = index
    end
    local batch = { results = {}, failed = {}, unknown = {}, not_found = notFound, remaining = {} }
    if #entries == 0 then return batch end
    local listedTwice = operation.duplicates == "refuse" and aliasesOf(resolved) or {}
    local title = operation.progress

    local function finish(entry, ok, value, written)
        local photoId = tostring(entry.photo.localIdentifier)
        if ok and operation.fits and not operation.fits(value) then
            batch.remaining[#batch.remaining + 1] = entry.id
            return false
        end
        if ok then
            value.photo_id = photoId
            batch.results[#batch.results + 1] = value
            return true
        end
        local class, reason = Reply.stopped(value, written)
        local list = class == "failed" and batch.failed or batch.unknown
        list[#list + 1] = { photo_id = photoId, reason = reason }
        return true
    end

    local function blocked(entry) return listedTwice[entry.photo] or (operation.held and operation.held(entry)) end

    local function loop()
        local captions = title and captionsOf(catalog, entries)
        local started, stopped, at = 0, false, 1
        local function stopping()
            if not stopped then
                stopped, batch.stop_cause = context:stopping(reserveFor(operation, started))
            end
            return stopped
        end
        while at <= #entries do
            local entry, count = entries[at], 1
            local photoId = tostring(entry.photo.localIdentifier)
            local held = blocked(entry)
            if listedTwice[entry.photo] then
                for _, reason in ipairs(listedTwice[entry.photo]) do
                    batch.failed[#batch.failed + 1] = { photo_id = photoId, reason = reason }
                end
            elseif held and not held.remaining then
                batch.failed[#batch.failed + 1] = { photo_id = photoId, reason = held.reason }
            elseif held or stopping() then
                batch.remaining[#batch.remaining + 1] = entry.id
            else
                if title then context:report(started, #entries, captions[entry.photo], title) end
                if operation.group then
                    count, stopped, batch.stop_cause =
                        groupStep(context, operation, entries, at, started, blocked, finish)
                else
                    stopped = not finish(entry, context.ledger:attempt(operation.each, entry.photo, entry))
                end
                started = started + count
            end
            at = at + count
        end
        if title and started > 0 then context:report(started, #entries, "Done", title) end
        return batch.results
    end

    if operation.around then
        operation.around(loop, entries)
    else
        loop()
    end

    if operation.confirm then
        local verdict = operation.confirm(batch.results)
        batch.results = verdict.confirmed
        for _, item in ipairs(verdict.failed or {}) do
            batch.failed[#batch.failed + 1] = item
        end
        for _, item in ipairs(verdict.unknown or {}) do
            batch.unknown[#batch.unknown + 1] = item
        end
        batch.report = verdict.report
    end
    local positionOf = {}
    for _, entry in ipairs(entries) do
        positionOf[tostring(entry.photo.localIdentifier)] = entry.index
    end
    inInputOrder(batch.failed, positionOf)
    inInputOrder(batch.unknown, positionOf)
    return batch
end

function PhotoBatch.reply(batch, dataOf, own)
    local data = #batch.results > 0 and dataOf(batch.results) or nil
    local warnings, problem = nil, own and own.problem
    if batch.report then
        local report = batch.report(data)
        data, warnings = report.data, report.warnings
        if report.problem then problem = problem and problem .. "; " .. report.problem or report.problem end
    end
    return Reply.parts({
        data = data,
        failed = batch.failed,
        unknown = batch.unknown,
        not_found = batch.not_found,
        remaining = batch.remaining,
        stop_cause = batch.stop_cause,
        warnings = warnings,
        problem = problem,
    })
end

return PhotoBatch
