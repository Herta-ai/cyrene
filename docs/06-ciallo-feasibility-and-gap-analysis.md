# 06. 基于 `unmbt/ciallo` 构建 MoonViking 的可行性评估与能力缺口清单

本文档结合对 `ciallo`（36 个公开 MoonBit 模块）以及 `OpenViking-main` 全量源码的调研，正面回答两个核心问题：
1. **能不能基于 `ciallo` 来做 MoonViking？**
2. **如果用 `ciallo` 这个框架，框架层、基础库层和业务层分别需要补什么功能？**

---

## 1. 总体结论

**结论：完全可以，而且 `ciallo`（Native 目标）是目前 MoonBit 生态中构建 MoonViking 的极佳底座。**

- **直接复用率高（约 65%–70% 的非 AI 基础设施开箱即用）**：OpenViking 服务端中大量的“脏活累活”——HTTP 路由与 Typed DTO、OpenAPI、**Streamable HTTP + Stdio 双传输 MCP 协议栈**、多租户鉴权（JWT/JWKS/RBAC/AeadKeyRing）、限流熔断重试、带 SSE 流式与空闲超时的出站 HTTP 客户端、SQLite WAL / PostgreSQL / MySQL / Redis / S3&FS Blob、后台队列与 CronRunner、拓扑启停 `Lifecycle`、Prometheus + OTel 可观测性、分层 `ConfigLoader` 与 `Secret[T]`——在 `ciallo` 中**都已经以纯 MoonBit（或 vendored `sqlite3.c`）高质量实现并过跨平台 CI（Windows/Linux/macOS）**。
- **架构契合度极高**：`ciallo` 的 `CapabilityBundle` 机制非常适合将 MoonViking 拆分为可插拔模块（核心 VFS、检索引擎、记忆模块、隐私库、MCP 端点、Web Studio、Gateway 等），并且可以在同一进程内同时提供 REST `/api/v1/*`、MCP `/mcp`（Streamable HTTP）甚至 `serve_stdio`（单二进制免 Node 代理）。
- **核心短板明确且可控**：`ciallo` 聚焦于 Web/API/企业级数据服务，它**不是** AI/向量计算或文档解析框架，且底层 `moonbitlang/core/async` 是**单线程协作式事件循环**。只要针对 CPU 密集型计算（大规模向量检索、重压缩、文档解析）规划好让出/FFI/Sidecar 策略，即可扬长避短。

---

## 2. `ciallo` 现有能力 vs OpenViking 需求映射矩阵

以下基于 `ciallo` v0.5.0+ 源码实测能力（关键路径见文末参考索引）：

