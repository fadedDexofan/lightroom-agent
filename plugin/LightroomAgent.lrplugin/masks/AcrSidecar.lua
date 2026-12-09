local AcrSidecar = {}

local MAGIC = "ACR\0"
local VERSION = 1
local HEADER_BYTES = 20
local ENTRY_BYTES = 32
local FINGERPRINT_BYTES = 16
local MASK_BLOCK_TYPE = 2
local MASK_BLOCK_VERSION = 1
local TIFF_OFFSET_IN_BLOCK = 16
local TIFF_SIGNATURE = "II*\0"
local IFD_ENTRY_BYTES = 12
local IMAGE_WIDTH_TAG = 256
local IMAGE_LENGTH_TAG = 257
local SHORT_TYPE = 3
local LONG_TYPE = 4

local PROBLEM = "\0sidecar:"

local function fail(text) error(PROBLEM .. text, 0) end

local function hexOf(bytes)
    return (bytes:gsub(".", function(char) return string.format("%02X", char:byte()) end))
end

local function wholeFile(bytes) return { first = 1, last = #bytes, name = "the sidecar" } end

local function requireBytes(bytes, first, count, what, region)
    region = region or wholeFile(bytes)
    if first < region.first or first + count - 1 > region.last then
        fail(
            string.format(
                "%s ends at byte %d, before %s (bytes %d-%d)",
                region.name,
                region.last - region.first + 1,
                what,
                first - region.first,
                first - region.first + count - 1
            )
        )
    end
end

local function u16(bytes, at, what, region)
    requireBytes(bytes, at, 2, what, region)
    local a, b = bytes:byte(at, at + 1)
    return a + b * 256
end

local function u32(bytes, at, what, region)
    requireBytes(bytes, at, 4, what, region)
    local a, b, c, d = bytes:byte(at, at + 3)
    return a + b * 256 + c * 65536 + d * 16777216
end

local function u64(bytes, at, what)
    local low, high = u32(bytes, at, what), u32(bytes, at + 4, what)
    if high ~= 0 then fail(string.format("%s does not fit in 32 bits (high word %d)", what, high)) end
    return low
end

local function directoryOf(bytes)
    requireBytes(bytes, 1, HEADER_BYTES, "the header")
    local magic = bytes:sub(1, 4)
    if magic ~= MAGIC then fail("the magic is " .. hexOf(magic) .. ", not ACR\\0 (41435200)") end
    local version = u32(bytes, 5, "the version")
    if version ~= VERSION then fail(string.format("the version is %d, not %d", version, VERSION)) end
    local count = u64(bytes, 13, "the block count")
    local blocks, order = {}, {}
    for index = 1, count do
        local at = HEADER_BYTES + (index - 1) * ENTRY_BYTES + 1
        requireBytes(bytes, at, ENTRY_BYTES, "directory entry " .. index)
        local fingerprint = hexOf(bytes:sub(at, at + FINGERPRINT_BYTES - 1))
        local length = u64(bytes, at + 16, "the length of block " .. fingerprint)
        local offset = u64(bytes, at + 24, "the offset of block " .. fingerprint)
        blocks[fingerprint] = { offset = offset, length = length }
        order[#order + 1] = fingerprint
    end
    return blocks, order
end

local function ifdSize(bytes, tiff, fingerprint, region)
    requireBytes(bytes, tiff, 8, "the TIFF header", region)
    local signature = bytes:sub(tiff, tiff + 3)
    if signature ~= TIFF_SIGNATURE then
        fail(
            string.format(
                "block %s holds no little-endian TIFF: its signature is %s, not 49492A00",
                fingerprint,
                hexOf(signature)
            )
        )
    end
    local ifd = tiff + u32(bytes, tiff + 4, "the TIFF's IFD offset", region)
    local entries = u16(bytes, ifd, "the TIFF's IFD entry count", region)
    local values = {}
    for index = 1, entries do
        local at = ifd + 2 + (index - 1) * IFD_ENTRY_BYTES
        requireBytes(bytes, at, IFD_ENTRY_BYTES, "TIFF IFD entry " .. index, region)
        local tag = u16(bytes, at, "TIFF IFD entry " .. index, region)
        if tag == IMAGE_WIDTH_TAG or tag == IMAGE_LENGTH_TAG then
            local kind, count = u16(bytes, at + 2, "TIFF tag " .. tag), u32(bytes, at + 4, "TIFF tag " .. tag)
            if count ~= 1 or (kind ~= SHORT_TYPE and kind ~= LONG_TYPE) then
                fail(string.format("TIFF tag %d has type %d and count %d, not one SHORT or LONG", tag, kind, count))
            end
            values[tag] = kind == SHORT_TYPE and u16(bytes, at + 8, "TIFF tag " .. tag)
                or u32(bytes, at + 8, "TIFF tag " .. tag)
        end
    end
    for _, tag in ipairs({ IMAGE_WIDTH_TAG, IMAGE_LENGTH_TAG }) do
        if values[tag] == nil then fail(string.format("block %s's TIFF has no tag %d", fingerprint, tag)) end
        if values[tag] == 0 then fail(string.format("block %s's TIFF tag %d is 0", fingerprint, tag)) end
    end
    return values[IMAGE_WIDTH_TAG], values[IMAGE_LENGTH_TAG]
end

local function sizeIn(bytes, block, fingerprint)
    local first = block.offset + 1
    requireBytes(bytes, first, block.length, "block " .. fingerprint)
    local region = { first = first, last = first + block.length - 1, name = "block " .. fingerprint }
    local kind, version =
        u32(bytes, first, "the block type", region), u32(bytes, first + 4, "the block version", region)
    if kind ~= MASK_BLOCK_TYPE or version ~= MASK_BLOCK_VERSION then
        fail(
            string.format(
                "block %s is type %d version %d, not type %d version %d",
                fingerprint,
                kind,
                version,
                MASK_BLOCK_TYPE,
                MASK_BLOCK_VERSION
            )
        )
    end
    return ifdSize(bytes, first + TIFF_OFFSET_IN_BLOCK, fingerprint, region)
end

local function sizesOf(bytes, digests)
    local blocks, order = directoryOf(bytes)
    local sizes, missing = {}, {}
    for _, digest in ipairs(digests) do
        local fingerprint = digest:upper()
        local block = blocks[fingerprint]
        if block then
            local width, height = sizeIn(bytes, block, fingerprint)
            sizes[digest] = { width = width, height = height }
        else
            missing[#missing + 1] = digest
        end
    end
    return { sizes = sizes, missing = missing, fingerprints = order }
end

function AcrSidecar.maskSizes(bytes, digests)
    local ok, result = pcall(sizesOf, bytes, digests)
    if ok then return result end
    if type(result) == "string" and result:sub(1, #PROBLEM) == PROBLEM then return nil, result:sub(#PROBLEM + 1) end
    error(result, 0)
end

return AcrSidecar
