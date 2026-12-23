# Issue #2：查询状态规格修补

时间：2026-12-23。关联[总任务 #2](https://github.com/fucusx/folio-ferry/issues/2)及 [#3](https://github.com/fucusx/folio-ferry/issues/3)–[#9](https://github.com/fucusx/folio-ferry/issues/9)。我以[上轮查询盘点](query-coverage-audit.md)和开发契约包的 IDL、业务及运行规约为范围。只改 TLA+、配置、用例清单和[覆盖矩阵](../../../specs/tla/coverage.md)；不改 Rust、传输或公共接口。

## 修补和代表性轨迹

| 模块 | 本轮改动与留存的 TLC 轨迹 |
|---|---|
| `Search` / `SearchSource` | `NoStageFallback`：重排阶段超时、总时限未尽且双边同意，按整窗融合顺序交付，标 `partial=true`、`reranked=false`；`fallback-consent`、`fallback-terminal` 分别捕获缺少同意和响应错配时非法回退。`NoHotReusedRows`：新查询用新 `topK`，物理行复用，旧缓存未命中；`NoSameWidthAbort`、`NoVocabularyAbort`、`NoPinAbort` 拒绝旧编码进入不相容计划。库归属和五类过滤独立核对；`NoRestrictedReadableHit`：可读但无外发许可的来源不会进入重排窗口。`NoLinkedExcerpt` 核对搜索 `[0,6)`、分片 `[0,10)` 和精确证据的一致正文；32 KiB 合法，超一字节、字符中间、旧来源拒绝。缓存检查限显式无重排请求。 |
| `Catalog` / `ReadPaging` | 独立审核者和编辑者，空指针审核头仍可取，发布视图不暴露草稿。`NoWithdrawnDependency`：来源撤下后依赖修订在详情、证据和历史列表里都隐藏，独立历史仍可见。`NoCollectionBytePage`、`NoDocumentHiddenTail` 检查先鉴权和过滤再分页，隐藏项不耗条数/编码预算和不产生后续页；改变委托、资源、过滤、授权、版本或到期均不可续旧页。库列表保留目录和归档投影，未单独跑它的续页轨迹。 |
| `KnowledgeViews` | `NoReadyPublicBuilding`：已组装但未激活的代公开为 `GEN_BUILDING`，`internal-state` 捕获内部状态外泄。跨目标同序号按代 ID 排序且逐代鉴权；新 Wiki／图请求指定旧代或错误锚点不能回退。Wiki 游标绑定完整读上下文并拒绝同时指定章节；`NoGraphBytes` 检查图结果的节点和边共同受字节上限约束，隐藏数据不能触发 `partial`。 |
| `MemoryRecall`（配合 `Memory` / `MemoryIndex`） | 先按所有者、真实物理键、档案和双时态选出的事实筛选再排名截取；`NoUnprovenError` 与 `NoAuthorizedEmpty` 分开证明向量绑定失败和有权空集。`NoHistoricalForgetGuard`：候选已经选好，先遗忘再交付，旧历史仍拒绝；另测来源、委托、复核期、保留期和切代。模型限定向量读取路径，不把关闭向量功能规定为结构化召回失败。 |
| `McpAccess` | `NoReadOffInFlightDenial`：已返回旧工具清单、已开始取原文后关闭 `mcpRead`，MCP 不交正文，等价 gRPC 读投影仍可返回；另测紧急停用和 Graph 单独关闭。`divergent-read` 捕获 MCP 读结果与共同投影不一致。 |
| `Migration` / `MigrationReads` / `Reparse` | `NoRevokedDelivery`：事件通知已唤醒，获准的库或部署任务权限撤销后，不返回事件或水位。长轮询先注册再复查，测试空页、重置和终态追平。`NoFrozenFailurePage` 固定故障扫描 `highWater` 并交错新增、解决、来源撤销；数字水位不是授权凭据，服务器逐次读真实任务目标。重解析候选列表按时间与 ID 排序、摘要不含正文；`NoRevokedPeerRefresh` 检查失效游标后重读依然不显示无权候选。 |
| `JobScheduler` / `Upload` | `NoImportedDraftRead`：导入成功后 `GetJob` 与 `ListJobs` 同时返回草稿文档和修订、无构建代；`NoImportedJobHiddenAfterRevocation`：失去必要输入访问后两者都隐藏。`NoReconnectAfterUploadsDisabled`：停止新上传后原调用者仍可查看已提交的 `nextPart`、会话版本和到期时间，换委托不可见。 |
| `Settings` / `ModelCalls` | `NoConfigAfterFailure`：失败候选不成为默认读版本，指定历史仍带当前头和紧急策略。检查库管理、部署管理、运维各自读面、依赖闭包和脱敏。`NoUsableRevocation`：宿主撤回一个库的档案绑定许可，仅相应库失去该档案；档案列表不构成模型外发许可。 |

## 实际验证

我用 TLC 1.8.0（`7c00e6c`）对受影响模型完成两次定向集成检查，均退出 0：

```sh
TLC_JOBS=6 sh specs/tla/check.sh Catalog JobScheduler KnowledgeViews McpAccess Memory MemoryIndex MemoryRecall Migration MigrationReads ModelCalls Reparse Settings Upload
TLC_JOBS=3 sh specs/tla/check.sh Search
```

实际通过 `TLA2TOOLS_JAR` 指定与发布摘要匹配的本地 JAR。一轮更早的联合运行超时；不计入下表。两次最终输出与清单按模块、用例名和类别逐项比对完全一致。`sh -n` 和 ShellCheck 均通过；清单涵盖所有 `.cfg`，无独立配置的辅助模块均被引用；覆盖矩阵中的 74 个 RPC 和 10 个 MCP 名称与附件逐项一致。

| 模块 | 基线 | 去重状态 | 故障负对照 | 可达见证 |
|---|---:|---:|---:|---:|
| Catalog | 4 | 1,604 | 35 | 28 |
| JobScheduler | 7 | 13,075 | 16 | 13 |
| KnowledgeViews | 6 | 222,455 | 21 | 35 |
| McpAccess | 2 | 8,554 | 9 | 14 |
| Memory | 4 | 3,746 | 10 | 7 |
| MemoryIndex | 3 | 3,283 | 8 | 5 |
| MemoryRecall | 3 | 1,498 | 21 | 25 |
| Migration | 7 | 6,799 | 9 | 15 |
| MigrationReads | 4 | 4,480 | 8 | 21 |
| ModelCalls | 10 | 2,048 | 13 | 11 |
| Reparse | 2 | 2,757 | 7 | 13 |
| Search | 7 | 2,876 | 29 | 39 |
| Settings | 4 | 4,408 | 15 | 11 |
| Upload | 3 | 240 | 9 | 10 |
| **合计** | **66** | **277,823** | **210** | **247** |

523 个用例均通过。各配置共生成 616,942 个状态，基线队列清空且无性质违例；负对照命中指定性质，可达见证均有轨迹。完整日志和配置由脚本保存到打印的路径，本轮为 `$TMPDIR/folio-tlc.yXWvGn` 和 `$TMPDIR/folio-tlc.tLgq1b`，可用命令重放。

## 范围和交接

我没有重跑未改动模块、独立审核本轮变更、运行 Rust/DST 或实机测试。有限模型不验证真实 ANN/BM25 召回、规范化实现、实际编码字节数、游标存储、通知定时以及 SeekDB、SpiceDB、MCP/gRPC 适配器原子性和权限。下一步可从上表性质和轨迹提取 Rust/DST 红灯测试；独立审核和人工确认仍待完成。

GitHub Issue #2 的公开读取成功，进度评论写入返回 HTTP 401，本轮未同步、未关单。