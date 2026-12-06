local FileKind = {}

local RAW_DATA = { RAW = true, DNG = true }

function FileKind.of(format)
    if format == nil or format == "" then return nil end
    return RAW_DATA[format] and "raw" or "rendered"
end

function FileKind.relation(source, target)
    local sourceKind, targetKind = FileKind.of(source), FileKind.of(target)
    if not (sourceKind and targetKind) then return nil, "the file kind of one of the photos is unknown" end
    return sourceKind == targetKind and sourceKind or "across"
end

return FileKind
