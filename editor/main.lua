-- Doriax Editor Extension: Tiled-Doriax
-- Registers .tmx in the Resources browser with right-click menu:
--   Tiled-Doriax -> Import  (opens per-TMX import settings window, converts & saves <map>.tmx.import.json)
--   Tiled-Doriax -> Update  (re-imports directly using that TMX's saved <map>.tmx.import.json)
-- All settings are stored per-TMX and excluded from game exports.

local tiled = require("tiled")
local parser = tiled.parser

local PLUGIN_DISPLAY_NAME = "Tiled-Doriax"
local WINDOW_TITLE = PLUGIN_DISPLAY_NAME
local GITHUB_REPO_URL = "https://github.com/CodeLazier/Tiled-Doriax"

local FILTER_ITEMS = { "nearest", "linear" }
local ALPHA_ITEMS = { "AUTO", "BLEND", "MASK", "ALPHA_OPAQUE" }
local FLIP_MODES = { "sprite", "ignore" }
local ANIMATED_TILE_MODES = { "sprite_animation", "static_first_frame" }
local ANIMATED_TILE_LABELS = {
    "Animated Sprite (Sprite + SpriteAnimation)",
    "Static First Frame (no animation)",
}

local function readPluginMeta()
    local meta = { version = "unknown", minDoriax = "" }
    local ok, pluginDir = pcall(Editor.pluginPath)
    if not ok or type(pluginDir) ~= "string" or pluginDir == "" then
        return meta
    end
    local f = io.open(parser.joinPath(pluginDir, "doriax-plugin.yaml"), "rb")
    if not f then
        return meta
    end
    local text = f:read("*a") or ""
    f:close()
    local ver = text:match("\nversion:%s*([^\r\n#]+)") or text:match("^version:%s*([^\r\n#]+)")
    local minD = text:match("\nminDoriax:%s*([^\r\n#]+)") or text:match("^minDoriax:%s*([^\r\n#]+)")
    if ver then
        meta.version = ver:match("^%s*(.-)%s*$"):gsub('^"(.*)"$', "%1"):gsub("^'(.*)'$", "%1")
    end
    if minD then
        meta.minDoriax = minD:match("^%s*(.-)%s*$"):gsub('^"(.*)"$', "%1"):gsub("^'(.*)'$", "%1")
    end
    return meta
end

local PLUGIN_META = readPluginMeta()

local function openExternalUrl(url)
    if type(url) ~= "string" or url == "" then
        return
    end
    local noop = function() end
    local isWindows = (package.config:sub(1, 1) == "\\")
    if isWindows then
        -- Use explorer.exe so Windows Job Object cleanup does not terminate the browser.
        pcall(Editor.run, { "explorer.exe", url }, noop)
        return
    end
    local macCheck = io.open("/System/Library/CoreServices/SystemVersion.plist", "rb")
    if macCheck then
        macCheck:close()
        pcall(Editor.run, { "open", url }, noop)
        return
    end
    local escaped = url:gsub("'", "'\\''")
    pcall(Editor.run, "nohup xdg-open '" .. escaped .. "' >/dev/null 2>&1 </dev/null &", noop)
end

local function indexOf(list, val)
    for i = 1, #list do
        if list[i] == val then return i end
    end
    return 1
end

local state = {
    targetTmxPath = "",
    hasSavedConfig = false,
    savedConfigPath = "",
    cfg = nil, -- Holds the active per-TMX config table directly (no duplicated field copies).
    pendingDrop = nil, -- Set when opened via first-time .tmx drag-and-drop into a scene.
    outputDirWarning = "",
    uiNonce = 0,
    lastStatus = "Right-click a .tmx file in Resources -> Tiled-Doriax -> Import.",
    lastWarnings = {},
}

local function getAssetsDir()
    local ok, data = pcall(Editor.call, "get_project_summary", {})
    if ok and type(data) == "table" and type(data.assets_dir) == "string" and data.assets_dir ~= "" then
        return data.assets_dir
    end
    return tiled.detectAssetsDir(Editor.projectPath())
end

local function instantiateBundleInScene(bundleRelPath, sceneId, dropPos)
    local args = { bundle_path = bundleRelPath }
    if sceneId and sceneId > 0 then
        args.scene_id = sceneId
    end
    local ok, data, msg = pcall(Editor.call, "import_bundle_instance", args)
    if not ok or not data then
        Editor.warn("Bundle written to '" .. bundleRelPath .. "', but scene instantiation failed: " .. tostring(msg or data))
        return false
    end
    if dropPos and data.instance_root_id then
        local tArgs = {
            entity_id = data.instance_root_id,
            position = {
                x = dropPos.x or 0,
                y = dropPos.y or 0,
                z = dropPos.z or 0,
            },
        }
        if sceneId and sceneId > 0 then
            tArgs.scene_id = sceneId
        end
        pcall(Editor.call, "set_entity_transform", tArgs)
    end
    Editor.log("Instantiated bundle '" .. bundleRelPath .. "' into scene.")
    return true
end

local function syncSceneInstancesAfterWrite(result)
    if not result or not result.projectRelativeBundlePath then
        return nil
    end
    local report = tiled.sceneSync.syncBundleInstances(Editor.call, {
        bundleRelPath = result.projectRelativeBundlePath,
        syncSignature = result.syncSignature,
    })

    local notes = {}
    if report.replaced > 0 then
        local msg
        if report.preservedLocals > 0 then
            msg = string.format(
                "Synced %d scene instance(s) of '%s' (preserved %d user-created local node(s)).",
                report.replaced,
                result.projectRelativeBundlePath,
                report.preservedLocals
            )
        else
            msg = string.format(
                "Synced %d scene instance(s) of '%s'.",
                report.replaced,
                result.projectRelativeBundlePath
            )
        end
        Editor.log(msg)
        notes[#notes + 1] = msg
    end

    if #report.skipped > 0 then
        for i = 1, #report.skipped do
            local s = report.skipped[i]
            Editor.warn(string.format(
                "Bundle '%s' was updated on disk, but scene instance '%s' in scene '%s' could not be auto-synced (%s).",
                result.projectRelativeBundlePath,
                tostring(s.entityName),
                tostring(s.sceneName),
                tostring(s.reason)
            ))
        end
        notes[#notes + 1] = string.format(
            "Disk bundle '%s' updated, but %d scene instance(s) require manual confirmation (see Output log).",
            result.projectRelativeBundlePath,
            #report.skipped
        )
    end

    for i = 1, #report.warnings do
        Editor.warn(report.warnings[i])
    end

    return report, (#notes > 0 and table.concat(notes, " ") or nil)
end

local function logConversionResult(verb, result)
    local s = result.stats
    local animPart = ""
    if (s.animatedTilesAsSprites or 0) > 0 then
        animPart = string.format(", %d animated sprites", s.animatedTilesAsSprites)
    end
    local summary = string.format(
        "%s '%s' -> '%s' (%d tile layers, %d tiles, %d rects%s, %d objects, %d tilemap colliders, %d textures copied).",
        verb,
        parser.basename(result.sourcePath),
        result.projectRelativeBundlePath,
        s.tileLayers,
        s.totalTiles,
        s.totalTileRects,
        animPart,
        s.objectEntities,
        s.tilemapBodies,
        #result.copiedTextures
    )
    Editor.log(summary)
    for i = 1, #(result.warnings or {}) do
        Editor.warn(result.warnings[i])
    end
    return summary
end

local function safeLoadConfig(tmxPath, projectPath, assetsDir)
    local ok, cfg, exists, cfgPath = pcall(tiled.loadMapConfig, tmxPath, projectPath, assetsDir)
    if ok then
        return cfg, exists, cfgPath
    end
    Editor.warn(tostring(cfg) .. " (falling back to defaults).")
    return tiled.createDefaultConfig(tmxPath, projectPath, assetsDir), false, tiled.getConfigPath(tmxPath, projectPath)
end

local function openImportWindowForTmx(tmxPath, statusHint, pendingDrop)
    local projectPath = Editor.projectPath()
    if not projectPath or projectPath == "" then
        Editor.error("No Doriax project is currently open.")
        return
    end
    if parser.extension(tmxPath) ~= ".tmx" then
        Editor.warn("Only .tmx files are supported (got '" .. tostring(tmxPath) .. "').")
        return
    end

    local cfg, exists, cfgPath = safeLoadConfig(tmxPath, projectPath, getAssetsDir())

    state.targetTmxPath = parser.normalizePath(tmxPath)
    state.hasSavedConfig = exists
    state.savedConfigPath = tiled.relativeToRoot(cfgPath, projectPath) or cfgPath
    state.cfg = cfg
    state.pendingDrop = pendingDrop
    state.outputDirWarning = ""
    state.lastWarnings = {}
    if statusHint then
        state.lastStatus = statusHint
    elseif exists then
        state.lastStatus = "Loaded saved per-TMX settings from '" .. state.savedConfigPath .. "'."
    else
        state.lastStatus = "First import for '" .. parser.basename(tmxPath) .. "': review options and click Import."
    end
    state.uiNonce = state.uiNonce + 1
    Editor.openWindow(WINDOW_TITLE)
end

local function executeWindowImport()
    local projectPath = Editor.projectPath()
    if not projectPath or projectPath == "" then
        state.lastStatus = "Error: No Doriax project is currently open."
        Editor.error(state.lastStatus)
        return
    end
    if state.targetTmxPath == "" or not state.cfg then
        state.lastStatus = "No .tmx file selected. Right-click a .tmx file in Resources -> Tiled-Doriax -> Import."
        return
    end

    local assetsDir = getAssetsDir()
    local ok, result = pcall(tiled.importMapWithConfig, state.targetTmxPath, projectPath, state.cfg, assetsDir)
    if not ok then
        state.lastStatus = "Import failed: " .. tostring(result)
        state.lastWarnings = {}
        Editor.error(state.lastStatus)
        return
    end

    state.cfg = result.config or state.cfg
    state.hasSavedConfig = true
    state.savedConfigPath = tiled.relativeToRoot(result.configPath, projectPath) or result.configPath
    state.lastWarnings = result.warnings or {}
    local summary = logConversionResult("Imported", result)
    if result.previousBundleExisted then
        local _, syncNote = syncSceneInstancesAfterWrite(result)
        if syncNote then
            summary = summary .. "\n" .. syncNote
        end
    end
    if state.pendingDrop then
        local dropInfo = state.pendingDrop
        state.pendingDrop = nil
        if instantiateBundleInScene(result.projectRelativeBundlePath, dropInfo.sceneId, dropInfo.position) then
            summary = summary .. "\nInstantiated bundle at dropped scene position."
        end
    end
    state.lastStatus = summary
    Editor.closeWindow(WINDOW_TITLE)
end

local function updateTmxFiles(tmxFiles)
    local projectPath = Editor.projectPath()
    if not projectPath or projectPath == "" then
        Editor.error("No Doriax project is currently open.")
        return
    end

    local assetsDir = getAssetsDir()
    local updated = 0
    local missing = {}

    for i = 1, #tmxFiles do
        local f = tmxFiles[i]
        if not tiled.hasMapConfig(f, projectPath) then
            missing[#missing + 1] = f
        else
            local ok, res, err = pcall(tiled.updateMapFromSavedConfig, f, projectPath, assetsDir)
            if not ok then
                Editor.error("Update failed for '" .. f .. "': " .. tostring(res))
            elseif not res then
                Editor.warn(tostring(err))
            else
                updated = updated + 1
                local summary = logConversionResult("Updated", res)
                local _, syncNote = syncSceneInstancesAfterWrite(res)
                if syncNote then
                    summary = summary .. "\n" .. syncNote
                end
                if parser.normalizePath(f) == state.targetTmxPath then
                    state.cfg = res.config or state.cfg
                    state.lastWarnings = res.warnings or {}
                    state.lastStatus = summary
                end
            end
        end
    end

    if #missing == 1 and #tmxFiles == 1 then
        openImportWindowForTmx(
            missing[1],
            "No saved settings found for '" .. parser.basename(missing[1]) .. "'. Configure options below and click Import."
        )
    elseif #missing > 0 then
        for i = 1, #missing do
            Editor.warn("Skipped '" .. missing[i] .. "' (no saved settings). Run 'Tiled-Doriax -> Import' first.")
        end
    end

    if #tmxFiles > 1 then
        Editor.log(string.format("Batch update complete (%d updated, %d missing settings).", updated, #missing))
    end
end

local function collectSelectedTmx(ctx)
    local out = {}
    if not ctx or not ctx.files then
        return out
    end
    for i = 1, #ctx.files do
        local f = ctx.files[i]
        if parser.extension(f) == ".tmx" then
            out[#out + 1] = f
        end
    end
    return out
end

local function drawAboutSection(nonce, defaultOpen)
    UI.spacing()
    UI.separator()
    if UI.collapsingHeader("About##" .. nonce, defaultOpen) then
        UI.text(string.format("%s  v%s", PLUGIN_DISPLAY_NAME, PLUGIN_META.version))
        UI.textWrapped("Zero-dependency pure Lua 5.5 Tiled (.tmx) to Doriax (.bundle) importer with per-TMX settings and automatic scene sync.")
        if PLUGIN_META.minDoriax ~= "" then
            UI.textDisabled("Minimum Doriax version: " .. PLUGIN_META.minDoriax)
        end
        UI.textDisabled("GitHub: " .. GITHUB_REPO_URL)
        if UI.button("Open GitHub Repository") then
            openExternalUrl(GITHUB_REPO_URL)
        end
    end
end

local function drawWindow()
    local cfg = state.cfg
    local nonce = tostring(state.uiNonce)
    if state.targetTmxPath == "" or not cfg then
        UI.textWrapped("No Tiled (.tmx) map is currently selected.")
        UI.spacing()
        UI.textDisabled("In the Resources browser, right-click any .tmx file and choose:")
        UI.textDisabled("  Tiled-Doriax -> Import   (configure and import this TMX)")
        UI.textDisabled("  Tiled-Doriax -> Update   (re-import using its saved per-TMX settings)")
        drawAboutSection(nonce, true)
        return
    end

    local opts = cfg.options

    UI.text("Source TMX: " .. state.targetTmxPath)
    if state.hasSavedConfig then
        UI.textDisabled("Per-TMX Settings: " .. state.savedConfigPath .. " (excluded from export)")
    else
        UI.textDisabled("Per-TMX Settings: will be saved to " .. state.savedConfigPath .. " on Import")
    end
    UI.separator()

    -- Section 1: Output & Textures
    if UI.collapsingHeader("Output and Textures##" .. nonce, true) then
        local projectPath = Editor.projectPath() or ""
        local assetsDir = getAssetsDir()
        local newOutputDir, dirChanged = UI.inputPath("Output Directory (optional)", cfg.outputDir or "", true)
        if dirChanged or newOutputDir ~= (cfg.outputDir or "") then
            local raw = (type(newOutputDir) == "string") and newOutputDir or ""
            local trimmed = raw:match("^%s*(.-)%s*$")
            if trimmed == "" then
                cfg.outputDir = ""
                state.outputDirWarning = ""
            elseif projectPath ~= "" then
                local cleanDir, escaped = tiled.sanitizeOutputDir(trimmed, projectPath)
                if escaped then
                    state.outputDirWarning = "Selected directory must be inside the current Doriax project (using TMX folder)."
                    -- If chosen via Browse (absolute path), reset immediately; if typed manually, keep text so user can edit.
                    cfg.outputDir = parser.isAbsolute(trimmed) and "" or raw
                else
                    -- Convert absolute Browse results to project-relative; preserve relative typing as-is so trailing '/' isn't eaten.
                    cfg.outputDir = parser.isAbsolute(trimmed) and cleanDir or raw
                    state.outputDirWarning = ""
                end
            else
                cfg.outputDir = raw
                state.outputDirWarning = ""
            end
            if projectPath ~= "" then
                cfg.outputBundlePath = tiled.resolveOutputBundlePath(state.targetTmxPath, projectPath, cfg.outputDir, assetsDir)
            end
        end
        if (cfg.outputDir or "") ~= "" then
            UI.sameLine()
            if UI.button("Use TMX Folder") then
                cfg.outputDir = ""
                state.outputDirWarning = ""
                if projectPath ~= "" then
                    cfg.outputBundlePath = tiled.resolveOutputBundlePath(state.targetTmxPath, projectPath, "", assetsDir)
                end
            end
        end
        UI.textDisabled("Leave empty to export next to the source .tmx file.")
        if state.outputDirWarning ~= "" then
            UI.textWrapped("Warning: " .. state.outputDirWarning)
        end
        local previewBundle = (projectPath ~= "")
            and tiled.resolveOutputBundlePath(state.targetTmxPath, projectPath, cfg.outputDir, assetsDir)
            or (cfg.outputBundlePath or "")
        UI.textDisabled("Output Bundle: " .. previewBundle)
        if opts.exportMetadataJson then
            UI.textDisabled("Output Metadata: " .. (previewBundle:gsub("%.bundle$", ".tiled-meta.json")))
        end
        cfg.copyExternalTextures = UI.checkbox("Copy external textures into project assets", cfg.copyExternalTextures)
        cfg.overwriteTextures = UI.checkbox("Overwrite existing copied textures", cfg.overwriteTextures)
        opts.exportMetadataJson = UI.checkbox("Export companion .tiled-meta.json (custom properties & animations)", opts.exportMetadataJson)
    end

    UI.spacing()

    -- Section 2: Doriax Tilemap & Rendering Options
    if UI.collapsingHeader("Tilemap and Rendering Options##" .. nonce, true) then
        opts.textureFilter = FILTER_ITEMS[UI.combo("Texture Filter", indexOf(FILTER_ITEMS, opts.textureFilter), FILTER_ITEMS)]
        opts.alphaMode = ALPHA_ITEMS[UI.combo("Material Alpha Mode", indexOf(ALPHA_ITEMS, opts.alphaMode), ALPHA_ITEMS)]
        if opts.alphaMode == "MASK" then
            opts.alphaCutoff = UI.sliderFloat("Alpha Cutoff", opts.alphaCutoff, 0.0, 1.0)
        end
        opts.textureScaleFactor = UI.sliderFloat("Texture Scale Factor (UV inset px)", opts.textureScaleFactor, 0.0, 1.0)
        opts.reserveTiles = UI.inputInt("Reserve Dynamic Tiles", opts.reserveTiles)
        if opts.reserveTiles < 0 then opts.reserveTiles = 0 end

        opts.automaticFlipY = UI.checkbox("Automatic Flip Y (recommended for 2D/3D scenes)", opts.automaticFlipY)
        if not opts.automaticFlipY then
            opts.flipY = UI.checkbox("Manual Flip Y", opts.flipY)
        end
        opts.includeAllTilesetRects = UI.checkbox("Include all unused tileset rects (for Doriax Tilemap Editor painting)", opts.includeAllTilesetRects)

        opts.receiveLights = UI.checkbox("Receive Lights (enable for Light2D / 3D lighting)", opts.receiveLights)
        opts.receiveIBL = UI.checkbox("Receive IBL", opts.receiveIBL)
        opts.castShadows = UI.checkbox("Cast Shadows", opts.castShadows)
        opts.receiveShadows = UI.checkbox("Receive Shadows", opts.receiveShadows)
        opts.transparent = UI.checkbox("Transparent", opts.transparent)
        opts.autoTransparency = UI.checkbox("Auto Transparency", opts.autoTransparency)
    end

    UI.spacing()

    -- Section 3: Layering, Animated & Flipped Tiles, Coordinates
    if UI.collapsingHeader("Layers and Coordinates##" .. nonce, false) then
        UI.textDisabled("Draw order follows Doriax scene hierarchy (later siblings and children render on top).")
        opts.animatedTileMode = ANIMATED_TILE_MODES[UI.combo("Animated Tile Mode", indexOf(ANIMATED_TILE_MODES, opts.animatedTileMode), ANIMATED_TILE_LABELS)]
        UI.textDisabled("Animated Sprite: Sprite + SpriteAnimation child (auto-plays with TMX frame durations); Static First Frame: no animation.")
        opts.flippedTileMode = FLIP_MODES[UI.combo("Flipped/Rotated Tile Mode", indexOf(FLIP_MODES, opts.flippedTileMode), FLIP_MODES)]
        UI.textDisabled("sprite: promote flipped tiles to child Sprite entities (accurate); ignore: keep in Tilemap.")
        opts.skipHiddenLayers = UI.checkbox("Skip hidden Tiled layers", opts.skipHiddenLayers)
        opts.centerMapOrigin = UI.checkbox("Center map root around origin (0, 0)", opts.centerMapOrigin)
        opts.importObjectLayers = UI.checkbox("Import Object Layers (tile objects, markers, triggers)", opts.importObjectLayers)
        if opts.importObjectLayers then
            opts.importTextObjects = UI.checkbox("Import Text Objects as Doriax Text (color, size, align, wrap)", opts.importTextObjects)
        end
        opts.importImageLayers = UI.checkbox("Import Image Layers (as Sprite entities)", opts.importImageLayers)
    end

    UI.spacing()

    -- Section 4: 2D Physics & Collisions
    if UI.collapsingHeader("Physics and Body2D Collisions##" .. nonce, false) then
        opts.generateTilemapCollision = UI.checkbox("Generate Body2D for solid Tilemap tiles (merged boxes)", opts.generateTilemapCollision)
        opts.collisionPropertyNames = UI.inputText("Solid Property Names", opts.collisionPropertyNames)
        opts.collisionLayerKeywords = UI.inputText("Solid Layer Keywords", opts.collisionLayerKeywords)
        opts.detailedTileCollisions = UI.checkbox("Generate detailed Body2D for non-full-tile shapes", opts.detailedTileCollisions)
        opts.generateObjectCollisions = UI.checkbox("Generate Body2D for Object Layer shapes", opts.generateObjectCollisions)
    end

    UI.separator()

    if UI.button(state.pendingDrop and "Import & Place in Scene" or "Import") then
        executeWindowImport()
    end
    UI.sameLine()
    if UI.button("Reset to Defaults") then
        local projectPath = Editor.projectPath()
        if projectPath and projectPath ~= "" then
            state.cfg = tiled.createDefaultConfig(state.targetTmxPath, projectPath, getAssetsDir())
            state.outputDirWarning = ""
            state.lastStatus = "Reset options to defaults (click Import to apply and save)."
        end
    end

    UI.spacing()
    UI.textWrapped(state.lastStatus)
    if #state.lastWarnings > 0 then
        UI.spacing()
        UI.textDisabled(string.format("Warnings (%d):", #state.lastWarnings))
        local limit = math.min(#state.lastWarnings, 12)
        for i = 1, limit do
            UI.textWrapped("- " .. state.lastWarnings[i])
        end
        if #state.lastWarnings > limit then
            UI.textDisabled(string.format("... and %d more warnings (see Output log).", #state.lastWarnings - limit))
        end
    end

    drawAboutSection(nonce, false)
end

-- ============================================================
-- Register Exclusions, Import Window, .tmx Asset Type, and File Context Menu
-- ============================================================

-- Exclude Tiled source files and per-TMX sidecar import settings from game exports.
pcall(Editor.excludeFromExport, { "*.tmx", "*.tsx", "*.tx", "*.tmx.import.json" })

-- Import configuration window (closed by default; opened via Resources right-click -> Tiled-Doriax -> Import).
Editor.addWindow(WINDOW_TITLE, drawWindow, false)

-- Register .tmx asset type in Resources browser with custom Tiled icon.
local okAsset, errAsset = pcall(Editor.addAssetType, {
    name = PLUGIN_DISPLAY_NAME,
    extensions = { ".tmx" },
    icon = "editor/icons/tiled-icon.png",
    shipSource = false,
    open = function(path)
        openImportWindowForTmx(path)
    end,
    drop = function(path, drop)
        local projectPath = Editor.projectPath()
        if not projectPath or projectPath == "" then
            return
        end
        if not tiled.hasMapConfig(path, projectPath) then
            local dropPos = drop and drop.position
            local pendingDrop = {
                sceneId = drop and drop.sceneId or nil,
                position = dropPos and {
                    x = dropPos.x or 0,
                    y = dropPos.y or 0,
                    z = dropPos.z or 0,
                } or nil,
            }
            openImportWindowForTmx(
                path,
                "First import on drop for '" .. parser.basename(path) .. "': review options and click Import to place it at the dropped position.",
                pendingDrop
            )
            return
        end
        local assetsDir = getAssetsDir()
        local cfg = safeLoadConfig(path, projectPath, assetsDir)
        local ok, result = pcall(tiled.importMapWithConfig, path, projectPath, cfg, assetsDir)
        if not ok then
            Editor.error("Drop import failed for '" .. path .. "': " .. tostring(result))
            return
        end
        logConversionResult("Imported on drop", result)
        instantiateBundleInScene(result.projectRelativeBundlePath, drop.sceneId, drop.position)
    end,
})
if not okAsset then
    Editor.error("Failed to register .tmx asset type: " .. tostring(errAsset))
end

-- Register Resources file browser right-click context submenu: Tiled-Doriax -> Import / Update.
local okImport, errImport = pcall(Editor.addContextItem, "file", PLUGIN_DISPLAY_NAME .. "/Import", function(ctx)
    local tmxFiles = collectSelectedTmx(ctx)
    if #tmxFiles == 0 then
        Editor.warn("Please right-click a .tmx file.")
        return
    end
    if #tmxFiles > 1 then
        Editor.warn("Multiple .tmx files selected; opening Import settings for '" .. parser.basename(tmxFiles[1]) .. "'.")
    end
    openImportWindowForTmx(tmxFiles[1])
end)
if not okImport then
    Editor.error("Failed to register context menu '" .. PLUGIN_DISPLAY_NAME .. "/Import': " .. tostring(errImport))
end

local okUpdate, errUpdate = pcall(Editor.addContextItem, "file", PLUGIN_DISPLAY_NAME .. "/Update", function(ctx)
    local tmxFiles = collectSelectedTmx(ctx)
    if #tmxFiles == 0 then
        Editor.warn("Please right-click one or more .tmx files.")
        return
    end
    updateTmxFiles(tmxFiles)
end)
if not okUpdate then
    Editor.error("Failed to register context menu '" .. PLUGIN_DISPLAY_NAME .. "/Update': " .. tostring(errUpdate))
end

Editor.on("projectClosed", function()
    state.targetTmxPath = ""
    state.hasSavedConfig = false
    state.savedConfigPath = ""
    state.cfg = nil
    state.pendingDrop = nil
    state.outputDirWarning = ""
    state.lastWarnings = {}
end)

Editor.log(PLUGIN_DISPLAY_NAME .. " plugin loaded.")
