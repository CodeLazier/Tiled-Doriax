# Tiled-Doriax - Tiled TMX Importer for Doriax Engine

A zero-dependency pure Lua 5.5 Doriax Editor plugin that converts native **Tiled `.tmx`** maps into drag-and-drop **Doriax `.bundle` prefabs** powered by `TilemapComponent`, `MeshComponent`, `Body2DComponent`, and `SpriteComponent`.

> 中文文档请查看 [README_CN.md](./README_CN.md)

---

## Highlights

- **TMX-Native & Zero External Dependencies**: Pure Lua 5.5 implementations of XML, Base64, RFC 1950/1951/1952 (`zlib` / `DEFLATE` / `gzip`), image dimension probing (PNG/JPEG/BMP/GIF/WebP), Box2D polygon ear-clipping triangulation, and Doriax-compatible YAML emission. Does **not** require `tiled.exe`, Node.js, or Python.
- **Resources Browser First Workflow**: Registers `.tmx` as a native asset type (`Tiled-Doriax`) in Doriax's **Resources** browser with a right-click submenu **`Tiled-Doriax`**:
  - **`Tiled-Doriax → Import`**: Opens the **`Tiled-Doriax`** import configuration window for that specific `.tmx`, lets you optionally pick a custom **Output Directory** (empty = same folder as `.tmx`), converts it into a `.bundle` (plus optional `.tiled-meta.json`), and saves a per-TMX sidecar config (`<map>.tmx.import.json`). Drag the generated `.bundle` into any scene manually whenever you want to place an instance.
  - **`Tiled-Doriax → Update`**: Directly re-imports one or multiple selected `.tmx` files using each TMX's own saved `<map>.tmx.import.json` settings (including its configured output directory), and **automatically force-syncs matching bundle instances** in all open scenes — replacing all bundle-owned (matching-name) nodes with the updated `.bundle` while **preserving all user-created local child entities** (including their IDs, components, local transforms, and relative draw order).
- **Per-TMX Settings (Excluded from Game Exports)**: Import options belong to each individual `.tmx` file (stored beside it in `<map>.tmx.import.json`), never shared globally. Raw `.tmx`, `.tsx`, `.tx`, and `.tmx.import.json` files are automatically excluded from game exports via `Editor.excludeFromExport`.
- **No Top-Bar `Plugins` Submenu Clutter**: All actions live directly on `.tmx` files in the Resources browser under `Tiled-Doriax`.
- **Animated Tiles (`Sprite` + `SpriteAnimation`)**: Converts Tiled `<animation>` tiles (both in Tile Layers and Object Layers) into `Sprite` entities with auto-playing `SpriteAnimation` children (`state: Running`, exact TMX millisecond frame durations), and offers a `static_first_frame` option when static output is preferred.
- **Drag-and-Drop `.bundle` Output & Full `TilemapComponent` Coverage**: Multi-layer maps become multiple child `Tilemap` entities under a single bundle root, supporting `automaticFlipY`, `flipY`, `textureScaleFactor`, `reserveTiles`, optional full-tileset `tilesRect` export, multi-tileset `submeshes`, `Body2D` `entity_tilemap` merged box collisions, lighting/shadow/transparency/filter options, and automatic `>16,383`-tile layer splitting.

---

## Installation

### Option 1: Global Plugins Directory (Recommended)

Copy this plugin folder into your platform's global Doriax plugins directory so it is available in every project automatically:

