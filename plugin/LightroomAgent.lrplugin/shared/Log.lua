local LrFileUtils = import "LrFileUtils"
local LrPathUtils = import "LrPathUtils"

local Log = {}

local MAX_LOG_BYTES = 5 * 1024 * 1024

local resolvedPath

function Log.filePath()
    if not resolvedPath then
        local dir = LrPathUtils.child(LrPathUtils.getStandardFilePath("documents"), "LrClassicLogs")
        LrFileUtils.createAllDirectories(dir)
        resolvedPath = LrPathUtils.child(dir, "LightroomAgent.log")
    end
    return resolvedPath
end

local function rotateIfLarge(path, size)
    if size <= MAX_LOG_BYTES then return end
    pcall(function()
        local rolled = path .. ".1"
        if LrFileUtils.exists(rolled) then LrFileUtils.delete(rolled) end
        LrFileUtils.move(path, rolled)
    end)
end

local function write(level, msg)
    local path = Log.filePath()
    local fh = io.open(path, "a")
    if not fh then return end
    fh:write(os.date("%Y-%m-%d %H:%M:%S") .. " [" .. level .. "] " .. tostring(msg) .. "\n")
    local size = fh:seek("end")
    fh:close()
    rotateIfLarge(path, size)
end

function Log.info(msg) write("info", msg) end
function Log.warn(msg) write("warn", msg) end
function Log.error(msg) write("error", msg) end

return Log
