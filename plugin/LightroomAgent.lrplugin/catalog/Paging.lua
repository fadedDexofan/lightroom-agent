local PluginLoader = require "PluginLoader"
local Contract = PluginLoader.load "Contract"

local Paging = {}

local Window = {}
Window.__index = Window

function Window:holds(ordinal) return ordinal >= self.first and ordinal <= self.last end

function Window:over(total)
    return { first = self.first, last = math.min(self.last, total), count = total, has_more = self.last < total }
end

function Paging.window(args)
    local offset = args.offset or Contract.DEFAULT_PAGE_OFFSET
    return setmetatable({ first = offset + 1, last = offset + (args.limit or Contract.DEFAULT_PAGE_LIMIT) }, Window)
end

function Paging.page(items, args)
    local bounds = Paging.window(args):over(#items)
    local slice = {}
    for i = bounds.first, bounds.last do
        slice[#slice + 1] = items[i]
    end
    return { items = slice, count = bounds.count, has_more = bounds.has_more }
end

return Paging
