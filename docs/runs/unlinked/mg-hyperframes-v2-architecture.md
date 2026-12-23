# 定稿标语「有据可查，撤权即止。」并重制两支 v2 HyperFrames MG 视频

- 时间：2026-12-23。Issue：未关联；本轮基于人工拍板的主标语、航道青色系与中英混排风格同步更新品牌手册并重制全部 MG 视频工程，未修改根 `README.md`，亦未新建 GitHub Issue。
- 我将主标语定稿同步至 `docs/brand-guidelines.md` 与 `assets/brand/design-tokens.json`（中文：**有据可查，撤权即止。** / 英文：**Proven by source. Stopped on revoke.**），并在确认 HyperFrames 0.10.63 原生支持 `Noto Sans SC` 简体中文解析后，按《知识引擎 v2 系统架构设计》的 `SOURCE → POLICY → VIEW` 叙事主线重构了两套视频工程：
  - `assets/motion/brand-intro/`（16:9 · `1920×1080` · `16.0 s` · 四幕：`act1-source` 不可变原文与 `UTF-8 [0, 27)` 字节证据 → `act2-policy` 珊瑚红 `#E11D48` 落闸拦截 + 薄荷青 `#5EEAD4` 双层对角 Color Flood 反转 + Wiki/图谱/旧缓存/遗忘记忆级联阻断清单 → `act3-view` 先鉴权再融合三路 RRF / `validAt × knownAt` 双时间线 / 四水位原子切代 / 零模型闭环 → `act4-lockup` 航道青 `Riley Continuum` 标志与主标语定格）。
  - `assets/motion/social-square/`（1:1 · `1080×1080` · `11.0 s` · 三拍：`sq1-source` → `sq2-policy` 珊瑚红落闸与暗室翻页 → `sq3-lockup` 方形海报定格）。
- 实际验证：
  - `brand-intro`：`hyperframes check --json` 通过（`lint 0/0`、`runtime 0/0`、`layout 0/0`、`contrast 19/19`、`craft 0/1` 仅留预期无声提示 `film_silent`）；经 `snapshot --review` 全 8 拍与 3 处接缝审片后微调第二幕珊瑚红删除线独立不透明度，高画质渲染出 `assets/motion/brand-intro/renders/folio-ferry-brand-intro.mp4`（`h264`，`1920×1080`，`30fps`，`480` 帧，`16.00s`，`3.75 MB`）。
  - `social-square`：初轮审片微调底部副句精简并提早 0.10s 入场后，终轮 `hyperframes check --json` 全项 `0` 错 `0` 警（`contrast 20/20`），高画质渲染出 `assets/motion/social-square/renders/folio-ferry-social-square.mp4`（`h264`，`1080×1080`，`30fps`，`330` 帧，`11.00s`，`1.87 MB`）。
  - 我通过 `ffprobe` 与逐秒帧读取直接检查了两支最终 MP4 画面，刷新启动 `127.0.0.1:3010` 与 `127.0.0.1:3011` 两个本地交互预览服务，同步更新 `docs/brand.md` 时长与叙事描述，并重跑 `python3 assets/brand/generate.py --check` 与文档行末空白检查全部通过。
- 两支视频交付为无声版（未含音轨亦未测响度），不涉及状态规格或 Rust 业务代码，未运行 Rust、TLC、DST 或独立 Agent 审核。
