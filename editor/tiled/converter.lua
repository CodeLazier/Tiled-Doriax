-- Converts a parsed Tiled map IR into a Doriax EntityBundle YAML tree
-- supporting TilemapComponent, MeshComponent, Body2DComponent, SpriteComponent,
-- multi-tileset submeshes, automatic >16383 tile splitting, tile & object collisions,
-- flipped tiles, layer hierarchy, and companion metadata extraction.

local yaml = require("tiled.yaml")
local geom = require("tiled.geometry")
local parser = require("tiled.parser")

local M = {}

-- Doriax hard limit from engine/core/component/TilemapComponent.h (16-bit index buffer).
-- Keep a small safety headroom for reserveTiles.
local MAX_TILES_PER_ENTITY = 16000
-- Doriax default MAX_SPRITE_FRAMES from engine/core/Engine.h.
local MAX_SPRITE_FRAMES = 32

M.DEFAULT_OPTIONS = {
    -- TilemapComponent options
    automaticFlipY = true,
    flipY = false,
    textureScaleFactor = 0.0,
    reserveTiles = 10,
    includeAllTilesetRects = false,

    -- Mesh / Material / Texture options
    textureFilter = "nearest",        -- "nearest" | "linear"
    alphaMode = "AUTO",               -- "AUTO" | "BLEND" | "MASK" | "ALPHA_OPAQUE"
    alphaCutoff = 0.5,
    receiveLights = false,
    receiveIBL = false,
    castShadows = false,
    receiveShadows = false,
    transparent = true,
    autoTransparency = true,

    -- Layering & coordinates (draw order follows Doriax scene-tree order: later siblings & children render on top)
    skipHiddenLayers = false,
    centerMapOrigin = false,

    -- Animated tile handling:
    -- "sprite_animation" (default): Sprite entity + SpriteAnimation child (auto-plays using TMX frame durations)
    -- "static_first_frame": static first frame without SpriteAnimation
    animatedTileMode = "sprite_animation",

    -- Flipped / rotated tile handling: "sprite" (accurate child Sprite) | "ignore" (pure Tilemap)
    flippedTileMode = "sprite",

    -- Physics / Body2D options
    generateTilemapCollision = true,
    collisionPropertyNames = "collision,solid,collidable",
    collisionLayerKeywords = "collision,solid",
    detailedTileCollisions = true,
    generateObjectCollisions = true,

    -- Object & Image layer options
    importObjectLayers = true,
    importTextObjects = false,        -- false: marker entity + metadata only; true: Doriax Text entity (color, size, align, wrap)
    importImageLayers = true,

    -- Output options
    exportMetadataJson = false,
}

local function mergeOptions(userOpts)
    local opts = {}
    for k, v in pairs(M.DEFAULT_OPTIONS) do
        opts[k] = v
    end
    if userOpts then
        for k, v in pairs(userOpts) do
            if v ~= nil then
                opts[k] = v
            end
        end
    end
    return opts
end

local function parseCsvKeywords(str)
    local set = {}
    if not str or str == "" then return set end
    for token in str:gmatch("[^,;]+") do
        local trimmed = token:match("^%s*(.-)%s*$"):lower()
        if trimmed ~= "" then
            set[trimmed] = true
        end
    end
    return set
end

local function hasTruthyProperty(props, keySet)
    if not props then return false end
    for k, v in pairs(props) do
        if keySet[tostring(k):lower()] then
            if v == true or v == 1 or tostring(v):lower() == "true" then
                return true
            end
        end
    end
    return false
end

local function nameMatchesKeywords(name, keySet)
    if not name or name == "" then return false end
    local lower = name:lower()
    for kw in pairs(keySet) do
        if lower:find(kw, 1, true) then
            return true
        end
    end
    return false
end

local function makeTransformNode(pos, rotQuat, scale, visible)
    pos = pos or { 0, 0, 0 }
    rotQuat = rotQuat or { 1, 0, 0, 0 }
    scale = scale or { 1, 1, 1 }
    if visible == nil then visible = true end

    return yaml.omap({
        { "position", yaml.flow({ pos[1], pos[2], pos[3] }) },
        { "rotation", yaml.flow({ rotQuat[1], rotQuat[2], rotQuat[3], rotQuat[4] }) },
        { "scale", yaml.flow({ scale[1], scale[2], scale[3] }) },
        { "visible", visible },
    })
end

local function makeTextureNode(assetPath, filter, wrapU, wrapV)
    return yaml.omap({
        { "textureType", "2D" },
        { "source", "path" },
        { "path", assetPath },
        { "minFilter", filter },
        { "magFilter", filter },
        { "wrapU", wrapU or "clamp_to_edge" },
        { "wrapV", wrapV or "clamp_to_edge" },
        { "releaseDataAfterLoad", true },
    })
end

