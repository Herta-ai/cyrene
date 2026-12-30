# 08. `herta-ai/cyrene` 洁净室实施蓝图与工程建议（草拟版）

本文档为 **`herta-ai/cyrene`（昔涟 · 如我所书）** 的落地实施建议，供后续评审与按需调整。所有模块划分、数据契约与开发步骤均严格遵循 **Strict Clean-Room（洁净室）原则**，立足 **`unmbt/ciallo`（Native / `core/async`）** 与已核验的 **`mooncakes.io` 零依赖/纯同步生态** 从零独立设计。

---

## 1. 洁净室开发边界与铁律

1. **物理隔离**：本仓库位于 `herta-ai/cyrene`，不存放任何第三方参考项目源码。进入编码阶段后，任何开发者与 AI Agent **严禁读取**外部参考实现源码、提示词原文或私有二进制格式。
2. **协议互操作但不抄袭实现**：对外遵循公开的 HTTP/REST、OpenAPI 3.1、MCP（Streamable HTTP & Stdio）与 RFC 9728 标准；内部存储结构、提示词、算法管线与配置格式全部以 MoonBit 惯用风格独立原创。
3. **异步运行时防火墙**：严禁引入依赖第三方 `moonbitlang/async` 的外部包，全工作区统一基于标准库 `moonbitlang/core/async*` 与 `unmbt/ciallo`。
4. **工具链与清单规范**：使用 MoonBit `v1.0.0-rc1+` 新 DSL（`moon.work` / `moon.mod` / `moon.pkg`），规范使用 `Int32` / `UInt32` / `T?`。

---

## 2. 推荐工作区拓扑（`moon.work` 多模块规划）

参考 `unmbt/ciallo` 的分层解耦思想，建议将 `herta-ai/cyrene` 拆分为「纯协议零 I/O 内核 → 数据与 AI 基础设施 → 业务 `CapabilityBundle` → 可执行入口」四层：

```text
herta-ai/cyrene/
├── moon.work
├── README.md
├── AGENTS.md
├── docs/                          # 架构调研、设计规格与 ADR
├── packages/
│   ├── mem-uri/                   # [Tier 0, 4-target] mem:// URI 解析、~ 展开、日历变量、路径规范化与校验
│   ├── mem-frontmatter/           # [Tier 0, 4-target] L0/L1 侧车元数据编解码、新鲜度冒泡与人工 L0 保护
│   ├── mem-vfs/                   # [Tier 1] 虚拟文件系统抽象 (MountableFS / LocalFS / BlobFS / PathLock / ACL)
│   ├── mem-index/                 # [Tier 1] 混合检索引擎封装 (moonsearch/pounce + roaring + DirIndex + SQLite FTS5)
│   ├── mem-ai/                    # [Tier 1] 基于 ciallo ResilientHttpClient 的统一 LLM / Embedding / Rerank 客户端
│   ├── mem-ingest/                # [Tier 1] 文档切分与解析 (moonmark / office / markitdown / readability / fzip)
│   ├── mem-retrieve/              # [Tier 1] 检索编排、Intent 规划、时间衰减与单次请求 ContextAssembler
│   ├── mem-session/               # [Tier 1] 会话模型、工具输出外置、Working Memory、两阶段提交与记忆抽取循环
│   ├── mem-privacy/               # [Tier 1] 隐私凭据库、Aho-Corasick 脱敏、{{mem_privacy:...}} 还原与信封加密
│   ├── mem-pack/                  # [Tier 1] .mempack ZIP 流式导入导出与备份恢复 (基于 hustcer/fzip)
│   ├── cyrene-core/               # [Tier 2] 组合各业务 CapabilityBundle、Queue 流水线与 TaskTracker
│   ├── cyrene-api/                # [Tier 2] REST /api/v1/* 路由、鉴权插件、统一响应信封与 OpenAPI
│   └── cyrene-mcp/                # [Tier 2] 基于 ciallo-mcp 暴露 /mcp (Streamable HTTP) 与 Stdio 工具集
└── cmd/
    ├── cyrene/                    # 主服务端单二进制入口 (cyrene serve / init / doctor)
    └── mem/                       # 客户端单二进制 CLI (mem ls / search / read / write / remember / privacy run)
```

> **后续独立发包弹性**：当 `mem-ai`、`mem-uri` 或客户端 SDK 成熟后，可直接拆出为独立包（如 `herta-ai/ai`、`herta-ai/mem`）发布到 `mooncakes.io`。

---

## 3. 独立协议与命名契约（Clean-Room 初始草案）

