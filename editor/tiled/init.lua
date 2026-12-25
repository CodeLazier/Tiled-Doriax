-- High-level TMX conversion pipeline and per-TMX import config management.
-- Each .tmx file keeps its own sidecar config (<map>.tmx.import.json, excluded from game exports)
-- so right-clicking "Tiled-Doriax -> Update" reuses that exact TMX's saved settings.

local parser = require("tiled.parser")
local converter = require("tiled.converter")
local json = require("tiled.json")
local sceneSync = require("tiled.scene_sync")

local M = {}

M.CONFIG_SUFFIX = ".import.json"
M.CONFIG_SCHEMA_VERSION = 1

local IS_WINDOWS = (package.config:sub(1, 1) == "\\")

local VALID_FILTERS = { nearest = true, linear = true }
local VALID_ALPHA_MODES = { AUTO = true, BLEND = true, MASK = true, ALPHA_OPAQUE = true }
local VALID_FLIP_MODES = { sprite = true, ignore = true }
local VALID_ANIMATED_TILE_MODES = { sprite_animation = true, static_first_frame = true }

local function quoteShell(path)
    if IS_WINDOWS then
        return '"' .. path:gsub('"', '""') .. '"'
    else
        return "'" .. path:gsub("'", "'\\''") .. "'"
    end
end

function M.ensureDir(dirPath)
    local norm = parser.normalizePath(dirPath)
    if norm == "" or norm == "." then return true end
    local cmd
    if IS_WINDOWS then
        local winPath = norm:gsub("/", "\\")
        cmd = 'mkdir ' .. quoteShell(winPath) .. ' 2>NUL'
    else
        cmd = 'mkdir -p ' .. quoteShell(norm) .. ' 2>/dev/null'
    end
    os.execute(cmd)
    return true
end

function M.fileExists(path)
    local f = io.open(path, "rb")
    if f then
        f:close()
        return true
    end
    return false
end

local function openForWrite(path)
    local f, err = io.open(path, "wb")
    if not f then
        M.ensureDir(parser.dirname(path))
        f, err = io.open(path, "wb")
    end
    return f, err
end

function M.copyFileBinary(srcPath, dstPath)
    local fin, err = io.open(srcPath, "rb")
    if not fin then
        return false, "Cannot open source texture '" .. srcPath .. "': " .. tostring(err)
    end
    local fout, werr = openForWrite(dstPath)
    if not fout then
        fin:close()
        return false, "Cannot write destination texture '" .. dstPath .. "': " .. tostring(werr)
    end
    while true do
        local chunk = fin:read(65536)
        if not chunk then break end
        fout:write(chunk)
    end
    fin:close()
    fout:close()
    return true
end

local function writeTextFile(path, content)
    local f, err = openForWrite(path)
    if not f then
        error("Cannot write file '" .. path .. "': " .. tostring(err))
    end
    f:write(content)
    f:close()
end

local function readTextFile(path)
    local f, err = io.open(path, "rb")
    if not f then
        return nil, err
    end
    local s = f:read("*a")
    f:close()
    return s
end

