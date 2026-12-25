-- Coordinate projections, Tiled GID flag decoding, color parsing,
-- and polygon triangulation (ear-clipping) for Box2D / Doriax 2D.

local M = {}

-- Tiled GID bit flags (unsigned 32-bit).
M.FLIPPED_H   = 0x80000000
M.FLIPPED_V   = 0x40000000
M.FLIPPED_D   = 0x20000000
M.GID_MASK    = 0x0FFFFFFF

--- Decode a raw 32-bit Tiled GID into clean GID + transform flags.
---@param rawGid integer
---@return integer gid, boolean flipH, boolean flipV, boolean flipD
function M.decodeGid(rawGid)
    local u = rawGid & 0xFFFFFFFF
    local flipH = (u & M.FLIPPED_H) ~= 0
    local flipV = (u & M.FLIPPED_V) ~= 0
    local flipD = (u & M.FLIPPED_D) ~= 0
    local gid = u & M.GID_MASK
    return gid, flipH, flipV, flipD
end

--- Map Tiled's (flipH, flipV, flipD) flags into Doriax 2D (Y-up) scale & Z-rotation degrees.
--- Assumes a centered Sprite quad (pivotPreset = "center").
---@param flipH boolean
---@param flipV boolean
---@param flipD boolean
---@return number scaleX, number scaleY, number rotDegZ
function M.flagsToDoriax2D(flipH, flipV, flipD)
    if not flipD then
        if not flipH and not flipV then
            return 1, 1, 0
        elseif flipH and not flipV then
            return -1, 1, 0
        elseif not flipH and flipV then
            return 1, -1, 0
        else
            return 1, 1, 180
        end
    else
        if not flipH and not flipV then
            return -1, 1, 90
        elseif flipH and not flipV then
            return 1, 1, -90
        elseif not flipH and flipV then
            return 1, 1, 90
        else
            return -1, 1, -90
        end
    end
end

--- Convert a Z-axis angle in degrees into a Doriax Quaternion { w, x, y, z }.
---@param deg number
---@return table
function M.quatFromZDeg(deg)
    if not deg or deg == 0 then
        return { 1, 0, 0, 0 }
    end
    local half = math.rad(deg) * 0.5
    return { math.cos(half), 0, 0, math.sin(half) }
end

