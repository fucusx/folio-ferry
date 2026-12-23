# 开发流程初始化

- 时间：2026-12-23。Issue：未关联；本轮只初始化仓库约定，未创建或更新 GitHub Issue。
- 我检查了仓库根目录、README 和远程配置。仓库没有现成的 agent 约定或 Rust workspace。我新增根目录 `AGENTS.md`，约定以 GitHub Issues 安排任务，以 TLA+ 明确状态语义，用 TDD 和确定性模拟交付，并要求人工与独立 Agent 审核补测。
- 我用 `awk` 检查了七个约定章节均存在且没有行末空白，检查通过。没有 Rust manifest，未运行 Rust、TLC 或 DST；本轮没有业务变更，未执行独立 Agent 审核。
- 下一轮从 GitHub Issue 明确首条交付路径和验收标准，将开发计划落到 `docs/plan.md`。