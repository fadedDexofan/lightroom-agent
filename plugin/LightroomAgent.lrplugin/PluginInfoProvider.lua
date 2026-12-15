local LrTasks = import "LrTasks"
local LrDate = import "LrDate"
local LrFunctionContext = import "LrFunctionContext"
local LrSocket = import "LrSocket"
local LrPrefs = import "LrPrefs"
local LrView = import "LrView"
local LrUUID = import "LrUUID"
local LrFileUtils = import "LrFileUtils"

local PluginLoader = require "PluginLoader"
local JSON = PluginLoader.load "shared/JSON"
local PluginFiles = PluginLoader.load "bridge/PluginFiles"
local Contract = PluginLoader.load "Contract"
local DevelopSession = PluginLoader.load "develop/DevelopSession"
local Reply = PluginLoader.load "shared/Reply"
local RequestContext = PluginLoader.load "bridge/RequestContext"
local Log = PluginLoader.load "shared/Log"
local HandlerLoads = PluginLoader.load "bridge/HandlerLoads"
local ServerStatus = PluginLoader.load "bridge/ServerStatus"
local PluginServerPolicy = PluginLoader.load "bridge/PluginServerPolicy"
local DetailFolders = PluginLoader.load "export/DetailFolders"

local function validPort(n) return type(n) == "number" and n == math.floor(n) and n >= 1 and n <= 65535 end

local function readPortPrefs()
    local prefs = LrPrefs.prefsForPlugin()
    local req = tonumber(prefs.requestPort)
    local res = tonumber(prefs.responsePort)
    if not validPort(req) then req = Contract.DEFAULT_REQUEST_PORT end
    if not validPort(res) then res = Contract.DEFAULT_RESPONSE_PORT end
    return req, res
end

if not _G.LightroomAgent_State then
    _G.LightroomAgent_State = {
        running = false,
        shuttingDown = false,
        requestSocket = nil,
        responseSocket = nil,
        sendConnected = false,
        receiveConnected = false,
        requestsProcessed = 0,
        lastEvent = nil,
        log = {},
        token = nil,
        lastRequestTime = nil,
        lastConnectedTime = nil,
        needsFullRestart = false,
        freshRestart = false,
        inFlightRequests = 0,
    }
end

local pluginState = _G.LightroomAgent_State
pluginState.activeRequests = pluginState.activeRequests or {}
local activeRequests = pluginState.activeRequests

local function shutdownRequested() return pluginState.shuttingDown == true end

local LOADED_AT = os.date("%H:%M:%S")

local function isBindFailure(errStr) return errStr:find("failed to open", 1, true) ~= nil end

local function addLog(msg)
    table.insert(pluginState.log, os.date("%H:%M:%S") .. " - " .. msg)
    if #pluginState.log > 100 then table.remove(pluginState.log, 1) end
    Log.info(msg)
end

local function logBindFailure(listener, reason)
    local now = LrDate.currentTime()
    if not PluginServerPolicy.bindFailureLogDue(listener.failureLoggedAt[reason], now) then return end
    listener.failureLoggedAt[reason] = now
    addLog(
        listener.name
            .. " port "
            .. tostring(listener.port)
            .. " failed to open ("
            .. reason
            .. ", instance loaded "
            .. LOADED_AT
            .. "), binding again in "
            .. PluginServerPolicy.BIND_RETRY_SECONDS
            .. " s; if this repeats, another process"
            .. " or a leftover pre-reload instance may hold it"
    )
end

local function generateToken()
    local u1 = LrUUID.generateUUID():gsub("-", "")
    local u2 = LrUUID.generateUUID():gsub("-", "")
    return (u1 .. u2):lower()
end

local function writeTokenFile(token)
    LrFileUtils.createAllDirectories(PluginFiles.directory())
    local path = PluginFiles.token()
    local fh, openErr = io.open(path, "w")
    if not fh then
        addLog("Token write failed: " .. tostring(openErr))
        return false
    end
    fh:write(token)
    fh:close()
    return true
end

