# Cyrene Personal Edition — 分阶段路线图与开发执行手册（ROADMAP.md）

本路线图聚焦于**个人本地单可执行文件（`mem.exe`）**的高质量交付，采用「**先补齐 `ciallo` 极小前置项 → 跑通零模型本地闭环 → 补齐 Agent 记忆自演化与安全硬护栏 → 按需挂载 Ollama 向量与生态扩展**」的节奏，预计 **3–4 周**交付生产可用的 v0.1–v0.2 个人版，并预留向团队/企业版演进的无损接口。

---

## 1. 前置准备：`unmbt/ciallo@0.5.0` 两项极小通用补丁（Day 1）

经实盘源码核验（详见 [INFRASTRUCTURE_AUDIT.md](./INFRASTRUCTURE_AUDIT.md)），两项前置改动极小且目标精准：

| 编号 | 目标模块 | 实盘现状与精确改动 | 验收测试 |
| :---: | :--- | :--- | :--- |
| **Pre-1** | `unmbt/ciallo-driver-sqlite` (`packages/driver-sqlite`) | **利好**：SQLite `3.45.1` 已在 `sqlite3.c:25-27` 默认开启 `SQLITE_ENABLE_FTS5` 且内置 JSON1！只需：① 在 `moon.pkg` 显式补 `cc-flags: ["-DSQLITE_ENABLE_FTS5"]` 防止后续升级丢失；② 在 `sqlite_driver_test.mbt` 补回归单测 | 单测跑通 `USING fts5(..., tokenize='unicode61')` + `bm25()` + `json_extract()` + `SqlValue::Bytes` BLOB 往返 |
| **Pre-2** | `unmbt/ciallo-mcp/protocol` (`packages/mcp/protocol/schema_export.mbt`) | 新增 4-target 纯函数 `pub fn flatten_portable_schema(schema : Json) -> Json`（内联非循环 `#/$defs/`、将可空 `anyOf: [T, null]` 拍平为可选字段或 `["T","null"]`、合并对象 `allOf`、剥离 `x-ciallo-schema-id`），在 `packages/mcp` 根包 re-export 并在 `register_tool` 执行 `compile_x_mcp_headers` 前可选应用 | 单测验证 7 个 Cyrene 工具 Schema 拍平后零 `$ref`/`anyOf`/`oneOf` 且通过 `validate_tool_arguments` 往返校验 |

---

## 2. 四阶段里程碑路线图（Milestones & DoD）

### Milestone 0（Week 1）：单 `.exe` 骨架、原地挂载与零模型 BM25 检索闭环
**阶段目标**：不依赖任何外部模型，编译出单个 `mem.exe`，挂进 Claude Code / Cursor 即可极速浏览、检索和按行精读本地 Markdown 与代码目录。

