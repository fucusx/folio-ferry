# folio-ferry 品牌标识与使用文档

本文档说明 `folio-ferry` 视觉资产目录、五套版画色系、接入示例与参数化复现方式。完整的品牌定位、标语体系、核心产品亮点、语调规范与动态短片内容请先阅读 **[品牌全案与产品表达规范 `docs/brand-guidelines.md`](brand-guidelines.md)**。所有矢量资产存放于 [`assets/brand/`](../assets/brand/)，由 [`assets/brand/generate.py`](../assets/brand/generate.py) 确定性生成。

## 设计概念与几何构造

主标识命名为 **Riley Continuum（连续折曲 · 相位光栅）**，取材自当代欧普艺术（Op-Art）的空间折曲语法：

- **书页与索引（Folio）**：8 条等间距平行垂直织带构成严整平切的正方知识画幅（`76 × 76` 居中于 `120 × 120` 坐标系），对应冻结修订与精确字节区间切片。
- **渡越与放行（Ferry）**：织带不在中线断裂，而是在一道斜向三维 S 折曲处连续滑移；宽度调制与折痕法线渐变共同制造出无需外轮廓的“翻动书页 / 液态涌浪”视错觉。
- **确定性复现**：全部路径均由数学参数计算，非手工拖拽节点，可通过 `generate.py --check` 校验仓库内全部 SVG 与源码一致。

## 资产清单

```text
assets/brand/
├── generate.py                                 # 参数化 SVG 生成与一致性校验脚本（仅依赖 Python 标准库）
├── design-tokens.json                          # 品牌设计令牌（色彩 / 字体 / 标语 / 留白元数据）
├── design-tokens.css                           # 可直接引入前端的 CSS Custom Properties 令牌
├── favicon.svg                                 # 浏览器标签页 / 应用图标（120×120，航道青深海圆角底座）
├── logo-mono.svg                               # 纯单色轮廓版（fill="currentColor"，无渐变）
├── mark/                                       # 独立图形标（120×120，5 色系 × dark/light）
│   ├── folio-ferry-mark-verdigris-{dark,light}.svg
│   ├── folio-ferry-mark-klein-{dark,light}.svg
│   ├── folio-ferry-mark-ikeda-{dark,light}.svg
│   ├── folio-ferry-mark-cruzdiez-{dark,light}.svg
│   └── folio-ferry-mark-turrell-{dark,light}.svg
└── lockup/                                     # 横版图形 + 字标组合（288×96，5 色系 × dark/light）
    ├── folio-ferry-lockup-verdigris-{dark,light}.svg
    ├── folio-ferry-lockup-klein-{dark,light}.svg
    ├── folio-ferry-lockup-ikeda-{dark,light}.svg
    ├── folio-ferry-lockup-cruzdiez-{dark,light}.svg
    └── folio-ferry-lockup-turrell-{dark,light}.svg
```

| 资产类型 | 尺寸（`viewBox`） | 适用场景 |
|---|---|---|
| `mark/folio-ferry-mark-<edition>-<surface>.svg` | `120 × 120` | 头像、仓库卡片、文档侧边栏图标、演示文稿角标 |
| `lockup/folio-ferry-lockup-<edition>-<surface>.svg` | `288 × 96` | README 顶部标题、文档站导航栏、发布页与横幅 |
| `favicon.svg` | `120 × 120` | 浏览器标签页 Favicon、书签图标、PWA/桌面应用基础图标 |
| `logo-mono.svg` | `120 × 120` | 通过 CSS `color` 动态着色的 UI 图标、单色印刷、激光蚀刻、水印 |

## 五套版画色系

所有色系均成对提供 `dark` 与 `light` 两个独立文件，文件内渐变 ID 彼此隔离，可在同一页面同时内联而互不冲突。其中 **`verdigris`（航道青）** 沿用架构设计的深海青与薄荷青，是默认主色系。

| 代号 | 名称 | 主体高亮 / 折痕阴影 / 尾色（Dark） | 主体墨色 / 折痕折射 / 尾色（Light） | 建议用途 |
|---|---|---|---|---|
| `verdigris` | **航道青**（Verdigris Waterway） | `#F8FAFC` / `#0F766E` / `#5EEAD4` | `#0B1D26` / `#14B8A6` / `#0D9488` | **默认主色**：架构文档、仓库首页和品牌短片 |
| `klein` | **克莱因靛**（Klein Ultramarine） | `#FFFFFF` / `#4F46E5` / `#818CF8` | `#09090B` / `#6366F1` / `#4F46E5` | 展陈海报、深邃技术主题与备选主视觉 |
| `ikeda` | **池田单色**（Ikeda Monochrome） | `#FFFFFF` / `#3F3F46` / `#A1A1AA` | `#09090B` / `#A1A1AA` / `#52525B` | 极简技术论文、黑白排版、克制型文档与周边印刷 |
| `cruzdiez` | **物理朱砂**（Cruz-Diez Vermilion） | `#FFFFFF` / `#C2410C` / `#FF5526` | `#09090B` / `#FF5526` / `#EA580C` | Rust 生态展示、crates.io、技术演讲与强调版专题 |
| `turrell` | **特瑞尔青**（Turrell Cyan） | `#FFFFFF` / `#0369A1` / `#38BDF8` | `#09090B` / `#38BDF8` / `#0284C7` | 云服务控制台、浅蓝系仪表盘与数据可视化主题 |

推荐配套底色（详见 [`design-tokens.css`](../assets/brand/design-tokens.css)）：

- **航道暗室（Dark Runtime）**：`#0B1D26`（主画布）、`#102834`（次级表面）、`#1F3F4F`（细描边）、`#FB7185`（撤下/阻断语义色）
- **白盒子图纸（White Gallery）**：`#FFFFFF`（主画布）、`#F4F8F7`（次级表面）、`#D7E6E3`（细描边）、`#E11D48`（撤下/阻断语义色）

