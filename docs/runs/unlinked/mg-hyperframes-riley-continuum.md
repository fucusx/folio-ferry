# HyperFrames 品牌 MG 动画工程固化与出片

- 时间：2026-12-23。Issue：未关联；本轮为设计资产延伸（动态品牌标识 MG 动画），未新建或修改 GitHub Issue，亦未改动根 `README.md`。
- 我先执行 `npx hyperframes doctor` 核验本机渲染链（`hyperframes 0.10.63`、`FFmpeg 8.1.2`、`FFprobe 8.1.2`、无头 Chrome 均就绪），按人工选定的双规格（16:9 品牌片头 8s + 1:1 社交方画幅 10s）和“白盒子画廊 → 克莱因靛对角 Color Flood 暗室反转”视觉策略，在 `assets/motion/` 下分别建立 `brand-intro/` 与 `social-square/` 两套可编辑 HyperFrames 工程（均含 `SPEC.md`、`index.html`、`compositions/*.html` 与 `REVIEW.md`），并同步更新 `docs/brand.md` 补充动态标识使用章节。
- 两套工程均用 GSAP 时间轴驱动与 `assets/brand/generate.py` 同源的 8 织带 `Riley Continuum` 实时参数化 SVG 方程，并在反色接缝处以三层同步矢量 + 确定性对角 `clip-path` 实现零闪白、逐像素反转的 Color Flood 效果，末尾收敛至完全一致的标准主标志。
- 实际验证：
  - `brand-intro`：首轮 `check` 与 `snapshot --review` 暴露 `2.7s` 反色闪白、`1.35s` 切字 42ms 重叠和右侧文字停留偏短问题；修复后复检 `runtime / layout / contrast (14/14) / craft` 全 0 错 0 警（仅保留 1 条 `composition_file_too_large` 提示以保持三层同步脚本内聚），随后高画质渲染出 `assets/motion/brand-intro/renders/folio-ferry-brand-intro.mp4`（`h264`，`1920×1080`，`30fps`，`240` 帧，`8.00s`，`1.75 MB`）。
  - `social-square`：`hyperframes check --json` 全项 0 错 0 警（`13/13` 对比度通过），经 `snapshot --review` 审片微调底部字标遮罩高度后，渲染出 `assets/motion/social-square/renders/folio-ferry-social-square.mp4`（`h264`，`1080×1080`，`30fps`，`300` 帧，`10.00s`，`1.67 MB`）。
  - 我通过 `ffprobe` 与逐秒帧读取抽检了两支最终 MP4 编码画面，确认无色带断层或跳帧，并启动了 `127.0.0.1:3010` 与 `127.0.0.1:3011` 两个本地 HyperFrames 后台预览服务；同时重跑 `python3 assets/brand/generate.py --check` 与文档链接/空白校验通过。
- 两支产物按短片片头与静音社媒场景设计为无声视频，未包含音轨也未做音频响度测量。本轮不涉及状态规格或业务代码，未运行 Rust、TLC、DST 或独立 Agent 审核。下一步可按需在本地预览中微调根变量或配乐重渲染；若决定纳入正式版本交付，可建 Issue 归档并按 `docs/brand.md` 接入首页。
