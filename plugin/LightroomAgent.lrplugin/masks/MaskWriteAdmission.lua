local LrFileUtils = import "LrFileUtils"
local LrPathUtils = import "LrPathUtils"

local PluginLoader = require "PluginLoader"
local CatalogIdentity = PluginLoader.load "catalog/CatalogIdentity"
local Reply = PluginLoader.load "shared/Reply"
local JSON = PluginLoader.load "shared/JSON"
local JsonValue = PluginLoader.load "shared/JsonValue"
local PluginFiles = PluginLoader.load "bridge/PluginFiles"
local RunningLightroom = PluginLoader.load "shared/RunningLightroom"

local MaskWriteAdmission = {}

local THROWAWAY_MARKER_FILE = "lragent-live-catalog.json"
local CERTIFY_COMMAND = "node tests/e2e/live/certify-mask-writes.mjs"

local function isThrowaway(catalog)
    local identity = CatalogIdentity.of(catalog)
    if not identity then return false end
    return LrFileUtils.exists(LrPathUtils.child(LrPathUtils.parent(identity.path), THROWAWAY_MARKER_FILE)) == "file"
end

local function stringList(value)
    if type(value) ~= "table" then return nil end
    local shape, count = JsonValue.shapeOf(value)
    if shape ~= "array" then return nil end
    for index = 1, count do
        if type(value[index]) ~= "string" then return nil end
    end
    return value
end

local function readCertification()
    local path = PluginFiles.maskCertification()
    if LrFileUtils.exists(path) ~= "file" then return nil end
    local ok, record = pcall(function() return JSON:decode(LrFileUtils.readFile(path)) end)
    local lightroom = ok and type(record) == "table" and record.lightroom or nil
    if
        type(lightroom) ~= "table"
        or type(lightroom.version) ~= "string"
        or type(lightroom.build) ~= "string"
        or not stringList(record.process_versions)
        or type(record.certified_at) ~= "string"
    then
        return nil, "the certification file " .. path .. " is not a certification record"
    end
    local spots = type(record.spots) == "table" and stringList(record.spots.process_versions) or nil
    return {
        version = lightroom.version,
        build = lightroom.build,
        process_versions = record.process_versions,
        spot_process_versions = spots,
        spot_problem = record.spots ~= nil
                and spots == nil
                and "spots.process_versions is not a list of process versions"
            or nil,
        certified_at = record.certified_at,
        checks = stringList(record.checks) or {},
    }
end

local function contains(list, value)
    for _, item in ipairs(list) do
        if item == value then return true end
    end
    return false
end

local function uncertifiedReason(status, subject)
    local build = status.running.build
    if build == nil then
        return string.format(
            "Lightroom Classic %s reports no build number, so no certification can name it.",
            status.running.version
        )
    end
    return string.format(
        "Lightroom Classic %s (%s) is not certified for %s (certified: %s). Run `%s`"
            .. " on the live kit's throwaway catalog to certify it.",
        status.running.version,
        build,
        subject,
        status.certified and status.certified.build or status.problem or "none",
        CERTIFY_COMMAND
    )
end

function MaskWriteAdmission.status(catalog)
    local status = {
        running = RunningLightroom.describe(),
        throwaway_catalog = isThrowaway(catalog),
        certification_file = PluginFiles.maskCertification(),
    }
    local certified, problem = readCertification()
    status.certified = certified
    local build = status.running.build
    status.admitted = status.throwaway_catalog or (build ~= nil and certified ~= nil and certified.build == build)
    if status.admitted then return status end
    status.problem = problem
    status.reason = uncertifiedReason(status, "writing mask geometry")
    return status
end

local function unexercisedReason(status, processVersion, certified)
    return string.format(
        "The photo's process version (%s) was not exercised by the certification of Lightroom Classic %s"
            .. " (certified: %s).",
        tostring(processVersion),
        status.running.version,
        table.concat(certified, ", ")
    )
end

local FAMILIES = {
    masks = {
        subject = "writing mask geometry",
        refusal = function(status, processVersion)
            local certified = status.certified.process_versions
            if contains(certified, tostring(processVersion)) then return nil end
            return unexercisedReason(status, processVersion, certified)
        end,
    },
    spots = {
        subject = "creating spots",
        refusal = function(status, processVersion)
            local certified = status.certified.spot_process_versions
            if certified == nil then
                return string.format(
                    "The certification of Lightroom Classic %s holds no passed spot steps%s, so it does not admit"
                        .. " creating spots. Run `%s` on the live kit's throwaway catalog to certify them.",
                    status.running.version,
                    status.certified.spot_problem and " (" .. status.certified.spot_problem .. ")" or "",
                    CERTIFY_COMMAND
                )
            end
            if contains(certified, tostring(processVersion)) then return nil end
            return unexercisedReason(status, processVersion, certified)
        end,
    },
}

local function refused(status, reason)
    local decision = {}
    for key, value in pairs(status) do
        decision[key] = value
    end
    decision.admitted = false
    decision.reason = reason
    return decision
end

function MaskWriteAdmission.decide(status, processVersion, family)
    if status.throwaway_catalog then return status end
    if not status.admitted then return refused(status, uncertifiedReason(status, FAMILIES[family].subject)) end
    local reason = FAMILIES[family].refusal(status, processVersion)
    if reason then return refused(status, reason) end
    return status
end

function MaskWriteAdmission.requireAdmitted(status, processVersion, family)
    local decision = MaskWriteAdmission.decide(status, processVersion, family)
    if not decision.admitted then Reply.refuse(decision.reason) end
end

return MaskWriteAdmission