local function readTokenFile()
    local fh = io.open(PluginFiles.token(), "r")
    if not fh then return nil end
    local content = fh:read("*a")
    fh:close()
    return content
end

local SUPERSEDED_CHECK_TICKS = 5

local function ping(_params) return { pong = true, version = Contract.VERSION, build = Contract.BUILD } end

local WITHOUT_COMMIT = {
    get_catalog_info = true,
    get_mask_status = true,
    ping = true,
    project_focus_subjects = true,
    read_focus_sources = true,
    render_duplicate_preview = true,
    render_preview = true,
    rotate_photos = true,
}

local REFUSED_WHILE_CROPPING = {}
for _, action in ipairs(Contract.REFUSED_WHILE_CROPPING) do
    REFUSED_WHILE_CROPPING[action] = true
end

local function refusedWhileCropping(action, params)
    if not REFUSED_WHILE_CROPPING[action] then return false end
    local target = Contract.DISPATCH[action]
    local declared = HandlerLoads.resolve(target[1]).drivesDevelop
    local narrowed = declared and declared[target[2]]
    return narrowed == nil or narrowed(params) == true
end

local function handlerFor(action)
    if action == "ping" then return ping end
    local target = Contract.DISPATCH[action]
    if not target then return nil end
    return HandlerLoads.resolve(target[1])[target[2]]
end

local SEND_WAIT_SECONDS = 25
local SEND_REBIND_TRIGGER_SECONDS = 5

local TOKEN_MISMATCH_MESSAGE = "The Lightroom Agent token does not match the running plug-in. "
    .. "Click Stop Server, then Start Server in Plug-in Manager, and check LIGHTROOM_AGENT_TOKEN_PATH if it is set."

local function sendResponse(response, waitLimitSeconds)
    local waitSeconds = math.min(SEND_WAIT_SECONDS, math.max(0, waitLimitSeconds or SEND_WAIT_SECONDS))
    if shutdownRequested() then
        addLog("Drop response (shutting down) id=" .. tostring(response.id))
        return
    end
    local waited = 0
    local selfHealRequested = false
    while not pluginState.sendConnected and waited < waitSeconds do
        if shutdownRequested() then
            addLog("Drop response (shutting down) id=" .. tostring(response.id))
            return
        end
        if not selfHealRequested and waited >= SEND_REBIND_TRIGGER_SECONDS then
            addLog(
                "sendResponse stalled "
                    .. SEND_REBIND_TRIGGER_SECONDS
                    .. "s, requesting rebind id="
                    .. tostring(response.id)
            )
            pluginState.responseNeedsRebind = true
            selfHealRequested = true
        end
        LrTasks.sleep(0.1)
        waited = waited + 0.1
    end
    if not pluginState.responseSocket or not pluginState.sendConnected then
        addLog("Drop response (send socket disconnected after " .. waitSeconds .. "s) id=" .. tostring(response.id))
        return
    end
    local ok, payload = pcall(function() return JSON:encode(response) end)
    if not ok then
        addLog("JSON encode failed id=" .. tostring(response.id) .. ": " .. tostring(payload))
        payload = JSON:encode({
            id = response.id,
            created_folders = response.created_folders,
            effect = "unknown",
            error = "The plug-in's reply could not be encoded as JSON ("
                .. tostring(payload)
                .. "); the operation may have run, so check Lightroom before retrying.",
        })
    end
    pluginState.responseSocket:send(payload .. "\n")
    pluginState.requestsProcessed = pluginState.requestsProcessed + 1
end

local function contextFor(request)
    local id = request.id
    local sendProgress = nil
    if request.reportProgress then
        sendProgress = function(progress) sendResponse({ progressFor = id, progress = progress }, 0) end
    end
    return RequestContext.new(tostring(request.action), request.budget_ms, sendProgress, request.expires_at_ms, id)
end

