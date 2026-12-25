-- Pure Lua 5.5 RFC 1951 (DEFLATE), RFC 1950 (zlib), and RFC 1952 (gzip) decompressor.
-- Used to decompress Tiled Base64+zlib and Base64+gzip tile layer data with zero external dependencies.

local M = {}

local LENGTH_BASE = {
    3, 4, 5, 6, 7, 8, 9, 10, 11, 13, 15, 17, 19, 23, 27, 31,
    35, 43, 51, 59, 67, 83, 99, 115, 131, 163, 195, 227, 258
}
local LENGTH_EXTRA = {
    0, 0, 0, 0, 0, 0, 0, 0, 1, 1, 1, 1, 2, 2, 2, 2,
    3, 3, 3, 3, 4, 4, 4, 4, 5, 5, 5, 5, 0
}
local DIST_BASE = {
    1, 2, 3, 4, 5, 7, 9, 13, 17, 25, 33, 49, 65, 97, 129, 193,
    257, 385, 513, 769, 1025, 1537, 2049, 3073, 4097, 6145, 8193, 12289, 16385, 24577
}
local DIST_EXTRA = {
    0, 0, 0, 0, 1, 1, 2, 2, 3, 3, 4, 4, 5, 5, 6, 6,
    7, 7, 8, 8, 9, 9, 10, 10, 11, 11, 12, 12, 13, 13
}
local CODE_LEN_ORDER = {
    16, 17, 18, 0, 8, 7, 9, 6, 10, 5, 11, 4, 12, 3, 13, 2, 14, 1, 15
}

local function makeBitReader(data, startPos)
    local pos = startPos or 1
    local len = #data
    local bitBuf = 0
    local bitCount = 0

    local reader = {}

    function reader.readBits(n)
        while bitCount < n do
            if pos > len then
                error("Unexpected end of compressed stream")
            end
            bitBuf = bitBuf | (data:byte(pos) << bitCount)
            pos = pos + 1
            bitCount = bitCount + 8
        end
        local val = bitBuf & ((1 << n) - 1)
        bitBuf = bitBuf >> n
        bitCount = bitCount - n
        return val
    end

    function reader.alignByte()
        local rem = bitCount & 7
        if rem > 0 then
            bitBuf = bitBuf >> rem
            bitCount = bitCount - rem
        end
    end

    function reader.readUint16LE()
        reader.alignByte()
        local b1 = reader.readBits(8)
        local b2 = reader.readBits(8)
        return b1 | (b2 << 8)
    end

    function reader.readRawBytes(count)
        reader.alignByte()
        local bytes = {}
        local idx = 0
        while bitCount >= 8 and count > 0 do
            idx = idx + 1
            bytes[idx] = bitBuf & 0xFF
            bitBuf = bitBuf >> 8
            bitCount = bitCount - 8
            count = count - 1
        end
        if count > 0 then
            if pos + count - 1 > len then
                error("Unexpected end of uncompressed DEFLATE block")
            end
            for i = 0, count - 1 do
                idx = idx + 1
                bytes[idx] = data:byte(pos + i)
            end
            pos = pos + count
        end
        return bytes
    end

    return reader
end

local function buildHuffman(lengths, maxSym)
    local blCount = {}
    local maxBits = 0
    for i = 0, maxSym do
        local l = lengths[i] or 0
        if l > 0 then
            blCount[l] = (blCount[l] or 0) + 1
            if l > maxBits then
                maxBits = l
            end
        end
    end

    local nextCode = {}
    local code = 0
    for bits = 1, maxBits do
        code = (code + (blCount[bits - 1] or 0)) << 1
        nextCode[bits] = code
    end

    -- Map (length -> code -> symbol) using canonical MSB-first codes.
    local tableByLen = {}
    for sym = 0, maxSym do
        local l = lengths[sym] or 0
        if l > 0 then
            local c = nextCode[l]
            nextCode[l] = c + 1
            local bucket = tableByLen[l]
            if not bucket then
                bucket = {}
                tableByLen[l] = bucket
            end
            bucket[c] = sym
        end
    end

    return {
        maxBits = maxBits,
        byLen = tableByLen,
    }
