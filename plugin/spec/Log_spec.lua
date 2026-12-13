local helper = require "spec_helper"

describe("Log", function()
    local documents, moves, now

    local function load()
        documents = io.popen("mktemp -d"):read("*l")
        moves = {}
        now = 0
        helper.installImport({
            LrDate = { currentTime = function() return now end },
            LrPathUtils = {
                child = function(a, b) return a .. "/" .. b end,
                getStandardFilePath = function(name)
                    assert.are.equal("documents", name)
                    return documents
                end,
            },
            LrFileUtils = {
                createAllDirectories = function(dir) os.execute('mkdir -p "' .. dir .. '"') end,
                exists = function(path)
                    local file = io.open(path)
                    if file then file:close() end
                    return file and "file" or false
                end,
                delete = function(path) os.remove(path) end,
                move = function(from, to)
                    moves[#moves + 1] = { from, to }
                    os.rename(from, to)
                end,
            },
        })
        return dofile("plugin/LightroomAgent.lrplugin/shared/Log.lua")
    end

    local function read(path)
        local file = io.open(path)
        if not file then return nil end
        local text = file:read("*a")
        file:close()
        return text
    end

    after_each(function() os.execute('rm -rf "' .. documents .. '"') end)

    it("appends each line with its time to the millisecond and its level to LrClassicLogs in Documents", function()
        local Log = load()
        local posix = 1765283696

        now = posix - 978307200 + 0.25
        Log.info("started")
        now = now + 0.5
        Log.warn(42)
        now = now + 1.25
        Log.error("failed")

        local path = documents .. "/LrClassicLogs/LightroomAgent.log"
        assert.are.equal(path, Log.filePath())
        local lines = {}
        for line in read(path):gmatch("[^\n]+") do
            lines[#lines + 1] = line
        end
        assert.are.same({
            os.date("%Y-%m-%d %H:%M:%S", posix) .. ".250 [info] started",
            os.date("%Y-%m-%d %H:%M:%S", posix) .. ".750 [warn] 42",
            os.date("%Y-%m-%d %H:%M:%S", posix + 2) .. ".000 [error] failed",
        }, lines)
    end)

    it("does not send a directory at the rotated log path to recursive deletion", function()
        local Log = load()
        local path = Log.filePath()
        local disk, deleted = import "LrFileUtils", {}
        disk.exists = function(name) return name == path .. ".1" and "directory" or false end
        disk.delete = function(name) deleted[#deleted + 1] = name end
        local file = assert(io.open(path, "w"))
        file:write(string.rep("x", 5 * 1024 * 1024))
        file:close()

        Log.info("over the cap")
        assert.are.same({}, deleted)
        assert.are.same({}, moves)
    end)

    it("moves a log past 5 MiB aside to .1, replacing an earlier one, and starts afresh", function()
        local Log = load()
        local path = Log.filePath()
        local file = io.open(path, "w")
        file:write(string.rep("x", 5 * 1024 * 1024))
        file:close()
        file = io.open(path .. ".1", "w")
        file:write("older")
        file:close()

        Log.info("over the cap")
        Log.info("fresh")

        assert.are.same({ { path, path .. ".1" } }, moves)
        assert.truthy(read(path .. ".1"):find("over the cap\n$"))
        assert.truthy(read(path):find("^%S+ %S+ %[info%] fresh\n$"))
    end)
end)
