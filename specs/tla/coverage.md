# 状态契约覆盖矩阵

接口依据是开发契约包中的 `api/content.proto`、`api/upload.proto`、`api/configuration.proto`、`api/migration.proto` 和 `api/tools-list.json`。`knowledge.v2` 是协议命名空间，不是项目发布版本。参考实现不是规范。表中**动作**是状态变更或带前置条件的放行；**投影**是根据已验证状态计算的读接口，不为每个 RPC 复制状态机。接口映射不代表已验证完整字段集、每个错误码或传输、分页、索引、数据库和授权服务的实际语义。

[查询覆盖盘点](../../docs/runs/2/query-coverage-audit.md)记录修补前的缺口；[修补与复验](../../docs/runs/2/query-contract-repair.md)记录实际覆盖和待做的适配器验收。模型中存在同名投影不等于该投影已被检查。

## gRPC：9 个服务、74 个方法

| 服务（方法数） | 接口 | 规格与验证边界 |
|---|---|---|
| LibraryService (9) | `PutKnowledgeBase`, `ArchiveKnowledgeBase`, `DeleteKnowledgeBase`, `PutCollection`, `DeleteCollection` | [`Catalog`](Catalog.tla)：可信父范围、关系就绪后才可读、归档冻结、解档重验、删空集合/库和墓碑。宿主关系初始化对账见 `Authorization`。 |
| | `GetKnowledgeBase`, `ListKnowledgeBases`, `GetCollection`, `ListCollections` | `Catalog` 检查目录与归档元数据、单独的集合权限和集合列表的授权后分页；对子项的直授不扩大为父目录列举权。库列表未单独执行续页轨迹，实际游标实现和错误信息另测。 |
| UploadService (5) | `BeginUpload`, `AppendUpload`, `CompleteUpload`, `AbortUpload` | [`Upload`](Upload.tla)：身份/委托/目标绑定、段序和重传、总量/摘要/类型校验、原件生成和会话终止。关闭上传后拒绝追加或完成，仍允许中止。实际哈希、UTF-8 解析与对象存储耐久性是适配器边界。 |
| | `GetUpload` | `Upload` 的 `ReconnectReadsCommittedParts` 检查受信会话绑定、服务端到期时间和已提交的分块号、版本。关闭上传功能不阻断已绑定用户查看状态。 |
| DocumentService (11) | `ImportDocument`, `PutDraft`, `DiscardDraft`, `DeleteDocument` | `Upload` 固定原件与目标头，只产新草稿；关闭上传后既不受理新导入，也不提交在途导入。`Catalog` 检查归属、草稿撤销与未发布时才可删除；`Publication` 保持草稿与发布指针独立。 |
| | `Publish`, `Withdraw` | [`Publication`](Publication.tla)：CAS、审计/回执/增量/任务原子性、同键幂等。撤下事务持久化独立清理意图，重放原作业号，不受普通构建队列阻塞；查证据时核对捕获的发布指针。 |
| | `GetDocumentHead`, `GetDocument`, `ListDocuments`, `ListRevisions`, `ListChunks` | `Catalog` 分开检查审核者、编辑者与读者，历史要求当前来源，文档列表精确筛选且授权后分页；`Publication` 检查最终放行；`Search` 检查分片的活动代、摘录和游标绑定。 |
| RetrievalService (8) | `Search`, `GetEvidence` | [`Search`](Search.tla) 检查库范围、可见排名、预算、双边降级同意、热更新/切代、模型外发与缓存复核。缺活动索引绑定时不进入编码或扫描；有效索引无匹配可返回空。搜索摘录、分片和证据读复用冻结正文的字节坐标；`GetEvidence` 不依赖索引。索引算法、规范化和真实召回质量另测。 |
| | `Compile`, `PutWiki`, `PutGraph` | [`KnowledgeViews`](KnowledgeViews.tla) 受理最新序号、来源和手工代竞争；`Publication` 展示代表性索引激活，`JobScheduler` 承担通用租约约束。 |
| | `ListGenerations`, `ReadWiki`, `ExploreGraph` | `KnowledgeViews` 检查公共状态映射、可见代排序/分页、列表和读请求共用公开 `generationId`、旧代或错误锚点不回退、Wiki 游标绑定、图遍历与端点/字节预算。兼容热更新保留活动视图，已退出物理代上的旧槽只返回历史元数据。真实字节计量和图数据另测。 |
| MemoryService (7) | `Observe`, `Correct`, `Forget`, `ProposeKnowledge` | [`Memory`](Memory.tla)：观察/采信、更正、遗忘、本人明确批准的独立草稿；`EngineComposition` 合成检查遗忘、缓存与切代。 |
| | `GetMemory`, `ListMemories`, `Recall` | `Memory` 按有效时间、获知时间、复核期和保留期选择事实；更正切分区间不改变被保留事实的复核期限。[`MemoryRecall`](MemoryRecall.tla) 检查选定的向量读取路径：物理绑定有效、事实和所有者过滤先于相关度截取、最终拒绝已过期或已遗忘的结果。向量路径失证不是业务空结果，不影响独立的结构化读取规则。 |
| ModelService (6) | `RegisterModel`, `ProbeModel`, `SetModelEnabled` | [`ModelCalls`](ModelCalls.tla)：注册默认停用、当前探测、受信端点；另有预算、派送、供应方未知结果对账和迟到结果保护。 |
| | `GetModel`, `ListModels`, `ListUsableModels` | `ModelCalls` 检查模型管理员档案视图及库管理者按宿主允许名单读取脱敏模型；可见档案不构成外发许可。真实档案目录、SDK 和配额另测。 |
| ConfigService (10) | `PreviewConfig`, `ApplyConfig`, `SetEmergencyPolicy` | [`Settings`](Settings.tla)：固定默认、覆盖/重置、计划、绑定预览、分项确认、不兼容异步激活、紧急限制。 |
| | `ExplainDependencies`, `DescribeConfig`, `GetDefaults`, `GetConfig`, `ListConfigVersions`, `GetCapabilities`, `GetEmergencyPolicy` | `Settings` 检查库/部署/运维权限分离、历史快照与当前头、字段硬限制、请求的依赖闭包和脱敏。完整字段与依赖表、文案按协议和 Rust 数据驱动测试验收。 |
| MigrationService (14) | `PauseMigration`, `ResumeMigration`, `PreviewRepair`, `ApplyRepair`, `ResolveReparseCandidate` | [`Migration`](Migration.tla) 的 `Pause`/`Resume`、修复票据/限定失败项；[`Reparse`](Reparse.tla) 在迁移成功后才允许对 `PENDING` 候选跳过或保存草稿，不得把失败工作项标记为已处置的候选。 |
| | `ListMigrations`, `GetMigration`, `ListMigrationShards`, `GetMigrationFailures`, `ListMigrationEvents`, `GetMigrationChecks`, `GetRepair`, `ListReparseCandidates`, `GetReparseCandidate` | `Migration` 检查持久进度与公开投影；[`MigrationReads`](MigrationReads.tla) 检查长轮询最终授权、游标位置及固定故障扫描水位与当前 `itemRef` 授权。`Reparse` 检查候选列表权限、分页、脱敏和未失效候选的正文读取。 |
| JobService (4) | `CancelJob`, `RetryJob` | [`JobScheduler`](JobScheduler.tla)：带版本的终态竞争，已失败旧作业不复开，唯一后继；重试回执绑定原主体与委托，管理权不能重放他人的请求。迁移/清理用专门流程。 |
| | `GetJob`, `ListJobs` | `JobScheduler` 的 `ScopedReads` 与 `ImportReadContract`：本人/管理员范围、私人任务隔离、清理进度脱敏。成功导入返回草稿文档与修订而非构建代，撤销必要访问权后两种投影均隐藏任务。 |

