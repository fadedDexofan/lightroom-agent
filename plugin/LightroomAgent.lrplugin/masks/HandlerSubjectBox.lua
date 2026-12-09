local LrApplication = import "LrApplication"
local LrDate = import "LrDate"
local LrFileUtils = import "LrFileUtils"
local LrPathUtils = import "LrPathUtils"
local LrTasks = import "LrTasks"

local PluginLoader = require "PluginLoader"
local AcrSidecar = PluginLoader.load "masks/AcrSidecar"
local AIMaskData = PluginLoader.load "masks/AIMaskData"
local HandlerExport = PluginLoader.load "export/HandlerExport"
local ImageFrame = PluginLoader.load "develop/ImageFrame"
local MaskTypes = PluginLoader.load "masks/MaskTypes"
local PhotoLookup = PluginLoader.load "catalog/PhotoLookup"
local Reply = PluginLoader.load "shared/Reply"

local HandlerSubjectBox = {}

local SUBJECT = "subject"
local SIDECAR_WAIT_SECONDS = 2
local SIDECAR_POLL_SECONDS = 0.1
local STEPS = 10000
local STEP_TOLERANCE = 1e-6

local function subjectComponents(settings)
    local found = {}
    for _, correction in
        ipairs(type(settings.MaskGroupBasedCorrections) == "table" and settings.MaskGroupBasedCorrections or {})
    do
        for _, component in
            ipairs(
                type(correction) == "table"
                        and type(correction.CorrectionMasks) == "table"
                        and correction.CorrectionMasks
                    or {}
            )
        do
            if type(component) == "table" and MaskTypes.nameOf(component) == SUBJECT then
                found[#found + 1] = component
            end
        end
    end
    return found
end

local function stateText(component)
    local state = AIMaskData.componentState(component)
    local text = state == "failed" and AIMaskData.errorReasonText(component.ErrorReason) or "not computed yet"
    return string.format("Subject %s: %s", tostring(component.MaskID), text)
end

local function splitCommas(text, count)
    if type(text) ~= "string" then return nil end
    local parts = {}
    for part in (text .. ","):gmatch("([^,]*),") do
        parts[#parts + 1] = part
    end
    if #parts ~= count then return nil end
    return parts
end

local function originOf(component)
    local parts = splitCommas(component.Origin, 2)
    local x = parts and parts[1]:match("^%s*(%d+)%s*$")
    local y = parts and parts[2]:match("^%s*(%d+)%s*$")
    if not (x and y) then return nil end
    return tonumber(x), tonumber(y)
end

local function rationalOf(text)
    local numerator, denominator = text:match("^%s*(%-?%d+)%s*/%s*(%d+)%s*$")
    numerator, denominator = tonumber(numerator), tonumber(denominator)
    if not numerator or not denominator or denominator == 0 then return nil end
    return numerator / denominator
end

local function gridOf(component)
    local parts = splitCommas(component.WholeImageArea, 4)
    if not parts then return nil end
    local values = {}
    for index, part in ipairs(parts) do
        values[index] = rationalOf(part)
        if values[index] == nil then return nil end
    end
    local grid = { top = values[1], left = values[2], bottom = values[3], right = values[4] }
    if grid.right <= grid.left or grid.bottom <= grid.top then return nil end
    return grid
end

local function undecodable(photoId, detail, leftOnPhoto)
    return { photo_id = photoId, absent = "undecodable", detail = detail, left_on_photo = leftOnPhoto }
end

local function requireGridOfFrame(component, grid, storedSize)
    local width, height = grid.right - grid.left, grid.bottom - grid.top
    local expectedHeight = width * storedSize.height / storedSize.width
    if math.abs(height - expectedHeight) <= 1 then return nil end
    return string.format(
        "Subject %s's grid is %sx%s, whose aspect differs from the stored frame's %dx%d by more than one grid pixel",
        tostring(component.MaskID),
        tostring(width),
        tostring(height),
        storedSize.width,
        storedSize.height
    )
end

local function prepared(photoId, read)
    local subjects = subjectComponents(read.settings)
    if #subjects == 0 then
        return nil,
            {
                photo_id = photoId,
                absent = "no_subject",
                detail = "The photo's saved settings hold no Subject mask: create one with create_mask (subject), then call again",
            }
    end
    local computed, notComputed = {}, {}
    for _, component in ipairs(subjects) do
        if AIMaskData.componentState(component) == "computed" then
            computed[#computed + 1] = component
        else
            notComputed[#notComputed + 1] = stateText(component)
        end
    end
    if #computed == 0 then
        return nil, { photo_id = photoId, absent = "not_computed", detail = table.concat(notComputed, "; ") }
    end
    local candidates = {}
    for _, component in ipairs(computed) do
        local x, y = originOf(component)
        local grid = gridOf(component)
        if not x then
            return nil,
                undecodable(
                    photoId,
                    string.format(
                        "Subject %s's Origin %s is not two whole numbers",
                        tostring(component.MaskID),
                        tostring(component.Origin)
                    )
                )
        end
        if not grid then
            return nil,
                undecodable(
                    photoId,
                    string.format(
                        "Subject %s's WholeImageArea %s is not four rationals top,left,bottom,right",
                        tostring(component.MaskID),
                        tostring(component.WholeImageArea)
                    )
                )
        end
        candidates[#candidates + 1] =
            { component = component, digest = component.MaskDigest, x = x, y = y, grid = grid }
    end
    return { candidates = candidates, notComputed = notComputed }
end

local function gridMismatch(photoId, plan, frame)
    for _, candidate in ipairs(plan.candidates) do
        local problem = requireGridOfFrame(candidate.component, candidate.grid, frame.storedSize)
        if problem then return undecodable(photoId, problem) end
    end
    return nil
end

local function waitForSidecar(path)
    local deadline = LrDate.currentTime() + SIDECAR_WAIT_SECONDS
    while true do
        if LrFileUtils.exists(path) == "file" then return true end
        if LrDate.currentTime() >= deadline then return false end
        LrTasks.sleep(SIDECAR_POLL_SECONDS)
    end
end

local function rectangleText(candidate)
    return string.format(
        "%s at %d,%d size %dx%d",
        tostring(candidate.component.MaskID),
        candidate.x,
        candidate.y,
        candidate.width,
        candidate.height
    )
end

local function sameRectangle(left, right)
    return left.x == right.x
        and left.y == right.y
        and left.width == right.width
        and left.height == right.height
        and left.grid.left == right.grid.left
        and left.grid.top == right.grid.top
        and left.grid.right == right.grid.right
        and left.grid.bottom == right.grid.bottom
end

local function storedRectangle(candidate)
    local grid = candidate.grid
    local spanX, spanY = grid.right - grid.left, grid.bottom - grid.top
    return {
        left = (candidate.x - grid.left) / spanX,
        top = (candidate.y - grid.top) / spanY,
        right = (candidate.x + candidate.width - grid.left) / spanX,
        bottom = (candidate.y + candidate.height - grid.top) / spanY,
    }
end

local function clamp(value) return math.max(0, math.min(1, value)) end

local function within(origin, span)
    while origin + span > 1 do
        span = span - 1e-12
    end
    return span
end

local function displayedBox(frame, stored)
    local xs, ys = {}, {}
    for _, corner in ipairs({
        { stored.left, stored.top },
        { stored.right, stored.top },
        { stored.left, stored.bottom },
        { stored.right, stored.bottom },
    }) do
        local u, v = frame.toDisplayed(corner[1], corner[2])
        xs[#xs + 1], ys[#ys + 1] = clamp(u), clamp(v)
    end
    local first = math.floor(math.min(unpack(xs)) * STEPS + STEP_TOLERANCE)
    local last = math.ceil(math.max(unpack(xs)) * STEPS - STEP_TOLERANCE)
    local top = math.floor(math.min(unpack(ys)) * STEPS + STEP_TOLERANCE)
    local bottom = math.ceil(math.max(unpack(ys)) * STEPS - STEP_TOLERANCE)
    if last <= first or bottom <= top then return nil end
    local x, y = first / STEPS, top / STEPS
    return { x = x, y = y, width = within(x, (last - first) / STEPS), height = within(y, (bottom - top) / STEPS) }
end

local function storedText(stored)
    return string.format(
        "left %.4f, top %.4f, right %.4f, bottom %.4f of the stored frame",
        stored.left,
        stored.top,
        stored.right,
        stored.bottom
    )
end

local function boxFromSidecar(context, photoId, plan, frame, renditionPath)
    local left = HandlerExport.LEFT_BY_EXPORT
    local sidecarPath = LrPathUtils.replaceExtension(renditionPath, "acr")
    if not waitForSidecar(sidecarPath) then
        return {
            photo_id = photoId,
            absent = "no_sidecar",
            detail = string.format(
                "Lightroom's Original export wrote no .acr sidecar beside %s within %d s",
                LrPathUtils.leafName(renditionPath),
                SIDECAR_WAIT_SECONDS
            ),
            left_on_photo = left,
        }
    end
    local digests = {}
    for index, candidate in ipairs(plan.candidates) do
        digests[index] = candidate.digest
    end
    local read, bytes = LrTasks.pcall(LrFileUtils.readFile, sidecarPath)
    if not read or type(bytes) ~= "string" then
        error(
            "The .acr sidecar beside the export could not be read: "
                .. (read and "no content" or Reply.messageOf(bytes)),
            0
        )
    end
    local sizes, problem = AcrSidecar.maskSizes(bytes, digests)
    if not sizes then return undecodable(photoId, "The .acr sidecar could not be read: " .. problem, left) end
    if #sizes.missing > 0 then
        return {
            photo_id = photoId,
            absent = "digest_not_in_sidecar",
            detail = string.format(
                "The .acr sidecar holds no block for the Subject digest %s; it holds %s. The mask may have been recomputed since it was read: call again",
                table.concat(sizes.missing, ", "),
                #sizes.fingerprints > 0 and table.concat(sizes.fingerprints, ", ") or "no blocks"
            ),
            left_on_photo = left,
        }
    end
    for _, candidate in ipairs(plan.candidates) do
        local size = sizes.sizes[candidate.digest]
        candidate.width, candidate.height = size.width, size.height
        local grid = candidate.grid
        if
            candidate.x < grid.left
            or candidate.y < grid.top
            or candidate.x + candidate.width > grid.right
            or candidate.y + candidate.height > grid.bottom
        then
            return undecodable(
                photoId,
                string.format(
                    "Subject %s's rectangle passes its grid %s,%s-%s,%s",
                    rectangleText(candidate),
                    tostring(grid.left),
                    tostring(grid.top),
                    tostring(grid.right),
                    tostring(grid.bottom)
                ),
                left
            )
        end
    end
    local first = plan.candidates[1]
    for index = 2, #plan.candidates do
        if not sameRectangle(first, plan.candidates[index]) then
            local named = {}
            for position, candidate in ipairs(plan.candidates) do
                named[position] = rectangleText(candidate)
            end
            return {
                photo_id = photoId,
                absent = "subjects_disagree",
                detail = "The computed Subject masks cover different rectangles: "
                    .. table.concat(named, "; ")
                    .. ". Delete the stale Subject mask, then call again",
                left_on_photo = left,
            }
        end
    end
    local stored = storedRectangle(first)
    if frame.warning then context:warn(frame.warning) end
    local box = displayedBox(frame, stored)
    if not box then
        return {
            photo_id = photoId,
            absent = "outside_frame",
            detail = "The Subject lies outside the cropped frame: " .. storedText(stored),
            left_on_photo = left,
        }
    end
    for _, text in ipairs(plan.notComputed) do
        context:warn("A Subject mask beside the computed one has no result and was left out: " .. text)
    end
    return { photo_id = photoId, box = box, left_on_photo = left }
end

function HandlerSubjectBox.read(args, context)
    local catalog = LrApplication.activeCatalog()
    local photo = PhotoLookup.requireOne(catalog, args.photo_ids[1])
    local photoId = tostring(photo.localIdentifier)
    local read = ImageFrame.read(catalog, photo)
    local plan, absent = prepared(photoId, read)
    if not plan then return absent end
    local frame = ImageFrame.of(read)
    local mismatch = gridMismatch(photoId, plan, frame)
    if mismatch then return mismatch end
    return HandlerExport.withExportLock("get_subject_box", function(run)
        local render, problem, mark = HandlerExport.render(context, photo, run, { format = "ORIGINAL" })
        if not render then
            local class, reason = Reply.stopped(problem, context.ledger:since(mark))
            return Reply.parts({ [class] = { { photo_id = photoId, reason = reason } } })
        end
        local ok, result = LrTasks.pcall(boxFromSidecar, context, photoId, plan, frame, render.path)
        HandlerExport.discardRender(context, render)
        if not ok then error(result, 0) end
        return result
    end)
end

return HandlerSubjectBox
