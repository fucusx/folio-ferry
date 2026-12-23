# folio-ferry 品牌与产品表达规范

本文档定义 **folio-ferry** 的品牌定位、标语、视觉识别与动态短片。文中的产品能力是设计目标，不代表已经发布或可以部署。矢量资产清单与工程接入见 [品牌标识与使用文档](brand.md)。

---

## 1. 品类与定位

### 品类定义

**Verifiable Knowledge Runtime（可信知识运行时）**
统一承载人工知识库（Human Knowledge）、双时间线智能体记忆（Bitemporal Agent Memory）与全链路可追溯知识加工（Traceable Knowledge Processing）的 Rust 基础设施内核（`Rust / SeekDB / SpiceDB / gRPC / MCP`）。

### 一句话定位

面向需要将内部文档与智能体记忆接入 AI 工作流的工程与平台团队，**folio-ferry** 是将权限裁决绑定在放行瞬间的可信知识运行时：确保每一份交付内容都具备明确来源（`SOURCE`）、不可变版本与当前授权（`POLICY`），并在文档撤下或记忆遗忘后让所有派生视图、图关系与缓存同步停止放行（`VIEW`）。

---

## 2. 品牌标语与口号矩阵

### 旗舰主标语

| 语言 | 主标语 | 副标语 |
|---|---|---|
| **中文** | **有据可查，撤权即止。** | 人工知识库、智能体记忆与可追溯的知识加工运行时 |
| **English** | **Proven by source. Stopped on revoke.** | The Verifiable Knowledge Runtime for human corpora and agent memory. |

### 短口号

| 适用场景 | 中文 | English |
|---|---|---|
| 仓库简介 / 首页副题 | **知识可溯，记忆可忘。** | **Knowledge that traces. Memory that forgets.** |
| 架构封面 / 视频标题 | **来源 · 策略 · 视图。放行时刻，即刻裁决。** | **Source. Policy. View. Authorized at release.** |
| 海报 / 社交卡片 | **只渡此刻获准的知识。** | **Only what still stands crosses.** |
| 特性总览 | **不越权，不复活，不猜出处。** | **Never leak. Never resurrect. Never guess.** |

### 电梯演讲

- **10 秒版**：`folio-ferry` 是用 Rust 打造的可信知识运行时——将人工知识库、双时间线 Agent 记忆和混合检索统一在“放行时刻强鉴权 + 全链路来源失效”的确定性内核之上。
- **30 秒版**：`folio-ferry` 按 `SOURCE → POLICY → VIEW` 组织整条知识链路：权限变更先关闸推进 `epoch`，放行瞬间复核全部来源授权；Wiki、图谱、摘要与缓存按实际输入清单级联失效；私人记忆分离有效时间与认知时间并支持灾备级真遗忘；索引升级采用不停服候选代与四水位原子切换。

---

## 3. 六大核心产品亮点