local function dispatchAction(request)
    if shutdownRequested() then return end
    local id = request.id
    local action = request.action
    local params = request.params or {}

    if request.undecodable then
        addLog("Rejecting undecodable request id=" .. tostring(id))
        sendResponse({ id = id, error = "Malformed request: " .. request.undecodable, effect = "none" })
        return
    end

    local isHeartbeat = (action == "ping")
    if not isHeartbeat then addLog("Request id=" .. tostring(id) .. " action=" .. tostring(action)) end

    pluginState.inFlightRequests = (pluginState.inFlightRequests or 0) + 1

    local found, handler = LrTasks.pcall(handlerFor, action)
    if not found or not handler then
        local problem = found and ("Unknown action: " .. tostring(action)) or tostring(handler)
        sendResponse({ id = id, error = problem, effect = "none" })
        pluginState.inFlightRequests = math.max(0, pluginState.inFlightRequests - 1)
        return
    end

    local context = (id ~= nil and activeRequests[id]) or contextFor(request)
    if not isHeartbeat then context:phaseSince("task_wait", context.receivedAt) end
    local handlerStartedAt
    local execOk, resultOrErr = LrTasks.pcall(function()
        local start = tostring(action) .. " started"
        local cropClear, cropRefusal = true, nil
        if refusedWhileCropping(action, params) then
            cropClear, cropRefusal = LrTasks.pcall(DevelopSession.refuseWhileCropping)
        end
        context:requireRunning(start)
        if not cropClear then error(cropRefusal, 0) end
        if not WITHOUT_COMMIT[action] then context:timed("commit", nil, DevelopSession.commitPendingEdits) end
        context:requireRunning(start)
        handlerStartedAt = LrDate.currentTime()
        return handler(params, context)
    end)
    if handlerStartedAt and not isHeartbeat then context:phaseSince("handler", handlerStartedAt) end
    local cancelled = context:isCanceled()
    if cancelled then addLog("Cancelled " .. action .. " id=" .. tostring(id)) end
    context:finish()
    if not execOk then addLog("Handler " .. action .. " error: " .. tostring(resultOrErr)) end
    local answer = Reply.outcome(execOk, resultOrErr, context)
    if cancelled and answer.result and answer.result.stop_cause then answer.result.stop_cause = "cancelled" end
    if not handlerStartedAt and answer.effect == "none" and Reply.causeOf(resultOrErr) == "cancelled" then
        answer.cancelled_before_start = true
    end
    answer.id = id
    local repliedAt = LrDate.currentTime()
    sendResponse(answer, context:timeLeft())
    if not isHeartbeat then context:phaseSince("reply", repliedAt) end
    pluginState.inFlightRequests = math.max(0, pluginState.inFlightRequests - 1)
end

local function consumeMessage(message)
    pluginState.lastEvent = os.date("%H:%M:%S")
    pluginState.lastRequestTime = os.time()

    local parsedOk, request = pcall(function() return JSON:decode(message) end)
    if not parsedOk or type(request) ~= "table" then
        addLog("JSON decode failed: " .. tostring(message))
        local salvagedToken = message:match('"hello"%s*:%s*"([^"]*)"')
        local salvagedId = message:match('"id"%s*:%s*"([^"]*)"')
        if salvagedId and pluginState.token and salvagedToken == pluginState.token then
            return { id = salvagedId, undecodable = tostring(request) }
        end
        return nil
    end

    if not pluginState.token or request.hello ~= pluginState.token then
        addLog("Auth failed (token mismatch) id=" .. tostring(request.id))
        if request.id then
            LrTasks.startAsyncTask(
                function() sendResponse({ id = request.id, error = TOKEN_MISMATCH_MESSAGE, effect = "none" }) end
            )
        end
        return nil
    end

    if request.action == "cancel" then
        local target = request.params and request.params.request_id
        if target and activeRequests[target] then activeRequests[target].cancelled = true end
        return nil
    end
    if request.id then activeRequests[request.id] = contextFor(request) end
    return request
end

local function takeGeneration(listener)
    pluginState[listener.gen] = (pluginState[listener.gen] or 0) + 1
    pluginState[listener.connected] = false
    return pluginState[listener.gen]
end

