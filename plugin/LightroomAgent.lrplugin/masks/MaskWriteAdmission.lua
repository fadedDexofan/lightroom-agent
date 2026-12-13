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

local FAMILIES = {
    masks = { subject = "writing mask geometry", versions = "process_versions" },
    spots = {
        subject = "creating spots",
        versions = "spot_process_versions",
        field = "process_versions",
        problem = "spot_problem",
        steps = "spot steps",
    },
    strokes = {
        subject = "creating Remove strokes",
        versions = "stroke_process_versions",
        field = "stroke_process_versions",
        problem = "stroke_problem",
        steps = "Remove stroke step",
    },
}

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
    local certified = {
        version = lightroom.version,
        build = lightroom.build,
        process_versions = record.process_versions,
        certified_at = record.certified_at,
        checks = stringList(record.checks) or {},
    }
    for _, family in ipairs({ FAMILIES.spots, FAMILIES.strokes }) do
        local value = type(record.spots) == "table" and record.spots[family.field] or nil
        certified[family.versions] = stringList(value)
        if value ~= nil and not certified[family.versions] then
            certified[family.problem] = "spots." .. family.field .. " is not a list of process versions"
        end
    end
    return certified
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
    local rule = FAMILIES[family]
    if not status.admitted then return refused(status, uncertifiedReason(status, rule.subject)) end
    local versions = status.certified[rule.versions]
    if not versions then
        local problem = status.certified[rule.problem]
        return refused(
            status,
            string.format(
                "The certification of Lightroom Classic %s holds no passed %s%s, so it does not admit %s."
                    .. " Run `%s` on the live kit's throwaway catalog to certify them.",
                status.running.version,
                rule.steps,
                problem and " (" .. problem .. ")" or "",
                rule.subject,
                CERTIFY_COMMAND
            )
        )
    end
    if not contains(versions, tostring(processVersion)) then
        return refused(status, unexercisedReason(status, processVersion, versions))
    end
    return status
end

function MaskWriteAdmission.requireAdmitted(status, processVersion, family)
    local decision = MaskWriteAdmission.decide(status, processVersion, family)
    if not decision.admitted then Reply.refuse(decision.reason) end
end

return MaskWriteAdmission
