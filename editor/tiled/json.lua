-- Pure Lua 5.5 JSON decoder and encoder for per-TMX import configs and companion metadata.

local M = {}

local MAX_DEPTH = 64

local ESCAPES = {
    ['"'] = '"',
    ['\\'] = '\\',
    ['/'] = '/',
    b = '\b',
    f = '\f',
    n = '\n',
    r = '\r',
    t = '\t',
}

local function decodeError(str, pos, msg)
    error(string.format("JSON decode error at byte %d: %s", pos, msg))
end

local function skipWs(str, pos)
    local _, nextPos = str:find("^[ \t\r\n]*", pos)
    return (nextPos or (pos - 1)) + 1
end

local parseValue

local function parseString(str, pos)
    pos = pos + 1 -- skip opening quote
    local out = {}
    local n = 0
    local len = #str

    while pos <= len do
        local ch = str:sub(pos, pos)
        if ch == '"' then
            return table.concat(out), pos + 1
        elseif ch == "\\" then
            local esc = str:sub(pos + 1, pos + 1)
            if esc == "u" then
                local hex = str:sub(pos + 2, pos + 5)
                if not hex:match("^[0-9a-fA-F][0-9a-fA-F][0-9a-fA-F][0-9a-fA-F]$") then
                    decodeError(str, pos, "invalid \\u escape")
                end
                local code = tonumber(hex, 16)
                pos = pos + 6
                -- Handle UTF-16 surrogate pairs and reject lone surrogates safely.
                if code >= 0xD800 and code <= 0xDBFF then
                    if str:sub(pos, pos + 1) == "\\u" then
                        local hex2 = str:sub(pos + 2, pos + 5)
                        local low = tonumber(hex2, 16)
                        if low and low >= 0xDC00 and low <= 0xDFFF then
                            code = 0x10000 + ((code - 0xD800) << 10) + (low - 0xDC00)
                            pos = pos + 6
                        else
                            code = 0xFFFD
                        end
                    else
                        code = 0xFFFD
                    end
                elseif code >= 0xDC00 and code <= 0xDFFF then
                    code = 0xFFFD
                end
                n = n + 1
                out[n] = utf8.char(code)
            else
                local mapped = ESCAPES[esc]
                if not mapped then
                    decodeError(str, pos, "invalid escape sequence \\" .. esc)
                end
                n = n + 1
                out[n] = mapped
                pos = pos + 2
            end
        else
            local nextSpecial = str:find('["\\]', pos)
            if not nextSpecial then
                decodeError(str, pos, "unterminated string")
            end
            n = n + 1
            out[n] = str:sub(pos, nextSpecial - 1)
            pos = nextSpecial
        end
    end

    decodeError(str, pos, "unterminated string")
end

local function parseNumber(str, pos)
    local s, e = str:find("^%-?%d+%.?%d*[eE]?[%+%-]?%d*", pos)
    if not s then
        decodeError(str, pos, "invalid number")
    end
    local numStr = str:sub(s, e)
    local num = tonumber(numStr)
    if not num then
        decodeError(str, pos, "invalid number: " .. numStr)
    end
    return num, e + 1
end

local function parseArray(str, pos, depth)
    if depth > MAX_DEPTH then
        decodeError(str, pos, "maximum JSON nesting depth exceeded")
    end
    pos = skipWs(str, pos + 1)
    local arr = {}
    local idx = 0
    if str:sub(pos, pos) == "]" then
        return arr, pos + 1
    end
    while true do
        local val
        val, pos = parseValue(str, pos, depth + 1)
        idx = idx + 1
        arr[idx] = val
        pos = skipWs(str, pos)
        local ch = str:sub(pos, pos)
        if ch == "]" then
            return arr, pos + 1
        elseif ch == "," then
            pos = skipWs(str, pos + 1)
        else
            decodeError(str, pos, "expected ',' or ']' in array")
        end
    end
end

local function parseObject(str, pos, depth)
    if depth > MAX_DEPTH then
        decodeError(str, pos, "maximum JSON nesting depth exceeded")
    end
    pos = skipWs(str, pos + 1)
    local obj = {}
    if str:sub(pos, pos) == "}" then
        return obj, pos + 1
    end
    while true do
        if str:sub(pos, pos) ~= '"' then
            decodeError(str, pos, "expected string key in object")
        end
        local key
        key, pos = parseString(str, pos)
        pos = skipWs(str, pos)
        if str:sub(pos, pos) ~= ":" then
            decodeError(str, pos, "expected ':' after object key")
        end
        pos = skipWs(str, pos + 1)
        local val
        val, pos = parseValue(str, pos, depth + 1)
        obj[key] = val
        pos = skipWs(str, pos)
        local ch = str:sub(pos, pos)
        if ch == "}" then
            return obj, pos + 1
        elseif ch == "," then
            pos = skipWs(str, pos + 1)
        else
            decodeError(str, pos, "expected ',' or '}' in object")
        end
    end
