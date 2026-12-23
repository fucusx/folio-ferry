<h1 align="center">
  <picture>
    <source media="(prefers-color-scheme: dark)" srcset="assets/brand/lockup/folio-ferry-lockup-verdigris-dark.svg">
    <img width="360" src="assets/brand/lockup/folio-ferry-lockup-verdigris-light.svg" alt="folio-ferry">
  </picture>
</h1>

<p align="center">
  <strong>有据可查，撤权即止。</strong><br>
  Proven by source. Stopped on revoke.
</p>

<p align="center">
  <a href="specs/tla/README.md">TLA+ 规格</a> ·
  <a href="docs/plan.md">开发计划</a> ·
  <a href="https://github.com/fucusx/folio-ferry/issues">任务与进度</a>
</p>

**folio-ferry** 是面向团队文档和 AI 智能体的可信知识运行时项目。它关心的不只是能否找到答案，还关心答案来自哪一份修订，以及资料撤下或权限变更后，依赖它的摘要、图谱和缓存是否还会被交付。

> **当前阶段：规格与模型验证。** 仓库提供可运行的 TLA+ 规格，尚无可部署的 Rust 服务。首个实现目标是不依赖模型服务的闭环：草稿 → 审核发布 → 全文检索 → 证据 → 撤下。

[![播放 folio-ferry 短片](assets/motion/brand-intro/poster.jpg)](assets/motion/brand-intro/renders/folio-ferry-brand-intro.mp4)

## 设计原则

- **SOURCE · 来源**：发布内容固定到不可变修订，证据定位到该修订的 UTF-8 字节区间。派生视图记录实际使用的全部输入，而不只依赖模型列出的引文。
- **POLICY · 策略**：在向读者交付或向模型外发前，重新核对当前权限与来源。撤下或撤权阻止新的放行；已经发出的字节无法追回。
- **VIEW · 视图**：同一套规则覆盖检索结果、Wiki、图谱与私人记忆。私人记忆区分事实何时有效、系统何时得知；遗忘后，即使指定历史时间也不得取回。

技术路线是 Rust 模块化单体：SeekDB 存储业务数据与索引，宿主通过 SpiceDB 管理权限关系，gRPC 和 MCP 提供不同的接入面。全文检索不要求接入大模型。

## 从规格开始

安装 TLC 1.8.0 并将 `tlc` 放入 `PATH`，或将 `TLA2TOOLS_JAR` 指向发布包中的 JAR。从仓库根目录运行：

```sh
sh specs/tla/check.sh Publication  # 发布、撤下与证据的首条状态规格
sh specs/tla/check.sh              # 全部有限状态模型
```

检查包含安全性质、故障负对照和正常场景的可达见证；通过只说明给定有限模型内的结果，不替代 Rust 或真实适配器验收。开发按 GitHub Issue → TLA+ → TDD → 确定性状态模拟（DST）→ 人工与独立 Agent 审核推进。

[覆盖矩阵](specs/tla/coverage.md) · [开发约定](AGENTS.md) · [品牌素材](docs/brand.md) · [MIT 许可证](LICENSE)