local PluginLoader = require "PluginLoader"
local AIMaskData = PluginLoader.load "masks/AIMaskData"
local Contract = PluginLoader.load "Contract"

local MaskTypes = {}

local AI_MASK_VERSION = 1
local ADD = "add"
local SUBTRACT = "subtract"
local INTERSECT = "intersect"
MaskTypes.ADD = ADD
MaskTypes.RADIAL_GRADIENT = "Mask/CircularGradient"
local FORMS = {
    [ADD] = { MaskBlendMode = 0, MaskValue = 1, MaskInverted = false },
    [SUBTRACT] = { MaskBlendMode = 1, MaskValue = 0, MaskInverted = false },
    [INTERSECT] = { MaskBlendMode = 1, MaskValue = 0, MaskInverted = true },
}

MaskTypes.SPECS = {}
for _, maskType in ipairs(Contract.MASK_TYPES) do
    MaskTypes.SPECS[maskType.name] = { label = maskType.label, stored = maskType.stored }
end

function MaskTypes.nameOf(component)
    if component.What ~= AIMaskData.KIND then return nil end
    for _, maskType in ipairs(Contract.MASK_TYPES) do
        local matches = true
        for key, value in pairs(maskType.stored) do
            if component[key] ~= value then matches = false end
        end
        if matches then return maskType.name end
    end
    return nil
end

function MaskTypes.invertedOf(component)
    if component.MaskInverted ~= nil then return component.MaskInverted == true end
    return component.What == MaskTypes.RADIAL_GRADIENT and component.Flipped == false
end

function MaskTypes.inversionsAgree(component)
    if component.What ~= MaskTypes.RADIAL_GRADIENT or component.Flipped == nil or component.MaskInverted == nil then
        return true
    end
    return component.Flipped == not component.MaskInverted
end

function MaskTypes.operationOf(component)
    if component.MaskBlendMode ~= FORMS[SUBTRACT].MaskBlendMode then return ADD end
    return MaskTypes.invertedOf(component) and INTERSECT or SUBTRACT
end

function MaskTypes.withInversionFlipped(operation)
    local form = FORMS[operation]
    return MaskTypes.operationOf({ MaskBlendMode = form.MaskBlendMode, MaskInverted = not form.MaskInverted })
end

function MaskTypes.polarityOf(component)
    return MaskTypes.operationOf(component) == ADD and MaskTypes.invertedOf(component)
end

function MaskTypes.storeInverted(component, inverted)
    component.MaskInverted = inverted
    component.Flipped = nil
    return component
end

function MaskTypes.encode(component, operation, polarity)
    local form = FORMS[operation]
    component.MaskBlendMode = form.MaskBlendMode
    component.MaskValue = form.MaskValue
    if operation == ADD then return MaskTypes.storeInverted(component, polarity == true) end
    return MaskTypes.storeInverted(component, form.MaskInverted)
end

local function withBlendSwapped(component)
    local swapped = component.MaskBlendMode == FORMS[SUBTRACT].MaskBlendMode and FORMS[ADD] or FORMS[SUBTRACT]
    component.MaskBlendMode = swapped.MaskBlendMode
    component.MaskValue = swapped.MaskValue
end

function MaskTypes.invertWhole(components)
    local first = components[1]
    local inverted = not MaskTypes.invertedOf(first)
    first.MaskInverted = inverted
    if first.Flipped ~= nil then first.Flipped = not inverted end
    for index = 2, #components do
        if components[index].MaskActive ~= false then withBlendSwapped(components[index]) end
    end
    return components
end

function MaskTypes.component(name, operation)
    local spec = MaskTypes.SPECS[name]
    local component =
        { What = AIMaskData.KIND, MaskVersion = AI_MASK_VERSION, MaskName = spec.label .. " 1", MaskActive = true }
    for key, value in pairs(spec.stored) do
        component[key] = value
    end
    return MaskTypes.encode(component, operation)
end

function MaskTypes.newCorrection(name, components)
    return {
        What = "Correction",
        CorrectionName = name,
        CorrectionActive = true,
        CorrectionAmount = 1,
        CorrectionMasks = components,
    }
end

return MaskTypes