end

local function decodeSymbol(reader, tree)
    if tree.maxBits <= 0 then
        error("Empty Huffman tree in DEFLATE stream")
    end
    local code = 0
    local byLen = tree.byLen
    for bits = 1, tree.maxBits do
        code = (code << 1) | reader.readBits(1)
        local bucket = byLen[bits]
        if bucket then
            local sym = bucket[code]
            if sym ~= nil then
                return sym
            end
        end
    end
    error("Invalid Huffman code in DEFLATE stream")
end

-- Precompute fixed Huffman trees (RFC 1951 section 3.2.6).
local FIXED_LIT_TREE
local FIXED_DIST_TREE
do
    local litLengths = {}
    for i = 0, 143 do litLengths[i] = 8 end
    for i = 144, 255 do litLengths[i] = 9 end
    for i = 256, 279 do litLengths[i] = 7 end
    for i = 280, 287 do litLengths[i] = 8 end
    FIXED_LIT_TREE = buildHuffman(litLengths, 287)

    local distLengths = {}
    for i = 0, 31 do distLengths[i] = 5 end
    FIXED_DIST_TREE = buildHuffman(distLengths, 31)
end

local function readDynamicTrees(reader)
    local hlit = reader.readBits(5) + 257
    local hdist = reader.readBits(5) + 1
    local hclen = reader.readBits(4) + 4

    local clLengths = {}
    for i = 1, hclen do
        clLengths[CODE_LEN_ORDER[i]] = reader.readBits(3)
    end
    local clTree = buildHuffman(clLengths, 18)

    local total = hlit + hdist
    local allLengths = {}
    local idx = 0
    while idx < total do
        local sym = decodeSymbol(reader, clTree)
        if sym <= 15 then
            allLengths[idx] = sym
            idx = idx + 1
        elseif sym == 16 then
            if idx == 0 then
                error("Invalid repeat code 16 at start of code lengths")
            end
            local rep = reader.readBits(2) + 3
            if idx + rep > total then
                error("DEFLATE code length repeat exceeds table size")
            end
            local prev = allLengths[idx - 1]
            for _ = 1, rep do
                allLengths[idx] = prev
                idx = idx + 1
            end
        elseif sym == 17 then
            local rep = reader.readBits(3) + 3
            if idx + rep > total then
                error("DEFLATE zero-length repeat exceeds table size")
            end
            for _ = 1, rep do
                allLengths[idx] = 0
                idx = idx + 1
            end
        elseif sym == 18 then
            local rep = reader.readBits(7) + 11
            if idx + rep > total then
                error("DEFLATE long zero-length repeat exceeds table size")
            end
            for _ = 1, rep do
                allLengths[idx] = 0
                idx = idx + 1
            end
        else
            error("Invalid code-length symbol: " .. tostring(sym))
        end
    end

    local litLengths = {}
    for i = 0, hlit - 1 do
        litLengths[i] = allLengths[i]
    end
    local distLengths = {}
    for i = 0, hdist - 1 do
        distLengths[i] = allLengths[hlit + i]
    end

    return buildHuffman(litLengths, hlit - 1), buildHuffman(distLengths, hdist - 1)
end

