-- Pure Lua 5.5 lightweight XML DOM parser tailored for Tiled TMX / TSX / TX files.

local M = {}

local ENTITIES = {
    amp = "&",
    lt = "<",
    gt = ">",
    quot = '"',
    apos = "'",
}

local function unescape(str)
    if not str or not str:find("&", 1, true) then
        return str
    end
    return (str:gsub("&(#?[%w]+);", function(entity)
        if entity:sub(1, 1) == "#" then
            local code
            if entity:sub(2, 2):lower() == "x" then
                code = tonumber(entity:sub(3), 16)
            else
                code = tonumber(entity:sub(2), 10)
            end
            if code and code >= 0 and code <= 0x10FFFF and not (code >= 0xD800 and code <= 0xDFFF) then
                return utf8.char(code)
            end
            return "&" .. entity .. ";"
        end
        return ENTITIES[entity] or ("&" .. entity .. ";")
    end))
end

local function parseAttributes(attrText)
    local attrs = {}
    if not attrText or attrText == "" then
        return attrs
    end
    for name, quote, value in attrText:gmatch("([%w_:%-%.]+)%s*=%s*([\"'])(.-)%2") do
        attrs[name] = unescape(value)
    end
    return attrs
end

--- Parse XML text into a tree of nodes: { tag = string, attrs = table, children = table, text = string }.
---@param xmlText string
---@return table
function M.parse(xmlText)
    -- Strip UTF-8 BOM if present.
    if xmlText:sub(1, 3) == "\239\187\191" then
        xmlText = xmlText:sub(4)
    end

    local root = { tag = "__root__", attrs = {}, children = {}, text = "" }
    local stack = { root }
    local pos = 1
    local len = #xmlText

    while pos <= len do
        local lt = xmlText:find("<", pos, true)
        if not lt then
            local tail = xmlText:sub(pos)
            if tail:find("%S") then
                local top = stack[#stack]
                top.text = top.text .. unescape(tail)
            end
            break
        end

        if lt > pos then
            local chunk = xmlText:sub(pos, lt - 1)
            if chunk:find("%S") then
                local top = stack[#stack]
                top.text = top.text .. unescape(chunk)
            end
        end

        local nextTwo = xmlText:sub(lt, lt + 1)
        if xmlText:sub(lt, lt + 3) == "<!--" then
            local closeComment = xmlText:find("-->", lt + 4, true)
            if not closeComment then
                error("Unclosed XML comment")
            end
            pos = closeComment + 3
        elseif xmlText:sub(lt, lt + 8) == "<![CDATA[" then
            local closeCdata = xmlText:find("]]>", lt + 9, true)
            if not closeCdata then
                error("Unclosed CDATA section")
            end
            local top = stack[#stack]
            top.text = top.text .. xmlText:sub(lt + 9, closeCdata - 1)
            pos = closeCdata + 3
        elseif nextTwo == "<?" then
            local closePi = xmlText:find("?>", lt + 2, true)
            if not closePi then
                error("Unclosed XML processing instruction")
            end
            pos = closePi + 2
        elseif nextTwo == "<!" then
            -- DOCTYPE or other declaration.
            local closeDecl = xmlText:find(">", lt + 2, true)
            if not closeDecl then
                error("Unclosed XML declaration")
            end
            pos = closeDecl + 1
        elseif nextTwo == "</" then
            local gt = xmlText:find(">", lt + 2, true)
            if not gt then
                error("Unclosed XML closing tag")
            end
            local closeTag = xmlText:sub(lt + 2, gt - 1):match("^%s*([%w_:%-%.]+)%s*$")
            local top = stack[#stack]
            if #stack <= 1 or top.tag ~= closeTag then
                error("Mismatched XML closing tag </" .. tostring(closeTag) .. "> (expected </" .. tostring(top.tag) .. ">)")
            end
            stack[#stack] = nil
            pos = gt + 1
        else
            -- Opening or self-closing tag. Scan past quoted attributes to locate '>'.
            local i = lt + 1
            local inQuote = nil
            local gt = nil
            while i <= len do
                local ch = xmlText:sub(i, i)
                if inQuote then
                    if ch == inQuote then
                        inQuote = nil
                    end
                else
                    if ch == '"' or ch == "'" then
                        inQuote = ch
                    elseif ch == ">" then
                        gt = i
                        break
                    end
                end
                i = i + 1
            end
            if not gt then
                error("Unclosed XML opening tag")
            end

            local inside = xmlText:sub(lt + 1, gt - 1)
            local selfClosing = false
            local trimmedSelf = inside:match("^(.-)/%s*$")
            if trimmedSelf then
                selfClosing = true
                inside = trimmedSelf
            end

            local tag, rest = inside:match("^%s*([%w_:%-%.]+)(.*)$")
            if not tag then
                error("Malformed XML tag: <" .. inside .. ">")
            end

            local node = {
                tag = tag,
                attrs = parseAttributes(rest),
                children = {},
                text = "",
            }
            local parent = stack[#stack]
            parent.children[#parent.children + 1] = node
            if not selfClosing then
                stack[#stack + 1] = node
            end
            pos = gt + 1
        end
    end

    if #stack ~= 1 then
        error("Unclosed XML element <" .. tostring(stack[#stack].tag) .. ">")
    end

    return root.children[1]
end

return M