| # | 亮点 | 痛点 | 核心能力 |
|---|---|---|---|
| **01** | **放行时刻强鉴权闸门**<br>`Release-Time Policy Gate` | 查询前单次鉴权无法阻断撤权并发期间的在途请求、缓存与模型外发 | 宿主经 SpiceDB 变更权限前先关闸（`k_barrier / k_gate`）并推进 `epoch`；向用户返回、向模型投递（`SendToModel`）、激活候选代各裁决一次；超时或 `UNKNOWN` 一律拒放，不回退旧权限缓存 |
| **02** | **全链路血缘与级联失效**<br>`Manifest Provenance & Cascade` | 模型脚注容易遗漏来源；原文档撤下后，派生 Wiki、摘要与图路径仍持续外露 | `k_manifest / k_input` 记录加工实际读过的全部资料；任一来源撤下或失权，关联摘要、Wiki、图边（含隐藏中间跳）立即停服并沿反向索引清理；原文证据精确定位到不可变修订的 UTF-8 字节区间 |
| **03** | **双时间线智能体记忆与真遗忘**<br>`Bitemporal Memory & True Forget` | 向量库难以区分事实生效时间与认知时间，删除后易在派生数据或备份恢复中复活 | 分离有效时间（`validAt`）与认知时间（`knownAt`），更正仅切分受影响区间；状态流转 `PENDING → DISPUTED → ACTIVE → STALE`（30 天未复核自动陈旧，访问不续期）；`Forget` 封禁并全量清除且灾备重放不复活；升格团队草稿（`ProposeKnowledge`）需本人显式确认 |
| **04** | **权限前置的三路混合检索**<br>`Authorized Hybrid Retrieval` | 先融合 Top-K 再过滤权限会浪费召回配额并泄露排序；模型不可用时检索中断 | 全文（BM25）+ 稠密向量（L2）+ 稀疏向量（内积）各自先去重、排撤、逐项鉴权，再按可见集合重排与加权 RRF 融合；重排前复核 `SendToModel`；大模型为可选加工步骤，零模型即可运行发布、全文检索、证据与撤回闭环 |
| **05** | **8 维正交版本与租约护栏**<br>`Orthogonal Versioning & Fences` | 单一版本号使配置改动与文档改动互相冲突；超时重试的旧执行者迟到覆盖新结果 | 独立维护 `objectVersion`、`revision`、`configVersion`（`active / desired / latest`）、`releaseId`、`buildSeq / generationId`、`epoch`、`jobVersion / fence`；迟到提交条件更新归零，提交后丢回复通过幂等回执安全重放 |
| **06** | **不停服蓝绿切代与定向修复**<br>`Zero-Downtime Cutover & Repair` | 更换嵌入模型或调整索引参数需停服重建或混代；局部失败只能全量重跑 | 93 项配置支持 `PreviewConfig` 预演与 39 节点 `ExplainDependencies` 阻塞解释；后台构建不可见候选代并追平 `k_delta`，满足 `appliedSeq = verifiedSeq = indexed_through = content_seq` 四水位严等后原子切换；局部失败支持 `RETRY_ITEM / RECOMPUTE / RECONCILE` 定向修复；MCP 仅暴露裁剪后的 9 读 + 默认关闭的 1 写 |

---

## 4. 受众沟通话术

| 受众 | 核心关注 | 主推亮点 | 推荐话术 |
|---|---|---|---|
| **AI / Agent 平台架构师** | MCP 越权访问、记忆时间线混乱、Prompt 越界 | 放行闸门 + 双时间线记忆 + 最小权限 MCP（9 读 1 写，发布/遗忘/配置不暴露） | “把知识检索与个人记忆的权限边界收进 Rust 内核，不交给 Prompt 赌运气。” |
| **企业安全与合规负责人** | 文档撤下后摘要/图谱/缓存继续泄露、模型外发失控、灾备恢复导致已删数据复活 | 级联失效 + `SendToModel` 外发白名单 + 灾备不复活机制 | “撤下一篇文档，从原文、缓存、摘要到图关系与记忆，全链路立刻止流。” |
| **存储与基础设施工程师** | 改索引参数停服、向量混代、旧任务覆盖新代、配置改动黑盒 | 8 维正交版本 + 四水位原子切代 + `PreviewConfig` 预演与定向修复 | “先算清影响、构建隔离候选代、四水位齐平再原子切流，绝不盲改线上索引。” |

---

## 5. 语调与用语规范

### 语调准则

- **确凿克制**：用机制、水位、状态机与边界陈述事实，不使用夸大形容词。
- **明示边界**：明确说明前提与能力边界（如“大模型是可选加工步骤”“放行事务提交是裁决点，已交出网络的字节不宣称可追回”）。
- **精炼直接**：短句、零冗余、面向工程师表达。

### 推荐与禁用表达

| 推荐表达 | 禁用表达 |
|---|---|
| “可信知识运行时” / `Verifiable Knowledge Runtime` | “全能 AI 超级大脑” / “下一代智慧中枢” |
| “大模型是可选加工步骤” | “大模型全自动托管一切知识” |
| “在放行时刻核验当前授权” | “100% 绝对零风险防护” |
| “支持灾备重放不复活的真遗忘” | “无限永久记忆，越用越懂你” |

---

## 6. 视觉识别规范

### 标志与色系

- **主标志**：`Riley Continuum`（图形标 `mark/`、横版组合 `lockup/`、单色标 `logo-mono.svg`、`favicon.svg`，见 [assets/brand/](../assets/brand/)）。
- **官方默认色系**：`verdigris`（航道青）。
- **扩展色系**：`klein`（克莱因靛）、`ikeda`（池田单色）、`cruzdiez`（物理朱砂）、`turrell`（特瑞尔青）。

