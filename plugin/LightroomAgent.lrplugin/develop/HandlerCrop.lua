local LrApplication = import "LrApplication"

local PluginLoader = require "PluginLoader"
local Contract = PluginLoader.load "Contract"
local ImageFrame = PluginLoader.load "develop/ImageFrame"
local PhotoLookup = PluginLoader.load "catalog/PhotoLookup"
local PhotoRecord = PluginLoader.load "catalog/PhotoRecord"

local Handler = {}

local CENTER = { x = 0.5, y = 0.5 }
local DECIMALS = 1e6

local function round(value) return math.floor(value * DECIMALS + 0.5) / DECIMALS end

local function stated(frame, args)
    if args.rectangle ~= nil then return ImageFrame.cropOfRectangle(frame, args.rectangle, args.angle) end
    local crop = ImageFrame.largestCrop(frame, args.aspect, args.center or CENTER, args.angle)
    local scale = args.scale or Contract.CROP_ARGUMENT_DEFAULTS.scale
    return { center = crop.center, width = crop.width * scale, height = crop.height * scale, angle = crop.angle }
end

local function cropFor(read, basis, args)
    if not basis.crop then return stated(read, args) end
    local current = ImageFrame.currentCrop(read)
    local inner = stated({ dimensions = { width = current.width, height = current.height } }, args)
    return ImageFrame.withinCrop(read, current, inner)
end

local function described(photo, read, crop)
    local rectangle = ImageFrame.rectangleOf(read, crop)
    for key, value in pairs(rectangle) do
        rectangle[key] = round(value)
    end
    return {
        photo_id = PhotoRecord.idOf(photo),
        rectangle = rectangle,
        angle = round(crop.angle),
        size = { width = math.floor(crop.width + 0.5), height = math.floor(crop.height + 0.5) },
    }
end

local function opened(photoId)
    local catalog = LrApplication.activeCatalog()
    local photo = PhotoLookup.requireOne(catalog, photoId)
    local read = ImageFrame.read(catalog, photo)
    return photo, read, ImageFrame.of(read)
end

function Handler.read(args, context)
    local photo, read, frame = opened(args.photo_ids[1])
    if frame.warning then context:warn(frame.warning) end
    return described(photo, read, ImageFrame.currentCrop(read))
end

function Handler.plan(args)
    local photo, read, frame = opened(args.photo_id)
    local basis = ImageFrame.cropBasis(frame, read, args.relative_to or "photo")
    local crop = cropFor(read, basis, args)
    local plan = described(photo, read, crop)
    plan.crop_basis = basis
    plan.settings = ImageFrame.cropSettingsFor(read, crop)
    return plan
end

return Handler