--- Parse a Tiled hex color (#RRGGBB or #AARRGGBB) into { r, g, b, a } in [0, 1].
---@param hex string?
---@return number, number, number, number
function M.parseTiledColor(hex)
    if not hex or hex == "" then
        return 1, 1, 1, 1
    end
    local s = hex:gsub("^#", "")
    if #s == 6 then
        local r = (tonumber(s:sub(1, 2), 16) or 255) / 255.0
        local g = (tonumber(s:sub(3, 4), 16) or 255) / 255.0
        local b = (tonumber(s:sub(5, 6), 16) or 255) / 255.0
        return r, g, b, 1.0
    elseif #s == 8 then
        local a = (tonumber(s:sub(1, 2), 16) or 255) / 255.0
        local r = (tonumber(s:sub(3, 4), 16) or 255) / 255.0
        local g = (tonumber(s:sub(5, 6), 16) or 255) / 255.0
        local b = (tonumber(s:sub(7, 8), 16) or 255) / 255.0
        return r, g, b, a
    end
    return 1, 1, 1, 1
end

--- Compute the overall pixel bounding dimensions of a Tiled map (in Tiled Y-down space).
---@param map table
---@return number pixelWidth, number pixelHeight
function M.getMapPixelSize(map)
    local tw = map.tilewidth or 32
    local th = map.tileheight or 32
    local mw = map.width or 0
    local mh = map.height or 0
    local orient = map.orientation or "orthogonal"

    if orient == "isometric" then
        return (mw + mh) * (tw * 0.5), (mw + mh) * (th * 0.5)
    elseif orient == "staggered" then
        if map.staggeraxis == "x" then
            local pw = mw * (tw * 0.5) + tw * 0.5
            local ph = mh * th + (mw > 1 and (th * 0.5) or 0)
            return pw, ph
        else
            local pw = mw * tw + (mh > 1 and (tw * 0.5) or 0)
            local ph = mh * (th * 0.5) + th * 0.5
            return pw, ph
        end
    end

    -- orthogonal (default)
    return mw * tw, mh * th
end

--- Project a tile grid cell (gx, gy) into Tiled Y-down screen pixel top-left (px, py)
--- accounting for tile size > map tile size (bottom-aligned) and tileset tileoffset.
---@param map table
---@param gx integer
---@param gy integer
---@param tileW number
---@param tileH number
---@param offsetX number
---@param offsetY number
---@return number px, number py
function M.tileCellToTiledPixel(map, gx, gy, tileW, tileH, offsetX, offsetY)
    local tw = map.tilewidth or 32
    local th = map.tileheight or 32
    local orient = map.orientation or "orthogonal"
    offsetX = offsetX or 0
    offsetY = offsetY or 0

    if orient == "isometric" then
        local originX = (map.height or 0) * (tw * 0.5)
        local centerX = (gx - gy) * (tw * 0.5) + originX
        local bottomY = (gx + gy + 2) * (th * 0.5)
        local px = centerX - (tileW * 0.5) + offsetX
        local py = bottomY - tileH + offsetY
        return px, py
    elseif orient == "staggered" then
        local oddTarget = (map.staggerindex ~= "even") and 1 or 0
        if map.staggeraxis == "x" then
            local staggered = ((gx & 1) == oddTarget)
            local px = gx * (tw * 0.5) + offsetX
            local bottomY = (gy + 1) * th + (staggered and (th * 0.5) or 0) + offsetY
            return px, bottomY - tileH
        else
            local staggered = ((gy & 1) == oddTarget)
            local px = gx * tw + (staggered and (tw * 0.5) or 0) + offsetX
            local bottomY = (gy + 2) * (th * 0.5) + offsetY
            return px, bottomY - tileH
        end
    end

    -- orthogonal: bottom-aligned to cell bottom edge (gy + 1) * th
    local px = gx * tw + offsetX
    local py = (gy + 1) * th - tileH + offsetY
    return px, py
end

--- Compute signed area of a 2D polygon ({ {x, y}, ... }). Positive = CCW in Y-up space.
function M.signedArea(pts)
    local area = 0
    local n = #pts
    for i = 1, n do
        local a = pts[i]
        local b = pts[(i % n) + 1]
        area = area + (a[1] * b[2] - b[1] * a[2])
    end
    return area * 0.5
end

local function cross(o, a, b)
    return (a[1] - o[1]) * (b[2] - o[2]) - (a[2] - o[2]) * (b[1] - o[1])
end

--- Check whether a simple polygon (assumed CCW) is strictly convex (or non-reflex).
function M.isConvexCCW(pts)
    local n = #pts
    if n < 3 then
        return false
    end
    for i = 1, n do
        local a = pts[i]
        local b = pts[(i % n) + 1]
        local c = pts[((i + 1) % n) + 1]
        if cross(a, b, c) < -1e-6 then
            return false
        end
    end
    return true
end

local function pointInTriangle(p, a, b, c)
    local c1 = cross(a, b, p)
    local c2 = cross(b, c, p)
    local c3 = cross(c, a, p)
    return c1 >= -1e-6 and c2 >= -1e-6 and c3 >= -1e-6
end

--- Clean duplicate consecutive points and ensure CCW winding in Y-up coordinates.
function M.normalizePolygonCCW(pts)
    local cleaned = {}
    for i = 1, #pts do
        local p = pts[i]
        local prev = cleaned[#cleaned]
        if not prev or math.abs(p[1] - prev[1]) > 1e-4 or math.abs(p[2] - prev[2]) > 1e-4 then
            cleaned[#cleaned + 1] = { p[1], p[2] }
        end
    end
    if #cleaned >= 2 then
        local first = cleaned[1]
        local last = cleaned[#cleaned]
        if math.abs(first[1] - last[1]) <= 1e-4 and math.abs(first[2] - last[2]) <= 1e-4 then
            cleaned[#cleaned] = nil
        end
    end
    if #cleaned < 3 then
        return nil
    end
    if M.signedArea(cleaned) < 0 then
        local rev = {}
        for i = #cleaned, 1, -1 do
            rev[#rev + 1] = cleaned[i]
        end
        cleaned = rev
    end
    return cleaned
end

--- Decompose any simple polygon into convex CCW polygons with at most maxVerts vertices (default 8 for Box2D).
---@param rawPts table
---@param maxVerts integer?
---@return table[] list of convex polygons
function M.toBox2DPolygons(rawPts, maxVerts)
    maxVerts = maxVerts or 8
    local pts = M.normalizePolygonCCW(rawPts)
    if not pts then
        return {}
    end
    if #pts <= maxVerts and M.isConvexCCW(pts) then
        return { pts }
    end

    -- Ear-clipping triangulation into CCW triangles (3 vertices each, always Box2D valid).
    local indices = {}
    for i = 1, #pts do
        indices[i] = i
    end

    local triangles = {}
    local guard = #pts * #pts + 16
    while #indices > 3 and guard > 0 do
        guard = guard - 1
        local clipped = false
        local m = #indices
        for i = 1, m do
            local prevIdx = indices[((i - 2) % m) + 1]
            local currIdx = indices[i]
            local nextIdx = indices[(i % m) + 1]
            local a, b, c = pts[prevIdx], pts[currIdx], pts[nextIdx]

            if cross(a, b, c) > 1e-5 then
                local containsAny = false
                for j = 1, m do
                    local testIdx = indices[j]
                    if testIdx ~= prevIdx and testIdx ~= currIdx and testIdx ~= nextIdx then
                        if pointInTriangle(pts[testIdx], a, b, c) then
                            containsAny = true
                            break
                        end
                    end
                end
                if not containsAny then
                    triangles[#triangles + 1] = { a, b, c }
                    table.remove(indices, i)
                    clipped = true
                    break
                end
            end
        end
        if not clipped then
            break
        end
    end

    if #indices == 3 then
        local a, b, c = pts[indices[1]], pts[indices[2]], pts[indices[3]]
        if math.abs(cross(a, b, c)) > 1e-5 then
            triangles[#triangles + 1] = { a, b, c }
        end
    end

    return triangles
end

return M