--- Decompress a raw DEFLATE stream starting at startPos (1-based).
---@param data string
---@param startPos integer?
---@return string
function M.inflateRaw(data, startPos)
    local reader = makeBitReader(data, startPos or 1)
    local out = {}
    local outLen = 0

    local bfinal = 0
    while bfinal == 0 do
        bfinal = reader.readBits(1)
        local btype = reader.readBits(2)

        if btype == 0 then
            local len = reader.readUint16LE()
            local nlen = reader.readUint16LE()
            if ((len ~ 0xFFFF) & 0xFFFF) ~= nlen then
                error("Corrupted uncompressed DEFLATE block length")
            end
            local raw = reader.readRawBytes(len)
            for i = 1, #raw do
                outLen = outLen + 1
                out[outLen] = raw[i]
            end
        elseif btype == 1 or btype == 2 then
            local litTree, distTree
            if btype == 1 then
                litTree = FIXED_LIT_TREE
                distTree = FIXED_DIST_TREE
            else
                litTree, distTree = readDynamicTrees(reader)
            end

            while true do
                local sym = decodeSymbol(reader, litTree)
                if sym < 256 then
                    outLen = outLen + 1
                    out[outLen] = sym
                elseif sym == 256 then
                    break
                else
                    local lenIdx = sym - 256
                    local baseLen = LENGTH_BASE[lenIdx]
                    if not baseLen then
                        error("Invalid DEFLATE length symbol: " .. tostring(sym))
                    end
                    local extra = LENGTH_EXTRA[lenIdx]
                    local matchLen = baseLen + (extra > 0 and reader.readBits(extra) or 0)

                    local distSym = decodeSymbol(reader, distTree)
                    local baseDist = DIST_BASE[distSym + 1]
                    if not baseDist then
                        error("Invalid DEFLATE distance symbol: " .. tostring(distSym))
                    end
                    local distExtra = DIST_EXTRA[distSym + 1]
                    local dist = baseDist + (distExtra > 0 and reader.readBits(distExtra) or 0)
                    if dist > outLen then
                        error("DEFLATE back-reference exceeds output buffer")
                    end

                    local src = outLen - dist
                    for i = 1, matchLen do
                        outLen = outLen + 1
                        out[outLen] = out[src + i]
                    end
                end
            end
        else
            error("Invalid DEFLATE block type: " .. tostring(btype))
        end
    end

    -- Convert byte array to string in chunks to avoid stack limits on string.char.
    local chunks = {}
    local chunkIdx = 0
    local i = 1
    while i <= outLen do
        local j = math.min(i + 4095, outLen)
        chunkIdx = chunkIdx + 1
        chunks[chunkIdx] = string.char(table.unpack(out, i, j))
        i = j + 1
    end
    return table.concat(chunks)
end

--- Decompress a zlib (RFC 1950) stream.
---@param data string
---@return string
function M.inflateZlib(data)
    if #data < 6 then
        error("zlib data too short")
    end
    local cmf = data:byte(1)
    local flg = data:byte(2)
    if (cmf & 0x0F) ~= 8 then
        error("Unsupported zlib compression method: " .. tostring(cmf & 0x0F))
    end
    if ((cmf * 256 + flg) % 31) ~= 0 then
        error("Invalid zlib header checksum")
    end
    local startPos = 3
    if (flg & 0x20) ~= 0 then
        startPos = 7 -- skip preset dictionary ID
    end
    return M.inflateRaw(data, startPos)
end

--- Decompress a gzip (RFC 1952) stream.
---@param data string
---@return string
function M.inflateGzip(data)
    if #data < 18 or data:byte(1) ~= 0x1F or data:byte(2) ~= 0x8B then
        error("Invalid gzip header")
    end
    if data:byte(3) ~= 8 then
        error("Unsupported gzip compression method")
    end
    local flg = data:byte(4)
    local len = #data
    local pos = 11
    if (flg & 0x04) ~= 0 then -- FEXTRA
        if pos + 1 > len then error("Truncated gzip FEXTRA header") end
        local xlen = data:byte(pos) | (data:byte(pos + 1) << 8)
        pos = pos + 2 + xlen
    end
    if (flg & 0x08) ~= 0 then -- FNAME
        while pos <= len and data:byte(pos) ~= 0 do
            pos = pos + 1
        end
        if pos > len then error("Unterminated gzip FNAME header") end
        pos = pos + 1
    end
    if (flg & 0x10) ~= 0 then -- FCOMMENT
        while pos <= len and data:byte(pos) ~= 0 do
            pos = pos + 1
        end
        if pos > len then error("Unterminated gzip FCOMMENT header") end
        pos = pos + 1
    end
    if (flg & 0x02) ~= 0 then -- FHCRC
        pos = pos + 2
    end
    if pos > len then
        error("Truncated gzip header")
    end
    return M.inflateRaw(data, pos)
end

return M