- **交付任务**：
  1. 初始化 `moon.work` 工作区（8 包 + `cmd/mem`，新版 `moon.mod`/`moon.pkg` DSL + `pkgtype(kind: "executable")`）与 Windows + Linux Native CI；
  2. 实现 **`mem-core`**：`mem://` URI 解析与规范化、6-hex `#docid`、`TrustClass`/`Origin` 枚举、CRLF/UTF-8 BOM 无损 YAML Frontmatter 编解码（`bobzhang/yaml`）、`YieldBudget`、`[mounts.<alias>]` 配置加载 + `${ENV}` 插值；
  3. 实现 **`mem-vfs`（只读 + 对账）**：`MountTable` 原地挂载、路径穿越/符号链接/Win32 保留名拦截、`moonbitstack/moonglob` `.gitignore`/`.memignore` 剪枝、读前采样 `(mtime_ns, byte_size)` + **5s racily-clean 窗口** + `ROOT_MISSING` 与两轮删档熔断；
  4. 实现 **`mem-parse`（第一阶段）**：`yuxuan-fan/moonmark` 代码块屏蔽标题提取、**评分断点 + 平方距离衰减 Markdown 分块器**（`start_line..end_line`）、确定性 L0/L1/保真词骨架、`@@ -start,count @@` 锚定片段；
  5. 实现 **`mem-store`（第一阶段）**：SQLite WAL + `files` / `chunks` / `chunks_fts`（含 `AFTER INSERT/UPDATE/DELETE` 同步触发器防幽灵）、500 文件/250ms 批事务提交、`IN (...)` 500 参数分片、接入 `Gelisi/moonsearch` 中英与代码标识符预分词、`strict_reads` 与 `PRAGMA integrity_check`；
  6. 实现 **`mem-engine`（第一阶段）**：容错 FTS5 查询构建器（4 KiB 限长、冒号转义、符号对称复合词、`OR` 兜底）、`MATERIALIZED` CTE 作用域护栏、基础 Coverage-First `ContextAssembler`；
  7. 实现 **`cmd/mem`**：`@cac.new(name="mem")` + `cli.parse(run=false)`、`Auto-Daemon`（`adapter-native` `127.0.0.1:0` + `on_listen` + Sidecar SQLite `BEGIN EXCLUSIVE` 锁 + 极小 C `native-stub` `CREATE_NO_WINDOW` 后台拉起 + 认证 `/healthz` & `/shutdown` + `RollingFileSink`）、Stdio↔HTTP 转发桥，以及首批 4 个只读 MCP 工具（`mem_context`、`mem_search`、`mem_read`、`mem_ls`）与 `mem cleanup`（含 FTS5 `optimize` + `VACUUM`）。
- **里程碑验收标准（DoD）**：
  - 同时打开 3–5 个 Windows 终端运行 `mem.exe mcp`，仅存在 1 个后台 `mem.exe daemon` 进程，零 `SQLITE_BUSY`，Stdio `stdout` 零日志污染；
  - 挂载含 2,000+ Markdown/代码文件的真实目录，建库期间 MCP 心跳不超时，重启对账 `< 50 ms`，带作用域与无作用域 BM25 检索 P95 `< 15 ms`；
  - 删除或移动测试文件后验证 `chunks_fts` 零幽灵残留，模拟挂载根目录断连验证 `ROOT_MISSING` 零误删。

---

### Milestone 1（Week 2）：Agent 主导记忆整理、1-Hop 关联图与安全硬护栏
**阶段目标**：打通「宿主 Agent 读写修补记忆 + 双时间线全量/局部软失效 + 有界 1-Hop 扩散 + 抗绕过脱敏 + 防提示词注入 + 原生 Hook 一键接入」完整闭环。

- **交付任务**：
  1. 实现 **`mem-redact`**：类型级 `Sanitized[T]` 边界、零宽字符/JSON 转义影子视图、ANSI/Bidi 清除、残缺 PEM/PGP 拦截、`helios-house/aho-corasick` + `moonbitlang/regexp` 写前脱敏（不误杀 Git SHA）；
  2. 实现 **`mem-vfs` 写护栏**：Windows `ERROR_SHARING_VIOLATION` 5 次退避原子替换写、孤儿 `.memtmp.*` 清理、`.mem/journal/` 50 步环形备份栈与 `mem undo`；
  3. 补齐 **`mem-store` 关联层**：`edges`（区分有向边 `supersedes`/`fixes`/`wikilink`/`partially_superseded_by` 与对称边 `contradicts`/`relates_to`）、`entity_mentions`（NFKC 保留 CJK 与代码标识）、`memory_lineage` 同事务脏标记；
  4. 升级 **`mem-engine`**：
     - 作用域优先 1-Hop 激活扩散（显式边优先 + Hub-IDF 抑制 + 单种子封顶 + 多源收敛 + `INNER JOIN files` 可见性对齐）；
     - `superseded_at` 强力降权（`× 0.15`）与 `partially_superseded_by` 内联提示；
     - 有界权威度 `[0.55, 1.50]`、`tool_result × 0.85` 信任降权与情景半衰期热力（60s 节流更新 `active_count`，绝不改 `updated_at`）；
     - 完整 Coverage-First 精确渲染 `ContextAssembler`（超长分块防阻塞回填、有界标题面包屑、单请求 `token_memo`、`SessionRecallLedger` 跨轮去重）；
  5. 上线 **`mem-mcp` 完整 7 工具**：补齐 `mem_remember`、`mem_patch`（`bobzhang/difflib` 唯一块/节哈希校验）、`mem_undo`；启用服务端 `origin` 强打标、`Origin:` 伪造行中和与 `untrusted-data` 围栏；
  6. 完成 **`mem init` / `mem doctor` / `mem hook`**：基于 `unmbt/clack` (`run_wizard` / `tasks`) 生成宿主 MCP 配置、代码围栏感知的 `<!-- cyrene:start/end -->` 受控块、`<400`-token `SKILL.md` 与原生单二进制 `mem hook`（`SessionStart` + `source=compact` 重锚定 + `PreCompact` + `Stop` 精准对话配对，严格 `exit 0` Fail-Open）。
