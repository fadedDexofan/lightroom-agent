local LrDate = import "LrDate"
local LrTasks = import "LrTasks"

local PluginLoader = require "PluginLoader"
local DevelopReadBack = PluginLoader.load "develop/DevelopReadBack"
local PhotoRecord = PluginLoader.load "catalog/PhotoRecord"
local Reply = PluginLoader.load "shared/Reply"
local SettingsChanges = PluginLoader.load "develop/SettingsChanges"

local TemporaryCopy = {}

local MINIMUM_AGE_SECONDS = 1
local STABLE_INTERVAL_SECONDS = 0.25

TemporaryCopy.SETTLE_SECONDS = MINIMUM_AGE_SECONDS + STABLE_INTERVAL_SECONDS

local function stable(previous, current)
    local changes = SettingsChanges.compare(previous, current)
    if changes.changeCount > 0 then return false end
    for _, item in ipairs(changes.unavailable) do
        if item.side ~= "both" then return false end
    end
    return true
end

local SETTLING = "waiting for the new copy to settle"

local function settled(context, catalog, copy, createdAt, held)
    context:requireRunning(SETTLING)
    local previous, changing = DevelopReadBack.readIn(catalog, copy), false
    while true do
        context:requireRunning(SETTLING)
        if context:timeLeft() < held + STABLE_INTERVAL_SECONDS then
            Reply.refuse(
                (
                    changing
                        and "Lightroom was still changing the new copy's settings when too little time was left"
                    or "Too little time was left to wait for the new copy to settle"
                ) .. " to develop and export the copy and finish cleanup"
            )
        end
        LrTasks.sleep(STABLE_INTERVAL_SECONDS)
        context:requireRunning(SETTLING)
        local current = DevelopReadBack.readIn(catalog, copy)
        changing = not stable(previous, current)
        if LrDate.currentTime() - createdAt >= MINIMUM_AGE_SECONDS and not changing then return end
        previous = current
    end
end

function TemporaryCopy.develop(context, catalog, copy, createdAt, development, state, held)
    local reserve = development.longest + held
    context:timed(
        "copy_settle",
        "photo " .. PhotoRecord.idOf(copy),
        settled,
        context,
        catalog,
        copy,
        createdAt,
        reserve
    )
    context:requireRunning("developing the new copy")
    development.apply(copy, state, held)
end

return TemporaryCopy
