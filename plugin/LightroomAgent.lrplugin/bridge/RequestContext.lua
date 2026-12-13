local LrDate = import "LrDate"
local LrTasks = import "LrTasks"
local LrProgressScope = import "LrProgressScope"

local PluginLoader = require "PluginLoader"
local Ledger = PluginLoader.load "shared/Ledger"
local Log = PluginLoader.load "shared/Log"
local Reply = PluginLoader.load "shared/Reply"

local RequestContext = {}
RequestContext.__index = RequestContext

function RequestContext.new(title, budgetMs, sendProgress, expiresAtMs, id)
    local receivedAt = LrDate.currentTime()
    local deadline = math.min(receivedAt + budgetMs / 1000, LrDate.timeFromPosixDate(expiresAtMs / 1000))
    return setmetatable({
        id = id,
        title = title,
        receivedAt = receivedAt,
        cancelled = false,
        deadline = deadline,
        lastProgress = -1,
        sendProgress = sendProgress,
        warnings = {},
        ledger = Ledger.new(),
    }, RequestContext)
end

function RequestContext:isCanceled() return self.cancelled or (self.scope ~= nil and self.scope:isCanceled()) end

function RequestContext:timeLeft() return self.deadline - LrDate.currentTime() end

function RequestContext:stopping(reserveSeconds)
    if self:isCanceled() then return true, "cancelled" end
    if self:timeLeft() < reserveSeconds then return true, "out_of_time" end
    return false
end

function RequestContext:requireRunning(before)
    if self:isCanceled() then Reply.refuse("the call was cancelled before " .. before, "cancelled") end
    if self:timeLeft() <= 0 then Reply.refuse("the call's time ran out before " .. before) end
end

function RequestContext:report(progress, total, message, title)
    if not self.scope then
        self.scope = LrProgressScope { title = title, caption = "Starting" }
        self.scope:setCancelable(true)
    end
    self.scope:setPortionComplete(progress, math.max(total, 1))
    self.scope:setCaption(tostring(message))
    if self.sendProgress and progress > self.lastProgress then
        self.lastProgress = progress
        self.sendProgress({ progress = progress, total = total, message = tostring(message) })
    end
end

function RequestContext:phaseSince(name, startedAt, detail)
    local ms = math.floor((LrDate.currentTime() - startedAt) * 1000 + 0.5)
    Log.info(
        string.format("Phase id=%s action=%s phase=%s ms=%d", tostring(self.id), self.title, name, ms)
            .. (detail and (" (" .. tostring(detail) .. ")") or "")
    )
end

local function packed(...) return { n = select("#", ...), ... } end

function RequestContext:timed(name, detail, step, ...)
    local startedAt = LrDate.currentTime()
    local results = packed(LrTasks.pcall(step, ...))
    self:phaseSince(name, startedAt, detail)
    if not results[1] then error(results[2], 0) end
    return unpack(results, 2, results.n)
end

function RequestContext:warn(text) self.warnings[#self.warnings + 1] = text end

function RequestContext:warnWithData(text)
    self.dataWarnings = self.dataWarnings or {}
    self.dataWarnings[#self.dataWarnings + 1] = text
end

function RequestContext:finish()
    if self.scope then self.scope:done() end
end

return RequestContext
