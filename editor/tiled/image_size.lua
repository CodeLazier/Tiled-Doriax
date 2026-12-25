-- Pure Lua 5.5 image dimension reader for PNG, JPEG, BMP, GIF, and WebP.
-- Used when Tiled Image Layers or Tilesets omit explicit image width/height attributes.

local M = {}

local function readU16BE(s, i)
    return (s:byte(i) << 8) | s:byte(i + 1)
end

local function readU32BE(s, i)
    return (s:byte(i) << 24) | (s:byte(i + 1) << 16) | (s:byte(i + 2) << 8) | s:byte(i + 3)
end

local function readU16LE(s, i)
    return s:byte(i) | (s:byte(i + 1) << 8)
end

local function readI32LE(s, i)
    local v = s:byte(i) | (s:byte(i + 1) << 8) | (s:byte(i + 2) << 16) | (s:byte(i + 3) << 24)
    if v >= 0x80000000 then
        v = v - 0x100000000
    end
    return v
end

local function readJpegSize(f)
    local soi = f:read(2)
    if not soi or #soi < 2 or soi:byte(1) ~= 0xFF or soi:byte(2) ~= 0xD8 then
        return nil, nil
    end
    while true do
        local b = f:read(1)
        if not b then break end
        if b:byte(1) == 0xFF then
            local marker
            repeat
                local mb = f:read(1)
                if not mb then return nil, nil end
                marker = mb:byte(1)
            until marker ~= 0xFF

            if marker == 0xD9 or marker == 0xDA then
                break
            end
            if marker ~= 0x01 and not (marker >= 0xD0 and marker <= 0xD7) then
                local lenBytes = f:read(2)
                if not lenBytes or #lenBytes < 2 then break end
                local segLen = readU16BE(lenBytes, 1)
                if segLen < 2 then break end
                if (marker >= 0xC0 and marker <= 0xC3) or (marker >= 0xC5 and marker <= 0xC7)
                    or (marker >= 0xC9 and marker <= 0xCB) or (marker >= 0xCD and marker <= 0xCF) then
                    local sof = f:read(5)
                    if sof and #sof >= 5 then
                        local h = readU16BE(sof, 2)
                        local w = readU16BE(sof, 4)
                        return w, h
                    end
                    break
                end
                if not f:seek("cur", segLen - 2) then break end
            end
        end
    end
    return nil, nil
end

--- Inspect an image file header and return width, height (or nil, nil if unreadable).
---@param filepath string
---@return integer?, integer?
function M.getSize(filepath)
    local f = io.open(filepath, "rb")
    if not f then
        return nil, nil
    end
    local header = f:read(32)
    if not header or #header < 10 then
        f:close()
        return nil, nil
    end

    -- PNG: 89 50 4E 47 0D 0A 1A 0A, IHDR width/height at bytes 17..24 (1-based)
    if #header >= 24 and header:sub(1, 8) == "\137PNG\r\n\26\n" then
        f:close()
        return readU32BE(header, 17), readU32BE(header, 21)
    end

    -- GIF: GIF87a / GIF89a, width/height at bytes 7..10
    if header:sub(1, 6) == "GIF87a" or header:sub(1, 6) == "GIF89a" then
        f:close()
        return readU16LE(header, 7), readU16LE(header, 9)
    end

    -- BMP: "BM", width/height at bytes 19..26
    if #header >= 26 and header:sub(1, 2) == "BM" then
        f:close()
        return math.abs(readI32LE(header, 19)), math.abs(readI32LE(header, 23))
    end

    -- WebP: RIFF....WEBP
    if #header >= 30 and header:sub(1, 4) == "RIFF" and header:sub(9, 12) == "WEBP" then
        local chunk = header:sub(13, 16)
        if chunk == "VP8X" then
            local w = (header:byte(25) | (header:byte(26) << 8) | (header:byte(27) << 16)) + 1
            local h = (header:byte(28) | (header:byte(29) << 8) | (header:byte(30) << 16)) + 1
            f:close()
            return w, h
        elseif chunk == "VP8 " and #header >= 30 then
            local w = readU16LE(header, 27) & 0x3FFF
            local h = readU16LE(header, 29) & 0x3FFF
            f:close()
            return w, h
        elseif chunk == "VP8L" and #header >= 25 then
            local b0, b1, b2, b3 = header:byte(22, 25)
            local bits = b0 | (b1 << 8) | (b2 << 16) | (b3 << 24)
            local w = (bits & 0x3FFF) + 1
            local h = ((bits >> 14) & 0x3FFF) + 1
            f:close()
            return w, h
        end
    end

    -- JPEG
    if header:byte(1) == 0xFF and header:byte(2) == 0xD8 then
        f:seek("set", 0)
        local w, h = readJpegSize(f)
        f:close()
        return w, h
    end

    f:close()
    return nil, nil
end

return M
