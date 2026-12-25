# Tiled-Doriax - Doriax 引擎 Tiled TMX 地图导入插件

一款**零外部依赖、纯 Lua 5.5 实现**的 Doriax 编辑器插件，专注于将 **Tiled 地图编辑器**原生保存的 `.tmx` 地图直接转换为可在 Doriax 编辑器中拖放使用的 **`.bundle` 预制体**（基于 `TilemapComponent`、`MeshComponent`、`Body2DComponent` 与 `SpriteComponent`）。

> English documentation: [README.md](./README.md)

---

## 核心特性

- **原生 TMX 专用、零外部依赖**：内置纯 Lua 5.5 实现的 XML 解析器、Base64 解码器、RFC 1950/1951/1952（`zlib` / `DEFLATE` / `gzip`）解压器、图片宽高读取器（PNG/JPEG/BMP/GIF/WebP）、Box2D 多边形耳切三角剖分器与 Doriax 兼容 YAML 生成器。**无需安装 `tiled.exe`、Node.js 或 Python**。
- **深度融入资源管理器（Resources）**：注册 `.tmx` 为原生资源类型（`Tiled-Doriax`），并在资源管理器右键菜单提供 **`Tiled-Doriax`** 子菜单，包含两个条目：
  - **`Tiled-Doriax → Import`**：打开 **`Tiled-Doriax`** 导入转换配置窗口，支持可选浏览选择**导出目录**（默认为空表示输出到 `.tmx` 同级目录，选定目录则将 `.bundle` 与 `.tiled-meta.json` 输出到目标目录），按用户所选选项生成 `.bundle`，并保存该 `.tmx` 专属的设置文件（`<地图名>.tmx.import.json`）。生成后由用户自行从资源管理器拖放创建场景实例。
  - **`Tiled-Doriax → Update`**：直接沿用该特定 `.tmx` 已保存的 `<地图名>.tmx.import.json` 设置（含目标导出目录）原地覆盖更新 `.bundle`（支持多选批量更新），并**默认自动同步所有已打开场景中的匹配 Bundle 实例**：强制以新版 `.bundle` 替换所有同名 Bundle 节点，同时**完整保留并迁移所有用户额外创建的本地子节点**（实体 ID、组件、脚本、局部坐标与相对层级顺序均保持不变）。
- **配置跟着特定 `.tmx` 走（导出游戏自动剔除）**：每张 `.tmx` 拥有各自独立的配置（保存在同目录 `<地图名>.tmx.import.json`），不使用全局配置，互不覆盖。通过 `Editor.excludeFromExport` 自动在导出游戏时剔除 `*.tmx`、`*.tsx`、`*.tx` 与 `*.tmx.import.json`。
- **界面洁净**：不向编辑器顶栏 `Plugins` 菜单注册多余子菜单，所有操作聚焦在资源管理器的 `.tmx` 文件右键 `Tiled-Doriax` 菜单上。
- **原生动画瓷砖支持（`Sprite` + `SpriteAnimation`）**：将 Tiled 的 `<animation>` 动画瓷砖（同时覆盖图块层与对象层 Tile Object）自动转为 `Sprite` 实体 + `SpriteAnimation` 子实体（默认启动即播 `state: Running`，精确读取 TMX 毫秒级帧时长）；并可在 UI 中切换为“静态第一帧（无动画）”模式。
- **直接输出可拖放 `.bundle` 并全面覆盖 `TilemapComponent` 能力**：多图层自动转为同一 Bundle 根下的多个子 `Tilemap` 实体，支持 `automaticFlipY`、`flipY`、`textureScaleFactor`、`reserveTiles`、可选导出完整图集 `tilesRect`、多图集 `submeshes`、`Body2D` `entity_tilemap` 自动合并碰撞、光照/阴影/透明/滤波配置以及超过 `16,383` 块图块时的自动分片。

---

## 安装方法

### 方式一：安装到全局插件库（推荐，所有项目自动生效）

将本插件文件夹复制到对应平台的 Doriax 全局插件目录：