| OpenViking 能力需求 | `ciallo` 现有对应模块与能力 | 匹配度 | 缺口 / 适配说明 |
| :--- | :--- | :---: | :--- |
| **HTTP 路由 / 自定义方法 / 子应用** | `ciallo/router`（压缩 Radix Trie，支持标准 + 自定义 HTTP 方法）、`App::mount`、`guard_group`、`use_bundle` | 🟢 **直接复用** | 需验证 WebDAV 非标准方法（`PROPFIND`/`MKCOL`/`MOVE`）在 `adapter-native` 请求解析中的透传情况 |
| **JSON 校验 / OpenAPI / 统一错误** | `ciallo/schema`、`#ciallo.schema`、`ciallo-gen`、`ciallo/openapi`、`kit-problem`（RFC 9457） | 🟢 **直接复用** | OpenViking REST 使用自定义 `{"status","result","error"}` 信封（非 RFC 9457），可通过 `MapResponse` / `OnError` 钩子轻松适配 |
| **MCP 服务端（`/mcp` Streamable HTTP & Stdio）** | **`ciallo-mcp`** 4 包栈：`protocol`、`root`（`McpServer` + `register_tool`/`register_resource_template`/订阅/Sampling）、`http`（`mount_http`）、`stdio`（`serve_stdio`） | 🟢 **极高契合** | 缺 **Portable JSON Schema 拍平器**（消 `$ref`/`anyOf` 兼容 Gemini）及 **OAuth 2.1 RFC 9728 `WWW-Authenticate` 401 头** |
| **流式响应（SSE / NDJSON / 分卷下载）** | `Body::Stream`、`ByteStream`、`ctx.sse_events`、`SseDecoder`/`NdjsonDecoder`、`stream_file_response`（ByteRange 206/304） | 🟢 **直接复用** | 覆盖 `/bot/v1/chat/stream`、`.ovpack` 分卷流式下载与 Gateway LLM SSE 代理 |
| **文件上传（Multipart）** | 零全量缓冲流式 `MultipartReader`、`ctx.read_uploaded_file` | 🟢 **直接复用** | 覆盖 `/api/v1/resources/temp_upload` |
| **出站 HTTP 客户端（调 VLM/Embedder/Rerank）** | `native_http_client`（Keep-Alive 连接池 + HTTPS）+ `ResilientHttpClient`（重试/熔断/限流）+ `stream_response: true` + `idle_read_timeout_ms` | 🟢 **直接复用** | 已具备调大模型流式接口最关键的空闲读超时与 `SseDecoder`，仅需在其上封装 LLM/Embedding/Rerank 协议层 |
| **进程生命周期与后台任务** | 拓扑 `Lifecycle`（`on_start`/`run_background`/逆序 `on_stop` + `SIGINT`/`SIGTERM` 优雅退出）、`kit-queue`（Memory/Redis/Outbox）、`CronRunner` | 🟢 **直接复用** | 可直接承载 QueueManager、WatchRunner、Session 空闲提交定时任务与任务清理 |
| **关系型存储 / 缓存 / 对象存储** | `driver-sqlite`（内置 `sqlite3.c` WAL 读写分离池）、`driver-pg`、`driver-mysql`、`ciallo-orm`、`ciallo-migrate`、`ciallo-redis`、`WeightedCache`、`SingleFlight`、`kit-blob`（FS / S3 SigV4 / R2） | 🟢 **直接复用** | 覆盖账户存储、TaskTracker、WatchStore、UsageAudit、本地/S3 文件存储与 Redis 分布式锁；`driver-pg` 尚缺 `pgvector` 类型支持 |
| **认证、RBAC、加密与配置** | `kit-security`（CORS、JWT/JWKS、Argon2id、RBAC/Policy、**`AeadKeyRing`**、PII 脱敏）、`kit-config`（JSON/TOML/`.env` + **`Secret[T]`**） | 🟡 **大部分复用** | 需补 OpenViking 特有 `<b64>.<b64>.<b64>` API Key 解析、单次签名上传/下载 Token、`OVE1` 二进制信封格式（若需兼容）、可选 OIDC Discovery/LDAP/OAuth 2.1 DCR |
| **可观测性与静态前端** | `kit-log`（`StderrSink`）、`kit-actuator`（`/healthz`/`/readyz`/`/metrics` Prometheus）、`kit-otel`（W3C `traceparent` + OTLP 批量导出）、`kit-static`（ETag/SPA Fallback） | 🟢 **直接复用** | 可直接挂载打包好的 `web-studio` SPA 到 `/studio/`；OpenViking 的 `observer` 表/JSON 视图按业务指标自建 |
| **本地向量检索引擎 & 标量/路径位图** | 无 | 🔴 **完全缺失** | 需自研纯 MoonBit Flat+Int8+TrieHI+Bitset（小中规模），或通过 Native C FFI 封装 SIMD 核 / `sqlite-vec` / 远端 `pgvector`/HTTP |
| **全文检索（BM25 / 正则 Grep）** | 无 | 🔴 **完全缺失** | SQLite FTS5（`driver-sqlite` 开启编译宏即可获得！）+ 正则/字符串扫描引擎 |
| **文档/代码解析（PDF/Office/HTML/AST）** | 无 | 🔴 **完全缺失** | Markdown/纯文本/OOXML 可纯 MoonBit 写；PDF/旧版 Office/Tree-sitter 建议 C FFI 或外部解析 Sidecar |
| **多模态 LLM/Embedding/Rerank SDK & 提示词引擎** | `ciallo-mcp/protocol` 有 OpenAI/Anthropic Tool Schema 导出，其余无 | 🔴 **完全缺失** | 需基于 `ResilientHttpClient` 编写协议客户端、`json_repair`、YAML 解析与轻量模板引擎 |
| **虚拟文件系统（RAGFS/PathLock/Git快照/.ovpack）** | `kit-blob` / `core/async/fs` 提供底层读写，无完整 VFS 抽象 | 🔴 **需业务自建** | 需构建 `viking://` URI 引擎、OKF 侧车、PathLock、QueueFS 与 `.ovpack` ZIP 编解码 |