- **里程碑验收标准（DoD）**：
  - 在 Claude Code / Cursor 多轮真实会话中验证：开场自动加载 Core 记忆；推翻旧架构方案时调用 `mem_remember(..., supersedes="...")` 软失效旧事实，下轮检索无新旧冲突；
  - 向 `mem_remember` 传入含 `sk-proj-xxxx`、插入 `\u200b` 零宽字符的密钥及截断 PEM 块，验证落盘 `.md` 100% 遮罩，同时普通 Git Commit SHA 不被误杀；
  - 执行 `mem undo` 无损恢复文件与 SQLite 索引；`mem doctor` 通过全部自检项。

---

### Milestone 2（Week 3）：可选 Ollama 向量增强、多格式文档入库与离线回归
**阶段目标**：开启 `[embedding]` 配置即可无感升级为「BM25 + Int8 向量 + 1-Hop 图」三路混合 RAG，并支持 PDF/Office/中文网页纯 MoonBit 入库。

- **交付任务**：
  1. 实现 **`mem-ai`**：基于 `NativeHttpClient::send_with_options` + `@resilience.retry_with_jitter` + `CircuitBreaker` + `ConcurrencyLimiter`（显式处理 `429` 与 `5xx`）封装 `EmbeddingClient`（Ollama/OpenAI 兼容）、`RerankClient` 与 `ChatClient`；
  2. 实现 **`ChunkHash` 增量向量流水线与对称 Int8 量化**：写入 `embedding_cache`、Fail-Closed 校验 `active_embed_fingerprint`（排除 API Key）、内存加载量化向量并用 `huanguan-Q/roaring` 预过滤 + `YieldBudget` 扫描；融合加权 RRF（`2.0x` 主查询 + Top-Rank `+0.05/+0.02` + 共识 `+0.012`）；可选 Rerank 仅评 Top-40 最佳单分块并执行位置感知融合（`0.75/0.60/0.40`）与常值哨兵 Fail-Open 守卫；`mem_remember` 增加两段式相似去重提示（`>=0.96` / `[0.85, 0.96)`）；
  3. 扩展 **`mem-parse` 多格式入库**：接入 `moonbitlang/office`（PDF/DOCX/XLSX）、`ZSeanYves/markitdown` 与 `fatedawn/readability`（`mem add-url` 抓取中文技术文章入库，服务端打标 `origin = 'web_import'`）；
  4. 引入 **`weopqrst/mooncassette`** 录制 Ollama Embedding 与 Rerank HTTP 桩，确保无模型 CI 环境 100% 跑通混合检索与降级回归测试。
