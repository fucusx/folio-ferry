# Issue #2：知识引擎全系统状态规格

- 时间：2026-12-23。任务：[总 Issue #2](https://github.com/fucusx/folio-ferry/issues/2)，关联 [发布基线 #1](https://github.com/fucusx/folio-ferry/issues/1) 及子任务 #3–#9。本轮状态：规格和模型检查通过，待独立审核与人工确认；未提交、推送或合并。
- 我保留原 `Publication` 状态机，按领域新增 `specs/tla/` 模块、TLC 配置和用例清单。没有把全部业务取笛卡尔积；另用 `EngineComposition` 检查跨域共用的来源、授权和切换约束，用 `Admission` 和 `WriteReceipts` 表达通用请求规则。
- 我更新开发计划、[规格入口](../../../specs/tla/README.md)与[覆盖矩阵](../../../specs/tla/coverage.md)。覆盖矩阵记录所有公开接口的动作/投影、外部假设与 Rust/DST 验收映射。
- 我加入统一 `check.sh` 与 GitHub Actions 配置：基线必须完成遍历；负对照必须命中指定性质并有轨迹；正向场景验收否定性质的轨迹。最初运行发现 `NoBadReindexFailure` 在初始未受理状态读取缺失的 `plan.mode`；我先限定失败阶段再访问字段，复验确认坏数值拒绝切换的见证可达。配置错误仍会以失败退出并打印诊断。

## 最后一次验证

| 项目 | 实际结果 |
|---|---|
| `sh -n specs/tla/check.sh`、`shellcheck -s sh specs/tla/check.sh`、`actionlint .github/workflows/tla.yml` | 通过。 |
| `TLC_JOBS=5 TLA2TOOLS_JAR=<TLC 1.8.0 jar> sh specs/tla/check.sh` | 退出码 0。TLC `7c00e6c`，19 个模块，64 个基线生成 843,689 个状态、每配置去重后合计 104,958 个，全部队列清空，无性质违例。152 个单故障负对照及 139 个可达见证全部通过。 |
| 独立比较用例清单与 TLC PASS 输出 | 355 个用例名称与类别逐项完全相同；每个 `.tla`、`.cfg` 均由清单纳入。 |
| 覆盖矩阵和开发契约包的 IDL / MCP 清单比对 | 74 个 RPC 和 10 个 MCP 名称逐项完全相同。 |
| 入口错误分支 | 无效模块名和 `TLC_JOBS=0` 均退出 2；临时复制的 `Admission` 注入无效性质，正确失败且不被计为见证。 |

| 模块 | 基线 | 去重状态 | 负对照 | 可达见证 |
|---|---:|---:|---:|---:|
| Admission | 1 | 113 | 6 | 4 |
| Authorization | 3 | 2,963 | 11 | 12 |
| Catalog | 3 | 993 | 13 | 8 |
| EngineComposition | 3 | 979 | 7 | 5 |
| JobScheduler | 6 | 13,050 | 14 | 11 |
| KnowledgeViews | 5 | 7,922 | 9 | 14 |
| McpAccess | 2 | 4,276 | 6 | 8 |
| Memory | 4 | 3,746 | 10 | 7 |
| MemoryIndex | 3 | 3,283 | 8 | 5 |
| Migration | 7 | 6,799 | 9 | 15 |
| ModelCalls | 9 | 2,021 | 8 | 6 |
| Publication | 2 | 51,115 | 10 | 4 |
| Recovery | 2 | 1,663 | 4 | 2 |
| Reparse | 1 | 1,678 | 2 | 4 |
| Search | 4 | 813 | 11 | 15 |
| Settings | 4 | 2,204 | 4 | 5 |
| Upgrade | 1 | 174 | 6 | 3 |
| Upload | 3 | 240 | 7 | 8 |
| WriteReceipts | 1 | 926 | 7 | 3 |

## 代表性轨迹

脚本打印包括 `case.cfg` 和 `tlc.log` 的目录；保存的 `.cases` 可重放所有轨迹。以下是本轮留存的动作摘要：

| 用例 | TLC 轨迹要点 |
|---|---|
| `Authorization/marker-only` | 关闸开始变更 → 关系与 marker 写入成功、回复丢失 → 关系核验仅部分完成。只靠 marker 继续违反 `VerifiedReconciliation`。 |
| `KnowledgeViews/NoManualBeforeFailedNew` | 手工候选成为活动代 → 较新的自动候选失败 → 旧活动 Wiki 仍可读。 |
| `Memory/NoIndependentForgottenCopy` | 本人直接观察并采信 → 保留 ANN 行 → 明确确认后复制成独立草稿 → Forget。旧 ANN 不能交付，独立草稿保留。 |
| `Migration/NoOnlineCutover` | 固定基线 → 编辑与撤下进入增量 → 首轮验完又写入 → 放弃旧证明 → 追平再验 → 原子切换。 |
| `Migration/NoBadReindexFailure` | 预览 → 受理 → 领取 → 发现坏数值拒绝 REINDEX，旧指针不变。 |
| `Recovery/skip-gap` | 从旧备份恢复 → 发现独立日志缺号 → 人为跳过后即使得到其他复核也不能开库。跳号违反 `CompleteRecovery`。 |
| `EngineComposition/NoForgottenCacheDenialAfterCutover` | Forget → 候选追平并核验 → 仍持有旧物理代候选 → 切换后最后复核拒绝。 |
| `Upgrade/downgrade` | 扩展结构、验证读、废止旧 worker，再写入不兼容新格式。原地切回旧写者违反 `VersionSafeWriter`。 |

## 边界与交接

我没有运行 Rust、DST、GitHub 托管 CI 或真实 SeekDB/SpiceDB、对象存储、模型联调。模型有明确有限边界；不是 74 个 RPC 实现正确性的证明，也不保证公平性、可用性或容量。独立实现模型的 Agent 不算审核者。本轮保持 Issues 打开，后续先独立审核并人工确认，再按覆盖矩阵把高风险轨迹转为 Rust/DST 测试。