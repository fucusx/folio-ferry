# 基于《知识引擎 v2 系统架构设计》重构品牌全案与设计令牌

- 时间：2026-12-23。Issue：未关联；本轮基于人工提供的完整系统架构文档重构品牌定位、标语、核心亮点与视觉令牌，未修改根 `README.md`，亦未新建 GitHub Issue。
- 我完整阅读了《知识引擎 v2 系统架构设计》全部 23 页文本并查看封面与内页视觉规范，修正了此前视频将产品狭义理解为普通文档检索工具的偏差，将品牌核心定位确立为 **Verifiable Knowledge Runtime（可信知识运行时）**，以 **`SOURCE → POLICY → VIEW`** 贯通人工知识库、双时间线智能体记忆（`validAt × knownAt` 与灾备级真遗忘）与可追溯的知识加工。
- 我新增[品牌与产品表达规范](../../brand-guidelines.md)，包含品类定位、双语标语、技术亮点、视觉规范和两支 HyperFrames 短片的分镜。我在 `assets/brand/generate.py` 中加入默认主色航道青（`verdigris`，沿用架构文档封面的配色），并更新 `favicon.svg`、品牌令牌和 `docs/brand.md`。交互式预览留在会话暂存目录。
- 实际验证：`python3 assets/brand/generate.py --check` 通过（22 份 SVG 一致）；用 `qlmanage` 目视检查了 `verdigris` 深浅标志、横版字标与新版 `favicon.svg` 渲染效果；通过脚本校验了全部 22 份 SVG 的 XML 合法性与渐变 ID 全局唯一性、`design-tokens.json` 合法性、`docs/brand-guidelines.md` 与 `docs/brand.md` 相对链接有效性及行末空白。本轮尚未改动现有两套视频工程，待人工确认新品牌标语、色系与分镜脚本后再行重拍渲染。
- 本轮不涉及状态规格或业务代码，未运行 Rust、TLC、DST 或独立 Agent 审核。