end

parseValue = function(str, pos, depth)
    pos = skipWs(str, pos)
    local ch = str:sub(pos, pos)
    if ch == '"' then
        return parseString(str, pos)
    elseif ch == "{" then
        return parseObject(str, pos, depth)
    elseif ch == "[" then
        return parseArray(str, pos, depth)
    elseif ch == "-" or (ch >= "0" and ch <= "9") then
        return parseNumber(str, pos)
    elseif str:sub(pos, pos + 3) == "true" then
        return true, pos + 4
    elseif str:sub(pos, pos + 4) == "false" then
        return false, pos + 5
    elseif str:sub(pos, pos + 3) == "null" then
        return nil, pos + 4
    else
        decodeError(str, pos, "unexpected character '" .. ch .. "'")
    end
end

--- Decode a JSON string into Lua values.
---@param str string
---@return any
function M.decode(str)
    if str:sub(1, 3) == "\239\187\191" then
        str = str:sub(4)
    end
    local val, pos = parseValue(str, 1, 0)
    pos = skipWs(str, pos)
    if pos <= #str then
        decodeError(str, pos, "trailing garbage after JSON document")
    end
    return val
end

local function escapeJsonString(s)
    return '"' .. s:gsub('[\\"\b\f\n\r\t%c]', function(c)
        if c == '\\' then return '\\\\'
        elseif c == '"' then return '\\"'
        elseif c == '\b' then return '\\b'
        elseif c == '\f' then return '\\f'
        elseif c == '\n' then return '\\n'
        elseif c == '\r' then return '\\r'
        elseif c == '\t' then return '\\t'
        else return string.format("\\u%04x", c:byte())
        end
    end) .. '"'
end

local function isArray(tbl)
    local count = 0
    local maxIdx = 0
    for k in pairs(tbl) do
        if type(k) ~= "number" or k < 1 or math.floor(k) ~= k then
            return false, 0
        end
        count = count + 1
        if k > maxIdx then
            maxIdx = k
        end
    end
    return count > 0 and count == maxIdx, maxIdx
end

local function encodeValue(val, indent, depth)
    if depth > MAX_DEPTH then
        error("JSON encode error: maximum nesting depth exceeded")
    end
    local t = type(val)
    if val == nil then
        return "null"
    elseif t == "boolean" then
        return val and "true" or "false"
    elseif t == "number" then
        if val ~= val or val == math.huge or val == -math.huge then
            return "0"
        end
        if math.type(val) == "integer" then
            return tostring(val)
        end
        return string.format("%.10g", val)
    elseif t == "string" then
        return escapeJsonString(val)
    elseif t == "table" then
        local arr, len = isArray(val)
        if arr then
            local parts = {}
            local pad = indent and ("\n" .. string.rep(" ", (depth + 1) * indent)) or ""
            local closePad = indent and ("\n" .. string.rep(" ", depth * indent)) or ""
            for i = 1, len do
                parts[i] = pad .. encodeValue(val[i], indent, depth + 1)
            end
            return "[" .. table.concat(parts, ",") .. closePad .. "]"
        else
            local keys = {}
            for k in pairs(val) do
                keys[#keys + 1] = tostring(k)
            end
            table.sort(keys)
            if #keys == 0 then
                return "{}"
            end
            local parts = {}
            local pad = indent and ("\n" .. string.rep(" ", (depth + 1) * indent)) or ""
            local closePad = indent and ("\n" .. string.rep(" ", depth * indent)) or ""
            local sep = indent and ": " or ":"
            for i = 1, #keys do
                local k = keys[i]
                local v = val[k]
                if v == nil then
                    v = val[tonumber(k)]
                end
                parts[i] = pad .. escapeJsonString(k) .. sep .. encodeValue(v, indent, depth + 1)
            end
            return "{" .. table.concat(parts, ",") .. closePad .. "}"
        end
    end
    return "null"
end

--- Encode a Lua value into JSON text.
---@param val any
---@param indent integer?
---@return string
function M.encode(val, indent)
    return encodeValue(val, indent, 0)
end

return M
