# Issue #1：首条发布与撤下规格

- 时间：2026-12-23。任务：[GitHub Issue #1](https://github.com/fucusx/folio-ferry/issues/1)。本轮交付状态规格与检查结果，待人工确认和独立审核，未合并。
- 我把草稿与发布头、发布/撤下事务、回执、构建租约和最终放行拆成可交错的动作。选择单库单文档，先做无模型依赖的全文交付；将队列压力/修订替换与授权交错放到同一规格的两组有限配置。初版组合枚举在 55 秒内未完成，随后去除纯请求号排列，按场景分配置，并用不含上次响应的 `ProtocolState` 去重，响应仍逐转换检查。
- 我新增 `specs/tla/Publication.tla`、`Publication.cfg`、`Revocation.cfg`、`check.sh` 和规格说明，建立 `docs/plan.md` 并从根 README 链接。Rust、数据库和服务端实现未改动。

## 实际验证

`sh -n specs/tla/check.sh` 与 `sh specs/tla/check.sh` 通过。工具：TLC 1.8.0（`7c00e6c`），单 worker。

| 配置 | 生成状态 | 去重后的协议状态 | 检查深度 | 结果 |
|---|---:|---:|---:|---|
| `Publication.cfg` | 603,581 | 44,324 | 17 | 队列清空，无性质违例 |
| `Revocation.cfg` | 32,202 | 6,791 | 13 | 队列清空，无性质违例 |

脚本为负对照生成单故障配置，要求 TLC 报指定的性质名并返回轨迹。以下是我保留的轨迹摘要；数字含初始状态。`sh specs/tla/check.sh` 会重新生成完整日志和轨迹并输出目录。

| 故障 | 被违反的性质 | 状态数与反例 |
|---|---|---|
| `omit-receipt` | `DurableMutationBundle` | 3；写入发布头、增量和任务但漏了回执。 |
| `reuse-key` | `ReplayMatchesOriginal` | 4；同键不同载荷被当成重放。 |
| `stale-cas` | `ReviewedVersion` | 3；头版本 1 时以预期版本 0 发布修订 1。 |
| `stale-source` | `PublishedArtifactOnly` | 7；读快照之后撤下，仍按旧发布指针放行。 |
| `stale-auth` | `AuthorizedAtRelease` | 9；改稿权限变更后闸门重开，读权虽仍有效，但旧代次不应放行。 |
| `unknown-auth` | `AuthorizedAtRelease` | 6；授权未知仍被放行。 |
| `stale-fence` | `CurrentLeaseActivation` | 7；执行代次 1 过期、代次 2 领取后，代次 1 的结果仍激活。 |
| `block-withdraw` | `WithdrawIndependentOfQueue` | 3；一个待领作业占满队列后撤下无有效提交动作。 |
| `publish-overflow` | `PublishBackpressure` | 4；第一稿排满队列，仍允许第二稿提交。 |
| `invalid-span` | `EvidenceCoordinates` | 6；偏移 `[0,1)` 切开 UTF-8 字符仍返回证据。 |

四个正常路径也有可达轨迹：新草稿存在且尚无当前索引时仍读到已发布原文（7 个状态）；激活后成功搜索（8）；合法子区间证据成功读取（6）；撤下后原发布命令仍能重放回执（5）。

## 验证边界和下一轮

我未运行 Rust、DST 或实机验收；未做独立 Agent 审核，未代替人工确认语义。TLC 结果只覆盖两组有限配置，不证明活性，也不证明实际储存和授权适配器实现了模型的原子性和新鲜度假设。下一轮先审核这份契约，再按 [验收映射](../../../specs/tla/README.md#转成-rustdst-验收) 把轨迹写成 Rust/DST 红灯用例。