--- Compute path relative to root if filePath is inside root; otherwise return nil.
function M.relativeToRoot(filePath, rootPath)
    local f = parser.normalizePath(filePath)
    local r = parser.normalizePath(rootPath):gsub("/+$", "")
    local fl = IS_WINDOWS and f:lower() or f
    local rl = IS_WINDOWS and r:lower() or r
    if fl == rl then
        return ""
    end
    if fl:sub(1, #rl + 1) == rl .. "/" then
        return f:sub(#rl + 2)
    end
    return nil
end

--- Detect assetsDir from a Doriax project's project.yaml when not passed explicitly.
function M.detectAssetsDir(projectPath)
    if not projectPath or projectPath == "" then
        return "."
    end
    local yamlPath = parser.joinPath(projectPath, "project.yaml")
    local text = readTextFile(yamlPath)
    if not text then
        return "."
    end
    local val = text:match("\nassetsDir:%s*([^\r\n#]+)") or text:match("^assetsDir:%s*([^\r\n#]+)")
    if val then
        val = val:match("^%s*(.-)%s*$"):gsub('^"(.*)"$', "%1"):gsub("^'(.*)'$", "%1")
        if val ~= "" then
            return val
        end
    end
    return "."
end

--- Resolve a TMX path (absolute or project-relative) into an absolute normalized path.
function M.resolveTmxPath(tmxPath, projectPath)
    if parser.isAbsolute(tmxPath) then
        return parser.normalizePath(tmxPath)
    end
    return parser.joinPath(projectPath, tmxPath)
end

--- Return the sidecar per-TMX config path: <tmxPath>.import.json
function M.getConfigPath(tmxPath, projectPath)
    local absTmx = projectPath and M.resolveTmxPath(tmxPath, projectPath) or parser.normalizePath(tmxPath)
    return absTmx .. M.CONFIG_SUFFIX
end

--- Normalize an optional output directory (empty string = TMX sibling folder).
--- Returns project-relative directory path ("" for sibling, "." for project root) and whether the input escaped the project root.
function M.sanitizeOutputDir(rawDir, projectPath)
    local trimmed = (type(rawDir) == "string") and rawDir:match("^%s*(.-)%s*$") or ""
    if trimmed == "" then
        return "", false
    end
    local absDir = parser.isAbsolute(trimmed)
        and parser.normalizePath(trimmed)
        or parser.joinPath(projectPath, trimmed)
    absDir = absDir:gsub("/+$", "")
    local rel = M.relativeToRoot(absDir, projectPath)
    if rel == nil or rel:match("^%.%.") then
        return "", true
    end
    rel = rel:gsub("/+$", "")
    if rel == "" then
        return ".", false
    end
    return rel, false
end

--- Compute the project-relative output .bundle path for a TMX and optional outputDir.
function M.resolveOutputBundlePath(tmxPath, projectPath, outputDir, assetsDir)
    local absTmx = M.resolveTmxPath(tmxPath, projectPath)
    local mapStem = parser.stem(absTmx)
    local cleanDir = M.sanitizeOutputDir(outputDir, projectPath)
    if cleanDir ~= "" then
        if cleanDir == "." then
            return mapStem .. ".bundle"
        end
        return cleanDir .. "/" .. mapStem .. ".bundle"
    end

    local defaultBundleAbs = (absTmx:gsub("%.[^%.]+$", "")) .. ".bundle"
    local defaultBundleRel = M.relativeToRoot(defaultBundleAbs, projectPath)
    if not defaultBundleRel or defaultBundleRel == "" then
        local aDir = (assetsDir and assetsDir ~= "") and assetsDir or M.detectAssetsDir(projectPath)
        local assetsRoot = (aDir == "." or aDir == "") and projectPath or parser.joinPath(projectPath, aDir)
        local fallbackAbs = parser.joinPath(assetsRoot, "maps/" .. mapStem .. ".bundle")
        defaultBundleRel = M.relativeToRoot(fallbackAbs, projectPath) or ("maps/" .. mapStem .. ".bundle")
    end
    return defaultBundleRel
end

--- Build a fresh default per-TMX import config table.
function M.createDefaultConfig(tmxPath, projectPath, assetsDir)
    local defaultBundleRel = M.resolveOutputBundlePath(tmxPath, projectPath, "", assetsDir)

    local opts = {}
    for k, v in pairs(converter.DEFAULT_OPTIONS) do
        opts[k] = v
    end

    return {
        schemaVersion = M.CONFIG_SCHEMA_VERSION,
        outputDir = "",
        outputBundlePath = defaultBundleRel,
        copyExternalTextures = true,
        overwriteTextures = false,
        options = opts,
    }
end

--- Check whether a specific TMX already has a saved sidecar config.
function M.hasMapConfig(tmxPath, projectPath)
    return M.fileExists(M.getConfigPath(tmxPath, projectPath))
end

local function clamp(v, lo, hi)
    if v < lo then return lo end
    if v > hi then return hi end
    return v
end

--- Validate and sanitize options loaded from disk or UI against schema types and enum domains.
local function sanitizeOptions(rawOpts, baseOpts)
    local out = {}
    for k, def in pairs(converter.DEFAULT_OPTIONS) do
        local v = rawOpts and rawOpts[k]
        if v == nil and baseOpts then
            v = baseOpts[k]
        end
        if type(v) ~= type(def) then
            v = def
        end
        out[k] = v
    end
    if not VALID_FILTERS[out.textureFilter] then out.textureFilter = "nearest" end
    if not VALID_ALPHA_MODES[out.alphaMode] then out.alphaMode = "AUTO" end
    if not VALID_FLIP_MODES[out.flippedTileMode] then out.flippedTileMode = "sprite" end
    if not VALID_ANIMATED_TILE_MODES[out.animatedTileMode] then out.animatedTileMode = "sprite_animation" end
    out.alphaCutoff = clamp(out.alphaCutoff, 0.0, 1.0)
    out.textureScaleFactor = clamp(out.textureScaleFactor, 0.0, 1.0)
    out.reserveTiles = math.max(0, math.floor(out.reserveTiles))
    return out
end

--- Ensure output bundle path stays safely inside the Doriax project root and ends with .bundle.
local function sanitizeBundlePath(rawPath, fallbackRel, projectPath)
    local trimmed = (type(rawPath) == "string") and rawPath:match("^%s*(.-)%s*$") or ""
    if trimmed == "" then
        return fallbackRel
    end
    local absPath = parser.isAbsolute(trimmed)
        and parser.normalizePath(trimmed)
        or parser.joinPath(projectPath, trimmed)
    local rel = M.relativeToRoot(absPath, projectPath)
    if not rel or rel == "" or rel:match("^%.%.") then
        return fallbackRel
    end
    if rel:lower():sub(-7) == ".bundle" then
        rel = rel:sub(1, -8) .. ".bundle"
    else
        rel = rel .. ".bundle"
    end
    return rel
end

--- Load a specific TMX's sidecar config merged onto defaults.
---@return table config, boolean exists, string configPath
function M.loadMapConfig(tmxPath, projectPath, assetsDir)
    local cfg = M.createDefaultConfig(tmxPath, projectPath, assetsDir)
    local cfgPath = M.getConfigPath(tmxPath, projectPath)
    if not M.fileExists(cfgPath) then
        return cfg, false, cfgPath
    end

    local raw = readTextFile(cfgPath)
    if not raw or raw == "" then
        return cfg, false, cfgPath
    end

    local ok, decoded = pcall(json.decode, raw)
    if not ok or type(decoded) ~= "table" then
        error("Failed to parse TMX import settings file '" .. cfgPath .. "': " .. tostring(decoded))
    end

    if type(decoded.outputDir) == "string" then
        cfg.outputDir = M.sanitizeOutputDir(decoded.outputDir, projectPath)
        if cfg.outputDir ~= "" then
            cfg.outputBundlePath = M.resolveOutputBundlePath(tmxPath, projectPath, cfg.outputDir, assetsDir)
        elseif type(decoded.outputBundlePath) == "string" and decoded.outputBundlePath ~= "" then
            cfg.outputBundlePath = sanitizeBundlePath(decoded.outputBundlePath, cfg.outputBundlePath, projectPath)
        end
    elseif type(decoded.outputBundlePath) == "string" and decoded.outputBundlePath ~= "" then
        -- Legacy configs stored only outputBundlePath: preserve custom directory if it differed from the TMX folder.
        local legacyRel = sanitizeBundlePath(decoded.outputBundlePath, cfg.outputBundlePath, projectPath)
        local defaultRel = cfg.outputBundlePath
        local cmpA = IS_WINDOWS and legacyRel:lower() or legacyRel
        local cmpB = IS_WINDOWS and defaultRel:lower() or defaultRel
        if cmpA == cmpB then
            cfg.outputDir = ""
            cfg.outputBundlePath = defaultRel
        else
            local legacyDir = parser.dirname(legacyRel)
            cfg.outputDir = M.sanitizeOutputDir(legacyDir, projectPath)
            cfg.outputBundlePath = legacyRel
        end
    end
    if type(decoded.copyExternalTextures) == "boolean" then
        cfg.copyExternalTextures = decoded.copyExternalTextures
    end
    if type(decoded.overwriteTextures) == "boolean" then
        cfg.overwriteTextures = decoded.overwriteTextures
    end
    if type(decoded.options) == "table" then
        cfg.options = sanitizeOptions(decoded.options, cfg.options)
    end

    return cfg, true, cfgPath
end

--- Persist a specific TMX's import config to its sidecar <map>.tmx.import.json file.
function M.saveMapConfig(tmxPath, projectPath, config, assetsDir)
    local defaults = M.createDefaultConfig(tmxPath, projectPath, assetsDir)
    local cfgPath = M.getConfigPath(tmxPath, projectPath)
    local cleanDir = M.sanitizeOutputDir(config.outputDir, projectPath)
    local resolvedBundle
    if cleanDir ~= "" then
        resolvedBundle = M.resolveOutputBundlePath(tmxPath, projectPath, cleanDir, assetsDir)
    else
        resolvedBundle = sanitizeBundlePath(config.outputBundlePath, defaults.outputBundlePath, projectPath)
    end
    local payload = {
        schemaVersion = M.CONFIG_SCHEMA_VERSION,
        outputDir = cleanDir,
        outputBundlePath = resolvedBundle,
        copyExternalTextures = (config.copyExternalTextures ~= false),
        overwriteTextures = (config.overwriteTextures == true),
        options = sanitizeOptions(config.options, defaults.options),
    }

    writeTextFile(cfgPath, json.encode(payload, 2) .. "\n")
    return cfgPath
end

--- Convert a single Tiled .tmx map file into a Doriax .bundle file.
---@param params table {
---   sourcePath: string,
---   projectPath: string,
---   assetsDir?: string,
---   outputBundlePath?: string,
---   copyExternalTextures?: boolean,
---   overwriteTextures?: boolean,
---   options?: table
--- }
---@return table result
function M.convertMapFile(params)
    assert(params and params.sourcePath and params.sourcePath ~= "", "sourcePath is required")
    assert(params.projectPath and params.projectPath ~= "", "projectPath is required")

    local projectPath = parser.normalizePath(params.projectPath)
    local assetsDir = params.assetsDir
    if not assetsDir or assetsDir == "" then
        assetsDir = M.detectAssetsDir(projectPath)
    end
    local assetsRoot = (assetsDir == "." or assetsDir == "") and projectPath or parser.joinPath(projectPath, assetsDir)

    local sourcePath = M.resolveTmxPath(params.sourcePath, projectPath)
    local mapStem = parser.stem(sourcePath)

    local outputBundlePath
    if params.outputBundlePath and params.outputBundlePath ~= "" then
        outputBundlePath = parser.isAbsolute(params.outputBundlePath)
            and parser.normalizePath(params.outputBundlePath)
            or parser.joinPath(projectPath, params.outputBundlePath)
    elseif type(params.outputDir) == "string" and params.outputDir:match("%S") then
        local relOut = M.resolveOutputBundlePath(sourcePath, projectPath, params.outputDir, assetsDir)
        outputBundlePath = parser.joinPath(projectPath, relOut)
    else
        local sibling = (sourcePath:gsub("%.[^%.]+$", "")) .. ".bundle"
        if M.relativeToRoot(sibling, projectPath) then
            outputBundlePath = sibling
        else
            outputBundlePath = parser.joinPath(assetsRoot, "maps/" .. mapStem .. ".bundle")
        end
    end
    if outputBundlePath:lower():sub(-7) == ".bundle" then
        outputBundlePath = outputBundlePath:sub(1, -8) .. ".bundle"
    else
        outputBundlePath = outputBundlePath .. ".bundle"
    end

    local copyExternal = (params.copyExternalTextures ~= false)
    local overwriteTex = (params.overwriteTextures == true)
    local textureDestDir = parser.joinPath(parser.dirname(outputBundlePath), mapStem .. "_textures")

    local map, parseWarnings = parser.parseFile(sourcePath)
    local copiedTextures = {}
    local copyWarnings = {}
    local usedDestNames = {}

    local function assetResolver(absImgPath)
        -- 1. Already inside project assets root: reference directly without copying.
        local existingRel = M.relativeToRoot(absImgPath, assetsRoot)
        if existingRel and existingRel ~= "" then
            return existingRel
        end

        -- 2. External image: copy into <bundleDir>/<mapStem>_textures/ if enabled.
        local baseName = parser.basename(absImgPath)
        local targetName = baseName
        if usedDestNames[targetName:lower()] and usedDestNames[targetName:lower()] ~= absImgPath then
            local idx = 2
            local stem = parser.stem(baseName)
            local ext = parser.extension(baseName)
            while usedDestNames[(stem .. "_" .. idx .. ext):lower()] do
                idx = idx + 1
            end
            targetName = stem .. "_" .. idx .. ext
        end
        usedDestNames[targetName:lower()] = absImgPath

        local dstAbs = parser.joinPath(textureDestDir, targetName)
        if copyExternal then
            if overwriteTex or not M.fileExists(dstAbs) then
                local ok, err = M.copyFileBinary(absImgPath, dstAbs)
                if ok then
                    copiedTextures[#copiedTextures + 1] = dstAbs
                else
                    copyWarnings[#copyWarnings + 1] = err
                end
            end
        else
            copyWarnings[#copyWarnings + 1] = "External texture not copied (copyExternalTextures=false): " .. absImgPath
        end

        local rel = M.relativeToRoot(dstAbs, assetsRoot)
        return rel or targetName
    end

    local previousBundleExisted = M.fileExists(outputBundlePath)
    local converted = converter.convert(map, assetResolver, params.options)
    writeTextFile(outputBundlePath, converted.yamlText)

    local metadataPath = nil
    local opts = params.options or {}
    if opts.exportMetadataJson == true then
        metadataPath = (outputBundlePath:gsub("%.bundle$", "")) .. ".tiled-meta.json"
        writeTextFile(metadataPath, json.encode(converted.metadata, 2) .. "\n")
    end

    local allWarnings = {}
    for i = 1, #parseWarnings do allWarnings[#allWarnings + 1] = parseWarnings[i] end
    for i = 1, #copyWarnings do allWarnings[#allWarnings + 1] = copyWarnings[i] end
    for i = 1, #converted.warnings do allWarnings[#allWarnings + 1] = converted.warnings[i] end

    local projectRelBundle = M.relativeToRoot(outputBundlePath, projectPath) or outputBundlePath

    return {
        sourcePath = sourcePath,
        bundlePath = outputBundlePath,
        projectRelativeBundlePath = projectRelBundle,
        previousBundleExisted = previousBundleExisted,
        syncSignature = converted.syncSignature,
        metadataPath = metadataPath,
        copiedTextures = copiedTextures,
        stats = converted.stats,
        warnings = allWarnings,
    }
end

--- Import a TMX using the given config and persist that config to <map>.tmx.import.json.
function M.importMapWithConfig(tmxPath, projectPath, config, assetsDir)
    local defaults = M.createDefaultConfig(tmxPath, projectPath, assetsDir)
    local cleanDir, escapedProject = M.sanitizeOutputDir(config.outputDir, projectPath)
    local resolvedBundle
    if cleanDir ~= "" then
        resolvedBundle = M.resolveOutputBundlePath(tmxPath, projectPath, cleanDir, assetsDir)
    elseif escapedProject then
        resolvedBundle = defaults.outputBundlePath
    else
        resolvedBundle = sanitizeBundlePath(config.outputBundlePath, defaults.outputBundlePath, projectPath)
    end
    local cleanCfg = {
        schemaVersion = M.CONFIG_SCHEMA_VERSION,
        outputDir = cleanDir,
        outputBundlePath = resolvedBundle,
        copyExternalTextures = (config.copyExternalTextures ~= false),
        overwriteTextures = (config.overwriteTextures == true),
        options = sanitizeOptions(config.options, defaults.options),
    }
    local res = M.convertMapFile({
        sourcePath = tmxPath,
        projectPath = projectPath,
        assetsDir = assetsDir,
        outputBundlePath = cleanCfg.outputBundlePath,
        copyExternalTextures = cleanCfg.copyExternalTextures,
        overwriteTextures = cleanCfg.overwriteTextures,
        options = cleanCfg.options,
    })
    if escapedProject then
        res.warnings[#res.warnings + 1] = "Output directory '" .. tostring(config.outputDir) .. "' is outside the Doriax project root; defaulted to TMX folder."
    end
    res.configPath = M.saveMapConfig(tmxPath, projectPath, cleanCfg, assetsDir)
    res.config = cleanCfg
    return res
end

--- Update a TMX directly by loading its saved per-TMX <map>.tmx.import.json settings.
function M.updateMapFromSavedConfig(tmxPath, projectPath, assetsDir)
    local cfg, exists, cfgPath = M.loadMapConfig(tmxPath, projectPath, assetsDir)
    if not exists then
        return nil, "No saved import settings found for '" .. parser.basename(tmxPath) .. "' (expected '" .. cfgPath .. "'). Run 'Tiled-Doriax -> Import' first."
    end
    local res = M.convertMapFile({
        sourcePath = tmxPath,
        projectPath = projectPath,
        assetsDir = assetsDir,
        outputBundlePath = cfg.outputBundlePath,
        copyExternalTextures = cfg.copyExternalTextures,
        overwriteTextures = cfg.overwriteTextures,
        options = cfg.options,
    })
    res.configPath = cfgPath
    res.config = cfg
    return res, nil
end

M.DEFAULT_OPTIONS = converter.DEFAULT_OPTIONS
M.parser = parser
M.converter = converter
M.sceneSync = sceneSync

return M
