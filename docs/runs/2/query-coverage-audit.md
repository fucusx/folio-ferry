# Issue #2：查询契约覆盖盘点

- 时间：2026-12-23。关联[总任务 #2](https://github.com/fucusx/folio-ferry/issues/2)及子任务 #3–#9。
- 我对照开发契约包的 IDL、业务契约、授权与运行规约、模型运行约束、私人向量版本和迁移操作接口，检查读投影是否被 `.cfg` 的性质或 `.cases` 的见证执行，以及场景是否能表达关键误用和并发。参考代码不作为验收依据。两位隔离上下文的审核者分别复核了目录/视图和管理查询。
- 这是规格审阅，不是生产缺陷复现。我没有修改 TLA+ 模型、配置或生产代码，没有运行 TLC、Rust/DST 或实机检查。下表的验收均待补，不是本轮运行结果。

## 明确的模型输出差异

| 优先级 | 差异与证据 | 补充验收 |
|---|---|---|
| P0 · [#5](https://github.com/fucusx/folio-ferry/issues/5) | [Search](../../../specs/tla/Search.tla#L182-L260) 的重排回退只看 `fallback`，`partial` 仅由候选预算或通道丢失决定。`NoWholeFallback` 允许在混合场景里请求与配置都不接受部分结果时仍回退，且不检查降级标志。契约《模型运行约束》§4 和《依赖与阻塞》要求双方同意、`keep_fused`、至少一路成功且属于可降级的暂时故障。 | 重排阶段超时但总期限仍有效时，只有条件齐全才返回整窗原融合序、`partial=true`、`reranked=false` 和稳定原因；授权未知、响应错配、停用或总超时均拒绝，不当作普通回退。 |
| P1 · [#5](https://github.com/fucusx/folio-ferry/issues/5) | [KnowledgeViews](../../../specs/tla/KnowledgeViews.tla#L129-L140) 直接返回内部状态 `ready`；IDL 的 `GenerationState` 无 `GEN_READY`。`GenerationListVisible` 检查的是内部状态相等，不是公开映射。 | 已组装、未激活的可见候选返回 `GEN_BUILDING`，只有活动槽中的代可报告 `GEN_ACTIVE`。跨目标时同一 `buildSeq` 按 `generationId` 稳定排序。 |
| P1 · [#9](https://github.com/fucusx/folio-ferry/issues/9) | [JobScheduler](../../../specs/tla/JobScheduler.tla#L359-L365) 的成功投影统一带 `generationId`，没有 `IMPORT` 成功后客户端查询草稿所需的 `documentId`、`revision`。`ScopedReads` 检查的是有权范围、排序和脱敏，不检查成功导入的返回。 | 导入完成后有权者从 `GetJob` 和 `ListJobs` 取到一致的当前状态和草稿坐标，不返回构建代；失去必需输入权限后，两种查询都不返回该任务详情。 |

## 状态和断言仍未覆盖的组合

| 优先级 | 当前验证边界 | 补充验收 |
|---|---|---|
| P0 · [#5](https://github.com/fucusx/folio-ferry/issues/5) 检索配置与集合 | [Search](../../../specs/tla/Search.tla#L54-L76) 仅在切换时同时改 `Config`/`Release`，按 `row.cfg = Config` 判可见。没有 HOT 改查询参数但复用物理集合的场景。模型调用和迁移各自检查了活动绑定，未检查实际查询编码结果如何进入下一阶段召回。 | 同集合更新 `topK` 或 RRF 参数，新查询仍读兼容索引行，用新参数并返回新 `config_version`；旧缓存不复用，无重编码。换同维度但不兼容的模型或词表时，旧查询向量不得和新集合混用；重新查询或明确中止。 |
| P0 · [#4](https://github.com/fucusx/folio-ferry/issues/4) / [#5](https://github.com/fucusx/folio-ferry/issues/5) 检索范围与外发 | [Search](../../../specs/tla/Search.tla#L33-L79) 使用固定库和候选；`SendRerank` 的外发是全局布尔量，候选窗口要求读权但不能表示逐来源、逐目的的模型投递权。[ModelCalls](../../../specs/tla/ModelCalls.tla#L124-L137) 单独检查输入清单的投递许可，不覆盖两者组合。当前过滤夹具的同一条排除文档同时不满足集合、标签和时间条件，不能独立查出其中任一条件漏掉。 | 两库和单篇直授独立建样本，服务端按实际归属核对指定库；分别验证集合/文档组内并集、跨条件交集、标签全命中和时间边界。可读但不得发送给本次模型的候选及其来源不得进入重排输入；照常复核用户交付。低可见率下在有权语料上对照精确 Top-K，区分候选耗尽与真实空结果；实际召回质量由适配器实测。 |
| P0 · [#3](https://github.com/fucusx/folio-ferry/issues/3) 文档角色与历史 | [Catalog](../../../specs/tla/Catalog.tla#L57-L112) 将文档 write、publish、manage 合并到同一主体，历史按已分配修订号返回，没有可失效的修订来源。`Visibility` 已验证普通读者看不到草稿/历史，未验证审核者和写入者分权后的正确返回。 | 只有 publish 的审核者能读待审稿和空指针的头，不能读历史；仅具 write 的人按规则读当前/历史。历史修订引用的来源撤下或不可读时，详情和 `ListRevisions` 都不返回该修订；独立仍有效的历史不受影响。 |
| P0 · [#3](https://github.com/fucusx/folio-ferry/issues/3) / [#5](https://github.com/fucusx/folio-ferry/issues/5) 分页与视图 | `Catalog` 按授权生成有序结果，但没有授权后分页、子集合单独 ACL、文档标签过滤。`SearchChunks` 已验证旧索引代游标，`KnowledgeViewsWikiCursor` 已验证 Wiki 换代；[Wiki/图的正常读请求](../../../specs/tla/KnowledgeViews.tla#L228-L241)只取活动代、固定锚点。多数其他列表只建单页或授权后序列。 | 先过滤授权条目再分页，隐藏项不占槽、不生成下一页、不影响字节限额。身份、委托、目标、筛选、版本或游标寿命变化后，旧游标不能续页。新 `ReadWiki`/`ExploreGraph` 指定旧代不回退到活动代；拒绝 `sectionId` 与游标并传。图结果遵守字节预算并保留边的端点；只对可见数据被省略标 `partial`。现有 `SearchRequest` 本身无 `Page`，不把缺少 Search 翻页当作接口漏实现。 |
| P1 · [#1](https://github.com/fucusx/folio-ferry/issues/1) / [#5](https://github.com/fucusx/folio-ferry/issues/5) 证据一致性 | [Publication](../../../specs/tla/Publication.tla#L29-L36) 检查固定 UTF-8 区间；[Search](../../../specs/tla/Search.tla#L309-L317) 验证来源引用，但不返回模型化的摘录内容。两者没有共同检查规范化正文、搜索摘录、分片和 `GetEvidence` 的坐标与文本。 | 用混合宽度的文本测试同一修订的 `SearchHit.snippet`、`ListChunks` 和同引用的 `GetEvidence.excerpt`；精确匹配对应字节区间。超出 32 KiB 的证据请求拒绝而不截断，摘要只在完整字符边界收窄；原文有效时无索引也可取证，失效来源不可取。 |
| P0 · [#6](https://github.com/fucusx/folio-ferry/issues/6) 私人召回 | [Memory](../../../specs/tla/Memory.tla#L134-L160) 检查单时间线的所有者、历史选择和遗忘；[MemoryIndex](../../../specs/tla/MemoryIndex.tla#L50-L67) 接收已选 `factVersion`，绑定不可信时投影为空集合。未把双时态选择、向量命中、当前授权、`topK` 和最终放行放在同一读请求内；尚未验证无可信绑定的对外错误。 | 对 `knownAt`/`validAt` 选出的事实版本，过滤旧事实和其他所有者后再按相关度截取 `topK`。绑定失证返回 `FAILED_PRECONDITION`，不当作没有匹配或跨代扫描。向量候选已取而遗忘先于放行时，历史时间也不得返回该事实。 |
| P0 · [#4](https://github.com/fucusx/folio-ferry/issues/4) MCP 读开关 | [McpAccess](../../../specs/tla/McpAccess.tla#L48-L97) 已检查工具名单、所有权、委托和部分功能切换，没有 `features.mcpRead`/紧急 `mcpRead` 或 Graph 停用状态。映射成功不等于实际返回和同语义的 gRPC 读一致。 | 关闭 `mcpRead` 后不再公布或放行九种读工具；先列举或调用开始再关闭也不能凭旧检查交付。关闭 Graph 只阻相应能力。MCP 与 gRPC 使用同一业务查询规则。 |
| P0 · [#8](https://github.com/fucusx/folio-ferry/issues/8) 迁移观察 | [Migration](../../../specs/tla/Migration.tla#L525-L559) 用单任务和固定管理员做即时投影。`TimelineAndProgress` 已检查事件顺序、旧/超前游标重置；`ManagementProjections` 同状态计算故障两页且固定不可读引用，未检查等待后的授权变化或真实续页交错。 | 用任务解析出的真实库/部署目标授权。长轮询等待期间失权不返回事件或水位；超时空页保持位置。故障分页固定首批 `highWater`，随后追加、修复或撤权时按当前状态过滤，并隐藏不可读或私人的 `itemRef`。 |
| P1 · [#7](https://github.com/fucusx/folio-ferry/issues/7) 配置和模型查询 | [Settings](../../../specs/tla/Settings.tla#L166-L205) 有配置读投影，但 `.cfg` 的 `DependenciesSound` 只验证阅读者的代表性能力；管理权不区分库/部署，依赖查询未表达目标和请求特性。[ModelCalls](../../../specs/tla/ModelCalls.tla#L93-L106) 的 `ListUsableModels` 没有库参数；已有性质检查库管理员不可读取完整档案、可用列表不含端点，但未检查按宿主库允许名单筛选。 | 仅库管理者不能读取部署配置；省略版本读 active，显式查历史仍带当前 head/紧急策略。普通读者只见获准依赖闭包和脱敏原因，不可用候选试算。两库按各自宿主允许名单显示可绑定模型；同一档案取消某库许可后从其列表移除，且不返回地址或凭据引用。 |
| P2 · [#3](https://github.com/fucusx/folio-ferry/issues/3) / [#8](https://github.com/fucusx/folio-ferry/issues/8) 其他读面 | [Upload](../../../specs/tla/Upload.tla#L60-L67) 检查错误绑定看不到会话，未用 `GetUpload` 验证成功重连读取和过期时间。[Reparse](../../../specs/tla/Reparse.tla#L104-L116) 的详情有可达见证及当前输入检查，候选列表没有同类断言或多候选排序。 | 原调用者重连读取已提交的 `nextPart`、版本和到期时间；另一个委托不可见。重解析只列当前有权审阅的摘要，按 `createdAtMs`、`candidateId` 排序，分页时不暴露失权候选。 |

## 后续顺序与同步

我建议先修重排降级，补查询的放行、权限与版本交错；然后补共享分页规则以及各领域的结果映射、边界用例。TLA+ 验证有状态的拒绝及交付，Rust 单测/DST 验证字节与字段投影、稳定顺序、排序参数和可重放 I/O，SeekDB 与授权适配器独立验收。不要把静态边界值和所有 RPC 拼进一个模型。

GitHub 本轮未同步：`issue://2` 因 GitHub CLI 未认证而无法读取，公开页面可查 #5。表内链接指向已有任务；未在远端标记完成或创建子任务。