---

## 3. 使用 `ciallo` 必须正视的 5 个架构约束

在动手设计之前，有 5 个来自 `ciallo` 与 MoonBit 运行时的硬约束必须纳入架构考量：

1. **单线程协作式事件循环（最核心风险）**：
   - `moonbitlang/core/async` 在 Native 目标下运行于**单 OS 线程**。I/O 并发（数千 HTTP/SSE/DB/LLM 请求）毫无压力，但任何超过几毫秒的 CPU 密集或同步阻塞调用（例如：全量暴力扫描 5 万条 1536 维向量、同步解析 20MB PDF、重型正则表达式、或者慢 SQLite 聚合查询）都会**卡死整个服务端的事件循环**。
   - 详见 `ciallo` 自身 `driver-sqlite/native_conn.mbt` 的处理经验：C FFI `sqlite3_step` 本质是同步的，锁冲突靠 `busy_timeout=0` + `@async.sleep` 规避，但重盘查询仍会阻塞事件循环。
2. **原生入站无 TLS 终止**：
   - `adapter-native` 只监听明文 TCP HTTP/1.1（但出站 `native_http_client` 支持 HTTPS）。生产公网部署需前置 Caddy/Nginx（与 OpenViking 官方 `docker-compose.yml` + `Caddyfile` 架构一致），`adapter-native` 已内置 `TrustProxyOptions` 配合反代。
3. **原生 WebSocket 升级头限制**：
   - 上游 `core/async/websocket::Conn::from_http_server` 在 `101` 成功升级时暂不支持附加额外响应头/Cookie（OpenViking 服务端目前不依赖入站 WebSocket，基本无影响）。
4. **Sticky Cancellation 与 `protect_from_cancel` 语义**：
   - 编写后台队列、SSE 流式代理与优雅停机清理时，必须遵循 `ciallo` 的取消规范（清理逻辑包在 `defer @async.protect_from_cancel(...)`，且带超时清理必须派发未屏蔽的子任务）。
5. **实验性标准库依赖与工具链绑定**：
   - `ciallo` 依赖 MoonBit `v1.0.0-rc1+` 与 `allow-experimental-packages`（`moonbitlang/core/async*`），升级编译器时需跟进适配层。

---

## 4. 需要补的功能清单（按三层职责拆分）

### 第一层：建议补充到 `ciallo` 框架本身的通用能力

这些能力不仅服务于 MoonViking，对所有基于 `ciallo` 的 AI/重计算 Native 服务都有通用价值：

1. **Native 阻塞/CPU 任务卸载原语（高优先级）**：
   - 场景：本地向量相似度扫描、SQLite 重查询、压缩/解压、本地正则检索或本地 FFI 解析，不能长时间占用事件循环线程。
   - 方案：
     - 轻量纯 MoonBit 计算：提供分片让出辅助工具（如每处理 N 条向量调用 `@async.pause()`）。
     - 重型 C/C++ 算子（SIMD 向量检索、PDF 解析、SQLite 慢查询）：在 `adapter-native` 或独立 `ciallo-native-worker` 包中提供基于 OS 线程池 + 事件循环唤醒（pipe/eventfd/IOCP）的安全异步桥接模式，或明确规定在 C 侧完成纯字节缓冲计算后再回调通知（严禁在非主线程操作 MoonBit 托管堆）。
2. **`ciallo-mcp` 生态兼容增强（高优先级）**：
   - **Portable JSON Schema 导出器**：在 `ciallo-mcp/protocol` 增加 schema 拍平工具（内联 `$ref`/`$defs`、消除可空 `anyOf` 联合类型），确保暴露的工具在 Gemini / OpenAI / Anthropic 等所有客户端下稳定可用。
   - **OAuth 2.1 受保护资源元数据支持（RFC 9728）**：在 `ciallo-mcp/http` 的鉴权失败路径支持配置 `WWW-Authenticate: Bearer resource_metadata="..."`，以及可选挂载 `/.well-known/oauth-protected-resource`（如果未来要直连 Claude.ai / Claude Desktop 远程 MCP）。
   - **动态工具注册/更新支持**：若要支持 OpenViking 的外部 MCP Broker（运行期动态注册工具），需核实 `McpServer` 是否允许运行期热增删工具并发送 `notifications/tools/list_changed`。
