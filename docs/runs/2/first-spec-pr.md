# 首个规格 PR 的交付检查

- 时间：2026-12-23。关联 [总任务 #2](https://github.com/fucusx/folio-ferry/issues/2)、[发布基线 #1](https://github.com/fucusx/folio-ferry/issues/1) 及子任务 #3–#9。
- 我从 `main` 创建 `feat/knowledge-spec-foundation`。交付范围为开发约定、TLA+ 有限规格、TLC CI、开发与验收记录、README 和品牌素材；不含 Rust 服务端。忽略 HyperFrames 预览与编辑缓存，保留演示源文件、封面和 MP4。
- 我用 `sh -n specs/tla/check.sh`、`shellcheck -s sh specs/tla/check.sh` 和 `actionlint .github/workflows/tla.yml` 核验运行入口和工作流，均通过。`python3 assets/brand/generate.py --check` 验证 22 个 SVG；FFmpeg 解码封面和两支 MP4 无错误。README、品牌、计划和规格文档中的 57 个相对链接目标存在；公开文件扫描未发现本地用户目录路径或常见凭据标记。
- `TLC_JOBS=6 sh specs/tla/check.sh` 在本地达到命令时限，至 `Upload` 前的模块均有完整结果。我用 `TLC_JOBS=5 sh specs/tla/check.sh Upload WriteReceipts` 补跑最后两个模块，退出 0。两批输出与用例清单按模块、配置、类别、预期性质逐项对账：21 个模块 620 项通过（79 组基线、261 个故障负对照、280 个正常可达见证）；基线在各配置内去重后合计 335,756 个状态，均清空队列。通过 `TLA2TOOLS_JAR` 使用 TLC 1.8.0 发布包。
- GitHub Issue 写入返回 HTTP 401，浏览器要求登录。已启动独立审核；本记录不代表人工确认、GitHub CI、PR 创建或合并完成。未运行 Rust/DST 或外部适配器验收。