local function startServer()
    local requestPort, responsePort = readPortPrefs()
    if shutdownRequested() then
        addLog("Start ignored (shutting down)")
        return
    end
    if pluginState.running then
        addLog("Already running")
        return
    end

    local requestListener = {
        name = "REQUEST",
        port = requestPort,
        mode = "receive",
        socket = "requestSocket",
        connected = "receiveConnected",
        gen = "requestGen",
        needsRebind = "requestNeedsRebind",
        needsReconnect = "requestNeedsReconnect",
        onConnected = function()
            pluginState.lastConnectedTime = os.time()
            pluginState.lastRequestTime = nil
            if pluginState.freshRestart then
                pluginState.freshRestart = false
                addLog("REQUEST socket connected (post-restart)")
            else
                pluginState.sendConnected = false
                pluginState.responseNeedsRebind = true
                addLog("REQUEST socket connected")
            end
        end,
        onMessage = function(_, message)
            if shutdownRequested() then return end
            local request = consumeMessage(message)
            if request then
                LrTasks.startAsyncTask(function()
                    dispatchAction(request)
                    if request.id ~= nil then activeRequests[request.id] = nil end
                end)
            end
        end,
    }
    local responseListener = {
        name = "RESPONSE",
        port = responsePort,
        mode = "send",
        socket = "responseSocket",
        connected = "sendConnected",
        gen = "responseGen",
        needsRebind = "responseNeedsRebind",
        needsReconnect = "responseNeedsReconnect",
        onConnected = function() addLog("RESPONSE socket connected") end,
    }

    pluginState.running = true
    pluginState.instanceId = (pluginState.instanceId or 0) + 1
    local instanceId = pluginState.instanceId
    local requestGen, responseGen = takeGeneration(requestListener), takeGeneration(responseListener)
    pluginState.needsFullRestart = false
    local function ownsState()
        return pluginState.running and pluginState.instanceId == instanceId and not shutdownRequested()
    end

    pluginState.token = generateToken()
    local tokenWritten = writeTokenFile(pluginState.token)
    if tokenWritten then addLog("Token written to " .. PluginFiles.token()) end

    pluginState.requestPort = requestPort
    pluginState.responsePort = responsePort

    local swept, removed, left = LrTasks.pcall(DetailFolders.removeStale)
    if not swept then
        addLog("Render folder sweep failed: " .. tostring(removed))
    else
        for _, folder in ipairs(removed) do
            addLog("Removed the stale render folder " .. folder)
        end
        for _, folder in ipairs(left) do
            addLog("Could not remove the stale render folder " .. folder)
        end
    end

    addLog("Starting LrSocket servers")

    LrFunctionContext.postAsyncTaskWithContext("LightroomAgentServer", function(context)
        context:addCleanupHandler(function()
            if pluginState.instanceId ~= instanceId then
                addLog("Stale cleanup skipped (instance " .. instanceId .. " superseded)")
                return
            end
            addLog("Server task context cleanup")
            pluginState.running = false
            if pluginState.requestSocket then pcall(function() pluginState.requestSocket:close() end) end
            if pluginState.responseSocket then pcall(function() pluginState.responseSocket:close() end) end
            pluginState.requestSocket = nil
            pluginState.responseSocket = nil
            pluginState.sendConnected = false
            pluginState.receiveConnected = false
            pluginState.token = nil
        end)

        local function bindListener(listener, myGen, done)
            local retrying = listener.bindFailedAt ~= nil
            local function isLive() return pluginState[listener.gen] == myGen end
            pluginState[listener.needsRebind] = false
            pluginState[listener.needsReconnect] = false
            listener.bindFailedAt = nil
            if not retrying then listener.failureLoggedAt = {} end
            local binding = true
            local function bindFailed(reason)
                listener.bindFailedAt = listener.bindFailedAt or LrDate.currentTime()
                logBindFailure(listener, reason)
            end
            local function socketLost(reason, event)
                pluginState[listener.connected] = false
                if binding then
                    bindFailed(reason)
                else
                    pluginState[listener.needsRebind] = true
                    addLog(listener.name .. " socket " .. event)
                end
            end
            pluginState[listener.socket] = LrSocket.bind {
                functionContext = context,
                plugin = _PLUGIN,
                port = listener.port,
                mode = listener.mode,
                onConnected = function()
                    if not isLive() then return end
                    pluginState[listener.connected] = true
                    pluginState[listener.needsReconnect] = false
                    listener.bindFailedAt = nil
                    listener.onConnected()
                end,
                onMessage = listener.onMessage,
                onClosed = function()
                    if not isLive() then return end
                    socketLost("socket closed", "closed (gen=" .. myGen .. ")")
                end,
                onError = function(_, err)
                    if not isLive() then return end
                    local errStr = tostring(err)
                    if isBindFailure(errStr) then
                        if not pluginState[listener.connected] then bindFailed(errStr) end
                    elseif errStr == "timeout" then
                        if not pluginState[listener.connected] then pluginState[listener.needsReconnect] = true end
                    else
                        socketLost(errStr, "error: " .. errStr)
                    end
                end,
            }
            binding = false
            if not retrying and not listener.bindFailedAt then
                addLog(listener.name .. " " .. done .. " on " .. listener.port .. " gen=" .. myGen)
            end
        end

        local function rebind(listener)
            local myGen = takeGeneration(listener)
            if pluginState[listener.socket] then pcall(function() pluginState[listener.socket]:close() end) end
            LrTasks.sleep(0.1)
            if not ownsState() then return end
            bindListener(listener, myGen, "rebound")
        end

        local function recover(listener)
            if pluginState[listener.needsRebind] or listener.bindFailedAt then
                if PluginServerPolicy.rebindDue(listener.bindFailedAt, LrDate.currentTime()) then rebind(listener) end
            elseif pluginState[listener.needsReconnect] and pluginState[listener.socket] then
                pluginState[listener.needsReconnect] = false
                local reconnected, reconnectErr = LrTasks.pcall(function() pluginState[listener.socket]:reconnect() end)
                if not reconnected and ownsState() then
                    addLog(listener.name .. " reconnect failed, rebinding: " .. tostring(reconnectErr))
                    pluginState[listener.needsRebind] = true
                end
            end
        end

        if not ownsState() then return end
        bindListener(requestListener, requestGen, "bound")
        bindListener(responseListener, responseGen, "bound")

        local myToken = tokenWritten and pluginState.token or nil
        local ticks = 0
        while ownsState() do
            ticks = ticks + 1
            local superseded = ticks % SUPERSEDED_CHECK_TICKS == 0
                and PluginServerPolicy.isSuperseded(myToken, readTokenFile())
            if not ownsState() then break end
            if superseded then
                addLog("Superseded by a newer plugin instance (token file changed), releasing ports")
                pluginState.running = false
                break
            end
            recover(requestListener)
            if not ownsState() then break end
            recover(responseListener)
            if not ownsState() then break end
            if pluginState.needsFullRestart then
                pluginState.needsFullRestart = false
                LrTasks.startAsyncTask(function()
                    if not ownsState() then return end
                    addLog("Restarting server (stale connection recovery)")
                    pluginState.running = false
                    LrTasks.sleep(0.5)
                    startServer()
                end)
            end
            if pluginState.receiveConnected then
                local ref = pluginState.lastRequestTime or pluginState.lastConnectedTime
                if ref then
                    local idle = os.time() - ref
                    local restart, suffix = PluginServerPolicy.staleRestart(idle, pluginState.inFlightRequests)
                    if restart then
                        addLog("Stale connection: " .. idle .. "s since last heartbeat, scheduling restart" .. suffix)
                        pluginState.lastRequestTime = nil
                        pluginState.lastConnectedTime = nil
                        pluginState.needsFullRestart = true
                        pluginState.freshRestart = true
                    end
                end
            end
            LrTasks.sleep(0.2)
        end

        addLog("Server loop exiting")
    end)
