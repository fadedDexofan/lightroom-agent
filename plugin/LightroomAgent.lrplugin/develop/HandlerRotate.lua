local LrApplication = import "LrApplication"
local LrTasks = import "LrTasks"

local PluginLoader = require "PluginLoader"
local CatalogWrite = PluginLoader.load "catalog/CatalogWrite"
local CropTool = PluginLoader.load "develop/CropTool"
local DevelopBatch = PluginLoader.load "develop/DevelopBatch"
local DevelopSession = PluginLoader.load "develop/DevelopSession"
local ImageFrame = PluginLoader.load "develop/ImageFrame"

local Handler = {}
local RESERVE_SECONDS = 45
local TURN_SECONDS = 7.5

local COMMANDS = { left = "rotateLeft", right = "rotateRight" }

local function readOrientation(catalog, photo)
    local orientation
    catalog:withReadAccessDo(function() orientation = photo:getRawMetadata("orientation") end)
    return orientation
end

local function rotate(context, catalog, photo, state, direction)
    local command = COMMANDS[direction]
    DevelopSession.requireFunctions("rotate_photos", "photo", photo, { command })
    DevelopSession.requireCropToolClosed()
    DevelopSession.requireAlone(catalog, photo, state)
    local before = readOrientation(catalog, photo)
    local expected = ImageFrame.turned(before, direction)
    DevelopSession.requireCropToolClosed()
    CatalogWrite.invokeAlone(context, catalog, photo, command, photo[command], photo)
    local after
    local turned = DevelopSession.waitFor(function()
        after = readOrientation(catalog, photo)
        return after == expected
    end, TURN_SECONDS)
    if not turned then
        error(
            string.format(
                "the orientation was %s, should read %s after the turn and reads %s",
                before,
                expected,
                tostring(after)
            ),
            0
        )
    end
    return { orientation = { before = before, after = after } }
end

function Handler.rotate(args, context)
    local catalog = LrApplication.activeCatalog()
    local closed = DevelopSession.run(
        context,
        catalog,
        nil,
        function() return CropTool.close(context, catalog, RESERVE_SECONDS) end
    )
    local ok, reply = LrTasks.pcall(function()
        return DevelopBatch.run(context, catalog, {
            inputs = args.photo_ids,
            progress = "Rotating photos",
            restoreView = true,
            reserveSeconds = RESERVE_SECONDS,
            each = function(photo, state) return rotate(context, catalog, photo, state, args.direction) end,
        })
    end)
    if closed and ok and reply.data then
        reply.data.crop_tool_closed = { closed }
    elseif closed then
        CropTool.warnWithoutData(context, closed)
    end
    if not ok then error(reply, 0) end
    return reply
end

return Handler
