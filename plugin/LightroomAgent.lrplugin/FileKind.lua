local FileKind = {}

local RAW_DATA = { RAW = true, DNG = true }

local function known(kind) return kind ~= nil and kind ~= "" end

function FileKind.relation(source, target)
    if not (known(source) and known(target)) then return nil, "the file kind of one of the photos is unknown" end
    if RAW_DATA[source] ~= RAW_DATA[target] then return "across" end
    return RAW_DATA[source] and "raw" or "rendered"
end

return FileKind
