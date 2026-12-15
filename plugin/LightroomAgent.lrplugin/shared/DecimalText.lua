local DecimalText = {}

function DecimalText.isFinite(value) return type(value) == "number" and math.abs(value) < math.huge end

local function requireFinite(value)
    if not DecimalText.isFinite(value) then error("cannot write the non-finite number " .. tostring(value), 0) end
end

local function localeSeparator() return string.format("%.1f", 0.5):sub(2, 2) end

local function decimalPoint(text)
    local separator = localeSeparator()
    if separator ~= "." then text = text:gsub("%" .. separator, ".") end
    return text
end

function DecimalText.significant(value, digits)
    requireFinite(value)
    return decimalPoint(string.format("%." .. digits .. "g", value))
end

function DecimalText.parse(text)
    if type(text) == "number" then return text end
    if type(text) ~= "string" then return nil end
    local separator = localeSeparator()
    if separator ~= "." then text = text:gsub("%.", separator) end
    return tonumber(text)
end

function DecimalText.parseFinite(text)
    local value = DecimalText.parse(text)
    if DecimalText.isFinite(value) then return value end
    return nil
end

function DecimalText.parseList(text)
    if type(text) ~= "string" then return nil end
    local numbers = {}
    for token in text:gmatch("%S+") do
        local number = DecimalText.parseFinite(token)
        if number == nil then return nil end
        numbers[#numbers + 1] = number
    end
    return numbers
end

function DecimalText.number(value)
    requireFinite(value)
    if value == math.floor(value) and math.abs(value) < 2 ^ 53 then return string.format("%d", value) end
    for digits = 15, 16 do
        local text = DecimalText.significant(value, digits)
        if DecimalText.parse(text) == value then return text end
    end
    return DecimalText.significant(value, 17)
end

function DecimalText.round(value, places)
    local text = DecimalText.number(value)
    local whole, fraction, exponent = text:match("^%-?(%d+)%.?(%d*)e?([+-]?%d*)$")
    local digits = whole .. fraction
    local kept = #whole + (tonumber(exponent) or 0) + places
    if kept >= #digits then return value end
    if kept < 0 then return 0 end
    local units = tonumber("0" .. digits:sub(1, kept))
    if digits:sub(kept + 1, kept + 1) >= "5" then units = units + 1 end
    return (value < 0 and -units or units) / 10 ^ places
end

function DecimalText.fixed(value, places)
    local rounded = DecimalText.round(value, places)
    return decimalPoint(string.format("%." .. places .. "f", rounded == 0 and 0 or rounded))
end

return DecimalText
