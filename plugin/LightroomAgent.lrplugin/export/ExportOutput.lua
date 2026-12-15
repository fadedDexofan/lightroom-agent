local PluginLoader = require "PluginLoader"
local Contract = PluginLoader.load "Contract"
local ExportPresets = PluginLoader.load "export/ExportPresets"

local ExportOutput = {}

local FORMAT_BY_NAME, FORMAT_BY_SESSION = {}, {}
for _, format in ipairs(Contract.EXPORT_FORMATS) do
    FORMAT_BY_NAME[format.name] = format
    FORMAT_BY_SESSION[format.session] = format
end

function ExportOutput.session(name) return FORMAT_BY_NAME[name or "jpeg"].session end

local function qualityOf(session)
    local format = FORMAT_BY_SESSION[session or ExportOutput.session()]
    return format and format.quality or "unverified"
end

function ExportOutput.takesQuality(session) return qualityOf(session) == "jpeg" end

function ExportOutput.isHdr(settings) return settings.LR_enableHDRDisplay == true end

local function outputsOf(session)
    local outputs = {}
    for _, output in ipairs(Contract.HDR_OUTPUTS) do
        if output.format == session then outputs[#outputs + 1] = output end
    end
    return outputs
end

local function named(settings, key)
    local value = settings["LR_" .. key]
    if value == nil then return "no " .. key end
    return key .. " " .. tostring(value)
end

local function mismatch(settings)
    return string.format(
        "HDR output (enableHDRDisplay true) with format %s, %s, %s and %s (unset ones at their HDR defaults) is not a"
            .. " combination Lightroom was seen to export; HDR output takes %s",
        tostring(settings.LR_format),
        named(settings, "export_colorSpace"),
        named(settings, "export_bitDepth"),
        named(settings, "maximumCompatibility"),
        Contract.HDR_OUTPUTS_TEXT
    )
end

local function contains(list, value)
    for _, item in ipairs(list) do
        if item == value then return true end
    end
    return false
end

local function completedHdr(settings)
    local outputs = outputsOf(settings.LR_format)
    if #outputs == 0 then return nil, mismatch(settings) end
    local completed = ExportPresets.layered(settings)
    if completed.LR_export_colorSpace == nil then completed.LR_export_colorSpace = outputs[1].colorSpace end
    local output
    for _, candidate in ipairs(outputs) do
        if candidate.colorSpace == completed.LR_export_colorSpace then output = candidate end
    end
    if not output then return nil, mismatch(completed) end
    if completed.LR_export_bitDepth == nil and output.bitDepthSent then
        completed.LR_export_bitDepth = output.bitDepth
    end
    if completed.LR_maximumCompatibility == nil then
        completed.LR_maximumCompatibility = output.maximumCompatibility[1]
    end
    local depth = completed.LR_export_bitDepth
    local depthHolds = depth == output.bitDepth or (depth == nil and not output.bitDepthSent)
    local compatibility = completed.LR_maximumCompatibility
    local compatibilityHolds = compatibility == nil or contains(output.maximumCompatibility, compatibility)
    if not (depthHolds and compatibilityHolds) then return nil, mismatch(completed) end
    return completed
end

local function hdrOnlySetting(requested, supplied)
    local function differs(key) return requested[key] ~= nil and requested[key] ~= supplied["LR_" .. key] end
    if differs("maximumCompatibility") then return "maximumCompatibility" end
    if requested.export_colorSpace == "Rec2020_hdr" and differs("export_colorSpace") then
        return "export_colorSpace Rec2020_hdr"
    end
    if differs("export_bitDepth") then return "export_bitDepth" end
    return nil
end

local function renderingArgument(args)
    if args.width then return "width" end
    if args.height then return "height" end
    for _, setting in ipairs(Contract.EXPORT_SETTINGS) do
        if setting.rendering and args.settings and args.settings[setting.name] ~= nil then
            return "settings " .. setting.name
        end
    end
end

function ExportOutput.complete(settings, args, supplied)
    local hdr = ExportOutput.isHdr(settings)
    if not hdr and ExportOutput.isHdr(supplied) then
        return "Cannot turn off HDR output (enableHDRDisplay) on an HDR preset; export without the preset or with HDR"
    end
    local session = settings.LR_format
    if args.quality ~= nil and not ExportOutput.takesQuality(session) then
        local reason = qualityOf(session) == "none" and "it has no quality setting"
            or "Lightroom's quality setting for it is not established"
        return "quality is refused with format " .. session .. ": " .. reason .. "; omit quality"
    end
    if session == "ORIGINAL" then
        local argument = renderingArgument(args)
        if argument then return argument .. " is refused with format ORIGINAL: the file is copied without rendering" end
    end
    local hdrOnly = not hdr and hdrOnlySetting(args.settings or {}, supplied)
    if hdrOnly then
        return "settings "
            .. hdrOnly
            .. " needs HDR output (enableHDRDisplay true in settings or the preset) unless the preset supplies the same"
            .. " value: its effect on an SDR export was not observed"
    end
    local requested = args.format ~= nil and FORMAT_BY_NAME[args.format]
    if requested and requested.argumentNeedsHdr and not hdr then
        return "format "
            .. args.format
            .. " needs HDR output (enableHDRDisplay true in settings or the preset): an SDR "
            .. requested.session
            .. " export was not observed"
    end
    if not hdr then return nil end
    local completed, problem = completedHdr(settings)
    if not completed then return problem end
    for key, value in pairs(completed) do
        settings[key] = value
    end
    return nil
end

return ExportOutput
