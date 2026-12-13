local LrDate = import "LrDate"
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
        local existing = LrFileUtils.exists(rolled)
        if existing == "directory" then return end
        if existing == "file" then LrFileUtils.delete(rolled) end
        LrFileUtils.move(path, rolled)
    end)
end

local function stamp()
    local ms = math.floor((LrDate.currentTime() - LrDate.timeFromPosixDate(0)) * 1000 + 0.5)
    return os.date("%Y-%m-%d %H:%M:%S", math.floor(ms / 1000)) .. string.format(".%03d", ms % 1000)
end

local function write(level, msg)
    local path = Log.filePath()
    local fh = io.open(path, "a")
    if not fh then return end
    fh:write(stamp() .. " [" .. level .. "] " .. tostring(msg) .. "\n")
    local size = fh:seek("end")
    fh:close()
    rotateIfLarge(path, size)
end

function Log.info(msg) write("info", msg) end
function Log.warn(msg) write("warn", msg) end
function Log.error(msg) write("error", msg) end

return Log
