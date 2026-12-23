# Issue #2：更正项目版本表述

- 时间：2026-12-23。关联 [Issue #2](https://github.com/fucusx/folio-ferry/issues/2)。
- 我更正了 `specs/tla/README.md`、`specs/tla/coverage.md` 和 `docs/runs/2/tla-full-system.md`：不再把附件标识写作项目版本，`knowledge.v2` 仅用于指代协议命名空间。未修改模型或测试。
- 我查询了 GitHub 的 Releases 和 tags 接口，未查到发布或标签。三个更正文档通过尾随空格检查；没有重跑 TLC。
- GitHub 未同步：读取 Issue #2 成功，尝试以 REST PATCH 只替换目标句返回 HTTP 401；`gh auth status` 确认当前凭据无效。恢复认证后，需将 Issue 目标中的版本表述更正为「项目架构设计和开发契约」。