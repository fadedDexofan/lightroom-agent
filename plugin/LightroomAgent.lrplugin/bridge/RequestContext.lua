local LrDate = import "LrDate"
local LrProgressScope = import "LrProgressScope"

local PluginLoader = require "PluginLoader"
local Ledger = PluginLoader.load "shared/Ledger"
local Reply = PluginLoader.load "shared/Reply"

local RequestContext = {}
RequestContext.__index = RequestContext

function RequestContext.new(title, budgetMs, sendProgress, expiresAtMs)
    local deadline = LrDate.currentTime() + budgetMs / 1000
    if expiresAtMs ~= nil then
        local converted, expiry = pcall(function() return LrDate.timeFromPosixDate(expiresAtMs / 1000) end)
        if converted and type(expiry) == "number" then deadline = math.min(deadline, expiry) end
    end
    return setmetatable({
        title = title,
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

function RequestContext:stopping(reserveSeconds) return self:isCanceled() or self:timeLeft() < reserveSeconds end

function RequestContext:requireRunning(before)
    if self:isCanceled() then Reply.refuse("the call was cancelled before " .. before) end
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

function RequestContext:warn(text) self.warnings[#self.warnings + 1] = text end

function RequestContext:finish()
    if self.scope then self.scope:done() end
end

return RequestContext