local function makeMaterialNode(assetPath, baseColorFactor, opts, wrapU, wrapV)
    local alphaMode = opts.alphaMode or "AUTO"
    if baseColorFactor[4] < 0.999 and alphaMode == "ALPHA_OPAQUE" then
        alphaMode = "BLEND"
    end
    local entries = {
        { "baseColorFactor", yaml.flow({ baseColorFactor[1], baseColorFactor[2], baseColorFactor[3], baseColorFactor[4] }) },
        { "metallicFactor", 0 },
        { "roughnessFactor", 1 },
        { "alphaCutoff", opts.alphaCutoff or 0.5 },
        { "foliageTransmission", 0 },
        { "alphaMode", alphaMode },
        { "emissiveFactor", yaml.flow({ 0, 0, 0 }) },
    }
    if assetPath and assetPath ~= "" then
        entries[#entries + 1] = { "baseColorTexture", makeTextureNode(assetPath, opts.textureFilter or "nearest", wrapU, wrapV) }
    end
    entries[#entries + 1] = { "baseColorTexCoord", 0 }
    entries[#entries + 1] = { "metallicRoughnessTexCoord", 0 }
    entries[#entries + 1] = { "occlusionTexCoord", 0 }
    entries[#entries + 1] = { "emissiveTexCoord", 0 }
    entries[#entries + 1] = { "normalTexCoord", 0 }
    entries[#entries + 1] = { "name", "" }
    return yaml.omap(entries)
end

local function makeSubmeshNode(assetPath, baseColorFactor, textureRect, opts, wrapU, wrapV)
    textureRect = textureRect or { 0, 0, 1, 1 }
    return yaml.omap({
        { "material", makeMaterialNode(assetPath, baseColorFactor, opts, wrapU, wrapV) },
        { "textureRect", yaml.flow({ textureRect[1], textureRect[2], textureRect[3], textureRect[4] }) },
        { "primitiveType", "triangles" },
        { "vertexCount", 0 },
        { "faceCulling", false },
        { "textureShadow", true },
        { "hasTexCoord1", true },
        { "hasTexCoord2", false },
        { "hasNormalMap", false },
        { "hasTangent", true },
        { "hasVertexColor3", false },
        { "hasVertexColor4", true },
        { "hasTextureRect", true },
        { "hasSkinning", false },
        { "hasMorphTarget", false },
        { "hasMorphNormal", false },
        { "hasMorphTangent", false },
    })
end

local function makeMeshNode(submeshes, opts, receiveLightsOverride)
    local recvLights = (receiveLightsOverride ~= nil) and receiveLightsOverride or (opts.receiveLights == true)
    local entries = {
        { "submeshes", yaml.seq(submeshes) },
        { "normAdjustJoint", 0 },
        { "normAdjustWeight", 0 },
        { "aabb", yaml.omap({ { "min", yaml.flow({ 0, 0, 0 }) }, { "max", yaml.flow({ 0, 0, 0 }) } }) },
        { "verticesAABB", yaml.omap({ { "min", yaml.flow({ 0, 0, 0 }) }, { "max", yaml.flow({ 0, 0, 0 }) } }) },
        { "worldAABB", yaml.omap({ { "min", yaml.flow({ 0, 0, 0 }) }, { "max", yaml.flow({ 0, 0, 0 }) } }) },
        { "receiveLights", recvLights },
        { "receiveIBL", opts.receiveIBL == true },
        { "castShadows", opts.castShadows == true },
        { "receiveShadows", opts.receiveShadows == true },
        { "lodEnabled", false },
        { "lodBias", 0 },
        { "renderInReflectionProbes", false },
        { "shadowsBillboard", false },
        { "transparent", opts.transparent ~= false },
        { "cullingMode", "back" },
        { "windingOrder", "ccw" },
    }
    if opts.autoTransparency == false then
        entries[#entries + 1] = { "autoTransparency", false }
    end
    return yaml.omap(entries)
end

local function makeShape2DNode(shape)
    local verts = {}
    if shape.vertices then
        for i = 1, #shape.vertices do
            verts[i] = yaml.flow({ shape.vertices[i][1], shape.vertices[i][2] })
        end
    end
    return yaml.omap({
        { "type", shape.type or "polygon" },
        { "source", shape.source or "none" },
        { "pointA", yaml.flow(shape.pointA or { 0, 0 }) },
        { "pointB", yaml.flow(shape.pointB or { 0, 0 }) },
        { "radius", shape.radius or 0 },
        { "loop", shape.loop == true },
        { "density", shape.density or 1.0 },
        { "friction", shape.friction ~= nil and shape.friction or 0.6 },
        { "restitution", shape.restitution or 0.0 },
        { "rollingResistance", shape.rollingResistance or 0.0 },
        { "tangentSpeed", shape.tangentSpeed or 0.0 },
        { "sensor", shape.sensor == true },
        { "enableHitEvents", shape.enableHitEvents == true },
        { "contactEvents", shape.contactEvents == true },
        { "preSolveEvents", shape.preSolveEvents == true },
        { "sensorEvents", shape.sensorEvents == true },
        { "categoryBits", shape.categoryBits or 1 },
        { "maskBits", shape.maskBits or 65535 },
        { "groupIndex", shape.groupIndex or 0 },
        { "vertices", yaml.seq(verts) },
    })
end

local function makeBody2DNode(bodyType, shapes)
    local shapeNodes = {}
    for i = 1, #shapes do
        shapeNodes[i] = makeShape2DNode(shapes[i])
    end
    return yaml.omap({
        { "type", bodyType or "static" },
        { "numShapes", #shapeNodes },
        { "shapes", yaml.seq(shapeNodes) },
    })
end

-- Guard against Doriax Rect::isNormalized() misclassifying 1x1 pixel tiles at (0..1, 0..1) as normalized UVs.
local function guardPixelRect(rx, ry, rw, rh, imgW, imgH)
    if rx >= 0 and rx <= 1 and ry >= 0 and ry <= 1 and rw >= 0 and rw <= 1 and rh >= 0 and rh <= 1
        and imgW > 1 and imgH > 1 then
        return rx / imgW, ry / imgH, rw / imgW, rh / imgH
    end
    return rx, ry, rw, rh
end

local function makeSpriteNode(width, height, opts, pivotPreset, framesRect)
    local entries = {
        { "width", math.max(1, math.floor(width + 0.5)) },
        { "height", math.max(1, math.floor(height + 0.5)) },
        { "automaticFlipY", opts.automaticFlipY ~= false },
        { "flipY", opts.flipY == true },
        { "textureScaleFactor", opts.textureScaleFactor or 0.0 },
        { "pivotPreset", pivotPreset or "center" },
    }
    if framesRect and #framesRect > 0 then
        local frameNodes = {}
        for i = 1, #framesRect do
            local fr = framesRect[i]
            frameNodes[i] = yaml.omap({
                { "name", fr.name or ("frame_" .. tostring(i - 1)) },
                { "rect", yaml.flow({ fr.rect[1], fr.rect[2], fr.rect[3], fr.rect[4] }) },
            })
        end
        entries[#entries + 1] = { "framesRect", yaml.seq(frameNodes) }
    end
    return yaml.omap(entries)
end

local function makeActionNode(targetEntityId, state, speed)
    return yaml.omap({
        { "state", state or "Running" },
        { "speed", speed or 1 },
        { "startOffset", 0 },
        { "randomStart", false },
        { "target", targetEntityId },
        { "ownedTarget", false },
    })
end

local function makeSpriteAnimationNode(frames, framesTime, loop)
    return yaml.omap({
        { "loop", loop ~= false },
        { "frames", yaml.seq(frames) },
        { "framesTime", yaml.seq(framesTime) },
    })
end

local VALID_TEXT_ALIGNS = { left = true, center = true, right = true, justify = true }

local function makeUINode(colorFactor, opts)
    return yaml.omap({
        { "primitiveType", "triangles" },
        { "color", yaml.flow({ colorFactor[1], colorFactor[2], colorFactor[3], colorFactor[4] }) },
        { "automaticFlipY", opts.automaticFlipY ~= false },
        { "flipY", opts.flipY == true },
    })
end

local function makeUILayoutNode(width, height)
    return yaml.omap({
        { "width", math.max(0, math.floor((width or 0) + 0.5)) },
        { "height", math.max(0, math.floor((height or 0) + 0.5)) },
        { "anchorPreset", "NONE" },
        { "usingAnchors", false },
        { "ignoreEvents", true },
    })
end

local function makeTextNode(textStr, style, width, customFont)
    local s = style or {}
    local str = textStr or ""
    local fontSize = math.max(1, math.floor((tonumber(s.pixelsize) or 16) + 0.5))
    local align = tostring(s.halign or "left"):lower()
    if not VALID_TEXT_ALIGNS[align] then
        align = "left"
    end
    local wrap = (s.wrap == true)
    local hasWidth = (width ~= nil and width > 0)
    local multiline = wrap or (str:find("\n", 1, true) ~= nil)

    local entries = {}
    if type(customFont) == "string" and customFont ~= "" then
        entries[#entries + 1] = { "font", yaml.flow({ customFont }) }
    end
    entries[#entries + 1] = { "text", str }
    entries[#entries + 1] = { "fontSize", fontSize }
    entries[#entries + 1] = { "multiline", multiline }
    entries[#entries + 1] = { "maxTextSize", math.max(100, #str + 32) }
    entries[#entries + 1] = { "fixedWidth", wrap and hasWidth }
    entries[#entries + 1] = { "fixedHeight", false }
    entries[#entries + 1] = { "pivotBaseline", false }
    entries[#entries + 1] = { "pivotCentered", false }
    entries[#entries + 1] = { "align", align }
    return yaml.omap(entries)
end

local function makeTilemapNode(width, height, tilesRect, tiles, opts)
    local rectNodes = {}
    for i = 1, #tilesRect do
        local r = tilesRect[i]
        rectNodes[i] = yaml.omap({
            { "name", r.name or "" },
            { "submeshId", r.submeshId },
            { "rect", yaml.flow({ r.rect[1], r.rect[2], r.rect[3], r.rect[4] }) },
            { "collision", r.collision == true },
        })
    end

    local tileNodes = {}
    for i = 1, #tiles do
        local t = tiles[i]
        local entry = {}
        if t.name and t.name ~= "" then
            entry[#entry + 1] = { "name", t.name }
        end
        entry[#entry + 1] = { "rectId", t.rectId }
        entry[#entry + 1] = { "position", yaml.flow({ t.position[1], t.position[2] }) }
        entry[#entry + 1] = { "width", t.width }
        entry[#entry + 1] = { "height", t.height }
        tileNodes[i] = yaml.omap(entry)
    end

    local entries = {
        { "width", math.floor(width + 0.5) },
        { "height", math.floor(height + 0.5) },
        { "automaticFlipY", opts.automaticFlipY ~= false },
        { "flipY", opts.flipY == true },
        { "textureScaleFactor", opts.textureScaleFactor or 0.0 },
        { "reserveTiles", math.max(0, math.floor(opts.reserveTiles or 10)) },
    }
    if #rectNodes > 0 then
        entries[#entries + 1] = { "tilesRect", yaml.seq(rectNodes) }
    end
    if #tileNodes > 0 then
        entries[#entries + 1] = { "tiles", yaml.seq(tileNodes) }
    end
    return yaml.omap(entries)
end

local function makeEntityNode(id, name, components, children, isRoot)
    local entries = {
        { "type", "Entity" },
        { "entity", id },
        { "name", name },
    }
    if isRoot then
        entries[#entries + 1] = { "visibilityInherited", true }
    end
    if components and #components > 0 then
        entries[#entries + 1] = { "components", yaml.omap(components) }
    end
    if children and #children > 0 then
        entries[#entries + 1] = { "children", yaml.seq(children) }
    end
    return yaml.omap(entries)
end

--- Check whether a tile's collision objectgroup is a single full-tile axis-aligned rectangle.
local function isFullTileRectCollision(collisions, tileW, tileH)
    if not collisions or #collisions ~= 1 then
        return false
    end
    local c = collisions[1]
    if c.shape ~= "rectangle" or (c.rotation and math.abs(c.rotation) > 1e-3) then
        return false
    end
    return math.abs(c.x) <= 0.5 and math.abs(c.y) <= 0.5
        and math.abs(c.width - tileW) <= 0.5 and math.abs(c.height - tileH) <= 0.5
end

--- Convert a Tiled collision shape (in Tiled Y-down coords relative to an origin) to Doriax Body2D shapes
--- in local Y-up coordinates around a reference point.
local function buildObjectPhysicsShapes(obj, props, warnings)
    local shapes = {}
    local sensor = (props and (props.sensor == true or tostring(props.sensor):lower() == "true"))
        or (obj.type and obj.type:lower() == "trigger")
    local friction = props and tonumber(props.friction) or 0.6
    local restitution = props and tonumber(props.restitution) or 0.0
    local density = props and tonumber(props.density) or 1.0

    local function applyCommon(s)
        s.sensor = sensor
        s.sensorEvents = sensor
        s.friction = friction
        s.restitution = restitution
        s.density = density
        return s
    end

    if obj.shape == "rectangle" then
        if obj.width > 0 and obj.height > 0 then
            local hw = obj.width * 0.5
            local hh = obj.height * 0.5
            shapes[#shapes + 1] = applyCommon({
                type = "polygon",
                pointA = { -hw, -hh },
                pointB = { hw, hh },
                vertices = {
                    { -hw, -hh },
                    { hw, -hh },
                    { hw, hh },
                    { -hw, hh },
                },
            })
        end
    elseif obj.shape == "ellipse" then
        if obj.width > 0 and obj.height > 0 then
            if math.abs(obj.width - obj.height) > 1.0 and warnings then
                warnings[#warnings + 1] = string.format(
                    "Ellipse object '%s' (id=%d, %.1fx%.1f) approximated as a circle in Box2D.",
                    obj.name or "", obj.id or 0, obj.width, obj.height
                )
            end
            shapes[#shapes + 1] = applyCommon({
                type = "circle",
                pointA = { 0, 0 },
                radius = (obj.width + obj.height) * 0.25,
            })
        end
    elseif obj.shape == "capsule" then
        if warnings then
            warnings[#warnings + 1] = string.format(
                "Capsule collision object '%s' (id=%d) is not supported; use rectangle, circle/ellipse, or polygon instead.",
                obj.name or "", obj.id or 0
            )
        end
    elseif obj.shape == "polygon" then
        local localPts = {}
        for i = 1, #(obj.points or {}) do
            local p = obj.points[i]
            localPts[i] = { p[1], -p[2] }
        end
        local convexList = geom.toBox2DPolygons(localPts, 8)
        for i = 1, #convexList do
            shapes[#shapes + 1] = applyCommon({
                type = "polygon",
                vertices = convexList[i],
            })
        end
    elseif obj.shape == "polyline" then
        local pts = obj.points or {}
        if #pts == 2 or #pts == 3 then
            -- Box2D v3 chain shapes require at least 4 vertices (PhysicsSystem.cpp); split 2-3 point polylines into segments.
            for i = 1, #pts - 1 do
                shapes[#shapes + 1] = applyCommon({
                    type = "segment",
                    pointA = { pts[i][1], -pts[i][2] },
                    pointB = { pts[i + 1][1], -pts[i + 1][2] },
                })
            end
        elseif #pts >= 4 then
            local localPts = {}
            for i = 1, #pts do
                localPts[i] = { pts[i][1], -pts[i][2] }
            end
            -- Note: MAX_SHAPE_POINTS_2D is statically sized in exports; Exporter scans maxShapePoints2D automatically.
            shapes[#shapes + 1] = applyCommon({
                type = "chain",
                loop = false,
                vertices = localPts,
            })
        end
    end

    return shapes
end

--- Iterate cells of a tile layer in Tiled's configured renderorder.
local function iterateLayerCells(layer, map, callback)
    local ro = map.renderorder or "right-down"
    local xRev = (ro == "left-down" or ro == "left-up")
    local yRev = (ro == "right-up" or ro == "left-up")

    local function emitGrid(data, ox, oy, w, h)
        local yStart = yRev and (h - 1) or 0
        local yEnd   = yRev and 0 or (h - 1)
        local yStep  = yRev and -1 or 1
        local xStart = xRev and (w - 1) or 0
        local xEnd   = xRev and 0 or (w - 1)
        local xStep  = xRev and -1 or 1

        for ly = yStart, yEnd, yStep do
            local rowBase = ly * w
            for lx = xStart, xEnd, xStep do
                local rawGid = data[rowBase + lx + 1]
                if rawGid and rawGid ~= 0 then
                    callback(ox + lx, oy + ly, rawGid)
                end
            end
        end
    end

    if layer.chunks and #layer.chunks > 0 then
        -- Sort chunks according to renderorder before emitting cells.
        local chunks = {}
        for i = 1, #layer.chunks do chunks[i] = layer.chunks[i] end
        table.sort(chunks, function(a, b)
            if a.y ~= b.y then
                return yRev and (a.y > b.y) or (a.y < b.y)
            end
            return xRev and (a.x > b.x) or (a.x < b.x)
        end)
        for i = 1, #chunks do
            local ch = chunks[i]
            emitGrid(ch.data, ch.x, ch.y, ch.width, ch.height)
        end
    else
        emitGrid(layer.data or {}, 0, 0, layer.width or map.width or 0, layer.height or map.height or 0)
    end
end

--- Convert a parsed Tiled map into a Doriax bundle YAML string + conversion statistics + metadata.
---@param map table Parsed Tiled map from parser.parseFile
---@param assetResolver fun(sourceImagePath: string): string Resolves an absolute image path to a Doriax asset-relative path
---@param userOpts table?
---@return table result { yamlText, stats, warnings, metadata }
function M.convert(map, assetResolver, userOpts)
    local opts = mergeOptions(userOpts)
    local warnings = {}
    local collPropKeys = parseCsvKeywords(opts.collisionPropertyNames)
    local collLayerKeys = parseCsvKeywords(opts.collisionLayerKeywords)

    local mapPixelW, mapPixelH = geom.getMapPixelSize(map)
    local rootOriginOffsetX = opts.centerMapOrigin and (-mapPixelW * 0.5) or 0
    local rootOriginOffsetY = opts.centerMapOrigin and (-mapPixelH * 0.5) or 0

    local nextEntityId = 1
    local function allocEntityId()
        local id = nextEntityId
        nextEntityId = nextEntityId + 1
        return id
    end

    local stats = {
        tileLayers = 0,
        tilemapEntities = 0,
        totalTiles = 0,
        totalTileRects = 0,
        flippedTilesAsSprites = 0,
        flippedTilesIgnored = 0,
        animatedTilesAsSprites = 0,
        animatedTilesStatic = 0,
        splitParts = 0,
        tilemapBodies = 0,
        detailedTileCollisionEntities = 0,
        objectLayers = 0,
        objectEntities = 0,
        textEntities = 0,
        imageLayers = 0,
        groupLayers = 0,
        maxSubmeshesInEntity = 0,
        maxTilesInEntity = 0,
        maxRectsInEntity = 0,
        animatedTilesFound = 0,
        texturesUsed = {},
    }

    -- Warn about tileset features that Doriax cannot directly represent.
    local animatedTilesMeta = {}
    for i = 1, #map.tilesets do
        local ts = map.tilesets[i]
        if ts.transparentcolor and ts.transparentcolor ~= "" then
            warnings[#warnings + 1] = string.format(
                "Tileset '%s' uses color-key transparency (trans=#%s). Doriax uses PNG alpha channels; convert color-key to alpha.",
                ts.name, ts.transparentcolor:gsub("^#", "")
            )
        end
        for tid, tinfo in pairs(ts.tiles or {}) do
            if tinfo.animation and #tinfo.animation > 0 then
                stats.animatedTilesFound = stats.animatedTilesFound + 1
                animatedTilesMeta[#animatedTilesMeta + 1] = {
                    tileset = ts.name,
                    firstgid = ts.firstgid,
                    localId = tid,
                    frames = tinfo.animation,
                }
            end
        end
    end
    if stats.animatedTilesFound > 0 and opts.animatedTileMode == "static_first_frame" then
        warnings[#warnings + 1] = string.format(
            "Found %d animated tile definition(s); rendered as static first frame (animatedTileMode='static_first_frame'). Animation data was saved to companion metadata.",
            stats.animatedTilesFound
        )
    end

    local textureCache = {}
    local function resolveTextureAsset(absImagePath)
        if not absImagePath or absImagePath == "" then
            return ""
        end
        local cached = textureCache[absImagePath]
        if cached then return cached end
        local rel = assetResolver(absImagePath)
        textureCache[absImagePath] = rel
        stats.texturesUsed[rel] = absImagePath
        return rel
    end

    local metadata = {
        source = parser.basename(map.sourcePath),
        format = map.format,
        orientation = map.orientation,
        renderorder = map.renderorder,
        width = map.width,
        height = map.height,
        tilewidth = map.tilewidth,
        tileheight = map.tileheight,
        pixelWidth = mapPixelW,
        pixelHeight = mapPixelH,
        backgroundcolor = map.backgroundcolor,
        properties = map.properties,
        animatedTiles = animatedTilesMeta,
        layers = {},
        objects = {},
    }

    local drawOrderIndex = 0
    local function nextRenderOrder()
        drawOrderIndex = drawOrderIndex + 1
        return drawOrderIndex
    end

    local function combineColor(parentColor, layerTint, layerOpacity)
        local tr, tg, tb, ta = geom.parseTiledColor(layerTint)
        return {
            parentColor[1] * tr,
            parentColor[2] * tg,
            parentColor[3] * tb,
            parentColor[4] * ta * (layerOpacity ~= nil and layerOpacity or 1.0),
        }
    end

    local warnedAnimKeys = {}
    local function warnAnimOnce(key, msg)
        if not warnedAnimKeys[key] then
            warnedAnimKeys[key] = true
            warnings[#warnings + 1] = msg
        end
    end

    local function readBoolProp(props, fallbackProps, key, defaultVal)
        local v = props and props[key]
        if v == nil and fallbackProps then v = fallbackProps[key] end
        if v == nil then return defaultVal end
        if type(v) == "boolean" then return v end
        local s = tostring(v):lower()
        if s == "false" or s == "0" then return false end
        if s == "true" or s == "1" then return true end
        return defaultVal
    end

    local function readPositiveNumberProp(props, fallbackProps, key1, key2, defaultVal)
        local v = props and (props[key1] or props[key2])
        if v == nil and fallbackProps then v = fallbackProps[key1] or fallbackProps[key2] end
        local n = tonumber(v)
        if n and n > 0 then return n end
        return defaultVal
    end

    --- Resolve a Tiled animated tile definition into validated frame rects & durations.
    local function resolveTileAnimationSpec(resolved, extraProps)
        local tinfo = resolved and resolved.tileInfo
        if not tinfo or not tinfo.animation or #tinfo.animation == 0 then
            return nil
        end
        local ts = resolved.tileset
        if not ts then return nil end

        local frameRects = {}
        local durations = {}
        local baseImage = nil
        local baseImgW, baseImgH = 0, 0
        local firstFrameResolved = nil
        local crossTexture = false

        for i = 1, #tinfo.animation do
            local fr = tinfo.animation[i]
            local frRes = parser.resolveTile(map, ts.firstgid + (fr.tileid or 0), ts)
            if frRes and frRes.image and frRes.image ~= "" then
                if not baseImage then
                    baseImage = frRes.image
                    baseImgW = frRes.imagewidth
                    baseImgH = frRes.imageheight
                    firstFrameResolved = frRes
                end
                if frRes.image == baseImage then
                    frameRects[#frameRects + 1] = {
                        frRes.rect[1], frRes.rect[2], frRes.rect[3], frRes.rect[4]
                    }
                    durations[#durations + 1] = math.max(1, math.floor((tonumber(fr.duration) or 100) + 0.5))
                else
                    crossTexture = true
                end
            end
        end

        if crossTexture then
            warnAnimOnce(
                "cross:" .. tostring(ts.name) .. ":" .. tostring(resolved.localId),
                string.format(
                    "Animated tile '%s' references multiple separate image files; Doriax SpriteAnimation requires all frames in one spritesheet texture. Frames from other images were skipped.",
                    resolved.name
                )
            )
        end

        if #frameRects == 0 then
            return nil
        end

        local tProps = tinfo.properties
        return {
            image = baseImage,
            imagewidth = baseImgW,
            imageheight = baseImgH,
            frameRects = frameRects,
            durations = durations,
            firstFrameResolved = firstFrameResolved,
            speed = readPositiveNumberProp(extraProps, tProps, "animationSpeed", "speed", 1),
            loop = readBoolProp(extraProps, tProps, "loop", true),
            playOnStart = readBoolProp(extraProps, tProps, "playOnStart", true),
        }
    end

    --- Build deduplicated Sprite framesRect + SpriteAnimation frames/framesTime payload.
    local function buildSpriteAnimPayload(image, frameRects, durations, imgW, imgH, speed, loop, playOnStart, warnKey, label)
        local totalFrames = #frameRects
        if totalFrames == 0 then
            return nil
        end
        if totalFrames > MAX_SPRITE_FRAMES then
            warnAnimOnce(
                "cap:" .. tostring(warnKey),
                string.format(
                    "Animated tile '%s' has %d frames (>%d Doriax default MAX_SPRITE_FRAMES); truncated to %d frames.",
                    tostring(label), totalFrames, MAX_SPRITE_FRAMES, MAX_SPRITE_FRAMES
                )
            )
            totalFrames = MAX_SPRITE_FRAMES
        end

        local uniqueRects = {}
        local rectKeyToIdx = {}
        local frameIndices = {}
        local framesTime = {}

        for i = 1, totalFrames do
            local r = frameRects[i]
            local gx, gy, gw, gh = guardPixelRect(r[1], r[2], r[3], r[4], imgW, imgH)
            local key = string.format("%g|%g|%g|%g", gx, gy, gw, gh)
            local idx = rectKeyToIdx[key]
            if idx == nil then
                idx = #uniqueRects
                rectKeyToIdx[key] = idx
                uniqueRects[#uniqueRects + 1] = {
                    name = "frame_" .. tostring(idx),
                    rect = { gx, gy, gw, gh },
                }
            end
            frameIndices[i] = idx
            framesTime[i] = durations[i]
        end

        local r0 = frameRects[1]
        local effW = (imgW and imgW > 0) and imgW or r0[3]
        local effH = (imgH and imgH > 0) and imgH or r0[4]
        local firstUvRect = {
            effW > 0 and (r0[1] / effW) or 0,
            effH > 0 and (r0[2] / effH) or 0,
            effW > 0 and (r0[3] / effW) or 1,
            effH > 0 and (r0[4] / effH) or 1,
        }

        return {
            image = image,
            framesRect = uniqueRects,
            frames = frameIndices,
            framesTime = framesTime,
            firstUvRect = firstUvRect,
            speed = speed or 1,
            loop = (loop ~= false),
            playOnStart = (playOnStart ~= false),
        }
    end

    local function buildTileSpriteEntity(name, resolved, centerX, centerY, drawW, drawH, rotDegZ, scaleX, scaleY, colorFactor, visible, receiveLightsOverride, extraBody2D, animPayload)
        local texPath = resolveTextureAsset((animPayload and animPayload.image) or resolved.image)
        local uvRect
        if animPayload and animPayload.firstUvRect then
            uvRect = animPayload.firstUvRect
        else
            local imgW = resolved.imagewidth
            local imgH = resolved.imageheight
            if imgW <= 0 then imgW = resolved.rect[3] end
            if imgH <= 0 then imgH = resolved.rect[4] end
            uvRect = {
                imgW > 0 and (resolved.rect[1] / imgW) or 0,
                imgH > 0 and (resolved.rect[2] / imgH) or 0,
                imgW > 0 and (resolved.rect[3] / imgW) or 1,
                imgH > 0 and (resolved.rect[4] / imgH) or 1,
            }
        end

        local spriteId = allocEntityId()
        local submesh = makeSubmeshNode(texPath, colorFactor, uvRect, opts, "clamp_to_edge", "clamp_to_edge")
        local meshNode = makeMeshNode({ submesh }, opts, receiveLightsOverride)
        local spriteNode = makeSpriteNode(drawW, drawH, opts, "center", animPayload and animPayload.framesRect or nil)
        local transformNode = makeTransformNode(
            { centerX, centerY, 0 },
            geom.quatFromZDeg(rotDegZ),
            { scaleX, scaleY, 1 },
            visible
        )

        local comps = {
            { "transform", transformNode },
            { "mesh", meshNode },
            { "sprite", spriteNode },
        }
        if extraBody2D then
            comps[#comps + 1] = { "body2d", extraBody2D }
        end

        local children = nil
        if animPayload and animPayload.frames and #animPayload.frames > 0 then
            local animState = animPayload.playOnStart and "Running" or "Stopped"
            children = {
                makeEntityNode(allocEntityId(), name .. "_anim", {
                    { "action", makeActionNode(spriteId, animState, animPayload.speed) },
                    { "spriteanimation", makeSpriteAnimationNode(animPayload.frames, animPayload.framesTime, animPayload.loop) },
                }, nil, false),
            }
        end

        return makeEntityNode(spriteId, name, comps, children, false)
    end

    --- Apply Tiled's (flipH, flipV, flipD) transform to a point (x, y) in Doriax local tile coordinates
    --- relative to tile bottom-left (0..tw, 0..th).
    local function transformTileLocalPoint(px, py, tw, th, flipH, flipV, flipD)
        local sx, sy, rotDeg = geom.flagsToDoriax2D(flipH, flipV, flipD)
        local cx = (px - tw * 0.5) * sx
        local cy = (py - th * 0.5) * sy
        local rad = math.rad(rotDeg)
        local cosR, sinR = math.cos(rad), math.sin(rad)
        local rx = cx * cosR - cy * sinR
        local ry = cx * sinR + cy * cosR
        return rx + tw * 0.5, ry + th * 0.5
    end

    local function buildDetailedTileCollisionEntity(baseName, resolved, tileBottomLeftX, tileBottomLeftY, visible, flipH, flipV, flipD)
        local tinfo = resolved.tileInfo
        if not tinfo or not tinfo.collisions or #tinfo.collisions == 0 then
            return nil
        end
        local parentId = allocEntityId()
        local tw = resolved.tilewidth
        local th = resolved.tileheight
        local hasFlip = flipH or flipV or flipD
        local allShapes = {}
        local childBodies = {}

        for ci = 1, #tinfo.collisions do
            local cobj = tinfo.collisions[ci]
            local cProps = cobj.properties or {}
            local cRot = cobj.rotation or 0
            local shapes = buildObjectPhysicsShapes(cobj, cProps, warnings)
            if #shapes > 0 then
                local rad = math.rad(-cRot)
                local cosR, sinR = math.cos(rad), math.sin(rad)
                local ax = cobj.x
                local ay = th - cobj.y
                local ox, oy = ax, ay
                if cobj.shape == "rectangle" or cobj.shape == "ellipse" then
                    local dx = cobj.width * 0.5
                    local dy = -cobj.height * 0.5
                    ox = ax + dx * cosR - dy * sinR
                    oy = ay + dx * sinR + dy * cosR
                end

                -- Bake rotation + offset + optional tile flip directly into local tile coordinates
                -- when flipped (since Box2D PhysicsSystem::absScale2D strips negative scale signs).
                if hasFlip then
                    for si = 1, #shapes do
                        local s = shapes[si]
                        if s.vertices and #s.vertices > 0 then
                            local pts = {}
                            for vi = 1, #s.vertices do
                                local vx = s.vertices[vi][1] * cosR - s.vertices[vi][2] * sinR + ox
                                local vy = s.vertices[vi][1] * sinR + s.vertices[vi][2] * cosR + oy
                                local tx, ty = transformTileLocalPoint(vx, vy, tw, th, flipH, flipV, flipD)
                                pts[vi] = { tx, ty }
                            end
                            if s.type == "polygon" then
                                local norm = geom.normalizePolygonCCW(pts)
                                s.vertices = norm or pts
                            else
                                s.vertices = pts
                            end
                        end
                        if s.pointA then
                            local vx = s.pointA[1] * cosR - s.pointA[2] * sinR + ox
                            local vy = s.pointA[1] * sinR + s.pointA[2] * cosR + oy
                            local tx, ty = transformTileLocalPoint(vx, vy, tw, th, flipH, flipV, flipD)
                            s.pointA = { tx, ty }
                        end
                        if s.pointB then
                            local vx = s.pointB[1] * cosR - s.pointB[2] * sinR + ox
                            local vy = s.pointB[1] * sinR + s.pointB[2] * cosR + oy
                            local tx, ty = transformTileLocalPoint(vx, vy, tw, th, flipH, flipV, flipD)
                            s.pointB = { tx, ty }
                        end
                        if #allShapes < 4 then
                            allShapes[#allShapes + 1] = s
                        else
                            childBodies[#childBodies + 1] = makeEntityNode(allocEntityId(), baseName .. "_col" .. ci .. "_" .. si, {
                                { "transform", makeTransformNode({ 0, 0, 0 }, nil, { 1, 1, 1 }, visible) },
                                { "body2d", makeBody2DNode("static", { s }) },
                            }, nil, false)
                        end
                    end
                elseif math.abs(cRot) > 1e-3 or #allShapes + #shapes > 4 then
                    -- Stored in tile-local coordinates (parent entity sits at tileBottomLeftX/Y).
                    childBodies[#childBodies + 1] = makeEntityNode(allocEntityId(), baseName .. "_col" .. ci, {
                        { "transform", makeTransformNode({ ox, oy, 0 }, geom.quatFromZDeg(-cRot), { 1, 1, 1 }, visible) },
                        { "body2d", makeBody2DNode("static", shapes) },
                    }, nil, false)
                else
                    for si = 1, #shapes do
                        local s = shapes[si]
                        if s.vertices and #s.vertices > 0 then
                            local shifted = {}
                            for vi = 1, #s.vertices do
                                shifted[vi] = { s.vertices[vi][1] + ox, s.vertices[vi][2] + oy }
                            end
                            s.vertices = shifted
                        end
                        if s.pointA then s.pointA = { s.pointA[1] + ox, s.pointA[2] + oy } end
                        if s.pointB then s.pointB = { s.pointB[1] + ox, s.pointB[2] + oy } end
                        allShapes[#allShapes + 1] = s
                    end
                end
            end
        end

        if #allShapes > 0 then
            local ent = makeEntityNode(parentId, baseName .. "_col", {
                { "transform", makeTransformNode({ tileBottomLeftX, tileBottomLeftY, 0 }, nil, nil, visible) },
                { "body2d", makeBody2DNode("static", allShapes) },
            }, #childBodies > 0 and childBodies or nil, false)
            stats.detailedTileCollisionEntities = stats.detailedTileCollisionEntities + 1 + #childBodies
            return ent
        elseif #childBodies > 0 then
            stats.detailedTileCollisionEntities = stats.detailedTileCollisionEntities + #childBodies
            return makeEntityNode(parentId, baseName .. "_cols", {
                { "transform", makeTransformNode({ tileBottomLeftX, tileBottomLeftY, 0 }, nil, nil, visible) },
            }, childBodies, false)
        end
        return nil
    end

    local function getReceiveLightsOverride(props)
        if props and props.receiveLights ~= nil then
            return props.receiveLights == true or tostring(props.receiveLights):lower() == "true"
        end
        return nil
    end

    local function convertTileLayer(layer, parentColor, parentVisible)
        stats.tileLayers = stats.tileLayers + 1
        local layerVisible = parentVisible and (layer.visible ~= false)
        local colorFactor = combineColor(parentColor, layer.tintcolor, layer.opacity)
        local renderOrder = nextRenderOrder()
        local recvLightsOverride = getReceiveLightsOverride(layer.properties)

        local layerIsSolid = opts.generateTilemapCollision and (
            hasTruthyProperty(layer.properties, collPropKeys)
            or nameMatchesKeywords(layer.name, collLayerKeys)
        )

        if (layer.parallaxx and layer.parallaxx ~= 1.0) or (layer.parallaxy and layer.parallaxy ~= 1.0) then
            warnings[#warnings + 1] = string.format(
                "Layer '%s' has parallax (%.2f, %.2f). Doriax has no built-in parallax property; values were recorded in companion metadata.",
                layer.name, layer.parallaxx or 1.0, layer.parallaxy or 1.0
            )
        end

        -- Collect all placed tiles in renderorder.
        -- Animated / flipped tile sprites and detailed colliders are recorded as deferred descriptors
        -- so entity IDs are allocated in strict pre-order DFS (parent before children, bottom before top).
        local placedTiles = {}
        local animatedSpecs = {}
        local flippedSpecs = {}
        local detailedColSpecs = {}
        local layerFlippedIgnored = 0

        local function makeSolidBoxBody(w, h)
            local hw = w * 0.5
            local hh = h * 0.5
            return makeBody2DNode("static", {
                {
                    type = "polygon",
                    pointA = { -hw, -hh },
                    pointB = { hw, hh },
                    vertices = {
                        { -hw, -hh },
                        { hw, -hh },
                        { hw, hh },
                        { -hw, hh },
                    },
                },
            })
        end

        iterateLayerCells(layer, map, function(gx, gy, rawGid)
            local gid, flipH, flipV, flipD = geom.decodeGid(rawGid)
            if gid <= 0 then return end
            local resolved = parser.resolveTile(map, gid)
            if not resolved then return end

            local px, py = geom.tileCellToTiledPixel(
                map, gx, gy,
                resolved.tilewidth, resolved.tileheight,
                resolved.tileoffset.x, resolved.tileoffset.y
            )
            local dx = px
            local dy = mapPixelH - (py + resolved.tileheight)

            local tinfo = resolved.tileInfo
            local hasDetailedCol = false
            local isSolid = layerIsSolid
            if not isSolid and opts.generateTilemapCollision and tinfo then
                if hasTruthyProperty(tinfo.properties, collPropKeys) then
                    isSolid = true
                elseif tinfo.collisions and #tinfo.collisions > 0 then
                    if isFullTileRectCollision(tinfo.collisions, resolved.tilewidth, resolved.tileheight) then
                        isSolid = true
                    elseif opts.detailedTileCollisions then
                        hasDetailedCol = true
                    else
                        isSolid = true
                    end
                end
            end

            local hasFlip = flipH or flipV or flipD
            local hasAnimation = tinfo and tinfo.animation and #tinfo.animation > 0
            if hasAnimation then
                local animSpec = resolveTileAnimationSpec(resolved)
                if opts.animatedTileMode == "sprite_animation" and animSpec and #animSpec.frameRects >= 2 then
                    local sx, sy, rotDegZ = geom.flagsToDoriax2D(flipH, flipV, flipD)
                    animatedSpecs[#animatedSpecs + 1] = {
                        name = string.format("%s_a_%d_%d", resolved.name, gx, gy),
                        resolved = resolved,
                        cx = dx + resolved.tilewidth * 0.5,
                        cy = dy + resolved.tileheight * 0.5,
                        w = resolved.tilewidth,
                        h = resolved.tileheight,
                        rotDegZ = rotDegZ,
                        sx = sx,
                        sy = sy,
                        body = isSolid and makeSolidBoxBody(resolved.tilewidth, resolved.tileheight) or nil,
                        animSpec = animSpec,
                        warnKey = tostring(resolved.tileset and resolved.tileset.name) .. ":" .. tostring(resolved.localId),
                    }
                    if hasDetailedCol then
                        detailedColSpecs[#detailedColSpecs + 1] = {
                            name = string.format("%s_a_%d_%d", resolved.name, gx, gy),
                            resolved = resolved,
                            dx = dx, dy = dy,
                            flipH = flipH, flipV = flipV, flipD = flipD,
                        }
                    end
                    return
                else
                    -- Static first-frame fallback (either user chose static_first_frame or animation had < 2 valid frames).
                    stats.animatedTilesStatic = stats.animatedTilesStatic + 1
                    if animSpec and animSpec.firstFrameResolved then
                        resolved = animSpec.firstFrameResolved
                    end
                end
            end

            if hasFlip and opts.flippedTileMode == "sprite" then
                local sx, sy, rotDegZ = geom.flagsToDoriax2D(flipH, flipV, flipD)
                local cx = dx + resolved.tilewidth * 0.5
                local cy = dy + resolved.tileheight * 0.5
                local spriteBody = isSolid and makeSolidBoxBody(resolved.tilewidth, resolved.tileheight) or nil
                flippedSpecs[#flippedSpecs + 1] = {
                    name = string.format("%s_f_%d_%d", resolved.name, gx, gy),
                    resolved = resolved,
                    cx = cx, cy = cy,
                    w = resolved.tilewidth, h = resolved.tileheight,
                    rotDegZ = rotDegZ, sx = sx, sy = sy,
                    body = spriteBody,
                }
                if hasDetailedCol then
                    detailedColSpecs[#detailedColSpecs + 1] = {
                        name = string.format("%s_f_%d_%d", resolved.name, gx, gy),
                        resolved = resolved,
                        dx = dx, dy = dy,
                        flipH = flipH, flipV = flipV, flipD = flipD,
                    }
                end
                stats.flippedTilesAsSprites = stats.flippedTilesAsSprites + 1
                return
            elseif hasFlip then
                layerFlippedIgnored = layerFlippedIgnored + 1
                stats.flippedTilesIgnored = stats.flippedTilesIgnored + 1
            end

            placedTiles[#placedTiles + 1] = {
                gx = gx,
                gy = gy,
                dx = dx,
                dy = dy,
                width = resolved.tilewidth,
                height = resolved.tileheight,
                resolved = resolved,
                collision = isSolid,
            }

            if hasDetailedCol then
                detailedColSpecs[#detailedColSpecs + 1] = {
                    name = string.format("%s_%d_%d", resolved.name, gx, gy),
                    resolved = resolved,
                    dx = dx, dy = dy,
                    flipH = false, flipV = false, flipD = false,
                }
            end
        end)

        if layerFlippedIgnored > 0 then
            warnings[#warnings + 1] = string.format(
                "Layer '%s' had %d flipped/rotated tile(s) kept inside TilemapComponent without flip/rotation (Doriax TileData lacks flip flags).",
                layer.name, layerFlippedIgnored
            )
        end

        metadata.layers[#metadata.layers + 1] = {
            id = layer.id,
            name = layer.name,
            type = "tilelayer",
            visible = layerVisible,
            opacity = layer.opacity,
            tintcolor = layer.tintcolor,
            offsetx = layer.offsetx,
            offsety = layer.offsety,
            parallaxx = layer.parallaxx,
            parallaxy = layer.parallaxy,
            renderOrder = renderOrder,
            tileCount = #placedTiles,
            properties = layer.properties,
        }

        local function materializeExtras()
            local out = {}
            for i = 1, #animatedSpecs do
                local ad = animatedSpecs[i]
                local as = ad.animSpec
                local animPayload = buildSpriteAnimPayload(
                    as.image, as.frameRects, as.durations, as.imagewidth, as.imageheight,
                    as.speed, as.loop, as.playOnStart, ad.warnKey, ad.name
                )
                out[#out + 1] = buildTileSpriteEntity(
                    ad.name, ad.resolved, ad.cx, ad.cy, ad.w, ad.h,
                    ad.rotDegZ, ad.sx, ad.sy, colorFactor, layerVisible, recvLightsOverride, ad.body, animPayload
                )
                stats.animatedTilesAsSprites = stats.animatedTilesAsSprites + 1
            end
            for i = 1, #flippedSpecs do
                local fs = flippedSpecs[i]
                out[#out + 1] = buildTileSpriteEntity(
                    fs.name, fs.resolved, fs.cx, fs.cy, fs.w, fs.h,
                    fs.rotDegZ, fs.sx, fs.sy, colorFactor, layerVisible, recvLightsOverride, fs.body
                )
            end
            for i = 1, #detailedColSpecs do
                local cs = detailedColSpecs[i]
                local colEnt = buildDetailedTileCollisionEntity(
                    cs.name, cs.resolved, cs.dx, cs.dy, layerVisible, cs.flipH, cs.flipV, cs.flipD
                )
                if colEnt then
                    out[#out + 1] = colEnt
                end
            end
            return #out > 0 and out or nil
        end

        -- Helper to build one Tilemap entity from a slice of placedTiles (<= MAX_TILES_PER_ENTITY).
        local function buildTilemapPart(partName, slice, attachExtras)
            local partEntityId = allocEntityId()
            local submeshes = {}
            local imageToSubmesh = {}
            local tilesRect = {}
            local rectKeyToId = {}

            local function getSubmeshId(absImagePath)
                local assetPath = resolveTextureAsset(absImagePath)
                local sid = imageToSubmesh[assetPath]
                if sid == nil then
                    sid = #submeshes
                    imageToSubmesh[assetPath] = sid
                    submeshes[#submeshes + 1] = makeSubmeshNode(assetPath, colorFactor, { 0, 0, 1, 1 }, opts, "clamp_to_edge", "clamp_to_edge")
                end
                return sid
            end

            local function getOrAddRect(resolved, isSolid)
                local sid = getSubmeshId(resolved.image)
                local r = resolved.rect
                local rx, ry, rw, rh = guardPixelRect(r[1], r[2], r[3], r[4], resolved.imagewidth, resolved.imageheight)
                local key = string.format("%d|%g|%g|%g|%g|%s", sid, rx, ry, rw, rh, isSolid and "1" or "0")
                local rid = rectKeyToId[key]
                if rid == nil then
                    rid = #tilesRect
                    rectKeyToId[key] = rid
                    tilesRect[#tilesRect + 1] = {
                        name = resolved.name,
                        submeshId = sid,
                        rect = { rx, ry, rw, rh },
                        collision = isSolid,
                    }
                end
                return rid
            end

            -- Optionally pre-populate all rects from all single-image tilesets so users can paint in Doriax TilemapEditWindow.
            if opts.includeAllTilesetRects then
                for ti = #map.tilesets, 1, -1 do
                    local ts = map.tilesets[ti]
                    if not ts.isCollection and ts.image and ts.tilecount > 0 then
                        for lid = 0, ts.tilecount - 1 do
                            local res = parser.resolveTile(map, ts.firstgid + lid)
                            if res then
                                local tinfo = res.tileInfo
                                local solid = layerIsSolid or (tinfo and (
                                    hasTruthyProperty(tinfo.properties, collPropKeys)
                                    or isFullTileRectCollision(tinfo.collisions, res.tilewidth, res.tileheight)
                                )) or false
                                getOrAddRect(res, solid)
                            end
                        end
                    end
                end
            end

            -- Shift negative tile positions to >= 0 because MeshSystem.cpp clamps negative local positions to 0.
            local minX, minY = 0, 0
            for i = 1, #slice do
                if slice[i].dx < minX then minX = slice[i].dx end
                if slice[i].dy < minY then minY = slice[i].dy end
            end
            local shiftX = (minX < 0) and (-minX) or 0
            local shiftY = (minY < 0) and (-minY) or 0

            local tileEntries = {}
            local maxW, maxH = 0, 0
            local solidTileCount = 0

            for i = 1, #slice do
                local item = slice[i]
                local rid = getOrAddRect(item.resolved, item.collision)
                if item.collision then
                    solidTileCount = solidTileCount + 1
                end
                local lx = item.dx + shiftX
                local ly = item.dy + shiftY
                tileEntries[#tileEntries + 1] = {
                    name = "",
                    rectId = rid,
                    position = { lx, ly },
                    width = item.width,
                    height = item.height,
                }
                if lx + item.width > maxW then maxW = lx + item.width end
                if ly + item.height > maxH then maxH = ly + item.height end
            end

            -- Ensure at least one submesh exists even on an empty tilemap.
            if #submeshes == 0 and #map.tilesets > 0 then
                for ti = #map.tilesets, 1, -1 do
                    if map.tilesets[ti].image then
                        getSubmeshId(map.tilesets[ti].image)
                        break
                    end
                end
            end

            local layerPosX = (layer.offsetx or 0) - shiftX
            local layerPosY = -(layer.offsety or 0) - shiftY

            local components = {
                { "transform", makeTransformNode({ layerPosX, layerPosY, 0 }, nil, nil, layerVisible) },
                { "mesh", makeMeshNode(submeshes, opts, recvLightsOverride) },
                { "tilemap", makeTilemapNode(maxW, maxH, tilesRect, tileEntries, opts) },
            }

            if opts.generateTilemapCollision and solidTileCount > 0 then
                components[#components + 1] = {
                    "body2d",
                    makeBody2DNode("static", {
                        {
                            type = "polygon",
                            source = "entity_tilemap",
                        },
                    }),
                }
                stats.tilemapBodies = stats.tilemapBodies + 1
            end

            local extraChildren = nil
            if attachExtras and (#animatedSpecs > 0 or #flippedSpecs > 0 or #detailedColSpecs > 0) then
                if shiftX ~= 0 or shiftY ~= 0 then
                    local wrapId = allocEntityId()
                    local builtExtras = materializeExtras()
                    if builtExtras then
                        extraChildren = {
                            makeEntityNode(wrapId, partName .. "_extras", {
                                { "transform", makeTransformNode({ shiftX, shiftY, 0 }, nil, nil, layerVisible) },
                            }, builtExtras, false),
                        }
                    end
                else
                    extraChildren = materializeExtras()
                end
            end

            stats.tilemapEntities = stats.tilemapEntities + 1
            stats.totalTiles = stats.totalTiles + #tileEntries
            stats.totalTileRects = stats.totalTileRects + #tilesRect
            if #submeshes > 8 then
                warnings[#warnings + 1] = string.format(
                    "Tilemap '%s' uses %d separate texture submeshes (consider packing images into an atlas to reduce draw calls and MAX_SUBMESHES).",
                    partName, #submeshes
                )
            end
            if #submeshes > stats.maxSubmeshesInEntity then stats.maxSubmeshesInEntity = #submeshes end
            if #tileEntries > stats.maxTilesInEntity then stats.maxTilesInEntity = #tileEntries end
            if #tilesRect > stats.maxRectsInEntity then stats.maxRectsInEntity = #tilesRect end

            return makeEntityNode(partEntityId, partName, components, extraChildren, false)
        end

        if #placedTiles <= MAX_TILES_PER_ENTITY then
            return { buildTilemapPart(layer.name, placedTiles, true) }
        end

        -- Auto-split large layers exceeding Doriax's 16-bit vertex index cap (16383 tiles).
        -- Parts are ordered from bottom to top; attach layer extras to the last part so flipped
        -- tiles render above all parts of this layer while staying below subsequent layers.
        local totalParts = math.ceil(#placedTiles / MAX_TILES_PER_ENTITY)
        local parts = {}
        local partIdx = 0
        local cursor = 1
        while cursor <= #placedTiles do
            partIdx = partIdx + 1
            local slice = {}
            local sliceEnd = math.min(cursor + MAX_TILES_PER_ENTITY - 1, #placedTiles)
            for i = cursor, sliceEnd do
                slice[#slice + 1] = placedTiles[i]
            end
            parts[#parts + 1] = buildTilemapPart(
                string.format("%s_part%d", layer.name, partIdx),
                slice,
                partIdx == totalParts
            )
            cursor = sliceEnd + 1
        end
        stats.splitParts = stats.splitParts + #parts
        warnings[#warnings + 1] = string.format(
            "Layer '%s' has %d tiles (>%d Doriax single-mesh 16-bit index limit); automatically split into %d Tilemap entities.",
            layer.name, #placedTiles, MAX_TILES_PER_ENTITY, #parts
        )
        return parts
    end

    local function convertImageLayer(layer, parentColor, parentVisible)
        if not opts.importImageLayers or not layer.image or layer.image == "" then
            return {}
        end
        stats.imageLayers = stats.imageLayers + 1
        local layerVisible = parentVisible and (layer.visible ~= false)
        local colorFactor = combineColor(parentColor, layer.tintcolor, layer.opacity)
        local renderOrder = nextRenderOrder()

        if layer.repeatx or layer.repeaty then
            warnings[#warnings + 1] = string.format(
                "Image layer '%s' uses repeatx/repeaty, which is not natively infinite-tiled in Doriax SpriteComponent.",
                layer.name
            )
        end

        local texPath = resolveTextureAsset(layer.image)
        local w = (layer.imagewidth and layer.imagewidth > 0) and layer.imagewidth or mapPixelW
        local h = (layer.imageheight and layer.imageheight > 0) and layer.imageheight or mapPixelH
        local px = (layer.offsetx or 0) + w * 0.5
        local py = mapPixelH - ((layer.offsety or 0) + h * 0.5)

        local wrapU = layer.repeatx and "repeat" or "clamp_to_edge"
        local wrapV = layer.repeaty and "repeat" or "clamp_to_edge"
        local submesh = makeSubmeshNode(texPath, colorFactor, { 0, 0, 1, 1 }, opts, wrapU, wrapV)
        local meshNode = makeMeshNode({ submesh }, opts, getReceiveLightsOverride(layer.properties))
        local spriteNode = makeSpriteNode(w, h, opts, "center")

        metadata.layers[#metadata.layers + 1] = {
            id = layer.id,
            name = layer.name,
            type = "imagelayer",
            visible = layerVisible,
            image = texPath,
            renderOrder = renderOrder,
            properties = layer.properties,
        }

        return {
            makeEntityNode(allocEntityId(), layer.name, {
                { "transform", makeTransformNode({ px, py, 0 }, nil, nil, layerVisible) },
                { "mesh", meshNode },
                { "sprite", spriteNode },
            }, nil, false),
        }
    end

    local function convertObjectLayer(layer, parentColor, parentVisible)
        if not opts.importObjectLayers then
            return {}
        end
        stats.objectLayers = stats.objectLayers + 1
        local layerEntityId = allocEntityId()
        local layerVisible = parentVisible and (layer.visible ~= false)
        local colorFactor = combineColor(parentColor, layer.tintcolor, layer.opacity)
        local renderOrder = nextRenderOrder()
        local recvLightsOverride = getReceiveLightsOverride(layer.properties)

        if (layer.parallaxx and layer.parallaxx ~= 1.0) or (layer.parallaxy and layer.parallaxy ~= 1.0) then
            warnings[#warnings + 1] = string.format(
                "Object layer '%s' has parallax (%.2f, %.2f); recorded in companion metadata.",
                layer.name, layer.parallaxx or 1.0, layer.parallaxy or 1.0
            )
        end

        local layerObjects = layer.objects or {}
        if layer.draworder ~= "index" then
            local sorted = {}
            for i = 1, #layerObjects do sorted[i] = layerObjects[i] end
            table.sort(sorted, function(a, b)
                if a.y ~= b.y then return a.y < b.y end
                return (a.id or 0) < (b.id or 0)
            end)
            layerObjects = sorted
        end

        local children = {}

        for i = 1, #layerObjects do
            local obj = layerObjects[i]
            local objVisible = layerVisible and (obj.visible ~= false)
            local objName = (obj.name and obj.name ~= "") and obj.name or (
                (obj.type and obj.type ~= "") and string.format("%s_%d", obj.type, obj.id or i) or string.format("Object_%d", obj.id or i)
            )
            local props = obj.properties or {}
            local rotDeg = obj.rotation or 0
            local rad = math.rad(-rotDeg)
            local cosR, sinR = math.cos(rad), math.sin(rad)

            if obj.gid and obj.gid ~= 0 then
                -- Tile Object: Tiled anchor (x, y) is bottom-left; rotation pivots around bottom-left.
                local gid, flipH, flipV, flipD = geom.decodeGid(obj.gid)
                local resolved = parser.resolveTile(map, gid, obj.resolvedTemplateTileset)
                if resolved then
                    local w = (obj.width and obj.width > 0) and obj.width or resolved.tilewidth
                    local h = (obj.height and obj.height > 0) and obj.height or resolved.tileheight
                    local ax = obj.x
                    local ay = mapPixelH - obj.y
                    local cx = ax + (w * 0.5) * cosR - (h * 0.5) * sinR
                    local cy = ay + (w * 0.5) * sinR + (h * 0.5) * cosR
                    local sx, sy, flagRot = geom.flagsToDoriax2D(flipH, flipV, flipD)

                    -- Optional Body2D on tile object if properties specify bodyType or collision.
                    local extraBody = nil
                    if opts.generateObjectCollisions and (props.bodyType or hasTruthyProperty(props, collPropKeys)) then
                        local btype = tostring(props.bodyType or "static"):lower()
                        if btype ~= "static" and btype ~= "kinematic" and btype ~= "dynamic" then
                            btype = "static"
                        end
                        local shapes = buildObjectPhysicsShapes({
                            shape = "rectangle",
                            width = w,
                            height = h,
                            type = obj.type,
                            name = objName,
                            id = obj.id,
                        }, props, warnings)
                        if #shapes > 0 then
                            extraBody = makeBody2DNode(btype, shapes)
                        end
                    end

                    local objRecvLights = getReceiveLightsOverride(props)
                    if objRecvLights == nil then objRecvLights = recvLightsOverride end

                    local objAnimPayload = nil
                    local objResolved = resolved
                    if resolved.tileInfo and resolved.tileInfo.animation and #resolved.tileInfo.animation > 0 then
                        local animSpec = resolveTileAnimationSpec(resolved, props)
                        if opts.animatedTileMode == "sprite_animation" and animSpec and #animSpec.frameRects >= 2 then
                            objAnimPayload = buildSpriteAnimPayload(
                                animSpec.image, animSpec.frameRects, animSpec.durations, animSpec.imagewidth, animSpec.imageheight,
                                animSpec.speed, animSpec.loop, animSpec.playOnStart,
                                tostring(resolved.tileset and resolved.tileset.name) .. ":" .. tostring(resolved.localId),
                                objName
                            )
                            stats.animatedTilesAsSprites = stats.animatedTilesAsSprites + 1
                        else
                            stats.animatedTilesStatic = stats.animatedTilesStatic + 1
                            if animSpec and animSpec.firstFrameResolved then
                                objResolved = animSpec.firstFrameResolved
                            end
                        end
                    end

                    children[#children + 1] = buildTileSpriteEntity(
                        objName, objResolved, cx, cy, w, h,
                        -rotDeg + flagRot, sx, sy, colorFactor, objVisible, objRecvLights, extraBody, objAnimPayload
                    )
                    stats.objectEntities = stats.objectEntities + 1

                    metadata.objects[#metadata.objects + 1] = {
                        id = obj.id,
                        layer = layer.name,
                        name = objName,
                        type = obj.type,
                        kind = "tile",
                        gid = gid,
                        position = { cx, cy, 0 },
                        width = w,
                        height = h,
                        rotation = -rotDeg,
                        properties = props,
                    }
                end
            else
                -- Shape / Point / Text object.
                local ax = obj.x
                local ay = mapPixelH - obj.y
                local px, py = ax, ay
                if obj.shape == "rectangle" or obj.shape == "ellipse" then
                    local dx = (obj.width or 0) * 0.5
                    local dy = -(obj.height or 0) * 0.5
                    px = ax + dx * cosR - dy * sinR
                    py = ay + dx * sinR + dy * cosR
                elseif obj.shape == "text" then
                    if opts.importTextObjects then
                        -- In Doriax 2D world (ui.flipY=true, pivotBaseline=false), Transform.position is the text box bottom-left.
                        local th = obj.height or 0
                        if th > 0 then
                            px = ax + th * sinR
                            py = ay - th * cosR
                        end
                    else
                        warnings[#warnings + 1] = string.format(
                            "Text object '%s' (id=%d) converted to a marker entity (enable 'Import Text Objects' to emit a Doriax Text entity); text content saved to companion metadata.",
                            objName, obj.id or 0
                        )
                    end
                end

                local comps = {
                    { "transform", makeTransformNode({ px, py, 0 }, geom.quatFromZDeg(-rotDeg), { 1, 1, 1 }, objVisible) },
                }

                if obj.shape == "text" and opts.importTextObjects then
                    local style = obj.textStyle or {}
                    local tr, tg, tb, ta = geom.parseTiledColor(style.color or "#000000")
                    local textColor = {
                        colorFactor[1] * tr,
                        colorFactor[2] * tg,
                        colorFactor[3] * tb,
                        colorFactor[4] * ta,
                    }
                    local customFont = (type(props.font) == "string" and props.font ~= "") and props.font or nil
                    comps[#comps + 1] = { "ui", makeUINode(textColor, opts) }
                    comps[#comps + 1] = { "uilayout", makeUILayoutNode(obj.width, obj.height) }
                    comps[#comps + 1] = { "text", makeTextNode(obj.text, style, obj.width, customFont) }
                    stats.textEntities = stats.textEntities + 1
                elseif opts.generateObjectCollisions and obj.shape ~= "point" and obj.shape ~= "text" then
                    local shapes = buildObjectPhysicsShapes(obj, props, warnings)
                    if #shapes > 0 then
                        local btype = tostring(props.bodyType or "static"):lower()
                        if btype ~= "static" and btype ~= "kinematic" and btype ~= "dynamic" then
                            btype = "static"
                        end
                        comps[#comps + 1] = { "body2d", makeBody2DNode(btype, shapes) }
                    end
                end

                children[#children + 1] = makeEntityNode(allocEntityId(), objName, comps, nil, false)
                stats.objectEntities = stats.objectEntities + 1

                metadata.objects[#metadata.objects + 1] = {
                    id = obj.id,
                    layer = layer.name,
                    name = objName,
                    type = obj.type,
                    kind = obj.shape,
                    position = { px, py, 0 },
                    width = obj.width,
                    height = obj.height,
                    rotation = -rotDeg,
                    text = obj.text,
                    points = obj.points,
                    properties = props,
                }
            end
        end

        metadata.layers[#metadata.layers + 1] = {
            id = layer.id,
            name = layer.name,
            type = "objectgroup",
            visible = layerVisible,
            objectCount = #children,
            renderOrder = renderOrder,
            properties = layer.properties,
        }

        return {
            makeEntityNode(layerEntityId, layer.name, {
                { "transform", makeTransformNode({ layer.offsetx or 0, -(layer.offsety or 0), 0 }, nil, nil, layerVisible) },
            }, children, false),
        }
    end

    local convertLayers
    local function convertGroupLayer(layer, parentColor, parentVisible)
        stats.groupLayers = stats.groupLayers + 1
        local groupEntityId = allocEntityId()
        local groupVisible = parentVisible and (layer.visible ~= false)
        local groupColor = combineColor(parentColor, layer.tintcolor, layer.opacity)
        local children = convertLayers(layer.layers or {}, groupColor, groupVisible)
        return {
            makeEntityNode(groupEntityId, layer.name, {
                { "transform", makeTransformNode({ layer.offsetx or 0, -(layer.offsety or 0), 0 }, nil, nil, groupVisible) },
            }, children, false),
        }
    end

    convertLayers = function(layers, parentColor, parentVisible)
        local out = {}
        for i = 1, #layers do
            local l = layers[i]
            if not (opts.skipHiddenLayers and l.visible == false) then
                local created
                if l.type == "tilelayer" then
                    created = convertTileLayer(l, parentColor, parentVisible)
                elseif l.type == "objectgroup" then
                    created = convertObjectLayer(l, parentColor, parentVisible)
                elseif l.type == "imagelayer" then
                    created = convertImageLayer(l, parentColor, parentVisible)
                elseif l.type == "group" then
                    created = convertGroupLayer(l, parentColor, parentVisible)
                end
                if created then
                    for j = 1, #created do
                        out[#out + 1] = created[j]
                    end
                end
            end
        end
        return out
    end

    local rootId = allocEntityId()
    local rootName = parser.stem(map.sourcePath)
    local rootChildren = convertLayers(map.layers or {}, { 1, 1, 1, 1 }, true)

    local rootEntity = makeEntityNode(rootId, rootName, {
        { "transform", makeTransformNode({ rootOriginOffsetX, rootOriginOffsetY, 0 }, nil, nil, true) },
    }, rootChildren, true)

    -- Build a lightweight structural signature so scene_sync can verify fresh disk reload without parsing YAML.
    local syncSignature = {
        nodeCount = 0,
        tileCountsByPath = {},
    }
    local function collectSignature(nodes, parentPath)
        local nameCounts = {}
        for i = 1, #(nodes or {}) do
            local node = nodes[i]
            local nodeName = ""
            local components, children = nil, nil
            for j = 1, #node do
                local k, v = node[j][1], node[j][2]
                if k == "name" then nodeName = v
                elseif k == "components" then components = v
                elseif k == "children" then children = v
                end
            end
            syncSignature.nodeCount = syncSignature.nodeCount + 1
            local occ = (nameCounts[nodeName] or 0) + 1
            nameCounts[nodeName] = occ
            local seg = nodeName .. "#" .. tostring(occ)
            local path = (parentPath == "") and seg or (parentPath .. "/" .. seg)
            if type(components) == "table" then
                for j = 1, #components do
                    if components[j][1] == "tilemap" then
                        local tm = components[j][2]
                        for m = 1, #tm do
                            if tm[m][1] == "tiles" and type(tm[m][2]) == "table" then
                                syncSignature.tileCountsByPath[path] = #tm[m][2]
                                break
                            end
                        end
                    end
                end
            end
            if type(children) == "table" then
                collectSignature(children, path)
            end
        end
    end
    collectSignature({ rootEntity }, "")

    return {
        yamlText = yaml.dump(rootEntity),
        stats = stats,
        warnings = warnings,
        metadata = metadata,
        syncSignature = syncSignature,
    }
end

return M