3. **`driver-sqlite` 启用 FTS5（与可选扩展加载）（高优先级）**：
   - `packages/driver-sqlite` 已内置 `sqlite3.c`！只需在 `moon.pkg` 的 C 编译参数中确认开启 `-DSQLITE_ENABLE_FTS5`（及可选 `JSON1`/`RTREE`），MoonViking 就能**零新增外部依赖**直接获得生产级 BM25 全文检索（支持关键词 `search_type="keywords"` 与 `grep` 加速）。
4. **`driver-pg` 扩展 `pgvector` 支持（中优先级，多副本云部署需要）**：
   - 在 `ciallo-driver-pg` 中增加 PostgreSQL `vector` 类型的编解码（文本 `[f1,f2,...]` 或二进制协议）及 `<=>` / `<->` / `<#>` 距离运算符 AST 支持（`ciallo-orm` 原始表达式或扩展算子），即可让 MoonViking 无缝接入生产级 `pgvector` 集群。
5. **非标准 HTTP 方法验证（低优先级，仅 WebDAV 需要）**：
   - 验证 `adapter-native/server.mbt` 与 `webstd/http` 对 WebDAV 方法（`PROPFIND`、`MKCOL`、`MOVE`、`COPY`）的完整透传（`ciallo/router` 已支持自定义方法槽位，主要需确认底层 HTTP 解析器白名单）。
6. **YAML 解析支持（中优先级）**：
   - `kit-config` 目前支持 JSON、TOML 与 `.env`，尚未内置 YAML。若作为基础能力补入 YAML（至少支持子集：Frontmatter + 模板配置），`kit-config` 与 MoonViking 的 OKF/提示词/记忆模板都能复用。

---

### 第二层：MoonBit 生态基础库盘点（已核验 `mooncakes.io`）

> [!TIP]
> **重大利好（详见 [07-mooncakes-ecosystem-audit.md](./07-mooncakes-ecosystem-audit.md)）**：经过对本机 `mooncakes.io` 注册表 **4,854 个活跃模块** 的全量实盘检索，原本预计需要从零自建的大部分第二层基础库**已有零依赖（`deps=[]`）或纯同步、与 `ciallo`（`core/async`）完全兼容的现成开源包**！选型时只需避开依赖第三方 `moonbitlang/async` 的包即可。

1. **嵌入式混合检索、向量索引与位图（已有现成轮子，仅需薄业务封装）**：
   - 现成包：`Gelisi/moonsearch@0.9.0`（零依赖：CJK/EN 分词 + Markdown 分块 + BM25F/WAND + HNSW + RRF/MMR）、`duobei/pounce@0.2.0`（零依赖：HNSW + C11 AVX2/NEON SIMD 核 + 增量持久化）、`yiwnagmolu/moonhnsw@0.12.5`、`huanguan-Q/roaring@0.1.3`（零依赖 Roaring Bitmap）。
   - **仅需自建**：在上述包 + `ciallo-driver-sqlite` WAL 之上写一层薄适配，补齐多租户 `account_id`、`DirIndex` 路径前缀树、ACL 位图预过滤与时间衰减融合。
2. **多模型 HTTP 协议客户端（✅ 唯一明确需要自建的基础层）**：
   - 原因：`mooncakes.io` 现有 LLM 客户端大多绑死 `moonbitlang/async` 或独立 HTTP 栈，且 Rerank 几乎空白。
   - 方案：直接基于 `ciallo` 的 `ResilientHttpClient` + `SseDecoder` 实现轻量统一客户端（OpenAI 兼容 Chat/Embeddings/Rerank、Anthropic Messages、Ollama、Cohere/DashScope Rerank）；结构化输出的 JSON 修复直接复用零依赖包 **`ZSY2221/json_repair@0.5.0`**（或 `zhanshishan/liwenjson@0.16.0`），CI 回归可复用 **`weopqrst/mooncassette@0.10.0`**。