- **Windows**: `%APPDATA%\Doriax\plugins\Tiled-Doriax\`
- **macOS**: `~/Library/Application Support/Doriax/plugins/Tiled-Doriax/`
- **Linux**: `${XDG_CONFIG_HOME:-~/.config}/doriax/plugins/Tiled-Doriax/`

Then restart Doriax Editor or click **Project → Reload Plugins**.

### Option 2: Per-Project Plugin

Copy this plugin folder into `<YourDoriaxProject>/plugins/Tiled-Doriax/` and reload plugins in the editor.

---

## Usage Workflows

1. **First-Time Import (`Tiled-Doriax → Import`)**
   - Put your `.tmx` map (and any `.tsx` / `.tx` / images) in your project's Resources folder.
   - Right-click the `.tmx` file in **Resources** and select **`Tiled-Doriax → Import`** (or double-click the `.tmx` file).
   - Adjust the optional **Output Directory** (leave empty to export next to the `.tmx`, or browse to a target directory inside the project for `.bundle` and `.tiled-meta.json`) and Doriax Tilemap / animated tile / rendering / coordinate / 2D physics options for this specific map.
   - Click **Import**. The plugin generates `<map>.bundle` (plus optional `<map>.tiled-meta.json`) and saves this map's settings to **`<map>.tmx.import.json`**.
   - Drag the generated `.bundle` from **Resources** directly into any 2D or 3D scene.

2. **Fast Re-Import & Automatic Scene Instance Sync (`Tiled-Doriax → Update`)**
   - After editing and saving the `.tmx` in Tiled, right-click the `.tmx` file (or multi-select several `.tmx` files) in **Resources** and click **`Tiled-Doriax → Update`**.
   - Each `.tmx` is immediately re-converted using its own saved `<map>.tmx.import.json` settings.
   - **Automatic scene sync**: for every open scene containing instances of that `.bundle`:
     - **Bundle-owned (matching-name) nodes** are forcefully replaced with the updated `.bundle` contents while preserving root placement (parent, sibling hierarchy order, position/rotation/scale, visibility, name, and `onDemand`).
     - **User-created local child entities** (`in_bundle == false`, placed under the bundle root or any bundle layer) are **preserved intact** (same entity IDs, components, scripts, subtrees, local transforms, and relative draw order) and migrated under the matching named parent in the new instance (falling back to the bundle root with a warning if that layer was removed in Tiled).
     - Instances nested inside another parent bundle or blocked by unsaved in-memory bundle edits (`bundle.isModified`) are safely left untouched with a clear warning.
   - If you run **Update** on a single `.tmx` that has never been imported before, the plugin opens the **`Tiled-Doriax`** window so you can confirm its initial settings.

3. **Direct Drag-and-Drop of `.tmx` into a Scene**
   - If the `.tmx` has **no saved `<map>.tmx.import.json`** yet (first-time import), dragging it into a scene opens the **`Tiled-Doriax`** import settings window; once you click **Import & Place in Scene**, it generates the `.bundle`, saves the config, and automatically instantiates the bundle at the dropped position.
   - If the `.tmx` **already has saved settings**, dragging it into a scene immediately re-imports/updates the `.bundle` using its saved config and instantiates it at the drop position.

> Export hygiene: `*.tmx`, `*.tsx`, `*.tx`, and `*.tmx.import.json` are automatically registered in `Editor.excludeFromExport` so they are never shipped in exported builds.

---

## Supported Features Matrix

| Category | Feature | Status | Details / Mapping in Doriax |
| :--- | :--- | :---: | :--- |
| **Map Format** | TMX (`.tmx` XML) | Full | Native pure Lua XML parser; `.tmx` registered as a native Resources asset type |
| | JSON / TMJ (`.tmj`, `.json`, `.tsj`, `.tj`) | Unsupported | Intentionally removed to keep the plugin TMX-native and low-complexity |
| **Layer Encoding & Compression** | CSV | Full | Native parser |
| | Base64 (uncompressed) | Full | Native pure Lua Base64 |
| | Base64 + `zlib` | Full | Native pure Lua RFC 1950/1951 decompressor |
| | Base64 + `gzip` | Full | Native pure Lua RFC 1952 decompressor |
| | Legacy XML `<tile gid="..."/>` | Full | Native parser |
| | Base64 + `zstd` | Unsupported | Intentionally unsupported (zero external dependency, no `tiled.exe` CLI); re-save in Tiled as `zlib`, `gzip`, uncompressed Base64, or `CSV` |
| **Map Projections** | Orthogonal (`orthogonal`) | Full | Exact pixel placement + Y-up flip + tall-tile bottom alignment |
| | Isometric (`isometric`) | Full | Projected to Doriax free-position `TileData` quads |
| | Staggered (`staggered`, X/Y, odd/even) | Full | Projected to Doriax free-position `TileData` quads |
| | Hexagonal (`hexagonal`) | Unsupported | Intentionally unsupported to reduce complexity (rejected with a clear error) |
| | Render Order (`right-down`, `right-up`, `left-down`, `left-up`) | Full | Preserves painter's draw order inside `tiles[]` |
| | Infinite Maps (`infinite="1"`, `<chunk>`) | Full | Negative chunk coords shifted to `>= 0` locally with inverse compensation on `Transform.position` |
| **Tilesets** | Embedded & External `.tsx` | Full | Automatic relative path resolution |
| | `margin`, `spacing`, `columns`, `tileoffset` | Full | Exact pixel rects + per-tileset offsets |
| | Multiple Tilesets in One Layer | Full | Mapped to multiple `MeshComponent.submeshes[]` on the same Tilemap entity |
| | Image Collection Tilesets (`columns="0"`) | Full | Supported both as Tile Objects (`Sprite`) and multi-submesh Tile Layers |
| **Layers** | Multi-Layer Tile Maps (`layer`) | Full | **Each Tiled tile layer is converted into a separate child `Tilemap` entity** under the bundle root (`Transform` + `MeshComponent` + `TilemapComponent` + optional `Body2DComponent`). Draw order follows Doriax's scene hierarchy order (later siblings and children render on top; all entities stay at `Z = 0`) with independent opacity, tint, visibility, offset, and collisions |
| | Group Layers (`group`) | Full | Nested parent `Entity` inheriting `offset`, `visible`, `opacity`, and `tintcolor` |
| | Object Layers (`objectgroup`) | Full | Container `Entity` + child entities for Tile Objects (`Sprite`), Rect/Ellipse/Polygon/Polyline (`Transform` + optional `Body2D`), Points, and optional Doriax `Text` entities (`importTextObjects`, off by default) |
| | Image Layers (`imagelayer`) | Full | `Entity` with `Transform` + `MeshComponent` + `SpriteComponent` |
| | Layer `opacity`, `tintcolor`, `visible`, `offsetx/y` | Full | Mapped to `material.baseColorFactor`, `Transform.visible`, `Transform.position` |
| | Large Layers (`> 16,383` rendered tiles) | Full | Automatically split into multiple Tilemap child entities (`<Layer>_part1`, `_part2`, ...) to stay within Doriax's 16-bit index buffer limit |
| **Tile Transforms & Animations** | Animated Tiles (`<animation>`, Tile Layers & Tile Objects) | Configurable | **`sprite_animation` mode (default)**: converts animated tiles to `Sprite` entities (`framesRect` deduplicated up to Doriax's `MAX_SPRITE_FRAMES=32`) + auto-playing `SpriteAnimation` child (`action.state: Running`, exact TMX millisecond `framesTime`, optional custom `speed`/`loop`/`playOnStart` properties).<br>**`static_first_frame` mode**: renders the first frame statically with no `SpriteAnimation`. |
| | Horizontal / Vertical / Diagonal Flip (8 orthogonal orientations) | Configurable | **`sprite` mode (default)**: promotes flipped tiles to child `Sprite` entities with exact scale/rotation.<br>**`ignore` mode**: keeps inside `TilemapComponent` without flip (warns). |
| **Doriax Tilemap Options** | `automaticFlipY`, `flipY`, `textureScaleFactor`, `reserveTiles` | Full | Stored per-TMX in `<map>.tmx.import.json` |
| | `includeAllTilesetRects` | Full | Optional: emit every tileset rect into `tilesRect[]` so you can keep painting in Doriax's built-in Tilemap Editor |
| | Texture `minFilter`/`magFilter`, `CLAMP_TO_EDGE` | Full | Supports `nearest` (pixel art) and `linear`; defaults to `clamp_to_edge` to prevent atlas bleeding |
| | Material `alphaMode`, `alphaCutoff`, `receiveLights`, `receiveIBL`, `castShadows`, `receiveShadows`, `transparent`, `autoTransparency` | Full | Configurable per-TMX and overridable per-layer via custom property (`receiveLights`) |
| **2D Physics (`Body2D`)** | Native Tilemap Merged Collisions (`source: entity_tilemap`) | Full | Triggered by solid layer keywords, layer/tile `collision`/`solid` properties, or full-tile Collision Editor rects |
| | Non-Full-Tile Collision Shapes (slopes, half-tiles, circles) | Full | Generated as child `Body2D` entities; concave or `>8`-vertex polygons are auto-triangulated via ear-clipping for Box2D |
| | Object Layer Colliders & Sensors (`Trigger` / `sensor=true`) | Full | Supports Rectangles, Circles, Polygons (ear-clipped), Polylines (`segment`/`chain`), and custom `bodyType`/`friction`/`restitution`/`density` |
| **Templates & Metadata** | External Object Templates (`.tx`) | Full | Loaded and merged with instance overrides |
| | Custom Properties (Map / Layer / Tile / Object) | Metadata + Hooks | Physics/render keys applied directly; all properties exported to `<map>.tiled-meta.json` |

---

## Unsupported or Partially Supported Features

| Feature | Limitation & Reason | Recommended Workaround |
| :--- | :--- | :--- |
| **JSON / TMJ / TSJ / TJ Map Formats** | Unsupported because native `.tmx` / `.tsx` / `.tx` XML is already fully supported. | Save maps directly in Tiled's native `.tmx` (and `.tsx` / `.tx`) format. |
| **Hexagonal Maps (`orientation="hexagonal"`)** | Intentionally not supported to keep the importer focused and maintainable (hex grids require 60°/120° tile rotation flags, non-rectangular collision geometry, and staggered edge rules). | Rejected immediately with a clear error; use `orthogonal`, `isometric`, or `staggered` maps instead. |
| **Base64 + `zstd` Compression** | Intentionally not supported (pure Lua has no built-in Zstandard decoder, and external `tiled.exe` CLI dependencies are intentionally omitted). | In Tiled **Map → Map Properties → Tile Layer Format**, switch to **Base64 (zlib compressed)**, **Base64 (gzip compressed)**, **Base64 (uncompressed)**, or **CSV**. |
| **Per-tile Flip/Rotation inside `TilemapComponent`** | Doriax's `TileData` struct (`engine/core/component/TilemapComponent.h`) only stores `{name, rectId, position, width, height}` with no flip/rotation flags. | Use the default **`flippedTileMode = sprite`** to accurately promote flipped tiles to child `Sprite` entities, or pre-bake flipped variants in your tileset atlas. |
| **Cross-Texture Animated Tiles (Image Collection Animations)** | Doriax `SpriteComponent` binds a single texture per sprite, so `SpriteAnimationComponent` can only switch UV rects within one spritesheet texture (and caps at `MAX_SPRITE_FRAMES = 32` by default). | Pack animation frames into a single tileset spritesheet image (cross-image frames are skipped with a warning; animations exceeding 32 frames are truncated with a warning). |
| **Color-Key Transparency (`trans="ff00ff"`)** | Doriax textures rely on PNG alpha channels and do not apply legacy color-key masking at load time. | Convert the color key to a real alpha channel in your image editor (plugin logs a warning whenever `trans` is detected). |
| **Parallax Scrolling (`parallaxx`, `parallaxy`, `parallaxorigin`)** | Doriax has no built-in layer parallax component on `Transform`. | Parallax factors are preserved in `<map>.tiled-meta.json` for your camera/parallax controller script. |
| **Infinite Image Layer Repeat (`repeatx`, `repeaty`)** | Doriax `SpriteComponent` draws a single finite quad (even though texture wrap is set to `repeat`). | Use a custom shader or repeating tile/scroll script for infinite scrolling backgrounds. |
| **Text Objects (`<text>`)** | Off by default (`importTextObjects = false`, exported as marker entities + metadata). When enabled, converts to Doriax `UI` + `UILayout` + `Text` using native engine fields (`text`, `pixelsize`, `color`, `halign`, `wrap`, size, position, rotation). Tiled-only font styling without a Doriax equivalent (`fontfamily` system font name, `bold`, `italic`, `underline`, `strikeout`, `valign`, `kerning`) is not supported. | Enable **Import Text Objects as Doriax Text** in the Import window; uses Doriax's built-in default font, or set a custom object property `font` to a project `.ttf`/`.otf` path (required for CJK/custom fonts). |
| **Non-Orthogonal Object Layer Projection** | In isometric/staggered Tiled maps, object coordinates use projection-specific pixel spaces; currently Object Layer coordinates assume standard orthogonal Y-flip. | Verify object placement on isometric/staggered maps or adjust positions using the exported metadata. |
| **Ellipses (Non-Circular)** | Box2D supports circles (`Shape2DType::CIRCLE`) but not true ellipses. | Approximated as a circle using `(width + height) / 4` with a warning logged (must have non-zero width and height). |
| **Capsule Shapes (`<capsule/>`, Tiled 1.11+)** | Intentionally not supported to keep collision handling simple (supported collision shapes are Rectangle, Circle/Ellipse `<ellipse/>`, and Polygon). | Use a Rectangle, Circle (`<ellipse/>`), or Polygon collision shape in Tiled instead. |
| **Wang Sets / Automapping / `.world` Multi-Map Files** | Authoring-time Tiled editor metadata not used for runtime rendering. | Ignored safely during conversion; convert individual `.tmx` maps into separate `.bundle` prefabs and assemble them in Doriax scenes. |

---

## Per-TMX Config & Metadata Files

- **`<map>.tmx.import.json`** (saved next to each `.tmx`, automatically excluded from game exports): stores that specific map's optional `outputDir` (empty = TMX folder), resolved output `.bundle` path, texture copy behavior, and all Tilemap / Animated Tile / Mesh / Layer / Physics options. Committing this file alongside `.tmx` allows any teammate to run **`Tiled-Doriax → Update`** and overwrite the exact target directory with identical results.
- **`<map>.tiled-meta.json`** (optional, off by default, saved next to the generated `.bundle`): contains map dimensions, orientation, custom properties, layer metadata (including `renderOrder` and parallax), converted object coordinates/properties, and animated tile frame definitions.

---

## Export & Build Capacity Notes

- Inside Doriax Editor, `HybridArray` grows dynamically for `TilemapComponent.tiles` (default `512`), `tilesRect` (default `64`), and `MeshComponent.submeshes` (default `4`).
- When exporting standalone builds, Doriax's `Exporter` automatically scans all scenes and registered bundles to inject `-DMAX_TILEMAP_TILES`, `-DMAX_TILEMAP_TILESRECT`, and `-DMAX_SUBMESHES`.
- If a generated `.bundle` is spawned **only dynamically at runtime** (via `BundleManager::createBundle` without placing it in any scene), add it to **Project → Bundles** (`standaloneBundles` in `project.yaml`).

---

## Running Automated Tests (AI-Generated)

Requires Lua 5.5 (same runtime embedded in Doriax Editor):

```bash
lua55 tests/run_tests.lua
```

---

## License

Released under the [MIT License](./LICENSE).
