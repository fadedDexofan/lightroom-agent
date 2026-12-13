local LrTasks = import "LrTasks"

local PrivateNegative = {}

PrivateNegative.DEFAULT_FILL_WARNING = "Lightroom may fill in default settings on this photo shortly after the call."

function PrivateNegative.withFinal(photo, edge, use)
    local request, negative
    local acquired = false
    local ok, result = LrTasks.pcall(function()
        request = photo:requestJpegThumbnail(edge, edge, function() end)
        local info = request.requestSet:loadNegativeInfo(edge, edge)
        negative = info and info.negative
        if not negative or negative:isFinalQuality() ~= true then return end
        acquired = true
        return use(negative)
    end)
    local invalidated = not negative or LrTasks.pcall(function() negative:invalidateReference() end)
    local cancelled = LrTasks.pcall(function()
        if request and request.cancel then request:cancel() end
    end)
    if not (ok and invalidated and cancelled) then result = nil end
    return result, acquired
end

return PrivateNegative