| 要素 | `cyrene` 原创默认规范 | 可选兼容模式说明 |
| :--- | :--- | :--- |
| **URI 协议** | `mem://{scope}/{path}`（作用域：`user`、`agent`、`resources`、`buckets`、`system`，以及请求别名 `mem://~`） | 仅在开启可选插件兼容层时提供 URI 前缀映射配置，核心存储层统一只认 `mem://` |
| **分层侧车文件** | `.abstract.md`（L0，默认 ≤256 字符）、`.overview.md`（L1，默认 ≤4000 字符），携带原创 YAML Frontmatter 规范；记忆文件支持可选 `valid_from` / `superseded_at` 时间软失效字段（借鉴 Bi-Temporal 范式） | 支持人工编辑 L0 后自动标记 `maintenance: manual` 免覆盖；零 LLM 配置下核心文件系统与 FTS5 检索仍可独立高速运行 |
| **隐私占位符** | `{{mem_privacy:<owner>:mem://~/privacy/<cat>/<key>#/values/<field>}}` | 由 `mem-privacy` 统一扫描、封存与单遍无重扫还原 |
| **配置文件** | 服务端 `cyrene.toml` / `cyrene.json`；CLI `mem.toml` / `mem.json`（均复用 `ciallo-config` 四级加载 + `${ENV}` 展开 + `Secret[T]`） | 支持 `CYRENE_CONFIG_FILE` / `MEM_CONFIG_FILE` 覆盖 |
| **归档格式** | `.mempack`（基于 `hustcer/fzip` 的 ZIP64 流式归档，含 `manifest.json` + `records.jsonl` + `vectors.f32` + `files/`） | 防 zip-bomb 与路径穿越 |
| **加密格式** | 复用 `ciallo-security` 的 `AeadKeyRing`（AES-256-GCM + HKDF-SHA256 按账户派生 KEK + 密钥轮换） | 无需兼容第三方私有二进制头 |
| **API 响应信封** | 服务端内部统一使用强类型 DTO；通过 `ciallo` `MapResponse` / `OnError` 决定输出标准 RFC 9457 或统一 `{status, result, error}` 信封 | 待 Phase 0 评审确认最终对外 API 风格 |

---

## 4. 启动前：`unmbt/ciallo` 需先补齐的前置增强清单

