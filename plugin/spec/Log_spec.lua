local helper = require "spec_helper"

describe("Log", function()
    local documents, moves

    local function load()
        documents = io.popen("mktemp -d"):read("*l")
        moves = {}
        helper.installImport({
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
                    return file ~= nil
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

    it("appends each line with its time and level to LrClassicLogs in Documents", function()
        local Log = load()

        Log.info("started")
        Log.warn(42)
        Log.error("failed")

        local path = documents .. "/LrClassicLogs/LightroomAgent.log"
        assert.are.equal(path, Log.filePath())
        local lines = {}
        for line in read(path):gmatch("[^\n]+") do
            lines[#lines + 1] = line:gsub("^%d%d%d%d%-%d%d%-%d%d %d%d:%d%d:%d%d ", "")
        end
        assert.are.same({ "[info] started", "[warn] 42", "[error] failed" }, lines)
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