### 色彩令牌

完整令牌文件见 [design-tokens.json](../assets/brand/design-tokens.json) 与 [design-tokens.css](../assets/brand/design-tokens.css)。

| 角色 | Token | Dark Runtime | White Gallery | 适用范围 |
|---|---|---|---|---|
| **主画布** | `--ff-ground` | `#0B1D26` | `#FFFFFF` | 页面底色、视频画布背景 |
| **次级表面** | `--ff-surface` | `#102834` | `#F4F8F7` | 卡片、面板、代码块、表格底色 |
| **细描边** | `--ff-border` | `#1F3F4F` | `#D7E6E3` | 分割线、框线 |
| **主墨色** | `--ff-ink` | `#F8FAFC` | `#0B1D26` | 标题、正文、主标志亮面 |
| **次级文字** | `--ff-ink-muted` | `#94B4C1` | `#47626E` | 注释、元数据、辅助标签 |
| **主强调色** | `--ff-accent` | `#5EEAD4` | `#0D9488` | 高亮状态、放行标识、关键分割线 |
| **深层强调** | `--ff-accent-deep` | `#0F766E` | `#115E59` | 织带阴影槽、深态辅助色 |
| **撤下 / 阻断态** | `--ff-revoke` | `#FB7185` | `#E11D48` | 关闸、撤权、拒放、遗忘状态标识 |

### 字体规范

| 层级 | 西文字体 | 中文字体 | 字重 / 字距 |
|---|---|---|---|
| **展示标题（Display）** | `Outfit` | `"PingFang SC"`, `"Noto Sans SC"`, sans-serif | `600` · `-0.03em` |
| **正文（Body）** | `Inter` | `"PingFang SC"`, `"Noto Sans SC"`, sans-serif | `400 / 500` · `0` |
| **代码 / 标注（Mono）** | `IBM Plex Mono` | `"SF Mono"`, monospace | `500` · `+0.08em ~ +0.16em` |

---

## 7. 动态短片内容规范

两套短片采用纯英文极简排版（每幕 2–4 个关键词，无示例文档名），资产位于 [`assets/motion/`](../assets/motion/)。

### 16:9 概念短片（`brand-intro` · `12.0 s` · `1920 × 1080` · `30 fps`）

| 幕次 | 时段 | 视觉底色 | 画面文案 |
|---|---|---|---|
| `act1-source` | `0.0–3.0 s` | `#FFFFFF` | `01 · SOURCE` / `PROVEN` / `IMMUTABLE REVISION` |
| `act2-policy` | `3.0–6.2 s` | `#FFFFFF` → `#5EEAD4` → `#0B1D26` | `02 · POLICY GATE` / `REVOKED` / 逐项清退 `WIKI · GRAPH · CACHE · MEMORY` |
| `act3-view` | `6.2–9.0 s` | `#0B1D26` | `03 · VIEW` / `AUTHORIZED` · `BITEMPORAL` / `TRUE FORGET` |
| `act4-lockup` | `9.0–12.0 s` | `#0B1D26` | `folio-ferry` / `Proven by source. Stopped on revoke.` / `SOURCE · POLICY · VIEW` / `Rust · SeekDB · SpiceDB · MCP` |

### 1:1 社交短片（`social-square` · `9.0 s` · `1080 × 1080` · `30 fps`）

| 幕次 | 时段 | 视觉底色 | 画面文案 |
|---|---|---|---|
| `sq1-source` | `0.0–2.8 s` | `#FFFFFF` | `SOURCE` / `IMMUTABLE REVISION` |
| `sq2-policy` | `2.8–6.0 s` | `#FFFFFF` → `#5EEAD4` → `#0B1D26` | `POLICY` / 逐项清退 `WIKI · GRAPH · CACHE · MEMORY` / `VIEW` / `AUTHORIZED AT RELEASE` |
| `sq3-lockup` | `6.0–9.0 s` | `#0B1D26` | `folio-ferry` / `Proven by source. Stopped on revoke.` / `SOURCE · POLICY · VIEW` |
