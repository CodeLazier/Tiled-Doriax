-- Pure Lua 5.5 Tiled TMX (XML) map parser.
-- Supports .tmx maps, embedded and external .tsx tilesets, image collection tilesets,
-- external .tx object templates, infinite chunked maps, CSV / Base64 (uncompressed, zlib, gzip)
-- / legacy XML tile data, tile collision shapes, tile animations, and custom properties.

local xml = require("tiled.xml")
local base64 = require("tiled.base64")
local inflate = require("tiled.inflate")
local imageSize = require("tiled.image_size")

local M = {}

--- Normalize path separators to forward slashes and resolve '.' / '..' segments.
---@param p string
---@return string
function M.normalizePath(p)
    local s = (p or ""):gsub("\\", "/")
    local prefix = ""
    if s:match("^%a:/") then
        prefix = s:sub(1, 3)
        s = s:sub(4)
    elseif s:sub(1, 1) == "/" then
        prefix = "/"
        s = s:sub(2)
    end
    local parts = {}
    for seg in s:gmatch("[^/]+") do
        if seg == ".." then
            if #parts > 0 and parts[#parts] ~= ".." then
                parts[#parts] = nil
            elseif prefix == "" then
                parts[#parts + 1] = ".."
            end
        elseif seg ~= "." then
            parts[#parts + 1] = seg
        end
    end
    return prefix .. table.concat(parts, "/")
end

function M.dirname(p)
    local s = M.normalizePath(p)
    local dir = s:match("^(.*)/[^/]+$")
    return dir or "."
end

function M.basename(p)
    local s = M.normalizePath(p)
    return s:match("([^/]+)$") or s
end

function M.stem(p)
    local name = M.basename(p)
    return (name:gsub("%.[^%.]+$", ""))
end

function M.extension(p)
    local name = M.basename(p)
    local ext = name:match("(%.[^%.]+)$")
    return ext and ext:lower() or ""
end

function M.isAbsolute(p)
    return (p:match("^%a:[/\\]") ~= nil) or (p:sub(1, 1) == "/")
end

function M.joinPath(a, b)
    if not b or b == "" then return M.normalizePath(a or "") end
    if M.isAbsolute(b) then return M.normalizePath(b) end
    if not a or a == "" or a == "." then return M.normalizePath(b) end
    return M.normalizePath(a .. "/" .. b)
end

local function readFile(filepath)
    local f, err = io.open(filepath, "rb")
    if not f then
        error("Cannot read file '" .. tostring(filepath) .. "': " .. tostring(err))
    end
    local content = f:read("*a")
    f:close()
    return content
end

local function toNum(v, default)
    if v == nil then return default end
    local n = tonumber(v)
    return n ~= nil and n or default
end

local function toBool(v, default)
    if v == nil then return default end
    if type(v) == "boolean" then return v end
    if type(v) == "number" then return v ~= 0 end
    local s = tostring(v):lower()
    if s == "true" or s == "1" then return true end
    if s == "false" or s == "0" then return false end
    return default
end

--- Decode raw little-endian uint32 tile GIDs from a binary byte string.
local function bytesToGids(rawBytes)
    local gids = {}
    local n = #rawBytes // 4
    for i = 1, n do
        local o = (i - 1) * 4 + 1
        local b1, b2, b3, b4 = rawBytes:byte(o, o + 3)
        gids[i] = b1 | (b2 << 8) | (b3 << 16) | (b4 << 24)
    end
    return gids
end

local function decodeTileData(rawData, encoding, compression, warnings)
    if type(rawData) ~= "string" then
        return {}
    end

    encoding = encoding or "csv"
    if encoding == "csv" then
        local gids = {}
        local idx = 0
        for numStr in rawData:gmatch("%d+") do
            idx = idx + 1
            gids[idx] = tonumber(numStr) or 0
        end
        return gids
    elseif encoding == "base64" then
        local decoded = base64.decode(rawData)
        if not compression or compression == "" then
            return bytesToGids(decoded)
        elseif compression == "zlib" then
            return bytesToGids(inflate.inflateZlib(decoded))
        elseif compression == "gzip" then
            return bytesToGids(inflate.inflateGzip(decoded))
        elseif compression == "zstd" then
            error("Unsupported tile layer compression 'zstd' (Base64 + zstd is not supported). "
                .. "Re-save the TMX map in Tiled using Base64 (zlib), Base64 (gzip), Base64 (uncompressed), or CSV.")
        else
            error("Unsupported tile layer compression: '" .. tostring(compression) .. "'")
        end
    else
        if warnings then
            warnings[#warnings + 1] = "Unknown tile layer encoding '" .. tostring(encoding) .. "', skipping layer data."
        end
        return {}
    end
end

local function parseXmlProperties(node)
    local props = {}
    for i = 1, #node.children do
        local child = node.children[i]
        if child.tag == "properties" then
            for j = 1, #child.children do
                local p = child.children[j]
                if p.tag == "property" and p.attrs.name then
                    local ptype = p.attrs.type or "string"
                    local val = p.attrs.value
                    if val == nil then
                        val = p.text
                    end
                    if ptype == "int" or ptype == "float" or ptype == "object" then
                        val = tonumber(val) or 0
                    elseif ptype == "bool" then
                        val = toBool(val, false)
                    end
                    props[p.attrs.name] = val
                end
            end
        end
    end
    return props
end

local function parsePointsString(str)
    local pts = {}
    if not str then return pts end
    for pair in str:gmatch("[^%s]+") do
        local xs, ys = pair:match("^([^,]+),([^,]+)$")
        if xs and ys then
            pts[#pts + 1] = { tonumber(xs) or 0, tonumber(ys) or 0 }
        end
    end
    return pts
end

local function resolveImageAttr(baseDir, attrs, warnings, contextLabel)
    local src = attrs and attrs.source
    if not src or src == "" then
        if warnings then
            warnings[#warnings + 1] = "Missing image source in " .. contextLabel .. "."
        end
        return nil, 0, 0
    end
    local imgPath = M.joinPath(baseDir, src)
    local w = toNum(attrs.width, 0)
    local h = toNum(attrs.height, 0)
    if w <= 0 or h <= 0 then
        local iw, ih = imageSize.getSize(imgPath)
        if iw and ih then
            w, h = iw, ih
        end
    end
    return imgPath, w, h
end

local parseXmlObject

local function mergeTemplate(obj, templatePath, baseDir, cache, warnings)
    local fullPath = M.joinPath(baseDir, templatePath)
    local ext = M.extension(fullPath)
    if ext ~= ".tx" and ext ~= ".xml" then
        error("Unsupported external object template format '" .. ext .. "' in '" .. fullPath .. "'. Only XML (.tx) templates are supported.")
    end

    if cache.activeTemplates[fullPath] then
        error("Circular template reference detected involving '" .. fullPath .. "'.")
    end

    local tpl = cache.templates[fullPath]
    if not tpl then
        local content = readFile(fullPath)
        local tplDir = M.dirname(fullPath)
        local root = xml.parse(content)
        local tsNode, objNode
        for i = 1, #root.children do
            local c = root.children[i]
            if c.tag == "tileset" then tsNode = c
            elseif c.tag == "object" then objNode = c end
        end
        tpl = {
            tilesetNode = tsNode,
            objectNode = objNode,
            baseDir = tplDir,
        }
        cache.templates[fullPath] = tpl
    end

    if not tpl.objectNode then
        return obj
    end

    cache.activeTemplates[fullPath] = true
    local ok, baseObj = pcall(parseXmlObject, tpl.objectNode, tpl.baseDir, cache, warnings)
    cache.activeTemplates[fullPath] = nil
    if not ok then
        error(baseObj)
    end
    baseObj.templateTilesetNode = tpl.tilesetNode
    baseObj.templateBaseDir = tpl.baseDir

    -- Overlay instance attributes onto template defaults.
    local mergedVisible = baseObj.visible
    if obj.hasVisible then
        mergedVisible = obj.visible
    end
    local merged = {
        id = obj.id or baseObj.id,
        name = (obj.name and obj.name ~= "") and obj.name or baseObj.name,
        type = (obj.type and obj.type ~= "") and obj.type or baseObj.type,
        x = obj.x ~= nil and obj.x or baseObj.x,
        y = obj.y ~= nil and obj.y or baseObj.y,
        width = (obj.hasWidth and obj.width) or baseObj.width,
        height = (obj.hasHeight and obj.height) or baseObj.height,
        rotation = (obj.hasRotation and obj.rotation) or baseObj.rotation,
        gid = obj.gid or baseObj.gid,
        visible = mergedVisible,
        shape = (obj.hasExplicitShape and obj.shape) or baseObj.shape,
        points = (#obj.points > 0) and obj.points or baseObj.points,
        text = obj.text or baseObj.text,
        textStyle = obj.textStyle or baseObj.textStyle,
        properties = {},
        templateTilesetNode = baseObj.templateTilesetNode,
        templateBaseDir = baseObj.templateBaseDir,
    }
    for k, v in pairs(baseObj.properties or {}) do
        merged.properties[k] = v
    end
    for k, v in pairs(obj.properties or {}) do
        merged.properties[k] = v
    end
    return merged
end

parseXmlObject = function(node, baseDir, cache, warnings)
    local a = node.attrs
    local obj = {
        id = toNum(a.id, 0),
        name = a.name or "",
        type = a.type or a.class or "",
        x = toNum(a.x, 0),
        y = toNum(a.y, 0),
        width = toNum(a.width, 0),
        height = toNum(a.height, 0),
        hasWidth = a.width ~= nil,
        hasHeight = a.height ~= nil,
        rotation = toNum(a.rotation, 0),
        hasRotation = a.rotation ~= nil,
        gid = a.gid and toNum(a.gid, nil) or nil,
        visible = toBool(a.visible, true),
        hasVisible = a.visible ~= nil,
        shape = "rectangle",
        hasExplicitShape = false,
        points = {},
        text = nil,
        textStyle = nil,
        properties = parseXmlProperties(node),
    }

    for i = 1, #node.children do
        local c = node.children[i]
        if c.tag == "ellipse" then
            obj.shape = "ellipse"
            obj.hasExplicitShape = true
        elseif c.tag == "capsule" then
            obj.shape = "capsule"
            obj.hasExplicitShape = true
        elseif c.tag == "point" then
            obj.shape = "point"
            obj.hasExplicitShape = true
        elseif c.tag == "polygon" then
            obj.shape = "polygon"
            obj.hasExplicitShape = true
            obj.points = parsePointsString(c.attrs.points)
        elseif c.tag == "polyline" then
            obj.shape = "polyline"
            obj.hasExplicitShape = true
            obj.points = parsePointsString(c.attrs.points)
        elseif c.tag == "text" then
            obj.shape = "text"
            obj.hasExplicitShape = true
            obj.text = c.text or ""
            obj.textStyle = {
                pixelsize = toNum(c.attrs.pixelsize, 16),
                color = c.attrs.color or "#000000",
                halign = c.attrs.halign or "left",
                wrap = toBool(c.attrs.wrap, false),
            }
        end
    end

    if a.template and a.template ~= "" then
        obj = mergeTemplate(obj, a.template, baseDir, cache, warnings)
    end
    return obj
end

local function parseXmlTilesetNode(node, baseDir, firstgid, cache, warnings)
    if node.attrs.source and node.attrs.source ~= "" then
        local extPath = M.joinPath(baseDir, node.attrs.source)
        local ext = M.extension(extPath)
        if ext ~= ".tsx" and ext ~= ".xml" then
            error("Unsupported external tileset format '" .. ext .. "' in '" .. extPath .. "'. Only XML (.tsx) tilesets are supported.")
        end
        local gidKey = tostring(firstgid or 1) .. "|" .. extPath
        if cache.tilesets[gidKey] then
            return cache.tilesets[gidKey]
        end
        local tsDir = M.dirname(extPath)
        local content = readFile(extPath)
        local tsRoot = xml.parse(content)
        local parsed = parseXmlTilesetNode(tsRoot, tsDir, firstgid, cache, warnings)
        cache.tilesets[gidKey] = parsed
        return parsed
    end

    local a = node.attrs
    local ts = {
        firstgid = firstgid or toNum(a.firstgid, 1),
        name = a.name or "tileset",
        tilewidth = toNum(a.tilewidth, 0),
        tileheight = toNum(a.tileheight, 0),
        spacing = toNum(a.spacing, 0),
        margin = toNum(a.margin, 0),
        tilecount = toNum(a.tilecount, 0),
        columns = toNum(a.columns, 0),
        tileoffset = { x = 0, y = 0 },
        image = nil,
        imagewidth = 0,
        imageheight = 0,
        transparentcolor = nil,
        properties = parseXmlProperties(node),
        tiles = {}, -- keyed by 0-based local tile id
        isCollection = false,
    }

    for i = 1, #node.children do
        local c = node.children[i]
        if c.tag == "image" then
            ts.image, ts.imagewidth, ts.imageheight = resolveImageAttr(baseDir, c.attrs, warnings, "tileset '" .. ts.name .. "'")
            ts.transparentcolor = c.attrs.trans
        elseif c.tag == "tileoffset" then
            ts.tileoffset = { x = toNum(c.attrs.x, 0), y = toNum(c.attrs.y, 0) }
        elseif c.tag == "tile" then
            local tid = toNum(c.attrs.id, 0)
            local tileInfo = {
                id = tid,
                type = c.attrs.type or c.attrs.class or "",
                properties = parseXmlProperties(c),
                image = nil,
                imagewidth = 0,
                imageheight = 0,
                x = toNum(c.attrs.x, 0),
                y = toNum(c.attrs.y, 0),
                width = toNum(c.attrs.width, 0),
                height = toNum(c.attrs.height, 0),
                collisions = {},
                animation = {},
            }
            for j = 1, #c.children do
                local sub = c.children[j]
                if sub.tag == "image" then
                    ts.isCollection = true
                    tileInfo.image, tileInfo.imagewidth, tileInfo.imageheight =
                        resolveImageAttr(baseDir, sub.attrs, warnings, "tile " .. tid .. " in tileset '" .. ts.name .. "'")
                    if tileInfo.width == 0 then tileInfo.width = tileInfo.imagewidth end
                    if tileInfo.height == 0 then tileInfo.height = tileInfo.imageheight end
                elseif sub.tag == "objectgroup" then
                    for k = 1, #sub.children do
                        if sub.children[k].tag == "object" then
                            tileInfo.collisions[#tileInfo.collisions + 1] = parseXmlObject(sub.children[k], baseDir, cache, warnings)
                        end
                    end
                elseif sub.tag == "animation" then
                    for k = 1, #sub.children do
                        local fr = sub.children[k]
                        if fr.tag == "frame" then
                            tileInfo.animation[#tileInfo.animation + 1] = {
                                tileid = toNum(fr.attrs.tileid, 0),
                                duration = toNum(fr.attrs.duration, 100),
                            }
                        end
                    end
                end
            end
            ts.tiles[tid] = tileInfo
        end
    end

    if not ts.isCollection and ts.image and ts.tilewidth > 0 and ts.tileheight > 0 then
        if ts.columns == 0 and ts.imagewidth > 0 then
            ts.columns = math.max(1, math.floor((ts.imagewidth - 2 * ts.margin + ts.spacing) / (ts.tilewidth + ts.spacing)))
        end
        if ts.tilecount == 0 and ts.imageheight > 0 and ts.columns > 0 then
            local rows = math.max(1, math.floor((ts.imageheight - 2 * ts.margin + ts.spacing) / (ts.tileheight + ts.spacing)))
            ts.tilecount = ts.columns * rows
        end
    end

    return ts
end

local function parseXmlLayer(node, baseDir, cache, warnings)
    local a = node.attrs
    local layer = {
        id = toNum(a.id, 0),
        name = a.name or node.tag,
        type = "tilelayer",
        visible = toBool(a.visible, true),
        opacity = toNum(a.opacity, 1.0),
        tintcolor = a.tintcolor,
        offsetx = toNum(a.offsetx, 0),
        offsety = toNum(a.offsety, 0),
        parallaxx = toNum(a.parallaxx, 1.0),
        parallaxy = toNum(a.parallaxy, 1.0),
        properties = parseXmlProperties(node),
    }

    if node.tag == "layer" then
        layer.type = "tilelayer"
        layer.width = toNum(a.width, 0)
        layer.height = toNum(a.height, 0)
        layer.chunks = nil
        layer.data = {}
        for i = 1, #node.children do
            local c = node.children[i]
            if c.tag == "data" then
                local enc = c.attrs.encoding
                local comp = c.attrs.compression
                local hasChunks = false
                local hasXmlTiles = false
                for j = 1, #c.children do
                    if c.children[j].tag == "chunk" then hasChunks = true; break end
                    if c.children[j].tag == "tile" then hasXmlTiles = true; break end
                end

                if hasChunks then
                    layer.chunks = {}
                    for j = 1, #c.children do
                        local ch = c.children[j]
                        if ch.tag == "chunk" then
                            local chGids
                            if enc then
                                chGids = decodeTileData(ch.text, enc, comp, warnings)
                            else
                                chGids = {}
                                for k = 1, #ch.children do
                                    if ch.children[k].tag == "tile" then
                                        chGids[#chGids + 1] = toNum(ch.children[k].attrs.gid, 0)
                                    end
                                end
                            end
                            layer.chunks[#layer.chunks + 1] = {
                                x = toNum(ch.attrs.x, 0),
                                y = toNum(ch.attrs.y, 0),
                                width = toNum(ch.attrs.width, 0),
                                height = toNum(ch.attrs.height, 0),
                                data = chGids,
                            }
                        end
                    end
                elseif hasXmlTiles then
                    local gids = {}
                    for j = 1, #c.children do
                        if c.children[j].tag == "tile" then
                            gids[#gids + 1] = toNum(c.children[j].attrs.gid, 0)
                        end
                    end
                    layer.data = gids
                else
                    layer.data = decodeTileData(c.text, enc or "csv", comp, warnings)
                end
            end
        end
    elseif node.tag == "objectgroup" then
        layer.type = "objectgroup"
        layer.draworder = a.draworder or "topdown"
        layer.objects = {}
        for i = 1, #node.children do
            if node.children[i].tag == "object" then
                layer.objects[#layer.objects + 1] = parseXmlObject(node.children[i], baseDir, cache, warnings)
            end
        end
    elseif node.tag == "imagelayer" then
        layer.type = "imagelayer"
        layer.repeatx = toBool(a.repeatx, false)
        layer.repeaty = toBool(a.repeaty, false)
        for i = 1, #node.children do
            local c = node.children[i]
            if c.tag == "image" then
                layer.image, layer.imagewidth, layer.imageheight =
                    resolveImageAttr(baseDir, c.attrs, warnings, "image layer '" .. layer.name .. "'")
            end
        end
    elseif node.tag == "group" then
        layer.type = "group"
        layer.layers = {}
        for i = 1, #node.children do
            local c = node.children[i]
            if c.tag == "layer" or c.tag == "objectgroup" or c.tag == "imagelayer" or c.tag == "group" then
                layer.layers[#layer.layers + 1] = parseXmlLayer(c, baseDir, cache, warnings)
            end
        end
    end

    return layer
end

--- Parse a Tiled TMX (.tmx) file into a unified intermediate representation.
---@param filepath string
---@return table map, string[] warnings
function M.parseFile(filepath)
    local normPath = M.normalizePath(filepath)
    local ext = M.extension(normPath)
    if ext ~= ".tmx" then
        error("Unsupported map format '" .. ext .. "' for '" .. normPath .. "'. Only Tiled TMX (.tmx) maps are supported.")
    end

    local baseDir = M.dirname(normPath)
    local content = readFile(normPath)
    local warnings = {}
    local cache = { templates = {}, activeTemplates = {}, tilesets = {} }

    local root = xml.parse(content)
    if not root or root.tag ~= "map" then
        error("Invalid TMX file: root <map> element not found in '" .. normPath .. "'")
    end

    local a = root.attrs
    local map = {
        sourcePath = normPath,
        format = "tmx",
        version = a.version or "",
        tiledversion = a.tiledversion or "",
        orientation = a.orientation or "orthogonal",
        renderorder = a.renderorder or "right-down",
        width = toNum(a.width, 0),
        height = toNum(a.height, 0),
        tilewidth = toNum(a.tilewidth, 32),
        tileheight = toNum(a.tileheight, 32),
        staggeraxis = a.staggeraxis or "y",
        staggerindex = a.staggerindex or "odd",
        infinite = toBool(a.infinite, false),
        backgroundcolor = a.backgroundcolor,
        properties = parseXmlProperties(root),
        tilesets = {},
        layers = {},
    }

    if map.orientation == "hexagonal" then
        error("Unsupported Tiled map orientation 'hexagonal'. Only 'orthogonal', 'isometric', and 'staggered' maps are supported.")
    end

    for i = 1, #root.children do
        local c = root.children[i]
        if c.tag == "tileset" then
            map.tilesets[#map.tilesets + 1] = parseXmlTilesetNode(c, baseDir, toNum(c.attrs.firstgid, 1), cache, warnings)
        elseif c.tag == "layer" or c.tag == "objectgroup" or c.tag == "imagelayer" or c.tag == "group" then
            map.layers[#map.layers + 1] = parseXmlLayer(c, baseDir, cache, warnings)
        end
    end

    -- Sort tilesets descending by firstgid for O(k) lookup during GID resolution.
    table.sort(map.tilesets, function(x, y)
        return (x.firstgid or 1) > (y.firstgid or 1)
    end)

    -- Resolve any template-referenced tilesets embedded inside objects.
    local function attachTemplateTilesets(layers)
        for i = 1, #layers do
            local l = layers[i]
            if l.type == "group" then
                attachTemplateTilesets(l.layers or {})
            elseif l.type == "objectgroup" then
                for j = 1, #(l.objects or {}) do
                    local o = l.objects[j]
                    if o.templateTilesetNode and not o.resolvedTemplateTileset then
                        o.resolvedTemplateTileset = parseXmlTilesetNode(o.templateTilesetNode, o.templateBaseDir, toNum(o.templateTilesetNode.attrs.firstgid, 1), cache, warnings)
                    end
                end
            end
        end
    end
    attachTemplateTilesets(map.layers)

    return map, warnings
end

--- Resolve a clean GID (flags already masked out) into tileset, localId, source rect, and tile metadata.
---@param map table
---@param gid integer
---@param overrideTileset table?
---@return table?
function M.resolveTile(map, gid, overrideTileset)
    if not gid or gid <= 0 then
        return nil
    end

    local ts = overrideTileset
    if not ts then
        for i = 1, #map.tilesets do
            if gid >= map.tilesets[i].firstgid then
                ts = map.tilesets[i]
                break
            end
        end
    end
    if not ts then
        return nil
    end

    local localId = gid - (ts.firstgid or 1)
    local tileInfo = ts.tiles and ts.tiles[localId] or nil

    if ts.isCollection then
        if not tileInfo or not tileInfo.image then
            return nil
        end
        local w = (tileInfo.width and tileInfo.width > 0) and tileInfo.width or tileInfo.imagewidth
        local h = (tileInfo.height and tileInfo.height > 0) and tileInfo.height or tileInfo.imageheight
        return {
            tileset = ts,
            localId = localId,
            image = tileInfo.image,
            imagewidth = tileInfo.imagewidth,
            imageheight = tileInfo.imageheight,
            rect = { tileInfo.x or 0, tileInfo.y or 0, w, h },
            tilewidth = w,
            tileheight = h,
            tileoffset = ts.tileoffset or { x = 0, y = 0 },
            tileInfo = tileInfo,
            name = (tileInfo.type ~= "" and tileInfo.type) or (ts.name .. "_" .. tostring(localId)),
        }
    end

    if not ts.image or ts.tilewidth <= 0 or ts.tileheight <= 0 then
        return nil
    end
    local cols = ts.columns > 0 and ts.columns or 1
    local col = localId % cols
    local row = localId // cols
    local rx = ts.margin + col * (ts.tilewidth + ts.spacing)
    local ry = ts.margin + row * (ts.tileheight + ts.spacing)

    return {
        tileset = ts,
        localId = localId,
        image = ts.image,
        imagewidth = ts.imagewidth,
        imageheight = ts.imageheight,
        rect = { rx, ry, ts.tilewidth, ts.tileheight },
        tilewidth = ts.tilewidth,
        tileheight = ts.tileheight,
        tileoffset = ts.tileoffset or { x = 0, y = 0 },
        tileInfo = tileInfo,
        name = (tileInfo and tileInfo.type ~= "" and tileInfo.type) or (ts.name .. "_" .. tostring(localId)),
    }
end

return M
