-- Doriax-compatible YAML serializer matching editor/Stream.cpp output conventions.
-- Supports deterministic key ordering via ordered maps, flow arrays (for vectors/rects/quaternions),
-- and safe YAML string quoting for yaml-cpp.

local M = {}

local FLOW_MT = { __name = "yaml_flow" }
local OMAP_MT = { __name = "yaml_omap" }
local SEQ_MT  = { __name = "yaml_seq" }

--- Mark a Lua array to emit in YAML flow style: [a, b, c].
function M.flow(arr)
    return setmetatable(arr, FLOW_MT)
end

--- Mark a Lua array to emit in YAML block sequence style (even when empty: []).
function M.seq(arr)
    return setmetatable(arr or {}, SEQ_MT)
end

--- Create an ordered map: entries are { key, value } pairs to keep deterministic readable YAML.
function M.omap(entries)
    return setmetatable(entries or {}, OMAP_MT)
end

local RESERVED_WORDS = {
    ["true"] = true, ["false"] = true, ["null"] = true, ["~"] = true,
    ["yes"] = true, ["no"] = true, ["on"] = true, ["off"] = true,
    ["y"] = true, ["n"] = true,
    ["True"] = true, ["False"] = true, ["Null"] = true,
    ["TRUE"] = true, ["FALSE"] = true, ["NULL"] = true,
    ["YES"] = true, ["NO"] = true, ["ON"] = true, ["OFF"] = true,
}

local function needsQuotes(s)
    if s == "" then
        return true
    end
    if RESERVED_WORDS[s] then
        return true
    end
    if s:match("^%s") or s:match("%s$") then
        return true
    end
    if tonumber(s) ~= nil then
        return true
    end
    if s:find("[:#%[%]{},&*!|>'\"%%@`?\r\n\t\\]") then
        return true
    end
    local first = s:sub(1, 1)
    if first == "-" or first == "?" or first == ":" then
        return true
    end
    return false
end

local function formatString(s)
    if not needsQuotes(s) then
        return s
    end
    local escaped = s:gsub("\\", "\\\\")
        :gsub('"', '\\"')
        :gsub("\n", "\\n")
        :gsub("\r", "\\r")
        :gsub("\t", "\\t")
    return '"' .. escaped .. '"'
end

local function formatNumber(n)
    if n ~= n or n == math.huge or n == -math.huge then
        return "0"
    end
    if math.type(n) == "integer" then
        return tostring(n)
    end
    -- Avoid "-0".
    if n == 0 then
        return "0"
    end
    if math.floor(n) == n and math.abs(n) < 1e15 then
        return string.format("%.0f", n)
    end
    return string.format("%.7g", n)
end

local function formatScalar(v)
    local t = type(v)
    if v == nil then
        return "null"
    elseif t == "boolean" then
        return v and "true" or "false"
    elseif t == "number" then
        return formatNumber(v)
    elseif t == "string" then
        return formatString(v)
    end
    error("Cannot format scalar of type " .. t)
end

local function formatFlow(arr)
    local parts = {}
    for i = 1, #arr do
        local item = arr[i]
        if type(item) == "table" and getmetatable(item) == FLOW_MT then
            parts[i] = formatFlow(item)
        else
            parts[i] = formatScalar(item)
        end
    end
    return "[" .. table.concat(parts, ", ") .. "]"
end

local function isBlockContainer(v)
    if type(v) ~= "table" then
        return false
    end
    local mt = getmetatable(v)
    return mt ~= FLOW_MT
end

local function isEmptyContainer(v)
    if type(v) ~= "table" then
        return false
    end
    local mt = getmetatable(v)
    if mt == OMAP_MT or mt == SEQ_MT then
        return #v == 0
    end
    return next(v) == nil
end

local emitNode

local function emitOmapEntries(lines, entries, indent, startIdx)
    local prefix = string.rep(" ", indent)
    for i = startIdx or 1, #entries do
        local pair = entries[i]
        local k = formatString(tostring(pair[1]))
        local v = pair[2]
        if v ~= nil then
            if type(v) == "table" and getmetatable(v) == FLOW_MT then
                lines[#lines + 1] = prefix .. k .. ": " .. formatFlow(v)
            elseif isBlockContainer(v) then
                if isEmptyContainer(v) then
                    local emptyTok = (getmetatable(v) == SEQ_MT) and "[]" or "{}"
                    lines[#lines + 1] = prefix .. k .. ": " .. emptyTok
                else
                    lines[#lines + 1] = prefix .. k .. ":"
                    emitNode(lines, v, indent + 2)
                end
            else
                lines[#lines + 1] = prefix .. k .. ": " .. formatScalar(v)
            end
        end
    end
end

local function emitSequence(lines, arr, indent)
    local prefix = string.rep(" ", indent)
    for i = 1, #arr do
        local item = arr[i]
        if type(item) == "table" and getmetatable(item) == FLOW_MT then
            lines[#lines + 1] = prefix .. "- " .. formatFlow(item)
        elseif type(item) == "table" and getmetatable(item) == OMAP_MT and #item > 0 then
            -- Put the first key on the same line as '-' for clean yaml-cpp style.
            local first = item[1]
            local k = formatString(tostring(first[1]))
            local v = first[2]
            if type(v) == "table" and getmetatable(v) == FLOW_MT then
                lines[#lines + 1] = prefix .. "- " .. k .. ": " .. formatFlow(v)
            elseif isBlockContainer(v) then
                if isEmptyContainer(v) then
                    local emptyTok = (getmetatable(v) == SEQ_MT) and "[]" or "{}"
                    lines[#lines + 1] = prefix .. "- " .. k .. ": " .. emptyTok
                else
                    lines[#lines + 1] = prefix .. "- " .. k .. ":"
                    emitNode(lines, v, indent + 4)
                end
            else
                lines[#lines + 1] = prefix .. "- " .. k .. ": " .. formatScalar(v)
            end
            if #item > 1 then
                emitOmapEntries(lines, item, indent + 2, 2)
            end
        elseif isBlockContainer(item) then
            if isEmptyContainer(item) then
                local emptyTok = (getmetatable(item) == SEQ_MT) and "[]" or "{}"
                lines[#lines + 1] = prefix .. "- " .. emptyTok
            else
                lines[#lines + 1] = prefix .. "-"
                emitNode(lines, item, indent + 2)
            end
        else
            lines[#lines + 1] = prefix .. "- " .. formatScalar(item)
        end
    end
end

emitNode = function(lines, val, indent)
    local mt = getmetatable(val)
    if mt == OMAP_MT then
        emitOmapEntries(lines, val, indent)
    elseif mt == SEQ_MT then
        emitSequence(lines, val, indent)
    elseif mt == FLOW_MT then
        lines[#lines + 1] = string.rep(" ", indent) .. formatFlow(val)
    elseif type(val) == "table" then
        -- Fallback for plain tables: treat as sorted map.
        local keys = {}
        for k in pairs(val) do
            keys[#keys + 1] = k
        end
        table.sort(keys, function(a, b) return tostring(a) < tostring(b) end)
        local entries = {}
        for i = 1, #keys do
            entries[i] = { keys[i], val[keys[i]] }
        end
        emitOmapEntries(lines, entries, indent)
    else
        lines[#lines + 1] = string.rep(" ", indent) .. formatScalar(val)
    end
end

--- Dump a YAML node tree into a string.
---@param root any
---@return string
function M.dump(root)
    local lines = {}
    emitNode(lines, root, 0)
    return table.concat(lines, "\n") .. "\n"
end

return M