## MCP：10 个工具

[`McpAccess`](McpAccess.tla) 检查名单、最终调用与观察写入；`ReadsUseSharedProjection` 检查 MCP 使用与等价 gRPC 请求相同的模型读投影。旧工具清单不构成授权；`mcpRead` 关闭或紧急停用阻止 MCP 读，不关闭 gRPC，图开关只限制对应能力。实际 Streamable HTTP/stdio、会话、完整 JSON schema 和服务端共用用例需做契约测试。

| 工具 | 对应查询/动作 |
|---|---|
| `knowledge_search` | `Search` |
| `knowledge_bases` | `ListKnowledgeBases` |
| `knowledge_documents` | `ListDocuments` 发布视图 |
| `knowledge_read` | `GetDocument` 发布视图 |
| `knowledge_evidence` | `GetEvidence` |
| `knowledge_wiki` | `ReadWiki` |
| `knowledge_graph` | `ExploreGraph` |
| `memory_recall` | `Recall` |
| `memory_read` | `GetMemory` |
| `memory_observe` | `Observe`，需启用 MCP 写与私人记忆、本人写权及单独委托；外部证据仍须当前有效、可读且来源库允许记忆。不可用于 `Forget`、发布或管理。 |

## 跨域约束与 Rust/DST 验收

