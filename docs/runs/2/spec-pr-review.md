# 规格基线 PR：独立审核与修补

- 时间：2026-12-23。关联 [Issue #2](https://github.com/fucusx/folio-ferry/issues/2)、#1、#3–#9 和 [PR #10](https://github.com/fucusx/folio-ferry/pull/10)。我延续 `feat/knowledge-spec-foundation`，未直接推送 `main`。参见[提交前检查](first-spec-pr.md)。
- CI：首次 [运行](https://github.com/fucusx/folio-ferry/actions/runs/51333385662) 在 checkout 失败，未执行 TLC。我用相同 PR 合并引用分别验证 SHA-1 和 SHA-256 工作目录：前者无法拉取该引用，后者通过。更新固定的 checkout、Java 和产物上传动作，不改 PR 合并引用语义。修复后的 [运行](https://github.com/fucusx/folio-ferry/actions/runs/51334365468) 通过并上传配置与轨迹；它验证的是 620 项的原规格，不包括本轮模型修订。
- 独立审核：三个新上下文分别检查发布/授权/上传入口、查询/视图/记忆、以及迁移/作业/灾备/升级。我把可达的错误行为复现为短模型轨迹，并将遗漏动作补入模型；审核者未执行生产复现。以下性质与见证是后续 Rust/DST 测试入口。

| Issue | 我处理的交错 | 规格中的回归入口 |
|---|---|---|
| #1 | 撤下时普通队列已满、提交丢回执、旧证据仍在；证据请求开始后才有对应发布版 | `DurableMutationBundle`、`NoWithdrawCleanupReplay`、`NoOldEvidenceDeniedAfterWithdraw`、`NoEvidenceCrossesPublish` |
| #3 | 禁用上传后下一块、导入受理和已领取导入均不能写；已绑定用户仍可查进度和中止 | `UploadAppendEnabled`、`NoDisabledAbortWithoutAppend`、`NoDisabledImportAdmission`、`NoDisabledPendingImportRejected` |
| #4 | 证据源在请求前或在途时撤下，或来源库停止记忆；独立观察仍可提交 | `ObservationSourceCurrent`、`NoWithdrawnFreshObserveDenied`、`NoWithdrawnInFlightObserveDenied`、`NoSourceMemoryOffObserveDenied`、`NoIndependentObserveDuringWithdraw` |
| #5 | 缺活动索引不进入全文或向量查询；证据仍可直读。热更新保留活动视图，旧物理代只列历史元数据；列表的代 ID 可直接用于读 | `UnavailableIndexNotSearched`、`NoVectorIndexNotReady`、`CompatibleViewRemainsReadable`、`NoRetiredWikiListedObsolete`、`ViewSelectionSafe`、`NoExplicitCurrentWiki`、`NoExplicitCurrentGraph` |
| #6 | 更正切出的旧事实有效期片段继承原复核期限；截止后结构化与向量召回均不返回旧值 | `NoSplitReviewDeadline`、`NoSplitReviewGuard`、`NoFreshSplitStale` |
| #8 | 新候选仍在构建时不能人工跳过；组装后原件不符或失去来源权限，迁移不激活 | `NoBuildingSkipBlocked`、`ActivationUsesRequiredInputs`、`NoRevokedPreparedInputFailure`、`NoCorruptPreparedInputFailure` |
| #9 | 已生效遗忘在独立完成记录前遇到主库丢失；旧写端停写后提交兼容写；不同主体或委托复用重试请求号 | `CommitHasIndependentIntent`、`NoUnresolvedForgetRemainsClosed`、`NoUnacknowledgedForgetDenied`、`CompatibleWritesUseCurrentWriter`、`RetryReceiptsArePrivate` |

## 我实际执行的检查

- 红灯：我用临时断言跑了关闭后追加、撤源后 MCP 新观察、无索引 Search 进入扫描、旧活动代状态、构建前跳过、从旧快照交付证据、未留独立意图的恢复、失效原件/来源切换、旧执行者兼容写、错误主体重试和切分丢复核期限等短轨迹。TLC 的解析或表达式错误不计作反例。单故障负对照及预期性质保留在对应 `.cases`；临时探针不进入仓库。
- 绿灯：我用 TLC 1.8.0 在 `sh specs/tla/check.sh` 后分别指定 `Publication Reparse Recovery Upgrade JobScheduler`（113 项）、`Search KnowledgeViews Memory MemoryRecall`（224 项）和此前已通过、之后没有改动的 `Upload McpAccess`（58 项）。按 `.cases` 对账，11 个受影响模块共 395 项通过：39 个基线、162 个故障负对照、194 个可达见证。基线在各配置内去重后累计 291,759 个状态，全部清空队列。`sh -n`、ShellCheck、actionlint 及覆盖矩阵格式检查通过。
- 合并判据：在 PR 最终提交的 Actions 上复跑全量，再由人工确认业务规则，以 PR 与 Issue 时间线记录确认和真实合并结果。本轮未运行 Rust、DST、真实存储和授权联调；未证明未知恢复意图一定能被对账，不以模型通过代替上线验收。