## 接入示例

### 1. GitHub Markdown 深浅主题自适应

在 Markdown 文档中使用 `<picture>`，GitHub 会随读者主题自动切换深浅版本（把 `klein` 替换为其他代号即可切换色系）：

```html
<picture>
  <source media="(prefers-color-scheme: dark)" srcset="assets/brand/lockup/folio-ferry-lockup-verdigris-dark.svg" />
  <source media="(prefers-color-scheme: light)" srcset="assets/brand/lockup/folio-ferry-lockup-verdigris-light.svg" />
  <img alt="folio-ferry" src="assets/brand/lockup/folio-ferry-lockup-verdigris-light.svg" height="44" />
</picture>
```

### 2. Web 页面 Favicon

```html
<link rel="icon" type="image/svg+xml" href="/assets/brand/favicon.svg" />
```

### 3. 前端单色图标（随父级 CSS `color` 变色）

内联 [`assets/brand/logo-mono.svg`](../assets/brand/logo-mono.svg) 后，图标颜色直接继承容器的 `color` 属性：

```html
<a href="/" style="display:inline-flex;align-items:center;gap:8px;color:#09090B;">
  <!-- 内联 assets/brand/logo-mono.svg，设置 width="22" height="22" -->
  <span>folio-ferry</span>
</a>
```

### 4. 按需导出位图（PNG / App Icon）

品牌标识以 SVG 保存。需要 PNG（如 GitHub 组织头像、OpenGraph、Apple Touch Icon）时可从 SVG 现转：

```sh
# 使用 ImageMagick 导出 512×512 透明底图标与 180×180 Apple Touch Icon
magick -background none -density 384 assets/brand/mark/folio-ferry-mark-klein-dark.svg -resize 512x512 folio-ferry-512.png
magick -background none -density 384 assets/brand/favicon.svg -resize 180x180 apple-touch-icon.png
```

## 使用边界与规范

- **留白**：`mark/*.svg` 与 `logo-mono.svg` 在 `120 × 120` 画布四周已预留约 `18%`（`~21px`）安全留白；`lockup/*.svg` 左右预留约 `23px` 安全留白。嵌入界面时不要强行裁剪到紧贴墨迹边缘。
- **最小尺寸**：独立 `mark` 或 `favicon.svg` 最小可用尺寸为 `16 × 16px`；横版 `lockup` 建议渲染高度不低于 `24px`，以保证字标清晰。
- **深浅匹配**：深色底必须使用 `*-dark.svg`，浅色底必须使用 `*-light.svg`，避免折痕低不透明度色阶与背景融合导致辨识度下降。
- **禁止改动**：请勿非等比拉伸、旋转倾角、为织带添加外描边/投影，或直接手改单个 SVG 的路径坐标。

## 参数化修改与校验

若需统一微调织带数量、折曲振幅、光学字重或新增版画色系，只修改 [`assets/brand/generate.py`](../assets/brand/generate.py)，随后重新生成并校验：

```sh
python3 assets/brand/generate.py
python3 assets/brand/generate.py --check
```

`--check` 会在任意一份输出 SVG 缺失或与生成结果不一致时返回非零退出码，可直接接入后续 CI 检查。

## 动态标识（HyperFrames MG）

仓库在 [`assets/motion/`](../assets/motion/) 固化了两套基于 **HyperFrames**（HTML / SVG / GSAP 确定性逐帧渲染）的极简英文 MG 动画工程，采用纯粹 `verdigris` 航道青（`#FFFFFF → #5EEAD4 → #0B1D26`）色系，收束至 **`Riley Continuum`** 主标与 **`Proven by source. Stopped on revoke.`**：

| 工程目录 | 画幅与时长 | 输出文件 | 适用场景 |
|---|---|---|---|
| [`assets/motion/brand-intro/`](../assets/motion/brand-intro/) | `1920 × 1080`（16:9）· `12.0 s` · `30 fps` | [横版 MP4](../assets/motion/brand-intro/renders/folio-ferry-brand-intro.mp4) | 官网 Hero、产品发布与架构演示开场短片 |
| [`assets/motion/social-square/`](../assets/motion/social-square/) | `1080 × 1080`（1:1）· `9.0 s` · `30 fps` | [方版 MP4](../assets/motion/social-square/renders/folio-ferry-social-square.mp4) | 社媒动态发布、方形卡片展示、静音循环预览 |

### 预览、校验与重新渲染

```sh
# 启动交互式时间轴预览（可直接在浏览器拖拽并调校根变量）
npx hyperframes preview assets/motion/brand-intro

# 校验规范、对比度、排版与节奏
npx hyperframes check assets/motion/brand-intro --json
npx hyperframes check assets/motion/social-square --json

# 渲染 MP4（也可按需导出高帧率 60fps、4K 或 GIF）
npx hyperframes render assets/motion/brand-intro --fps 30 --quality high --output assets/motion/brand-intro/renders/folio-ferry-brand-intro.mp4
npx hyperframes render assets/motion/social-square --fps 30 --quality high --output assets/motion/social-square/renders/folio-ferry-social-square.mp4

# 通过根变量临时切换配色或副标题（无需改代码）
npx hyperframes render assets/motion/brand-intro --variables '{"color-accent":"#FF5526","color-accent-light":"#FF5526"}' --output out-vermilion.mp4
```

两支默认产物均为无声版本（`12.0 s` 片头与 `9.0 s` 静音社媒展示）；如需配乐，在对应工程的 `index.html` 中添加带 `id` 的 `<audio>` 轨道后重新渲染即可。

