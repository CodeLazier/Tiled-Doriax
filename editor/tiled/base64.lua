-- Pure Lua 5.5 Base64 decoder for Tiled TMX layer data.

local M = {}

local B64_CHARS = "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789+/"
local DECODE_MAP = {}
for i = 1, #B64_CHARS do
    DECODE_MAP[B64_CHARS:byte(i)] = i - 1
end

--- Decode a Base64 string (ignoring whitespace) into raw binary bytes.
---@param input string
---@return string
function M.decode(input)
    local out = {}
    local n = 0
    local buf = 0
    local bits = 0

    for i = 1, #input do
        local b = input:byte(i)
        if b == 61 then -- '=' padding
            break
        end
        local v = DECODE_MAP[b]
        if v ~= nil then
            buf = (buf << 6) | v
            bits = bits + 6
            if bits >= 8 then
                bits = bits - 8
                n = n + 1
                out[n] = string.char((buf >> bits) & 0xFF)
            end
        end
    end

    return table.concat(out)
end

return M
