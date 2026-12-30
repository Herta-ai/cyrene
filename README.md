<div align="center">

# 🌸 Cyrene（昔涟）

**「如我所书，让每一段对话与知识化作永不消散的涟漪。」**  
*As I've Written — A Native MoonBit Context & Memory Database for AI Agents.*

<br/>

![Org](https://img.shields.io/badge/org-herta--ai-C084FC?style=flat-square)
![Language](https://img.shields.io/badge/MoonBit-v1.0.0--rc3%2B-8B5CF6?style=flat-square)
![Powered By](https://img.shields.io/badge/powered%20by-unmbt%2Fciallo-EC4899?style=flat-square)
![Protocol](https://img.shields.io/badge/protocol-mem%3A%2F%2F%20%C2%B7%20MCP%20%C2%B7%20REST-3B82F6?style=flat-square)
![Mode](https://img.shields.io/badge/development-Strict%20Clean--Room-10B981?style=flat-square)
![Status](https://img.shields.io/badge/status-Design%20%26%20Roadmap-F59E0B?style=flat-square)

<br/>

[设计理念](#-核心特性与设计理念) · [命名体系](#-世界观与命名体系) · [行业对标](#-行业生态对标与设计借鉴) · [架构总览](#-系统架构) · [技术栈选型](#-技术底座与生态选型) · [实施路线图](#-分阶段实施路线图) · [洁净室声明](#-严格洁净室开发规范) · [完整文档](#-设计调研与实施文档)

</div>

---

## ✨ 项目简介

**Cyrene（`herta-ai/cyrene`）** 是由 **`herta-ai`** 发起、基于 [`unmbt/ciallo`](https://github.com/unmbt/ciallo) 全栈框架打造的 **MoonBit 原生 AI Agent 上下文与长期记忆数据库**。

当前 AI 编程助手与智能体的上下文管理普遍面临三大痛点：**记忆碎片化、Token 上下文冗余浪费、以及多语言运行时极其笨重**（动辄需要 Python + Rust + Node.js + C++ 混合部署）。Cyrene 旨在以 **MoonBit Native 单二进制** 给出更轻盈、更优雅的解法：

- 🗂️ **像管理文件一样管理 AI 记忆**：通过统一的 `mem://` 虚拟文件系统，把长期记忆（Memory）、知识文档（Resource）、技能包（Skill）、规则（Rule）与会话历史（Session）纳入同一棵清晰的目录树。
- 📑 **L0 / L1 / L2 三层渐进式加载**：自动为目录与文档构建「摘要（Abstract）→ 概览（Overview）→ 原文（Detail）」三层视图，并在服务端按 Token 预算一步组装高信噪比上下文。
- 🔌 **单进程双模接入（REST + MCP）**：原生集成 `ciallo-mcp`，同时提供 **Streamable HTTP `/mcp`**、**Stdio MCP** 与 **REST `/api/v1/*`**，开箱对接 Claude Code、Cursor、Codex、Antigravity 等主流 Agent 工具。
- ⚡ **单二进制低开销，跨平台即开即用**：无 Python/Node 运行时负担，内置 SQLite WAL + FTS5 全文与嵌入式混合检索，从个人笔记本单机部署平滑扩展至团队多租户集群。

---

## 🎀 世界观与命名体系

Cyrene 采用「**主品牌立意 + 极简高频代号**」的双层设计，兼顾二次元辨识度与极客工程手感：

| 层次 | 命名 | 含义与使用场景 |
| :--- | :--- | :--- |
| **组织 / 发包域** | **`herta-ai`** | 黑塔 AI 基础设施生态（GitHub & `mooncakes.io`） |
| **主品牌 / 仓库 / 服务端** | **`herta-ai/cyrene`**（昔涟） | 核心服务端 `cyrene`、架构与文档主品牌 |
| **项目灵魂标语** | **「如我所书 · *As I've Written*」** | 记忆归档、知识沉淀与自我演化的核心理念 |
| **URI 协议与命令行** | **`mem://`** & **`mem`**（迷迷） | 昔涟的忆灵化身！日常高频读写极其简短顺手（`mem ls`、`mem search`、`mem://~/memories/...`） |
| **配置 / 隐私 / 归档** | `cyrene.toml` · `mem.toml` · `{{mem_privacy:...}}` · `.mempack` | 全链路独立原创的 Clean-Room 协议与格式规范 |

### 命令行与路径一览（设计预览）

```bash
# 1. 启动 Cyrene 本地服务端（同时暴露 REST API 与 /mcp）
cyrene serve --config cyrene.toml

# 2. 用迷迷（mem CLI）像本地终端一样浏览与检索上下文
mem ls mem://~/memories/
mem read mem://~/memories/profile.md
mem search "MoonBit 异步取消与生命周期最佳实践" --mode context --max-tokens 4000

# 3. 导入知识文档（自动切分并异步生成 L0/L1 分层摘要与混合索引）
mem add-resource ./architecture-notes.pdf --to mem://resources/notes/

# 4. 隐私凭据安全注入：自动替换占位符并实时遮罩子进程日志中的明文密钥
mem privacy run --env API_KEY='{{mem_privacy:me:mem://~/privacy/credential/openai#/values/key}}' -- ./deploy.sh
```

---

## 🌟 核心特性与设计理念

1. **统一 `mem://` 上下文文件系统**
   - 清晰的命名空间隔离：`mem://user/<uid>/`（支持请求期 `mem://~/` 别名）、`mem://resources/`、`mem://agent/`、`mem://buckets/`、`mem://system/`。
   - 支持路径锁（精确锁 / 目录树锁）、多租户目录级 ACL、标签与属性元数据、以及基于 ZIP64 的 `.mempack` 导入导出。
2. **分层上下文与单次请求组装（Context Assembler）**
   - 侧车文件 `.abstract.md`（L0）与 `.overview.md`（L1）携带结构化 YAML Frontmatter，追踪新鲜度并保护人工修订内容。
   - 结合语义向量、BM25 全文、路径前缀 `DirIndex` 与 Roaring Bitmap 预过滤、时间衰减、跨轮去重账本与 Token 预算裁剪，单次请求即可返回可直接注入 Prompt 的精选上下文。
3. **纯 MoonBit 多格式文档解析与异步语义流水线**
   - 原生支持 Markdown、PDF、Office（DOCX/XLSX/PPTX）、CJK 优化网页正文提取（Readability）与代码仓库；复杂 OCR/音视频预留可选外部解析 Sidecar 接口。
   - 解耦「解析落盘（零 LLM）」与「自底向上 DAG 异步语义生成」，支持任务追踪、失败重试与取消。
4. **会话工作记忆与长期记忆自演化**
   - 支持多形态消息（Text / Context / Image / Tool）与超大工具输出自动外置；
   - 轮次感知保留（Turn-Aware Retention）+ 守卫式结构化 **Working Memory** + 两阶段提交（同步归档 + 异步抽取）+ 空闲自动提交；
   - 模板化记忆分类（`profile`、`preferences`、`entities`、`events`、`experiences` 等）配合 ReAct + PatchMerge 抽取循环与双向关联链接（`links`/`backlinks`）。
5. **隐私凭据隔离与静态加密**
   - 版本化凭据库 + Aho-Corasick 毫秒级多模式脱敏 + 结构化 JSON/YAML 安全改写；
   - 基于 `ciallo-security` `AeadKeyRing` 的 AES-256-GCM + HKDF-SHA256 按账户信封加密。

---

## 🔭 行业生态对标与设计借鉴

AI Agent 记忆与上下文赛道已经演化出多条清晰的技术流派。Cyrene 在坚持 **Strict Clean-Room 独立原创** 的前提下，横向参考各流派的公开范式长板，力求在「**人类可读透明性**」「**单二进制极简部署**」与「**检索/演化智能度**」之间取得最佳平衡：

| 代表项目 / 流派 | 核心范式 | 代表性亮点 | Cyrene 的差异化定位与吸收灵感 |
| :--- | :--- | :--- | :--- |
| **Mem0 / OpenMemory** | 向量 + 可选图谱 + LLM 事实抽取 | 生态成熟、开箱即用的用户/会话/Agent 个性化事实记忆；OpenMemory 主打本地 MCP | 弥补扁平 Fact List 对大型文档树/代码库/技能包管理偏弱的短板，用 `mem://` 目录树统一承载 |
| **Zep / Graphiti** | **双时间线知识图谱**（Bi-Temporal KG） | 事实变更时采用时间戳**软失效**而非硬删除，支持回溯「过去某刻 vs 当下」的事实真相，检索延迟极低 | **重点借鉴**：在记忆文件 Frontmatter 引入可选 `valid_from` / `superseded_at` 软失效字段，以极低复杂度获得时间感知能力 |
| **Letta**（原 MemGPT） | **OS 虚拟内存分页** | 将上下文窗口抽象为可编辑 Core Memory 块，由 Agent 通过工具自主换入换出 | **重点借鉴**：保留可被 Agent 主动读写的 Working Memory / Core 块，同时保持 Cyrene 为轻量化、可插拔的上下文数据库而非绑定式 Agent Runtime |
| **Cognee** | 知识图谱优先引擎 | 擅长将 PDF、代码、对话等多源异构内容映射为多跳实体关系图以支持深度关联推理 | 以轻量双向 `links`/`backlinks` + L0/L1 层级导航兼顾关联遍历与可控 Token 成本，避免重型图谱构建开销 |
| **Supermemory** | 高吞吐上下文与记忆 API | 面向产品团队的极速多源知识接入与云端/边缘托管体验 | 专注**本地优先、单二进制自托管**与完全数据主权，同时借助 `ciallo` 架构保留平滑扩展至团队多租户集群的能力 |
| **ai-memory 系列**（`alphaonedev/ai-memory-mcp` · `akitaonrails/ai-memory` · `scanadi/mcp-ai-memory`） | 单二进制 MCP / Git+Markdown / 衰减与关系图 | ① 单二进制同时提供 MCP + HTTP + CLI（SQLite 本地 / PG 企业）；② 普通 Markdown + Git 为唯一真相源、零 LLM 即可跑索引；③ 内置记忆衰减曲线与 `references`/`contradicts`/`extends` 关系边 | **重点借鉴**：同样走 MoonBit 原生单二进制（MCP + HTTP + CLI）路线；确保零 LLM 配置下（纯文件 + FTS5/正则 + MCP）即可极速可用，并在关系边与衰减评分上吸收其轻量设计 |
| **文件系统上下文流派**（如 OpenViking 等） | 虚拟文件系统 + L0/L1/L2 分层 + MCP | 统一纳管记忆、知识文档、技能与会话，通过三层渐进加载与单次请求预算组装显著省 Token | 以 `mem://` 独立原创契约吸收「分层渐进加载 + 上下文组装」范式，结合 `unmbt/ciallo` 与纯 MoonBit 生态消除多语言运行时负担 |

---

## 🏗️ 系统架构

```mermaid
flowchart TB
  CLI["mem CLI (单二进制)"] -->|REST /api/v1/*| API
  Agents["AI Agents / IDE<br/>Claude Code · Cursor · Codex · Antigravity"] -->|Streamable HTTP /mcp<br/>或 Stdio MCP| MCP
  UI["Web Studio / SDK"] -->|REST & SSE| API

  subgraph Cyrene["herta-ai/cyrene (MoonBit Native · Powered by unmbt/ciallo)"]
    direction TB
    API["cyrene-api<br/>路由 · 9阶段管道 · 多租户鉴权 · OpenAPI"]
    MCP["cyrene-mcp<br/>ciallo-mcp (Streamable HTTP / Stdio + Portable Schema)"]

    subgraph Bundles["核心业务 CapabilityBundles"]
      VFS["mem-vfs & mem-uri<br/>mem:// · Local/S3FS · PathLock · ACL · .mempack"]
      RET["mem-retrieve<br/>find / search / ContextAssembler / Rerank"]
      SES["mem-session<br/>Working Memory · 两阶段提交 · 记忆抽取循环"]
      ING["mem-ingest<br/>文档解析 · 分层切分 · 自底向上 L0/L1 DAG"]
      PRV["mem-privacy<br/>Aho-Corasick 脱敏 · 凭据库 · AeadKeyRing"]
    end

    subgraph Infra["底层引擎与外部协议"]
      IDX["mem-index<br/>moonsearch/pounce + Roaring + DirIndex + FTS5"]
      AI["mem-ai<br/>ciallo ResilientHttpClient + SSE + json_repair"]
      DATA["ciallo 数据与治理<br/>SQLite WAL · Blob · Queue/Cron · Lifecycle · OTel"]
    end

    API --> Bundles
    MCP --> Bundles
    Bundles --> IDX
    Bundles --> AI
    Bundles --> DATA
  end
```

---

## 🧰 技术底座与生态选型

本项目以 **`unmbt/ciallo`（Native 目标，标准库 `moonbitlang/core/async`）** 为核心框架底座，严格执行 **`core/async` 运行时防火墙**（不引入依赖第三方 `moonbitlang/async` 的外部包），充分复用 `mooncakes.io` 实盘核验通过的零依赖/纯同步开源组件：

| 层次 | 选型组件 | 作用说明 |
| :--- | :--- | :--- |
| **Web / MCP / 治理底座** | [`unmbt/ciallo`](https://github.com/unmbt/ciallo)（`ciallo`、`ciallo-native`、`ciallo-mcp`、`ciallo-security`、`ciallo-resilience`、`ciallo-config`、`ciallo-log`、`ciallo-actuator`、`ciallo-otel`、`ciallo-testing`） | 覆盖 ~65%–70% 的 HTTP、MCP（HTTP+Stdio）、鉴权加密、限流熔断、配置与可观测性基础设施 |
| **持久化、队列与对象存储** | `ciallo-driver-sqlite`（内置 `sqlite3.c` WAL + 拟启 FTS5）、`ciallo-blob`（FS/S3）、`ciallo-queue` & `CronRunner`、后期可选 `ciallo-driver-pg` & `ciallo-redis` | 元数据、任务追踪、异步队列、定时调度与多副本扩展 |
| **检索与位图（`mooncakes.io`）** | `Gelisi/moonsearch`、`duobei/pounce`、`huanguan-Q/roaring` | 零依赖 CJK/EN 分词、BM25F、HNSW/SIMD 向量索引与 Roaring Bitmap 过滤 |
| **文档与文本（`mooncakes.io`）** | `moonbitlang/office`（`pdflite`/`pdf2md`/`ooxml`）、`ZSeanYves/markitdown`、`fatedawn/readability`、`yuxuan-fan/moonmark`、`bobzhang/yaml`、`ZSeanYves/moonjinja`、`hustcer/fzip` | 零 Python 依赖覆盖 PDF/Office/CJK 网页/Markdown 解析、YAML、Jinja 模板与流式 ZIP64 |
| **安全、匹配与测试（`mooncakes.io`）** | `helios-house/aho-corasick`、`moonbitlang/regexp`、`moonbitstack/moonglob`、`bobzhang/difflib`、`ZSY2221/json_repair`、`weopqrst/mooncassette` | 隐私多模式扫描、RE2 线性正则、`.gitignore` Glob、补丁比对、LLM JSON 修复与离线录制回放 |
| **核心自研层** | `mem-ai`（基于 `ciallo` `ResilientHttpClient`）+ 多租户路径感知向量过滤层 + 全部业务模块 | 统一 OpenAI/Anthropic/Ollama/Rerank 协议；多租户 `DirIndex`/ACL/时间衰减与记忆引擎 |

---

## 🗺️ 分阶段实施路线图

> 详细任务拆分、模块拓扑、`ciallo` 前置增强与开放议题见 [docs/08-implementation-roadmap.md](./docs/08-implementation-roadmap.md)，后续可根据开发节奏随时调整。

- **🔧 前置增强（`unmbt/ciallo`）**
  - `ciallo-driver-sqlite` 启用 `-DSQLITE_ENABLE_FTS5`；
  - `ciallo-mcp/protocol` 补齐 Portable JSON Schema 拍平器（兼容 Gemini 等严格工具协议）；
  - 确立 Native 单线程事件循环的 CPU 密集计算让出规范（`@async.pause()` / 异步队列隔离）。
- **🌱 Phase 0 — 骨架、VFS 与 MCP 最小闭环**
  - 初始化 `moon.work` 工作区，实现 `mem-uri`、`LocalFS` + `PathLock`、`dev`/`api_key` 鉴权、SQLite WAL + FTS5；
  - 暴露 REST 文件读写与 `/mcp`（Streamable HTTP + Stdio）首批 9 个工具（`list`/`tree`/`read`/`write`/`edit`/`rm`/`mv`/`grep`/`glob`），配极简 `mem` CLI。
- **🔍 Phase 1 — AI 客户端、混合检索与文档分层入库**
  - 实现 `mem-ai`（OpenAI/Ollama/Anthropic/Rerank + `json_repair`）与 `mem-index`（混合检索 + `DirIndex` + Roaring + 时间衰减）；
  - 打通 Markdown/PDF/Office/Readability 文档入库与自底向上 L0/L1 异步语义队列；
  - 上线 `find` 与 `search(mode="context")` 单次请求上下文组装器，引入 `mooncassette` 离线 CI 回归。
- **🧠 Phase 2 — 会话记忆自演化与隐私凭据库**
  - 实现 Message Part 与超大工具输出外置、Turn-Aware 保留、Working Memory、两阶段提交与空闲自动提交；
  - 落地模板化记忆抽取（`profile`/`preferences`/`entities`/`events`/`experiences`）与双向链接；
  - 完成版本化隐私库、Aho-Corasick 脱敏、`AeadKeyRing` 加密与 `mem privacy run`。
- **🚀 Phase 3 — 生产硬化与生态扩展**
  - `.mempack` 流式备份恢复、多租户 Admin/ACL、可选 `pgvector` + Redis 多副本集群、外部解析 Sidecar 接口、外部 MCP Broker 与静态管理台挂载。

---

## 🛡️ 严格洁净室开发规范（Strict Clean-Room）

本项目实行严格的 **两阶段洁净室（Clean-Room）开发防火墙**（详见仓库级约束 [AGENTS.md](./AGENTS.md)）：

1. **阶段 A（规范提炼期，已完成）**：仅做公开范式与功能边界的宏观分析，提炼抽象化的需求规格与工程选型文档沉淀于 `docs/`。
2. **阶段 B（洁净室实现期）**：
   - 本仓库内**物理零包含**任何第三方参考项目源码；
   - 实现阶段所有开发者与 AI Agent **严禁读取、复制、改写或翻译**任何第三方参考项目的源代码、提示词模板或私有配置；
   - 全部代码、数据模型、提示词与测试均仅依据本项目自有 `docs/` 设计文档与公开协议标准，以 MoonBit 惯用风格独立原创实现。

---

## 📚 设计调研与实施文档

- 📖 [docs/README.md](./docs/README.md) — 文档总览与核心结论
- 🏛️ [docs/01-architecture-and-storage.md](./docs/01-architecture-and-storage.md) — 核心架构、虚拟文件系统与向量存储范式
- 🔎 [docs/02-retrieval-parsing-and-models.md](./docs/02-retrieval-parsing-and-models.md) — 检索引擎、文档解析入库与模型抽象
- 🧠 [docs/03-sessions-memory-privacy-and-services.md](./docs/03-sessions-memory-privacy-and-services.md) — 会话生命周期、记忆演化、隐私库与后台服务
- 🌐 [docs/04-server-api-auth-gateway-and-ops.md](./docs/04-server-api-auth-gateway-and-ops.md) — HTTP 服务端、多租户鉴权、Gateway 与部署拓扑
- 🔌 [docs/05-cli-mcp-plugins-and-ecosystem.md](./docs/05-cli-mcp-plugins-and-ecosystem.md) — CLI、MCP 工具集、Agent 插件与生态分层
- 🧩 [docs/06-ciallo-feasibility-and-gap-analysis.md](./docs/06-ciallo-feasibility-and-gap-analysis.md) — 基于 `unmbt/ciallo` 的可行性评估与三层能力缺口
- 🧁 [docs/07-mooncakes-ecosystem-audit.md](./docs/07-mooncakes-ecosystem-audit.md) — `mooncakes.io` 全量基础库实盘选型与避坑清单
- 🗺️ [docs/08-implementation-roadmap.md](./docs/08-implementation-roadmap.md) — `herta-ai/cyrene` 洁净室实施蓝图与工程建议

---

<div align="center">

*「往昔的涟漪荡起，如我所书，为每一个 AI Agent 留住珍贵的记忆 ♪」*

</div>
