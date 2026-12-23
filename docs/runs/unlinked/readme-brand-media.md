# 仓库首页与品牌短片

- 时间：2026-12-23。Issue 未关联：我查看了公开任务列表，未找到对应任务；`gh issue create` 返回 HTTP 401，本轮未同步 GitHub。
- 我更新了根 `README.md`，区分当前可运行的 TLA+ 规格与计划实现的 Rust 服务。接入现有航道青深浅 SVG 和两段 MP4，横版封面从现有片尾第 10 秒提取，压到 960 × 540、21,101 字节。封面和文字均提供相对链接，不依赖 GitHub README 支持内嵌播放器或第三方托管。
- 我同步修正 `docs/brand.md` 与 `docs/brand-guidelines.md` 的首页相关表述：默认主色不挂项目版本，能力是设计目标。未改标识源文件、视频或 TLA+ 模型。

## 验证

- `python3 assets/brand/generate.py --check`：22 个品牌 SVG 与生成源码一致。
- `ffprobe` 和 `ffmpeg -v error -xerror … -f null -`：封面和两支 MP4 均能解码；横版 1920 × 1080 / 12 秒，方版 1080 × 1080 / 9 秒。
- 我用 cmark-gfm 渲染 README，检查 11 个不同的相对链接与素材。Orca 浏览器里实看浅色桌面和 390 px 深色预览：选中对应 SVG，封面无横向溢出；点击封面及方版链接后，两支 MP4 都加载到浏览器播放器。未把本地预览当作远端 GitHub 渲染验证。
- `sh specs/tla/check.sh Publication`：2 组基线、10 个故障负对照、4 个可达见证通过。未运行全量模型检查，未提交或推送。