end

local function startServerFromPanel()
    pluginState.shuttingDown = false
    startServer()
end

local function stopServer()
    if not pluginState.running then
        addLog("Not running")
        return
    end
    addLog("Stopping LrSocket servers")
    pluginState.running = false
    for _, activeRequest in pairs(activeRequests) do
        activeRequest.cancelled = true
    end
end

local function resetForReload()
    pluginState.shuttingDown = false
    if not pluginState.running then return end
    addLog("Reload detected - resetting previous server instance")
    pluginState.running = false
    if pluginState.requestSocket then pcall(function() pluginState.requestSocket:close() end) end
    if pluginState.responseSocket then pcall(function() pluginState.responseSocket:close() end) end
    pluginState.requestSocket = nil
    pluginState.responseSocket = nil
    pluginState.sendConnected = false
    pluginState.receiveConnected = false
    pluginState.token = nil
    pluginState.requestNeedsReconnect = false
    pluginState.requestNeedsRebind = false
    pluginState.responseNeedsRebind = false
    pluginState.responseNeedsReconnect = false
    pluginState.lastEvent = nil
    pluginState.requestsProcessed = 0
    pluginState.requestPort = nil
    pluginState.responsePort = nil
    pluginState.lastRequestTime = nil
    pluginState.lastConnectedTime = nil
    pluginState.needsFullRestart = false
    pluginState.freshRestart = false
    pluginState.inFlightRequests = 0
