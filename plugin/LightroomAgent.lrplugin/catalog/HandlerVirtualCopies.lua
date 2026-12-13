local LrApplication = import "LrApplication"
local LrTasks = import "LrTasks"

local PluginLoader = require "PluginLoader"
local CatalogWrite = PluginLoader.load "catalog/CatalogWrite"
local DevelopBatch = PluginLoader.load "develop/DevelopBatch"
local DevelopSession = PluginLoader.load "develop/DevelopSession"
local PhotoLookup = PluginLoader.load "catalog/PhotoLookup"
local Reply = PluginLoader.load "shared/Reply"

local Handler = {}
Handler.RESERVE_SECONDS = 30

function Handler.createOne(context, catalog, photo, state, copyName, reserve)
    DevelopSession.requireAlone(catalog, photo, state)
    local masterId = tostring(PhotoLookup.masterOf(photo).localIdentifier)
    local collapsed = photo:getRawMetadata("stackInFolderIsCollapsed") == true
    local created = CatalogWrite.createVirtualCopies(context, catalog, photo, copyName, reserve)
    if not created then return end
    if collapsed and #created > 0 then
        context:warn(
            "Creating a virtual copy expanded the collapsed stack of photo "
                .. tostring(photo.localIdentifier)
                .. ". Collapse it again in Lightroom."
        )
    end
    local createdIds = {}
    for index, made in ipairs(created) do
        createdIds[index] = tostring(made.localIdentifier)
    end
    local function stop(problem)
        if #createdIds > 0 then problem = problem .. "; virtual copies created: " .. table.concat(createdIds, ", ") end
        error(problem, 0)
    end
    if #created ~= 1 then stop("Lightroom returned " .. #created .. " virtual copies instead of one") end
    local copyId = createdIds[1]
    local read, copyMaster = LrTasks.pcall(PhotoLookup.copyMaster, created[1])
    if not read then stop(Reply.messageOf(copyMaster)) end
    if not copyMaster then stop("Lightroom did not return a distinct virtual copy") end
    local copyMasterId = tostring(copyMaster.localIdentifier)
    if copyMasterId ~= masterId then
        stop(
            "Lightroom made virtual copy "
                .. copyId
                .. " of photo "
                .. tostring(copyMasterId)
                .. ", not of photo "
                .. masterId
        )
    end
    return { master_photo_id = masterId, copy_photo_id = copyId }, created[1]
end

function Handler.create(args, context)
    local catalog = LrApplication.activeCatalog()
    return DevelopBatch.run(context, catalog, {
        inputs = args.photo_ids,
        progress = "Creating virtual copies",
        restoreView = true,
        reserveSeconds = Handler.RESERVE_SECONDS,
        each = function(photo, state) return Handler.createOne(context, catalog, photo, state, args.copy_name) end,
        dataOf = function(results) return { copies = results } end,
    })
end

return Handler