- **里程碑验收标准（DoD）**：
  - 修改 500 行长文档中的 1 段话，验证仅向 Ollama 发送 1 个变更 Chunk，其余全命中 `embedding_cache`；
  - 关闭 Ollama 或触发 Rerank 超时/哨兵返回，验证 `<= 1.5 s` 内无错退化回纯 BM25 + 1-Hop 且响应携带 `degraded_mode`，宿主 Agent 零中断；
  - 成功导入本地 PDF、DOCX 与中文技术网页并按行号精准召回。

---

### Milestone 3（Week 4+，按需选做与生态联动）：两级 `mem dream`、`.mempack` 与桌面端
- **两级后台整理（`mem dream`，默认 `--dry-run`，`--apply` 全走 `Undo Journal`）**：
  - **Tier-1（零 LLM，开箱可用）**：过期/热力报告、基于共享实体与向量 `[0.35, 0.70]` 甜点带 + 共享领域词护栏推荐缺失 `[[Wikilink]]`/`relates_to`、检出疑似重复与 `ungrounded`/`needs_rebuild` 血缘卡片；
  - **Tier-2（可选 Chat API + `ZSY2221/json_repair`）**：对积压 `events/YYYY-MM.md` 阈值化归纳为原子语义卡片（`< 5` 条快路径不调模型），绑定 `memory_lineage` 与同事务 `llm_cache`，排除自产摘要防回声室，冲突先后严格按 `valid_from` 判定。
- **`.mempack` 单文件归档**：基于 `hustcer/fzip` 流式导出/导入记忆目录与可选向量缓存，防 zip-bomb 与路径穿越。
- **`unmbt/kaguya` 原生桌面记忆工作台（`Cyrene Desktop`）**：复用 `kaguya` GPU 渲染、`ui_markdown`、`ui_editor` 与撤销栈，打造轻量化桌面审阅器，可视化查看记忆双链图、命中分块与一键撤销。

---

## 3. 架构升维触发器（保持代码克制的硬阈值）

| 演进方向 | 保持当前极简方案的区间 | 触发架构升级的硬阈值与动作 |
| :--- | :--- | :--- |
| **本地向量计算核** | `< 100,000` 分块（纯 MoonBit Int8 点积 / `moonsearch` + `YieldBudget`） | 单库突破 `100,000` 分块且检索 P95 `> 80 ms` → 通过底层向量 Trait 无痛切换至 `duobei/pounce`（C11 AVX2/NEON SIMD 核） |
| **复杂 PDF / 扫描件解析** | 纯数字原生 PDF / Office / MD（纯 MoonBit `office` 套件） | 扫描版图片 PDF 或跨页复杂表格占比 `> 15%` → 开启可选外部 HTTP 解析 Webhook 对接 MinerU / Docling |
| **从个人单机扩向团队公网服** | 个人本机或局域网单人多设备（SQLite WAL + 静态 Token） | 多人并发写入 `> 200 TPS` 或需部门级权限隔离 → 启用 `unmbt/ciallo` 的 `driver-pg`（`pgvector`）+ `redis` + 多租户 ACL Bundle |

---

## 4. 本地 AI 辅助开发合规策略

仓库内 [`AGENTS.md`](../AGENTS.md) 第 1 节已同步修订为**分级白名单制度**：
- ❌ **严格封禁（严禁下载或读取）**：一切 AGPL-3.0 或附加反改写限制项目源码（包括但不限于 `OpenViking`、`basic-memory`、`khoj`）。
- ✅ **允许只读参考（位于仓库外兄弟目录 `../cyrene-refs/`）**：本组织基础设施（`unmbt/ciallo`、`unmbt/cac`、`unmbt/clack` + 已声明 `mooncakes.io` 依赖）及 4 个已核验 MIT/Apache-2.0 仓库（`ai-memory`、`qmd`、`mcp-memory-service`、`LightRAG`）。
- 🛡️ **参考铁律**：仅借鉴架构模式、SQL/Schema、Hook 流与数学公式；严禁跨语言逐文件翻译，全部代码以地道 MoonBit 风格独立实现并经独立单测验证。
