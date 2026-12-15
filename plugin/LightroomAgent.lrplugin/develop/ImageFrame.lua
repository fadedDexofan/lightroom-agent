local PluginLoader = require "PluginLoader"
local Contract = PluginLoader.load "Contract"
local DevelopReadBack = PluginLoader.load "develop/DevelopReadBack"
local JsonValue = PluginLoader.load "shared/JsonValue"
local LensProfile = PluginLoader.load "develop/LensProfile"
local Log = PluginLoader.load "shared/Log"
local Reply = PluginLoader.load "shared/Reply"
local UprightMode = PluginLoader.load "develop/UprightMode"

local ImageFrame = {}

local atan2 = math.atan2 or math.atan

local CROPPED_FROM_DISPLAYED = {
    AB = function(u, v) return u, v end,
    BA = function(u, v) return 1 - u, v end,
    CD = function(u, v) return 1 - u, 1 - v end,
    DC = function(u, v) return u, 1 - v end,
    CB = function(u, v) return v, u end,
    BC = function(u, v) return v, 1 - u end,
    AD = function(u, v) return 1 - v, 1 - u end,
    DA = function(u, v) return 1 - v, u end,
}

local AB_TURNED = { left = "DA", right = "BC" }

local CORNERS = { { 0, 0 }, { 1, 0 } }

local STEPS = 10000
local STEP_TOLERANCE = 1e-6

local FIT_TOLERANCE = 1e-9

local CROP_DEFAULTS = { CropLeft = 0, CropTop = 0, CropRight = 1, CropBottom = 1, CropAngle = 0 }

local MANUAL_DISTORTION = "LensManualDistortionAmount"
local WARPS = {
    { key = UprightMode.KEY, neutral = UprightMode.OFF },
    { key = "PerspectiveVertical", neutral = 0 },
    { key = "PerspectiveHorizontal", neutral = 0 },
    { key = "PerspectiveRotate", neutral = 0 },
    { key = "PerspectiveScale", neutral = 100 },
    { key = "PerspectiveAspect", neutral = 0 },
    { key = "PerspectiveX", neutral = 0 },
    { key = "PerspectiveY", neutral = 0 },
    { key = MANUAL_DISTORTION, neutral = 0 },
}

local function orientationMapOf(orientation)
    local map = type(orientation) == "string" and CROPPED_FROM_DISPLAYED[orientation] or nil
    if not map then
        Reply.refuse(
            string.format(
                "The photo reports the orientation %s, which this tool cannot map to the stored" .. " frame",
                tostring(orientation)
            )
        )
    end
    return map
end

local function inverseOf(map)
    local originX, originY = map(0, 0)
    local acrossX, acrossY = map(1, 0)
    local downX, downY = map(0, 1)
    acrossX, acrossY, downX, downY = acrossX - originX, acrossY - originY, downX - originX, downY - originY
    return function(x, y)
        local offsetX, offsetY = x - originX, y - originY
        return offsetX * acrossX + offsetY * acrossY, offsetX * downX + offsetY * downY
    end,
        acrossX == 0
end

local function pixelSizeOf(dimensions)
    local width = type(dimensions) == "table" and tonumber(dimensions.width) or nil
    local height = type(dimensions) == "table" and tonumber(dimensions.height) or nil
    if width == nil or height == nil or width <= 0 or height <= 0 then
        Reply.refuse(
            "Lightroom reports no pixel size for this photo, so positions in its displayed frame cannot"
                .. " be mapped to the stored frame"
        )
    end
    return width, height
end

local function settingOf(settings, key)
    local value = tonumber(settings[key])
    if value == nil then return CROP_DEFAULTS[key] end
    return value
end

local function sameMap(left, right)
    for _, corner in ipairs(CORNERS) do
        local leftX, leftY = left(corner[1], corner[2])
        local rightX, rightY = right(corner[1], corner[2])
        if leftX ~= rightX or leftY ~= rightY then return false end
    end
    return true
end

function ImageFrame.turned(orientation, direction)
    local cropFromDisplayed = orientationMapOf(orientation)
    local turn = CROPPED_FROM_DISPLAYED[AB_TURNED[direction]]
    local function turnedMap(u, v) return cropFromDisplayed(turn(u, v)) end
    for candidate, map in pairs(CROPPED_FROM_DISPLAYED) do
        if sameMap(map, turnedMap) then return candidate end
    end
end

function ImageFrame.storedCrop(settings)
    local crop = {}
    for key in pairs(CROP_DEFAULTS) do
        crop[key] = settings[key]
    end
    return crop
end