| 契约 | 后续可重放用例与真实适配器界限 |
|---|---|
| [#1](https://github.com/fucusx/folio-ferry/issues/1) 发布 | 同一头版本并发审核；提交丢回复；普通队列满时撤下；物理旧索引仍在，仅当前版本允许放行。见 [Publication 用例](README.md#转成-rustdst-验收)。 |
| [#3](https://github.com/fucusx/folio-ferry/issues/3) 目录/上传 | ACL 未证实前关读，归档/解档不恢复旧句柄；历史来源失效后只隐藏受影响的修订。代表性目录夹具验证隐藏项不影响可见条目的分页与字节预算。上传限一个会话、两块、一次导入及一次竞争写稿：重连读已提交进度，导入 pin 保护原件，旧任务不覆盖头也不发布。真对象需做耐久性、摘要、内容类型验证。 |
| [#4](https://github.com/fucusx/folio-ferry/issues/4) [`Authorization`](Authorization.tla) 与 MCP | 跨库组变更关闸后丢关系回复，按唯一 marker 对账；旧 epoch、过期委托和来源不全不能放行。MCP 检查读写开关、紧急停用和 Graph 能力变化，旧清单不能复用为凭据。授权模型限两库各一篇、一个共享组、一条在途请求；MCP 限一个委托会话、一次列举及一次调用。实机要证明授权读下界、宿主无旁路及入口一致性。 |
| [#5](https://github.com/fucusx/folio-ferry/issues/5) 检索/视图 | 对同一有权语料试验候选耗尽与真实空结果、整窗允许降级与终止故障、同物理集合热更新和换模型切代；验证搜索、分片、证据读取的混合宽度字节范围。视图保留全实际来源，隐藏节点不能参与路径。Search 每请求最多两轮、八个不同候选和一次环境变化；视图执行夹具限一个锚点目标槽、另有跨目标列表夹具。真实 ANN/BM25 召回和质量需数据集压测。 |
| [#6](https://github.com/fucusx/folio-ferry/issues/6) 私人记忆 | `Memory` 保留修正历史和合法独立转稿；`MemoryIndex` 检查热更新不换物理键、切代不丢新写或遗忘。`MemoryRecall` 限一个请求、五个记忆 ID、六个事实版本及一次环境变化，检查双时态、当前已采信的可用事实、排名截取和最终放行；有权结果为空与无法证明向量绑定分别验收。真实模型、索引和权威时间线适配须实测。 |
| [#7](https://github.com/fucusx/folio-ferry/issues/7) 配置/模型 | 确认配置写入与公有读快照语义、目标权限和脱敏、失败候选不解除即时限制。按当前库筛选可用档案，模型停用、来源撤回或计费未知不绕过派送/消费与重试边界。设置限一库加部署目标和五类代表字段；模型读取限一档案、两库，调用限一次逻辑调用、两次尝试和两个来源。真实分词、第三方对账和并发费用上限由适配器验证。 |
| [#8](https://github.com/fucusx/folio-ferry/issues/8) 重建/迁移 | `ContinuousReplay`、`AppliedCurrentProof`、`DurableActivation`、`ActivatedIndependentLayout` 检查连续追平和独立布局。事件读检查登记后复查、失权、空页和重置；故障页的数字水位由客户端保持，不是授权凭据。重解析转稿仍只修改一个文档，列表有多个候选保证排序和逐项授权；真实索引可读、锁和一致快照须独立取证。 |
| [#9](https://github.com/fucusx/folio-ferry/issues/9) 作业 | `CommitUsesAuthority` 同时防旧任务、旧分片执行者和旧输入；普通池满时独立许可仍可用；失败释放、崩溃重扫、重试只建一个后继。`ImportReadContract` 检查完成导入后本人/所属库管理员读取草稿坐标，撤权后不给详情或列表行。公平性、容量和实际数据库时钟未证明。 |
| [#9](https://github.com/fucusx/folio-ferry/issues/9) [`Recovery`](Recovery.tla) | `CommitHasIndependentIntent`、`AckHasIndependentRecord`：独立写入意图先于主库提交，独立完成记录先于回复。`CompleteRecovery` 检查截止点、无空洞、无待核对意图及当前复核；已提交但未回复的遗忘也不得复活。缺少独立证据时不开放。模型限单备份、单次主库丢失、分别检查 3/2 个事件；未建模取得未知提交凭据的运维过程或测量 RPO/RTO。 |
| [#9](https://github.com/fucusx/folio-ferry/issues/9) [`Upgrade`](Upgrade.tla) | `VersionSafeWriter`、`OldLeasesCannotCommit`、`CompatibleWritesUseCurrentWriter`、`CleanUpAfterDrain`：先扩展和验证读、停旧写/旧租约，再切新写；格式兼容的旧执行者同样必须通过写入代次检查；回退不删除已提交内容。两代二进制、一个代表性作业、至多两次业务提交；真实 ProtoJSON、旧客户端、滚动数据库升级仍需集成验证。 |
| [#9](https://github.com/fucusx/folio-ferry/issues/9) [`EngineComposition`](EngineComposition.tla) | `VerifiedCutoverOnly`：人工改 Wiki 或遗忘后，带旧内容水位的验证不得切代；`ReleasedPayloadStillEligible`：旧缓存、权限 epoch、来源撤下、模型停用和执行代次要在最后核对。三组配置局部合成领域输入/输出，不是对所有模块做乘积或等价性证明。 |

### 通用协议规则

- [`ReadPaging`](ReadPaging.tla) 在已授权、有序的快照上同时按条数和剩余编码字节取前缀，继续读取绑定查询、身份、版本和期限。它不决定调用者的可见范围，也不实现游标的持久化或编码。
- [`Admission`](Admission.tla) 的 `AdmissionIsRequestBound`、`PublicOutputBoundaries`：嵌入、UDS、gRPC、MCP 逐请求绑定受信身份和较短期限，未授权冲突不带版本，超限完整对象不截断返回。限固定连接预算、两个主体和单个请求；真实凭据验证、ProtoJSON 拒绝规则和错误封装仍需边界测试。
- [`WriteReceipts`](WriteReceipts.tla) 的 `ReplayUsesExactContext`、`VersionAndLifetime`、`NoNewIntentWithoutReconcile`：校验主体、委托、方法、存在位和预期版本；未终结异步任务保留回执；回执过期后对不确定结果先核查再决定，删除后仅可脱敏重查。用一条代表回执、两类方法、临界 TTL 与两次提交抽象。真实回执格式、TTL 数值和跨存储原子性另测。

迁移/重建所需独立且健康的物理布局、真实锁语义和索引水位，宿主写入授权的最新读下界，以及崩溃后的日志完整性是实机必须证明的前提。规格不以成功可达代替系统可用性、公平性、延迟或费用承诺。