在正式推进 Phase 0/1 的同时，建议先向 [`unmbt/ciallo`](https://github.com/unmbt/ciallo) 补充以下 4 项高复用通用增强（改动小、收益大）：

| 优先级 | 目标包 | 建议补充内容 | 预计改动量 |
| :---: | :--- | :--- | :--- |
| **P0** | `ciallo-driver-sqlite` | 在 `moon.pkg` 的 `sqlite3.c` 编译参数中确认启用 `-DSQLITE_ENABLE_FTS5`（及可选 `SQLITE_ENABLE_JSON1`），并补 FTS5 冒烟测试 | 极小（数行配置 + 测试） |
| **P0** | `ciallo-mcp/protocol` | 新增 **Portable JSON Schema 导出器**（自动内联 `$ref`/`$defs`、将可空 `anyOf` 拍平为单一 `type`），保障 Gemini / OpenAI / Anthropic 全客户端兼容 | 小（纯函数，4-target） |
| **P1** | `ciallo-mcp/http` | 支持可选配置 OAuth 2.1 RFC 9728 `WWW-Authenticate: Bearer resource_metadata="..."` 401 响应头与动态工具列表刷新通知 | 小 |
| **P1** | `adapter-native` / 通用约定 | 建立 **CPU 密集操作让出助手**（如每批 N 条向量计算插入 `@async.pause()`），并调研 `moonbit-community/parallel` 或轻量 C 线程池用于未来十万级向量检索卸载 | 中（先做让出，后期按需做线程池） |
| **P2** | `ciallo-driver-pg` | 扩展 PostgreSQL `pgvector` 类型编解码与 `<=>` / `<->` 距离运算符（仅在 Phase 3 多副本云部署时需要） | 中 |

---

## 5. 四阶段分步实施路线图

### Phase 0：骨架搭建、VFS 核心与 MCP 最小闭环（目标：2–3 周）
**核心目标**：跑起单二进制 `cyrene` 服务端与 `mem` CLI，使 AI 编程客户端可以通过 `/mcp` 或 Stdio 正常读写与检索 `mem://` 文件。

- **实施项**：
  1. 初始化 `herta-ai/cyrene` 的 `moon.work` 与 CI 流水线（Windows + Linux Native 检查与测试）。
  2. 完成 `mem-uri`（路径解析、`~` 展开、保留名校验）与 `mem-frontmatter`（基于 `bobzhang/yaml`）。
  3. 完成 `mem-vfs`：`LocalFS` + 内存/文件 `PathLock`（精确锁 + 树锁）+ 多租户路径前缀隔离（`/accounts/{account_id}/...`）。
  4. 集成 `ciallo`：`adapter-native` + `kit-config` + `kit-log`（`StderrSink`）+ `kit-actuator`（`/healthz`/`/readyz`/`/metrics`）+ `dev`/`api_key` 鉴权。
  5. 启用 `ciallo-driver-sqlite` WAL + FTS5，存储文件元信息、全文索引与简单 `TaskTracker`。
  6. 挂载 REST `/api/v1/fs/*`、`/api/v1/content/*` 以及 `ciallo-mcp` `/mcp`（Streamable HTTP）+ `cyrene mcp-stdio`（Stdio 模式），暴露首批 9 个工具：`list`、`tree`、`read`、`write`、`edit`、`rm`、`mv`、`grep`（`moonbitlang/regexp`）、`glob`（`moonbitstack/moonglob`）。
  7. 编写极简 `cmd/mem` CLI（基于 `unmbt/cac`）。
- **验收标准（DoD）**：
  - Antigravity / Claude Code / Cursor 直接配置 `cyrene` 的 `/mcp` 或 Stdio 后，可流畅读写 `mem://~/...` 文件并执行 `grep`/`glob`。
  - `ciallo-testing` 覆盖跨租户越权拦截、路径穿越拦截、并发写 PathLock 冲突测试。

---

### Phase 1：AI 客户端、混合检索引擎与文档分层入库（目标：3–4 周）
**核心目标**：打通「文档/网页/代码入库 → 自动 L0/L1 分层摘要 → 向量+BM25 混合检索 → Token 预算上下文组装」主链路。

- **实施项**：
  1. 构建 `mem-ai`：基于 `ciallo` `ResilientHttpClient` + `SseDecoder` 实现 OpenAI 兼容（Chat/Embeddings/Rerank，涵盖 Ollama/DeepSeek/Volcengine Ark）、Anthropic Messages、Cohere/DashScope Rerank；集成 `ZSY2221/json_repair` 实现可靠结构化输出与 `TokenUsage` 统计。
  2. 构建 `mem-index`：以 `Gelisi/moonsearch`（或 `duobei/pounce`）+ `huanguan-Q/roaring` + SQLite WAL 持久化，封装 `DirIndex` 路径前缀树、租户 `account_id` 强过滤、时间衰减与 BM25+向量 RRF 融合。
  3. 构建 `mem-ingest`：
     - Markdown 标题层级切分（基于 `yuxuan-fan/moonmark`）；
     - PDF / Office 文档转 Markdown（基于 `moonbitlang/office` / `ZSeanYves/markitdown`）；
     - 网页正文抽取（基于 `fatedawn/readability`）；
     - 技能包校验与入库（`add_skill`）。
  4. 接入后台队列（基于 `ciallo` `Lifecycle` + `kit-queue` SQLite 持久化）：实现 `EmbeddingQueue` 与自底向上 DAG `SemanticQueue`（防抖合并，通过 `ZSeanYves/moonjinja` 渲染目录 `.overview.md` 与 LLM 生成 `.abstract.md`）。
  5. 构建 `mem-retrieve`：实现 `find`（无状态快速召回）、`search(mode="list")`（会话意图扩展 + Rerank）与 **`search(mode="context")` 单次请求上下文组装器**（跨轮去重账本、分类配额、分层预取 `uri < abstract < overview < full` 与 Token 预算裁剪）。
- **验收标准（DoD）**：
  - 导入一个包含 Markdown/PDF/代码文件的目录，异步自动产出全树 L0/L1 与向量/BM25 索引；
  - 单次 `search(mode="context", max_tokens=4000)` 在本地 Ollama / 远端 Embedding 下端到端返回精准预算化上下文；
  - 使用 `weopqrst/mooncassette` 录制离线回归用例，CI 无外网也能稳定跑通检索与摘要流水线。

---

### Phase 2：会话记忆自演化与隐私凭据库（目标：3–4 周）
**核心目标**：补齐 AI Agent 最核心的「长期记忆自动沉淀」与「敏感凭据零泄露」能力。

- **实施项**：
  1. 构建 `mem-session`：
     - Message Part 模型（Text / Context / Image / Tool）与超大工具输出自动外置存储；
     - Turn-Aware 保留策略与结构化 **Working Memory**（7 节守卫式增量更新）；
     - 两阶段提交（Phase 1 加锁归档 + Phase 2 异步队列抽取）与基于 `CronRunner` 的空闲自动提交策略；
     - `session_history` 跨会话只读检视工具。
  2. 原创记忆抽取与合并循环：
     - 定义清晰可扩展的记忆模板（首期聚焦 5 大高频类型：`profile`、`preferences`、`entities`、`events`、`experiences`，预留 `cases`/`trajectories`/`rules` 扩展口）；
     - 实现轻量 ReAct + JSON Patch 抽取循环（借助 `ZSY2221/json_repair` 与 `bobzhang/difflib`），支持 `PATCH`/`REPLACE`/`SUM` 合并与双向 `links`/`backlinks`。
  3. 构建 `mem-privacy`：
     - 版本化凭据库（`mem://~/privacy/<cat>/<key>/`）；
     - 基于 `helios-house/aho-corasick` 的毫秒级脱敏与结构化 JSON/YAML 安全替换；
     - 基于 `ciallo-security` `AeadKeyRing` 的静态信封加密；
     - 在 `cmd/mem` 中实现 **`mem privacy run`**（解析占位符注入子进程环境变量 + 实时遮罩 stdout/stderr 防止明文回显）。
- **验收标准（DoD）**：
  - 模拟完整多轮 Agent 对话 → 自动捕获 → 触发 `commit` → 产出生效的 Working Memory 与去重后的长期记忆文件；
  - `mem privacy run` 执行外部命令时可正确注入凭据，且命令打印的秘钥被实时打码为 `{{mem_privacy:...}}`。

---

### Phase 3：生产硬化、备份迁移与生态扩展（按需迭代）
- **`.mempack` 流式备份与迁移**：基于 `hustcer/fzip` 实现单文件/分卷导出导入（含向量重建或透传选项）。
- **多租户企业治理**：目录级 ACL、用户组、`trusted`/`oidc` 鉴权插件、审计与 Token 用量统计表（复用 `ciallo-orm` + `ciallo-migrate`）。
- **高性能与多副本扩展**：
  - 本地向量大规模场景评估切换 `duobei/pounce` SIMD C 核；
  - 分布式集群接入 `ciallo-driver-pg`（`pgvector`）+ `ciallo-redis`（分布式 PathLock 与队列）+ `ciallo-blob`（S3 SigV4）。
- **可选扩展模块（独立 `CapabilityBundle`）**：
  - 外部解析 Sidecar 接口（对接 MinerU/Docling 等应对扫描 PDF OCR 与音视频）；
  - 外部 MCP Broker & Live Context 动态挂载节点；
  - 轻量嵌入式 Web 控制台（经 `ciallo-static` 挂载）或对接 OpenAPI 生成的 TS 前端。

---

## 6. 风险评估与应对预案

| 风险 | 影响 | 缓解策略 |
| :--- | :--- | :--- |
| **单线程 `core/async` 被重计算阻塞** | 大向量扫描或大 PDF 解析期间 HTTP/心跳延迟飙升 | 向量批扫描每隔 N 条执行 `@async.pause()` 让出；大文件解析拆分为异步队列任务并限制并发度；后期高负载场景引入多进程 Worker（`moonbit-community/parallel`）或 C 线程池 |
| **社区第三方包版本/工具链兼容波动** | 个别 `mooncakes.io` 包可能滞后于 `moonc v1.0.0-rc3+` | 每个外部依赖均通过内部 thin trait 隔离（如 `VectorBackend`、`DocParser`、`YamlCodec`），Phase 0 先写编译冒烟测试锁定实测可用版本 |
| **本地 PDF/Office 复杂版面解析质量不足** | 扫描件、复杂多栏表格纯 MoonBit 解析精度有限 | 保持 `DocParser` 插件化路由：常规文档走纯 MoonBit 零依赖引擎，复杂文档允许用户配置外部解析 HTTP Endpoint |
| **REST/MCP 契约兼容度取舍** | 若完全自创接口，需配套自写各 IDE 插件 | 建议 MCP 工具名与核心参数语义保持行业通用直观，并为 Claude Code / Cursor / Antigravity 提供极薄的官方 Skill + Hook 配置模板 |

---

## 7. 待后续拍板的开放设计议题（调整清单）

以下决策点先保留为开放项，待你审阅后再定稿：

1. **REST API 风格**：采用 `ciallo` 原生 **RFC 9457 `ProblemDetails` + 干净 RESTful JSON**，还是提供兼容 `{status, result, error}` 信封的适配层？
2. **向量引擎首期主选**：优先直接接入 **`Gelisi/moonsearch`**（零依赖一步到位混合检索+中文分词），还是自己组合 **`duobei/pounce` + `huanguan-Q/roaring` + SQLite FTS5**？
3. **记忆抽取输出协议**：采用强 Schema JSON Patch（配合 `ZSY2221/json_repair`，MoonBit 原生零解释器成本），避免引入脚本执行器复杂性——是否确认？
4. **`herta-ai/ai` 是否独立拆仓**：先把 AI 模型客户端放在 `cyrene/packages/mem-ai` 迭代，还是从一开始就独立为 `herta-ai/ai` 以便复用给 `herta-ai` 下其他项目？
