<div align="center">

# 🌸 Cyrene（昔涟）· Personal Edition

**「如我所书，让每一段对话与知识化作永不消散的涟漪。」**  
*As I've Written — A Single-Binary Native MoonBit Local AI Memory & Hybrid RAG Engine.*

<br/>

![Org](https://img.shields.io/badge/org-herta--ai-C084FC?style=flat-square)
![Language](https://img.shields.io/badge/MoonBit-v1.0.0--rc3%2B-8B5CF6?style=flat-square)
![Powered By](https://img.shields.io/badge/powered%20by-unmbt%2Fciallo%200.5-EC4899?style=flat-square)
![Binary](https://img.shields.io/badge/single%20binary-mem.exe%20(%E2%89%A415MB)-3B82F6?style=flat-square)
![Baseline](https://img.shields.io/badge/zero--LLM-ready%20out%20of%20the%20box-10B981?style=flat-square)
![Status](https://img.shields.io/badge/status-Spec%20Ready%20%C2%B7%20Pre--M0-F59E0B?style=flat-square)

<br/>

[项目简介](#-项目简介) · [命名体系](#-命名体系与使用预览) · [架构总览](#-系统架构) · [工作区拓扑](#-精简工作区拓扑) · [技术栈](#-技术底座与生态选型) · [路线图](#-分阶段路线图) · [合规边界](#-分级白名单合规规范) · [完整文档](#-设计规格与调研文档)

</div>

---

## ✨ 项目简介

**Cyrene Personal Edition（`herta-ai/cyrene`，单二进制入口 `mem.exe` / `mem`）** 是由 **`herta-ai`** 发起、基于 [`unmbt/ciallo`](https://github.com/unmbt/ciallo) 打造的 **零外部运行时依赖（无 Python / Node.js / Docker）、单可执行文件个人本地 AI 记忆与轻量混合 RAG 引擎**。

相比动辄需要多语言进程拼装、强依赖外置 LLM 才能启动的重型记忆服务端，Cyrene 个人版将重心聚焦到极致的**本地工程体验**与**高信噪比上下文供给**：

- ⚡ **开箱零模型可用**：无需配置任何 API Key 或本地推理服务，即刻拥有中英文与代码标识符分词、SQLite FTS5/BM25 全文检索、确定性 L0/L1 文档与代码骨架提取、`[[双链]]` + 实体标签 1-Hop 关联扩散。
- 📂 **本地真实 Markdown 为唯一真相源**：支持通过 `mem mount` 原地双向挂载 Obsidian Vault、Git 仓库或项目 `docs/`，不复制原文件、不污染原目录；单文件 SQLite WAL 为 100% 可重建派生索引。
- 🧠 **宿主 Agent 主导记忆整理**：把复杂推理交给调用方前沿编码 Agent（Claude Code、Cursor、Codex、Antigravity），Cyrene 仅暴露 **7 个高正交、扁平 Portable Schema MCP 工具** + 原生单二进制 `mem hook`，并在服务端提供双时间线软失效、抗绕过脱敏、防记忆投毒与 50 步 `Undo Journal` 硬护栏。
- 🔌 **Auto-Daemon 多窗口零冲突**：同时开启 5+ 个 IDE 窗口调用 `mem.exe mcp` 时自动复用同一个后台本地守护进程（Sidecar SQLite 锁 + 认证回环 `/mcp`），零 `SQLITE_BUSY`、零重复内存索引、Windows 一等公民支持。
- 📈 **按需渐进增强且 100% Fail-Open**：一行配置即可接入本机 **Ollama Embedding** 解锁「BM25 + Int8 向量 + 1-Hop 图」混合检索，按需启用外部 Rerank API 或 Chat API；任意模型离线或超时自动无感退化回纯 BM25 模式，绝不阻塞工作流。

---

## 🎀 命名体系与使用预览

| 层次 | 命名 | 含义与使用场景 |
| :--- | :--- | :--- |
| **组织 / 主品牌** | **`herta-ai/cyrene`**（昔涟 · *As I've Written*） | 核心仓库、架构品牌与桌面端愿景 |
| **单二进制与 URI** | **`mem.exe` / `cyrene.exe`** & **`mem://`** | 双薄壳入口防撞名（`moon install herta-ai/cyrene/cmd/mem` 或 `cmd/cyrene`）；高频路径 `mem://~/memories/...`、`mem://resources/<alias>/...`、`mem://~/skills/...` 及 6-hex `#docid` |
| **默认主目录与自定义** | `~/.herta-ai/cyrene/` · `$CYRENE_HOME` · `[storage]` · `.mempack` | 组织命名空间隔离防撞；支持 `--home`、`$CYRENE_HOME` 及 `config.toml` `[storage]` 将 `memories_dir` / `data_dir` 自由迁至 D 盘或 Obsidian 同步盘 |

```bash
# 1. 交互式向导：自动为 Claude Code / Cursor / Codex 配置 MCP、SKILL.md 与原生 Hook
mem init

# 2. 原地挂载本地笔记库或代码文档（不复制文件，遵循 .gitignore）
mem mount D:/notes/obsidian-vault vault
mem mount D:/project/my-app/docs my-app-docs --readonly

# 3. 命令行极速检索与按行精读（零模型可用）
mem search "core/async 取消与超时陷阱" --explain
mem read mem://~/memories/experiences/ciallo-async.md --start-line 1 --end-line 60

# 4. 误操作一键回滚与健康自检
mem undo
mem doctor
mem cleanup
```

---

## 🏗️ 系统架构

```mermaid
flowchart TB
  IDE["AI Agents / IDE<br/>Claude Code · Cursor · Codex · Antigravity"]
  CLI["mem CLI / mem hook<br/>(cac + clack · 原生单二进制)"]

  IDE -->|"Stdio JSON-RPC<br/>(mem.exe mcp)"| Bridge["Stdio ↔ HTTP 轻转发桥<br/>(&lt;3MB · stdout 零污染)"]
  CLI -->|"CLI / Hook"| Bridge
  Bridge -->|"自动唤醒 + Bearer Token<br/>127.0.0.1:&lt;port&gt;/mcp"| Daemon

  subgraph Daemon["mem.exe daemon (单实例本地守护 · Auto-Daemon)"]
    direction TB
    HTTP["ciallo-native HTTP + ciallo-mcp<br/>Loopback DNS 防护 · 7 核心工具 · 认证 /shutdown"]

    subgraph Core["核心业务域 (纯 MoonBit · core/async)"]
      ENG["mem-engine<br/>容错 FTS5 + 加权 RRF + 1-Hop (Hub-IDF/收敛)<br/>Coverage-First 精确渲染 ContextAssembler"]
      VFS["mem-vfs & mem-parse<br/>原地挂载 · 5s racily-clean · 两轮删档熔断<br/>平方衰减分块 · L0/L1 · Windows 原子写 · 50步 Undo"]
      SEC["mem-redact & mem-core<br/>Sanitized[T] 抗绕过脱敏 · Origin/Trust 防投毒<br/>YieldBudget · 双时间线"]
      AI["mem-ai (纯可选 · 100% Fail-Open)<br/>Ollama/OpenAI Embedding · 可选 Rerank & Chat"]
    end

    STORE["mem-store (单文件 SQLite WAL + FTS5 触发器)<br/>files · chunks · chunks_fts · embedding_cache(Int8)<br/>edges(有向/对称) · entity_mentions · memory_lineage"]
    DISK["本地真实 Markdown 目录<br/>~/.mem/memories/ · Obsidian · Git 仓库"]

    HTTP --> ENG & VFS & SEC
    ENG --> STORE & AI
    VFS <--> DISK
    VFS --> STORE
  end
```

---

## 🧩 精简工作区拓扑

9 个高内聚纯 MoonBit 库包 + 2 个 3 行薄壳可执行入口（新版 `moon.work` / `moon.mod` / `moon.pkg` DSL）：

```text
herta-ai/cyrene/
├── moon.work
├── AGENTS.md
├── docs/
│   ├── REQUIREMENTS.md          # 产品与系统需求规格
│   ├── IMPLEMENTATION_PLAN.md   # 底层架构、SQLite Schema 与七大核心机制
│   ├── ROADMAP.md               # Pre-1/Pre-2 补丁与 Milestone 0–3 执行手册
│   ├── INFRASTRUCTURE_AUDIT.md  # unmbt/ciallo 0.5 + cac + clack + mooncakes 实盘核验
│   └── references/              # 4 个 MIT/Apache-2.0 参考仓库洁净室拆解笔记
├── packages/
│   ├── mem-core/                # [0-IO] mem:// URI、#docid、Frontmatter、TrustClass、YieldBudget、${ENV} 配置展开
│   ├── mem-redact/              # [0-IO] 类型级 Sanitized[T]、零宽/JSON转义影子视图、Aho-Corasick + Regexp
│   ├── mem-vfs/                 # 原地挂载表、racily-clean 快对账、两轮删档熔断、Windows 退避原子写、50 步 Undo
│   ├── mem-parse/               # CRLF/BOM 预处理、代码块屏蔽、平方衰减分块、确定性 L0/L1、PDF/Office/Readability
│   ├── mem-store/               # SQLite WAL + FTS5 触发器、Int8 向量缓存与 GC、有向/对称边、实体倒排、血缘表
│   ├── mem-ai/                  # 基于 NativeHttpClient + @resilience (含 429 重试)：可选 Embedding/Rerank/Chat
│   ├── mem-engine/              # 容错 FTS5 + 加权 RRF + 作用域优先 1-Hop + 位置感知 Rerank + ContextAssembler
│   ├── mem-mcp/                 # ciallo-mcp Portable 拍平、7 核心工具、Origin 防投毒中和与硬护栏
│   └── mem-cli/                 # 共享 CLI / clack 向导 / Auto-Daemon / Stdio↔HTTP 桥 / 原生 hook / C native-stub
└── cmd/
    ├── mem/                     # 薄壳入口 mem.exe（3 行调用 @mem_cli.run(bin_name="mem")）
    └── cyrene/                  # 备选防撞名入口 cyrene.exe（3 行调用 @mem_cli.run(bin_name="cyrene")）
```

---

## 🧰 技术底座与生态选型

严格执行 **`moonbitlang/core/async` 依赖防火墙**（零第三方 `moonbitlang/async` 冲突）：

| 层次 | 已核验选型组件 | 用途说明 |
| :--- | :--- | :--- |
| **HTTP / MCP / SQLite / 治理** | `unmbt/ciallo@0.5.0`（`ciallo`、`ciallo-native`、`ciallo-mcp` 4 包栈、`ciallo-driver-sqlite`、`ciallo-config`、`ciallo-log`、`ciallo-resilience`、`ciallo-testing`） | SQLite `3.45.1`（内置 FTS5+JSON1）WAL 读写分离池、`127.0.0.1:0` 动态端口、Loopback DNS 防护、Stdio MCP、Stderr 日志 |
| **CLI 与交互向导** | `unmbt/cac@0.1.3` + `unmbt/clack@0.4.1` | 异步子命令分发、`mem init` 交互式向导与 `mem doctor` 诊断任务流 |
| **分词、检索与位图** | `Gelisi/moonsearch@0.9.0` + `huanguan-Q/roaring@0.1.3`（高规模按需切 `duobei/pounce@0.2.0`） | 零依赖 CJK/EN 与代码标识符分词、本地向量检索与作用域位图预过滤 |
| **文档、YAML 与文本安全** | `yuxuan-fan/moonmark@0.37.0`、`bobzhang/yaml@0.1.3`、`bobzhang/difflib@0.2.3`、`moonbitstack/moonglob@0.4.0`、`helios-house/aho-corasick@0.4.0`、`moonbitlang/regexp@0.3.7` | AST 标题树与代码块屏蔽、Frontmatter、锚点 Patch、`.gitignore` 过滤、写前抗绕过脱敏 |
| **多格式、备份与离线测试** | `moonbitlang/office@0.3.12`、`ZSeanYves/markitdown@0.11.0`、`fatedawn/readability@0.2.1`、`ZSY2221/json_repair@0.5.0`、`hustcer/fzip@0.10.0`、`weopqrst/mooncassette@0.10.0` | 纯 MoonBit PDF/Office/中文网页解析、`.mempack` ZIP64、可选 Dream 输出修复与无模型 CI 录制回归 |

---

## 🗺️ 分阶段路线图

> 详细验收标准（DoD）与任务拆解见 [docs/ROADMAP.md](./docs/ROADMAP.md)。

- **🔧 前置补丁（`unmbt/ciallo@0.5.0`，Day 1）**：为 `driver-sqlite` 补齐 FTS5/JSON1/BLOB 回归单测与显式 `cc-flags`；为 `ciallo-mcp/protocol` 新增 4-target `flatten_portable_schema`。
- **🌱 Milestone 0（Week 1）— 单 `.exe` 骨架与零模型 BM25 闭环**：初始化 `moon.work`，交付原地挂载、5s racily-clean + 删档熔断、平方衰减分块、SQLite WAL + FTS5 触发器、Auto-Daemon 与 4 个只读 MCP 工具。
- **🧠 Milestone 1（Week 2）— Agent 记忆整理、1-Hop 图与安全硬护栏**：上线 `mem-redact` 抗绕过脱敏、Windows 退避原子写 + 50 步 `Undo Journal`、有向/对称边 + Hub-IDF 1-Hop 扩散、完整 `ContextAssembler`、3 个写/回滚工具以及 `mem init` / `mem doctor` / 原生 `mem hook`。
- **🔮 Milestone 2（Week 3）— 可选 Ollama 向量与多格式入库**：上线 `mem-ai`（`429`/熔断/Fail-Open）、`ChunkHash` Int8 向量缓存 + 加权 RRF + 位置感知 Rerank、纯 MoonBit PDF/Office/中文网页入库与 `mooncassette` 离线 CI。
- **🌙 Milestone 3（Week 4+，按需）— 两级 `mem dream`、`.mempack` 与 `Cyrene Desktop`**：零 LLM Tier-1 + 可选 Chat API Tier-2 整理（默认 `--dry-run`）、流式备份及基于 `unmbt/kaguya` 的原生桌面工作台。

---

## 🛡️ 分级白名单合规规范

详见仓库级约束 [AGENTS.md](./AGENTS.md)：
- ❌ **严格封禁**：严禁下载或读取任何 AGPL-3.0 或附加反改写限制项目源码（包括但不限于 `OpenViking`、`basic-memory`、`khoj`）。
- ✅ **宽松协议只读借鉴（仓库外 `../cyrene-refs/`）**：本组织 `unmbt/*` 基础设施及已核验的 MIT/Apache-2.0 仓库（`ai-memory`、`qmd`、`mcp-memory-service`、`LightRAG`），仅借鉴公开架构模式、Schema 与数学公式，严禁跨语言机械翻译。

---

## 📚 设计规格与调研文档

- 📖 [docs/README.md](./docs/README.md) — 文档总索引与阅读顺序
- 📋 [docs/REQUIREMENTS.md](./docs/REQUIREMENTS.md) — 产品与系统需求规格说明书
- 🏗️ [docs/IMPLEMENTATION_PLAN.md](./docs/IMPLEMENTATION_PLAN.md) — 技术架构、SQLite Schema 与七大底层机制规约
- 🗺️ [docs/ROADMAP.md](./docs/ROADMAP.md) — Pre-1/Pre-2 补丁与 Milestone 0–3 执行手册
- 🔍 [docs/INFRASTRUCTURE_AUDIT.md](./docs/INFRASTRUCTURE_AUDIT.md) — `unmbt/ciallo@0.5.0` / `cac` / `clack` 与 `mooncakes.io` 实盘核验
- 🧪 [docs/references/README.md](./docs/references/README.md) — 4 个 MIT/Apache-2.0 参考仓库洁净室拆解与融合决策矩阵

---

<div align="center">

*「往昔的涟漪荡起，如我所书，为每一个 AI Agent 留住珍贵的记忆 ♪」*

</div>