3. **YAML / Frontmatter / Markdown / 模板引擎（全部现成！）**：
   - YAML 1.2：`bobzhang/yaml@0.1.3` / `Pratricia/yaml12@0.1.0` / `moonbit-community/yaml@0.0.10`（均零依赖）。
   - Markdown：`yuxuan-fan/moonmark@0.37.0`（零依赖，含 GFM + HTML 转 MD + TOC/搜索索引）。
   - Jinja 模板：`ZSeanYves/moonjinja@0.5.1`（纯同步无 `moonbitlang/async`）或 `moonbit-community/liquid@0.2.0`（零依赖）。
4. **ZIP 流式编解码（已有现成！）**：
   - 直接复用 **`hustcer/fzip@0.10.0`**（零依赖，DEFLATE/GZIP/Zlib/ZIP + 流式 ZIP64 + zip-bomb/路径穿越防护），同时覆盖 `.ovpack` 与 OOXML。
5. **非结构化文档与代码解析（纯 MoonBit 已有强力现成生态！）**：
   - **PDF / Office**：官方 **`moonbitlang/office@0.3.12`**（含 `pdflite`/`pdf2md`/`ooxml`/`mbtexcel`/`docx2html`）与 **`ZSeanYves/markitdown@0.11.0`** 均为纯同步无 `moonbitlang/async` 依赖！
   - **HTML 正文提取**：**`fatedawn/readability@0.2.1`**（零依赖，专为中文/CJK 网页优化的 LLM-Ready Markdown 提取器）+ `hustcer/html2md@0.3.0`。
   - **代码 AST / Glob / Diff**：`tonyfettes/tree_sitter@0.4.7` 或 `moonbit-community/treesitter@0.4.0`、`moonbitstack/moonglob@0.4.0`（含 `.gitignore`，纯同步）、`bobzhang/difflib@0.2.3`。
   - 仅对扫描 PDF OCR、复杂版面或音视频保留可选外部解析 Sidecar 接口即可，MVP 阶段已可 **100% 纯 MoonBit 零 Python 依赖**跑通主流文档入库！
6. **高吞吐多模式字符串匹配（已有现成！）**：
   - 直接复用 **`helios-house/aho-corasick@0.4.0`**（零依赖）或 `dsyuuii/moonlexicon@0.3.0`，配合 `moonbitlang/regexp@0.3.7` / `jiujitong/moonbit-regexp@0.1.1`（RE2 线性时间防 ReDoS）构建隐私脱敏引擎。

---

### 第三层：MoonViking 自身业务领域层核心模块

基于上述两层基础，MoonViking 的核心业务可清晰划分为 8 个 `CapabilityBundle`：

1. **`mv-uri`（命名空间与上下文模型）**：`viking://` URI 解析/规范化、`~` 别名与 `{calendar:...}` 展开、作用域校验、OKF Frontmatter 编解码与新鲜度冒泡策略。
2. **`mv-vfs`（虚拟文件系统与锁）**：`LocalFS` / `S3FS`（复用 `kit-blob`）挂载路由、内存/文件/SQLite `PathLock`（精确锁 + 树锁）、目录 ACL 鉴权、`.ovpack` 导入导出、可选 Git 快照集成。
3. **`mv-queue`（任务与异步流水线）**：基于 `ciallo` `Lifecycle` + SQLite/Redis `JobQueue` 实现 `EmbeddingQueue`、`SemanticQueue`（版本合并防抖）、`SessionCommitQueue` 与 `TaskTracker`。
4. **`mv-retrieve`（检索引擎与 Context Assembler）**：`find` / `search` / `grep` / `glob`、`IntentAnalyzer`、`Rerank`、时间衰减融合、`ContextAssembler`（跨轮去重账本、分类配额、分层预取与 Token 预算）。
5. **`mv-session-memory`（会话与记忆引擎）**：Message Part 与超大工具输出外置化、Turn-Aware 保留、Working Memory v2、两阶段提交、`session_history`、模板化记忆抽取循环与 `MergeOp`（`PATCH`/`REPLACE`/`SUM`）、双向 `links`/`backlinks`。
6. **`mv-privacy`（隐私库与信封加密）**：版本化凭据 CRUD、`{{ov_privacy:...}}` 扫描/封存/还原、基于 `kit-security` / `webstd/crypto` 的 AES-256-GCM + HKDF-SHA256 文件加密。
7. **`mv-api-mcp`（对外协议兼容层）**：
   - REST `/api/v1/*`（对齐 OpenViking 响应信封与错误码，直接复用 OpenViking `ov` CLI、TS/Python/Go SDK 与 Web Studio 前端！）；
   - `/mcp` Streamable HTTP（通过 `ciallo-mcp` 暴露 18 个核心工具，**零改动兼容现有 11 个 Agent Hook 插件**！）。