function ImageFrame.activeWarps(settings)
    local active = {}
    for _, warp in ipairs(WARPS) do
        local value = tonumber(settings[warp.key])
        if value ~= nil and value ~= warp.neutral then active[#active + 1] = { key = warp.key, value = value } end
    end
    return active
end

local function warningOf(warps)
    local active = {}
    for index, warp in ipairs(warps) do
        active[index] = warp.key .. " " .. tostring(warp.value)
    end
    if #active == 0 then return nil end
    return "Upright, Transform or manual distortion is active ("
        .. table.concat(active, ", ")
        .. "): Lightroom"
        .. " shows the photo through those corrections and exposes no inverse for them, so a position read off a"
        .. " preview can land up to about 0.05 of the frame away near the edges (none at the centre); check the render"
end

local function subjectWarp(settings, warps)
    for _, warp in ipairs(warps) do
        if warp.key ~= MANUAL_DISTORTION then return "unsupported_warp" end
    end
    if #warps > 0 then return "manual_distortion" end
    if LensProfile.correctsDistortion(settings) then return "profile_distortion" end
end

function ImageFrame.of(photo)
    local cropFromDisplayed = orientationMapOf(photo.orientation)
    local displayedFromCrop, swapsAxes = inverseOf(cropFromDisplayed)
    local storedWidth, storedHeight = pixelSizeOf(photo.dimensions)
    if swapsAxes then
        storedWidth, storedHeight = storedHeight, storedWidth
    end

    local settings = photo.settings
    local warps = ImageFrame.activeWarps(settings)
    local radians = math.rad(settingOf(settings, "CropAngle"))
    local cosine, sine = math.cos(radians), math.sin(radians)
    local originX = settingOf(settings, "CropLeft") * storedWidth
    local originY = settingOf(settings, "CropTop") * storedHeight
    local spanX = (settingOf(settings, "CropRight") - settingOf(settings, "CropLeft")) * storedWidth
    local spanY = (settingOf(settings, "CropBottom") - settingOf(settings, "CropTop")) * storedHeight
    local cropWidth = spanX * cosine + spanY * sine
    local cropHeight = spanY * cosine - spanX * sine

    local function toStored(u, v)
        local p, q = cropFromDisplayed(u, v)
        local x = originX + p * cropWidth * cosine - q * cropHeight * sine
        local y = originY + p * cropWidth * sine + q * cropHeight * cosine
        return x / storedWidth, y / storedHeight
    end

    local function toDisplayed(x, y)
        local offsetX, offsetY = x * storedWidth - originX, y * storedHeight - originY
        return displayedFromCrop(
            (offsetX * cosine + offsetY * sine) / cropWidth,
            (offsetY * cosine - offsetX * sine) / cropHeight
        )
    end

    local displayedWidth, displayedHeight = cropWidth, cropHeight
    if swapsAxes then
        displayedWidth, displayedHeight = cropHeight, cropWidth
    end

    local cornerX, cornerY = toStored(0, 0)
    local acrossX, acrossY = toStored(1, 0)
    local downX, downY = toStored(0, 1)
    acrossX = (acrossX - cornerX) * storedWidth / displayedWidth
    acrossY = (acrossY - cornerY) * storedHeight / displayedWidth
    downX = (downX - cornerX) * storedWidth / displayedHeight
    downY = (downY - cornerY) * storedHeight / displayedHeight

    local function turned(degrees, transpose)
        local angle = math.rad(degrees)
        local x, y = math.cos(angle), math.sin(angle)
        if transpose then return math.deg(atan2(x * downX + y * downY, x * acrossX + y * acrossY)) end
        return math.deg(atan2(x * acrossY + y * downY, x * acrossX + y * downX))
    end

    return {
        toStored = toStored,
        toDisplayed = toDisplayed,
        storedSize = { width = storedWidth, height = storedHeight },
        displayedSize = { width = displayedWidth, height = displayedHeight },
        turnToStored = function(degrees) return turned(degrees, false) end,
        turnToDisplayed = function(degrees) return turned(degrees, true) end,
        longEdgeToStored = function(fraction)
            return fraction * math.max(displayedWidth, displayedHeight) / math.max(storedWidth, storedHeight)
        end,
        warning = warningOf(warps),
        subjectWarp = subjectWarp(settings, warps),
    }
end

local function clamp(value) return math.max(0, math.min(1, value)) end

local function within(origin, span)
    while origin + span > 1 do
        span = span - 1e-12
    end
    return span
end

local function mappedBounds(map, left, top, right, bottom)
    local x1, y1 = map(left, top)
    local x2, y2 = map(right, top)
    local x3, y3 = map(left, bottom)
    local x4, y4 = map(right, bottom)
    return math.min(x1, x2, x3, x4), math.min(y1, y2, y3, y4), math.max(x1, x2, x3, x4), math.max(y1, y2, y3, y4)
end

function ImageFrame.displayedBox(frame, stored)
    local left, upper, right, lower = mappedBounds(frame.toStored, 0, 0, 1, 1)
    if stored.right <= left or stored.left >= right or stored.bottom <= upper or stored.top >= lower then return nil end
    local x0, y0, x1, y1 = mappedBounds(frame.toDisplayed, stored.left, stored.top, stored.right, stored.bottom)
    local first = math.floor(clamp(x0) * STEPS + STEP_TOLERANCE)
    local last = math.ceil(clamp(x1) * STEPS - STEP_TOLERANCE)
    local top = math.floor(clamp(y0) * STEPS + STEP_TOLERANCE)
    local bottom = math.ceil(clamp(y1) * STEPS - STEP_TOLERANCE)
    if last <= first or bottom <= top then return nil end
    local x, y = first / STEPS, top / STEPS
    return { x = x, y = y, width = within(x, (last - first) / STEPS), height = within(y, (bottom - top) / STEPS) }
end

function ImageFrame.projectSubject(frame, stored, eye)
    if frame.subjectWarp == "unsupported_warp" then return { absent = frame.subjectWarp } end
    local subject = { box = ImageFrame.displayedBox(frame, stored) }
    if frame.subjectWarp == "manual_distortion" then
        subject.warning = "Positions ignore lens distortion correction, including manual adjustments. Check the render."
    elseif frame.subjectWarp == "profile_distortion" then
        subject.warning = "Positions ignore lens distortion correction; the error grows with the lens's distortion."
            .. " Check the render."
    end
    if not subject.box then
        subject.absent = "outside_frame"
        return subject
    end
    if eye then
        local x, y = frame.toDisplayed(eye.x, eye.y)
        if x < 0 or x > 1 or y < 0 or y > 1 then
            subject.eye_absent = "outside_frame"
        else
            subject.eye = { x = x, y = y }
        end
    end
    return subject
end

local function reachOf(crop)
    local radians = math.rad(crop.angle)
    local cosine, sine = math.abs(math.cos(radians)), math.abs(math.sin(radians))
    return (crop.width * cosine + crop.height * sine) / 2, (crop.width * sine + crop.height * cosine) / 2
end

local function fitScaleOf(width, height, crop)
    local reachX, reachY = reachOf(crop)
    local x, y = crop.center.x * width, crop.center.y * height
    return math.min(math.min(x, width - x) / reachX, math.min(y, height - y) / reachY)
end

local function scaled(crop, scale)
    return { center = crop.center, width = crop.width * scale, height = crop.height * scale, angle = crop.angle }
end

function ImageFrame.cropOfRectangle(photo, rectangle, angle)
    local width, height = pixelSizeOf(photo.dimensions)
    return {
        center = { x = (rectangle.left + rectangle.right) / 2, y = (rectangle.top + rectangle.bottom) / 2 },
        width = (rectangle.right - rectangle.left) * width,
        height = (rectangle.bottom - rectangle.top) * height,
        angle = angle,
    }
end

function ImageFrame.largestCrop(photo, aspect, center, angle)
    local width, height = pixelSizeOf(photo.dimensions)
    local unit = { center = center, width = aspect.width, height = aspect.height, angle = angle }
    return scaled(unit, fitScaleOf(width, height, unit))
end

function ImageFrame.rectangleOf(photo, crop)
    local width, height = pixelSizeOf(photo.dimensions)
    local halfX, halfY = crop.width / 2 / width, crop.height / 2 / height
    return {
        left = crop.center.x - halfX,
        top = crop.center.y - halfY,
        right = crop.center.x + halfX,
        bottom = crop.center.y + halfY,
    }
end

function ImageFrame.cropSettingsFor(photo, crop)
    local width, height = pixelSizeOf(photo.dimensions)
    local scale = fitScaleOf(width, height, crop)
    if scale < 1 - FIT_TOLERANCE then
        local largest = ImageFrame.rectangleOf(photo, scaled(crop, math.max(scale, 0)))
        Reply.refuse(
            string.format(
                "The crop leaves the photo at angle %s, so its corners would be empty; the largest"
                    .. " frame with this centre, angle and aspect is left %.4f, top %.4f, right %.4f, bottom %.4f",
                tostring(crop.angle),
                largest.left,
                largest.top,
                largest.right,
                largest.bottom
            )
        )
    end
    local displayedFromCrop = inverseOf(orientationMapOf(photo.orientation))
    local uncropped = ImageFrame.of({ orientation = photo.orientation, dimensions = photo.dimensions, settings = {} })
    local radians = math.rad(crop.angle)
    local cosine, sine = math.cos(radians), math.sin(radians)
    local function corner(p, q)
        local u, v = displayedFromCrop(p, q)
        local x = crop.center.x * width + (u - 0.5) * crop.width * cosine - (v - 0.5) * crop.height * sine
        local y = crop.center.y * height + (u - 0.5) * crop.width * sine + (v - 0.5) * crop.height * cosine
        return uncropped.toStored(x / width, y / height)
    end
    local left, top = corner(0, 0)
    local right, bottom = corner(1, 1)
    if left >= right or top >= bottom then
        Reply.refuse(
            string.format(
                "At angle %g this frame's turned corners cross in Lightroom's crop keys; set_crop does"
                    .. " not write crossed corners until Lightroom is shown to keep them. Use a smaller angle or an aspect closer"
                    .. " to square",
                crop.angle
            )
        )
    end
    local acrossX, acrossY = corner(1, 0)
    local stored = uncropped.storedSize
    return {
        CropLeft = left,
        CropTop = top,
        CropRight = right,
        CropBottom = bottom,
        CropAngle = math.deg(atan2((acrossY - top) * stored.height, (acrossX - left) * stored.width)),
    }
end

function ImageFrame.currentCrop(photo)
    local width, height = pixelSizeOf(photo.dimensions)
    local cropped = ImageFrame.of(photo)
    local uncropped = ImageFrame.of({ orientation = photo.orientation, dimensions = photo.dimensions, settings = {} })
    local function corner(u, v)
        local x, y = uncropped.toDisplayed(cropped.toStored(u, v))
        return x * width, y * height
    end
    local originX, originY = corner(0, 0)
    local acrossX, acrossY = corner(1, 0)
    local downX, downY = corner(0, 1)
    acrossX, acrossY, downX, downY = acrossX - originX, acrossY - originY, downX - originX, downY - originY
    return {
        center = { x = (originX + (acrossX + downX) / 2) / width, y = (originY + (acrossY + downY) / 2) / height },
        width = math.sqrt(acrossX * acrossX + acrossY * acrossY),
        height = math.sqrt(downX * downX + downY * downY),
        angle = math.deg(atan2(acrossY, acrossX)),
    }
end

function ImageFrame.withinCrop(photo, current, inner)
    local width, height = pixelSizeOf(photo.dimensions)
    local radians = math.rad(current.angle)
    local cosine, sine = math.cos(radians), math.sin(radians)
    local alongX, alongY = (inner.center.x - 0.5) * current.width, (inner.center.y - 0.5) * current.height
    return {
        center = {
            x = current.center.x + (alongX * cosine - alongY * sine) / width,
            y = current.center.y + (alongX * sine + alongY * cosine) / height,
        },
        width = inner.width,
        height = inner.height,
        angle = current.angle + inner.angle,
    }
end

function ImageFrame.readInGate(photo)
    local reading = DevelopReadBack.read(photo)
    return {
        orientation = photo:getRawMetadata("orientation"),
        dimensions = photo:getRawMetadata("dimensions"),
        settings = reading.settings,
        reading = reading,
    }
end

function ImageFrame.cropBasis(frame, read, relativeTo)
    local basis = {
        relative_to = relativeTo,
        orientation = read.orientation,
        width = frame.storedSize.width,
        height = frame.storedSize.height,
    }
    if relativeTo == "crop" then
        basis.crop = {}
        for key in pairs(CROP_DEFAULTS) do
            basis.crop[key] = settingOf(read.settings, key)
        end
    end
    return basis
end

function ImageFrame.requireSameMapping(planned, current)
    if not JsonValue.equal(planned, current) then Reply.refuse(Contract.FRAME_CHANGED) end
end

function ImageFrame.confirmInGate(planned, photo, map)
    local read = ImageFrame.readInGate(photo)
    local frame = ImageFrame.of(read)
    ImageFrame.requireSameMapping(planned, map(frame, read))
    return frame, read.reading
end

function ImageFrame.read(catalog, photo)
    local read
    catalog:withReadAccessDo(function() read = ImageFrame.readInGate(photo) end)
    Log.info("Photo " .. tostring(photo.localIdentifier) .. " reports orientation " .. tostring(read.orientation))
    return read
end

function ImageFrame.forPhoto(catalog, photo) return ImageFrame.of(ImageFrame.read(catalog, photo)) end

return ImageFrame