- **Windows**：`%APPDATA%\Doriax\plugins\Tiled-Doriax\`
- **macOS**：`~/Library/Application Support/Doriax/plugins/Tiled-Doriax/`
- **Linux**：`${XDG_CONFIG_HOME:-~/.config}/doriax/plugins/Tiled-Doriax/`

复制完成后重启 Doriax 编辑器，或在编辑器菜单点击 **Project → Reload Plugins** 即可生效。

### 方式二：安装到单个项目

将本插件文件夹复制到 `<你的Doriax项目>/plugins/Tiled-Doriax/`，并在编辑器中重新加载插件。

---

## 使用方式

1. **首次导入配置（`Tiled-Doriax → Import`）**
   - 将 `.tmx` 地图（及其引用的 `.tsx` / `.tx` / 贴图）放入项目资源目录。
   - 在编辑器 **Resources** 资源面板中右键点击该 `.tmx` 文件，选择 **`Tiled-Doriax → Import`**（或直接双击 `.tmx` 文件）。
   - 在弹出的 **`Tiled-Doriax`** 窗口中，为这张特定 `.tmx` 可选浏览设置**导出目录**（留空则输出到 `.tmx` 同级目录；选择项目内目录则将 `.bundle` 与 `.tiled-meta.json` 输出到该目标目录），并调整动画瓷砖模式、Tilemap、渲染、坐标原点和 2D 物理碰撞选项。
   - 点击 **Import**，插件会生成 `<地图名>.bundle`（及可选的 `<地图名>.tiled-meta.json`），同时把当前选项保存至同目录的 **`<地图名>.tmx.import.json`**。
   - 直接从 **Resources** 面板把生成的 `.bundle` 拖进任意 2D/3D 场景即可使用。

2. **后续一键更新与场景实例自动同步（`Tiled-Doriax → Update`）**
   - 在 Tiled 中修改并保存 `.tmx` 后，回到 Doriax 编辑器 **Resources** 面板，右键该 `.tmx`（支持同时多选多个 `.tmx`），点击 **`Tiled-Doriax → Update`**。
   - 插件直接读取每张 `.tmx` 对应的 `<地图名>.tmx.import.json` 专属设置，静默重新生成 `.bundle`。
   - **已打开场景自动同步**：刷新磁盘 `.bundle` 后，插件会自动同步所有已打开场景中引用该 `.bundle` 的实例：
     - **同名 Bundle 节点强制替换**：直接用新版 `.bundle` 更新全部同名图层/图块/材质/碰撞节点，完整保留根实体的父节点、同级结构树顺序、位置/旋转/缩放/显隐、名称和 `onDemand`。
     - **用户额外创建的本地子节点无损保留**：所有挂在 Bundle 根下或任意图层下的非 Bundle 本地实体（`in_bundle == false`）均不会被删除，而是自动原地迁移到新实例对应的同名父节点下（保持原有实体 ID、全部组件/脚本、子孙树、局部坐标与图层间相对绘制顺序；若原父图层在 Tiled 中被删除，则挂回 Bundle 根下并输出警告）。
     - 若实例嵌套在另一个父 Bundle 中或编辑器内存持有未保存的 Bundle 修改（`bundle.isModified`），则会安全跳过/回滚并输出清晰警告。
   - 若对某张尚未配置过的单个 `.tmx` 直接点击 **Update**，插件会自动打开 **`Tiled-Doriax`** 窗口引导完成首次配置。

3. **直接拖放 `.tmx` 到场景**
   - 若该 `.tmx` **尚未生成 `<地图名>.tmx.import.json`**（首次导入），拖入场景会自动弹出 **`Tiled-Doriax`** 导入配置窗口；点击 **Import & Place in Scene** 后生成 `.bundle`、保存专属配置，并自动在刚才拖放的场景位置创建 Bundle 实例。
   - 若该 `.tmx` **已有专属配置文件**，拖入场景会直接沿用已保存的配置重新更新 `.bundle` 并在拖放位置创建实例。

> 导出洁净保证：`*.tmx`、`*.tsx`、`*.tx` 与 `*.tmx.import.json` 均已自动加入 `Editor.excludeFromExport`，导出游戏时自动剔除，不会进入发布包。

---

## 支持的功能清单

| 分类 | 功能项 | 支持程度 | 在 Doriax 中的映射与说明 |
| :--- | :--- | :---: | :--- |
| **地图格式** | TMX (`.tmx` XML) | 完整支持 | 纯 Lua 5.5 XML 解析器；在资源管理器注册为原生 `.tmx` 资源类型 |
| | JSON / TMJ（`.tmj`, `.json`, `.tsj`, `.tj`） | 不支持 | 因原生 TMX 已完整支持，v0.3.0 起主动移除 JSON 系列格式以降低复杂度 |
| **图层编码与压缩** | CSV | 完整支持 | 原生解析 |
| | Base64（未压缩） | 完整支持 | 纯 Lua Base64 解码 |
| | Base64 + `zlib` | 完整支持 | 纯 Lua RFC 1950/1951 解压 |
| | Base64 + `gzip` | 完整支持 | 纯 Lua RFC 1952 解压 |
| | 旧版 XML `<tile gid="..."/>` | 完整支持 | 原生解析 |
| | Base64 + `zstd` | 不支持 | 为保持零外部依赖（不依赖 `tiled.exe`）已明确移除；请在 Tiled 中改用 `zlib`/`gzip`/未压缩 Base64/`CSV` |
| **地图投影模式** | 正交（`orthogonal`） | 完整支持 | 精确像素定位 + Y 轴向上翻转 + 超高图块底对齐 |
| | 等距（`isometric`） | 完整支持 | 投影计算精确像素坐标后写入 Doriax 自由坐标 `TileData` |
| | 交错等距（`staggered`, X/Y 轴, odd/even） | 完整支持 | 投影计算精确像素坐标后写入 `TileData` |
| | 六边形（`hexagonal`） | 不支持 | 为降低维护复杂度已明确移除，遇到将直接报错拒绝 |
| | 渲染顺序（`right-down` 等 4 种） | 完整支持 | 严格按 Tiled `renderorder` 顺序输出 `tiles[]` 保持正确遮挡 |
| | 无限地图（`infinite="1"`, `<chunk>`） | 完整支持 | 自动将负坐标块整体平移至 `>= 0`（满足 Doriax 非负约束），并反向补偿至 `Transform.position` |
| **图集（Tileset）** | 内嵌图集与外部 `.tsx` | 完整支持 | 自动解析相对路径 |
| | `margin`、`spacing`、`columns`、`tileoffset` | 完整支持 | 精确像素裁切与图集偏移 |
| | 单层混用多个图集 | 完整支持 | 自动映射为同一 Tilemap 实体下的多个 `MeshComponent.submeshes[]` |
| | 独立图片集（Image Collection，`columns="0"`） | 完整支持 | 完整支持作为 Tile Object（Sprite）或多 submesh Tile Layer |
| **图层体系** | 多图块层（Tile Layer） | 完整支持 | **每个 Tiled 图块层会转换为 Bundle 根节点下的一个独立子 `Tilemap` 实体**（含 `Transform` + `Mesh` + `Tilemap` + 可选 `Body2D`），严格按照 Doriax 场景结构树的节点顺序决定渲染前后层级（同级晚创建的节点渲染在先创建的节点之上，子节点渲染在父节点之上，所有实体固定 `Z = 0`），各自独立控制透明度、色调、可见性、偏移与碰撞 |
| | 图层组（Group Layer） | 完整支持 | 保留父子层级结构，并递归继承 `offset`、`visible`、`opacity`、`tintcolor` |
| | 对象层（Object Layer） | 完整支持 | 容器实体 + 子实体：Tile Object（`Sprite`）、矩形/椭圆/多边形/折线（`Transform` + 可选 `Body2D`）、点标记，以及可选的 Doriax `Text` 文本实体（`importTextObjects`，默认关闭） |
| | 图像层（Image Layer） | 完整支持 | 转换为 `Transform` + `Mesh` + `Sprite` 实体 |
| | 图层透明度、色调、可见性、偏移 | 完整支持 | 映射到 `baseColorFactor`、`Transform.visible`、`Transform.position` |
| | 超大图层（`> 16,383` 图块） | 完整支持 | 突破 Doriax 16 位索引缓冲上限，自动分片为多个同级 `Tilemap` 实体（`_part1`, `_part2`...） |
| **图块动画与翻转** | 动画瓷砖（`<animation>`，支持图块层与对象层 Tile Object） | 可配置 | **`sprite_animation` 模式（默认）**：自动生成 `Sprite` 实体（去重 `framesRect`，受 Doriax 默认 `MAX_SPRITE_FRAMES=32` 约束）+ `SpriteAnimation` 子实体（`action.state: Running` 启动即播、精确读取 TMX 每帧毫秒 `framesTime`，支持自定义 `speed`/`loop`/`playOnStart` 属性）。<br>**`static_first_frame` 模式**：静态渲染第 1 帧，不创建 `SpriteAnimation`。 |
| | 水平/垂直/对角翻转（正交 8 种姿态） | 可配置 | **`sprite` 模式（默认）**：自动将翻转图块提升为子 `Sprite` 实体，100% 还原姿态。<br>**`ignore` 模式**：强制留在 `TilemapComponent` 内忽略翻转并打印警告。 |
| **Doriax Tilemap 选项** | `automaticFlipY`、`flipY`、`textureScaleFactor`、`reserveTiles` | 完整支持 | 按 `.tmx` 独立保存于 `<地图名>.tmx.import.json` |
| | `includeAllTilesetRects`（导出完整图集槽位） | 完整支持 | 勾选后将图集所有格子写入 `tilesRect[]`，便于拖入场景后继续用 Doriax 内置 Tilemap Editor 手绘修改 |
| | 纹理滤波（`nearest`/`linear`）与 `CLAMP_TO_EDGE` | 完整支持 | 默认 `nearest` + `clamp_to_edge` 杜绝像素风边缘渗色 |
| | 材质 `alphaMode`、`alphaCutoff`、`receiveLights`、`receiveIBL`、`castShadows`、`receiveShadows`、`transparent`、`autoTransparency` | 完整支持 | 支持每张 `.tmx` 独立配置，也支持在 Tiled 图层自定义属性中写 `receiveLights` 单独覆盖 |
| **2D 物理（`Body2D`）** | 原生 Tilemap 合并碰撞（`source: entity_tilemap`） | 完整支持 | 通过图层关键词、图层/图块自定义属性 `collision`/`solid` 或图块碰撞编辑器整格矩形自动触发，由 Doriax 引擎自动按行列合并为最少矩形 |
| | 精细图块碰撞形状（斜坡/半砖/圆形/子矩形） | 完整支持 | 自动生成子 `Body2D` 实体；凹多边形或超过 8 顶点的多边形自动耳切三角剖分为合法 Box2D 凸形状 |
| | 对象层碰撞体与触发器（`Trigger` / `sensor=true`） | 完整支持 | 支持矩形、圆形、多边形（自动三角化）、折线（`segment`/`chain`）以及自定义 `bodyType`/`friction`/`restitution`/`density` |
| **模板与自定义属性** | 外部对象模板（`.tx`） | 完整支持 | 自动加载模板并与实例属性合并 |
| | 地图/图层/图块/对象自定义属性 | 消费 + 元数据导出 | 物理与渲染约定属性直接生效；全部自定义属性同步导出至 `<地图名>.tiled-meta.json` |

---

## 不支持或部分支持的功能及原因说明

| 功能项 | 限制原因与现状 | 推荐替代方案 |
| :--- | :--- | :--- |
| **JSON / TMJ / TSJ / TJ 格式** | 因 `.tmx` / `.tsx` / `.tx` 原生格式已完整支持。 | 在 Tiled 中直接保存为原生 `.tmx`（外部图集 `.tsx`、模板 `.tx`）即可。 |
| **六边形地图（`orientation="hexagonal"`）** | 为控制插件复杂度已主动移除（六边形涉及 60°/120° 特殊旋转位、非矩形碰撞体与错位边长换算，与 Doriax 矩形 `TilemapComponent` 契合度低）。 | 解析阶段直接报错提示；请使用 `orthogonal`、`isometric` 或 `staggered` 地图。 |
| **Base64 + `zstd` 压缩格式** | 为保持插件纯 Lua 零外部依赖已主动移除（纯 Lua 无内置 Zstandard 解压，也不依赖外部 `tiled.exe`）。 | 在 Tiled **地图 → 地图属性 → 图块层格式** 中改选 **Base64 (zlib 压缩)**、**Base64 (gzip 压缩)**、**Base64 (未压缩)** 或 **CSV**。 |
| **`TilemapComponent` 原生单图块翻转/旋转** | Doriax 引擎 `TileData` 结构体（`engine/core/component/TilemapComponent.h`）仅包含 `{name, rectId, position, width, height}`，底层不支持每图块独立翻转/旋转 UV。 | 使用默认的 **`flippedTileMode = sprite`** 自动将翻转图块转为子 `Sprite`；或将常用翻转图块预先烘焙到图集图片中。 |
| **跨多张独立图片的图块动画（Image Collection 动画）** | Doriax `SpriteComponent` 单精灵仅绑定一张纹理，`SpriteAnimationComponent` 只能在同一张图集内切换 UV 区域（且引擎默认容量上限 `MAX_SPRITE_FRAMES = 32`）。 | 请将动画各帧合并到同一张图集纹理中（异图帧会被跳过并输出警告；超过 32 帧的动画会截断并输出警告）。 |
| **传统色键透明（`trans="ff00ff"`）** | Doriax 纹理渲染依赖 PNG Alpha 透明通道，不支持加载时按 RGB 色键抠图。 | 在图片软件中将背景色转为 Alpha 透明通道（插件遇到 `trans` 属性时会自动输出警告）。 |
| **视差滚动（`parallaxx` / `parallaxy`）** | Doriax 的 `Transform` 组件没有内置视差滚动系数。 | 视差系数已完整记录在 `<地图名>.tiled-meta.json` 中，可在游戏的相机/背景控制脚本中读取应用。 |
| **图像层无限平铺（`repeatx` / `repeaty`）** | Doriax `SpriteComponent` 为有限尺寸四边形（即使纹理 wrap 设为 `repeat` 也不会无限延伸）。 | 使用自定义 UV 滚动 Shader 或由脚本循环拼接背景。 |
| **文本对象（`<text>`）** | 默认关闭转换（`importTextObjects = false`，输出标记实体 + 元数据）。勾选开启后，转换为 Doriax 原生 `UI` + `UILayout` + `Text` 实体，仅映射引擎字段（文本内容、`pixelsize` 字号、`color` 颜色、`halign` 对齐、`wrap` 换行、尺寸与位置旋转）；Tiled 特有而 Doriax 无对应的字体样式（系统字体名 `fontfamily`、`bold`、`italic`、`underline`、`strikeout`、`valign`、`kerning`）不作支持。 | 在导入窗口勾选 **Import Text Objects as Doriax Text** 即可启用；默认使用引擎内置字体，如需中文或自定义字体可在对象的自定义属性中添加 `font`（填入项目内 `.ttf`/`.otf` 路径）。 |
| **非正交地图上的对象层坐标投影** | 在等距/交错地图中，Tiled 对象层使用各自投影对应的斜角像素空间；当前版本对象层坐标默认按正交 Y 轴翻转处理。 | 在等距/交错地图使用对象层时，建议在编辑器微调或结合 `.tiled-meta.json` 做游戏侧投影换算。 |
| **非正圆椭圆碰撞体** | Box2D 仅原生支持正圆（`Shape2DType::CIRCLE`），不支持椭圆刚体。 | 自动以 `(width + height) / 4` 近似为圆形碰撞体并打印警告（绘制时需拖出非零宽高）。 |
| **胶囊碰撞体（`<capsule/>`，Tiled 1.11+）** | 为保持碰撞转换简洁而未支持（当前支持的碰撞形状为矩形、圆形/椭圆 `<ellipse/>` 与多边形）。 | 请在 Tiled 中改用矩形、圆形（`<ellipse/>`）或多边形碰撞区域。 |
| **Wang 笔刷 / 自动映射规则 / `.world` 多图世界** | 属于 Tiled 编辑器创作期辅助数据，不参与游戏运行时渲染。 | 转换时自动安全忽略；多地图世界可将各子地图分别转为 `.bundle` 后在 Doriax 场景中拼接或按需加载。 |

---

## 单 TMX 专属配置文件与元数据

- **`<地图名>.tmx.import.json`**（保存在 `.tmx` 同目录，导出游戏时自动剔除）：保存该特定 `.tmx` 的可选导出目录 `outputDir`（留空为 `.tmx` 同级目录）、解析后的输出 `.bundle` 路径、贴图拷贝规则以及全部动画瓷砖 / Tilemap / Mesh / Layer / Physics 选项。可随 `.tmx` 一同提交到项目 Git，团队成员拉取后直接右键 **`Tiled-Doriax → Update`** 即可覆盖目标目录并得到完全一致的结果。
- **`<地图名>.tiled-meta.json`**（可选，默认不勾选，勾选后保存在生成的 `.bundle` 同目录）：包含地图尺寸、投影、自定义属性、各层 `renderOrder` 与视差系数、对象坐标/属性及图块动画帧列表。

---

## 导出构建与容量上限提示

- Doriax 引擎在编辑器内对 `TilemapComponent.tiles`（默认 `512`）、`tilesRect`（默认 `64`）与 `MeshComponent.submeshes`（默认 `4`）使用动态扩容的 `HybridArray`。
- 导出独立游戏构建时，Doriax `Exporter` 会自动扫描所有场景与已注册 Bundle，自动注入足够的 `-DMAX_TILEMAP_TILES`、`-DMAX_TILEMAP_TILESRECT` 与 `-DMAX_SUBMESHES` 编译宏。
- **重要提醒**：如果某个转换出来的地图 `.bundle` **没有直接放在任何 `.scene` 中**，而是仅在游戏脚本里通过 `BundleManager::createBundle` 动态加载，请务必在编辑器 **Project → Bundles**（`project.yaml` 的 `standaloneBundles`）里勾选它，否则导出时不会为其生成工厂代码与容量上限！

---

## 运行自动化测试(由AI自动化测试生成)

本插件附带自动化端到端测试套件（使用与 Doriax 内置一致的 Lua 5.5 运行）：

```bash
lua55 tests/run_tests.lua
```

---

## 开源协议

本项目采用 [MIT License](./LICENSE) 开源。