end

addLog("PluginInfoProvider loaded")

local PluginInfoProvider = {
    startServer = startServer,
    resetForReload = resetForReload,
}

function PluginInfoProvider.sectionsForTopOfDialog(f, propertyTable)
    local prefs = LrPrefs.prefsForPlugin()
    if prefs.autoStartServer == nil then prefs.autoStartServer = true end
    propertyTable.autoStartServer = prefs.autoStartServer
    propertyTable:addObserver("autoStartServer", function(_, _, value) prefs.autoStartServer = value end)

    local cfgRequestPort, cfgResponsePort = readPortPrefs()
    propertyTable.requestPort = cfgRequestPort
    propertyTable.responsePort = cfgResponsePort
    propertyTable:addObserver("requestPort", function(_, _, value)
        local n = tonumber(value)
        if validPort(n) then prefs.requestPort = n end
    end)
    propertyTable:addObserver("responsePort", function(_, _, value)
        local n = tonumber(value)
        if validPort(n) then prefs.responsePort = n end
    end)

    return {
        {
            title = "Lightroom Agent Server Status",
            bind_to_object = propertyTable,
            f:static_text {
                title = ServerStatus.text(pluginState),
                fill_horizontal = 1,
                width_in_chars = 70,
                height_in_lines = 25,
            },
            f:checkbox {
                title = "Auto-start server on Lightroom launch",
                value = LrView.bind("autoStartServer"),
            },
            f:row {
                f:static_text { title = "Request port:", width = 110 },
                f:edit_field {
                    value = LrView.bind("requestPort"),
                    width_in_chars = 7,
                    precision = 0,
                    min = 1,
                    max = 65535,
                },
                f:static_text { title = "(default " .. Contract.DEFAULT_REQUEST_PORT .. ")" },
            },
            f:row {
                f:static_text { title = "Response port:", width = 110 },
                f:edit_field {
                    value = LrView.bind("responsePort"),
                    width_in_chars = 7,
                    precision = 0,
                    min = 1,
                    max = 65535,
                },
                f:static_text { title = "(default " .. Contract.DEFAULT_RESPONSE_PORT .. ")" },
            },
            f:static_text {
                title = "Port changes apply on next Start. Server env vars must match: LIGHTROOM_AGENT_REQUEST_PORT / LIGHTROOM_AGENT_RESPONSE_PORT.",
                fill_horizontal = 1,
                width_in_chars = 70,
                height_in_lines = 2,
            },
            f:row {
                f:push_button {
                    title = "Start Server",
                    action = function()
                        if pluginState.running then
                            addLog("Start ignored (already running)")
                            return
                        end
                        startServerFromPanel()
                    end,
                },
                f:push_button {
                    title = "Stop Server",
                    action = function() stopServer() end,
                },
            },
        },
    }
end

return PluginInfoProvider