8. **`mv-cli`（可选原生 CLI）**：基于同工作区的 `unmbt/cac` 构建轻量单二进制 `mv`（含 `privacy run` 与内置 Stdio MCP 模式，彻底告别 Python + Rust + Node 三运行时拼装）。

---

## 5. 推荐的分阶段 MVP 实施路线

为避免陷入 OpenViking 数十万行多语言工程的泥潭，建议按「**先通协议、再补智能、最后扩生态**」的四阶段推进：

| 阶段 | 核心交付物 | 验证里程碑 |
| :--- | :--- | :--- |
| **Phase 0：骨架与协议打通** | 基于 `ciallo` Native 搭建服务框架；完成 `mv-uri`、`LocalFS` + `PathLock`、`api_key`/`dev` 鉴权；挂载 REST `/api/v1/fs` + `/api/v1/content` 与 `ciallo-mcp` `/mcp` 基础工具（`ls`/`tree`/`read`/`write`/`edit`/`rm`/`mv`/`grep`/`glob`）；`driver-sqlite` 开启 FTS5 | 现有 Antigravity / Claude Code / Cursor 插件可通过 `/mcp` 正常读写 `viking://` 文件 |
| **Phase 1：检索引擎与文档入库** | 补齐 `moon-ai-client`（OpenAI/Ollama Embedding + VLM）、SQLite 持久化 `moon-vectordb`（Flat+Int8+`DirIndex`+FTS5）、Markdown 结构切分器、自底向上 L0/L1 异步语义队列、`find` + `search(mode="context")` Context Assembler | 支持 `add_resource`（MD/代码/URL）自动生成 L0/L1 摘要，并完成带 Token 预算的语义召回 |
| **Phase 2：会话记忆与隐私凭据** | 完成 Session 两阶段提交、Working Memory v2、核心记忆类型（`profile`/`preferences`/`entities`/`events`/`experiences`）的 ReAct+PatchMerge 抽取循环、`session_history`、Aho-Corasick 隐私库与 `{{ov_privacy:...}}` | 完整跑通 `SessionStart` 注入 → 对话自动捕获 → 空闲/手动 `commit` → 长期记忆沉淀闭环 |
| **Phase 3：生产硬化与生态扩展** | 可选 C FFI SIMD 向量核 / `pgvector` 适配、`.ovpack` 备份恢复、外部解析 Sidecar（PDF/Office）、Web Studio 静态产物挂载、多租户 Admin/ACL、可选 `Context Gateway` 或 `mv` 原生 CLI | 单二进制覆盖个人本地到团队多租户生产场景 |

---

## 6. 关键源码参考索引

- **`ciallo` 核心文件**：
  - 框架总览与规范：`README.mbt.md`、`AGENTS.md`、`moon.work`
  - 路由、管道与运行时：`router.mbt`、`pipeline.mbt`、`adapter-native/server.mbt`、`adapter-native/http_client.mbt`
  - 4 包 MCP 栈：`mcp/pkg.generated.mbti`、`mcp/protocol/pkg.generated.mbti`、`mcp/http/pkg.generated.mbti`、`mcp/stdio/pkg.generated.mbti`
  - 数据与企业组件：`driver-sqlite/native_conn.mbt`、`driver-pg/pkg.generated.mbti`、`kit-blob/pkg.generated.mbti`、`kit-queue/pkg.generated.mbti`、`kit-security/pkg.generated.mbti`、`kit-resilience/pkg.generated.mbti`
- **OpenViking 关键合规文件**：
  - `OpenViking-main/README.md`、`OpenViking-main/LICENSING.md`
