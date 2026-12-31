# Cyrene Personal Edition — 产品与系统需求规格说明书（REQUIREMENTS.md）

- **项目名称**：`herta-ai/cyrene`（昔涟 · *As I've Written*；单二进制 CLI/MCP 入口：`mem.exe` / `mem`）
- **版本定位**：Personal Local Single-Binary Edition（v0.1 – v0.3 个人本地单可执行文件版）
- **目标平台**：Windows x86_64（一等公民）、macOS arm64/x86_64、Linux x86_64/arm64（MoonBit Native 编译目标）
- **技术底座**：MoonBit `v1.0.0-rc3+`（新版 `moon.work` / `moon.mod` / `moon.pkg` DSL）+ `unmbt/ciallo@0.5.0`（严格绑定标准库 `moonbitlang/core/async`）

---

## 1. 产品愿景与核心边界

### 1.1 核心定位
构建一个**零外部运行时依赖（无 Python / Node.js / Docker）、单可执行文件（`.exe` / ELF）**的个人本地 AI 记忆与轻量混合 RAG 引擎：

1. **开箱零模型可用**：不配置任何大模型 API 或本地推理服务时，默认提供中英文分词与代码标识符拆词、SQLite FTS5/BM25 全文检索、确定性文档大纲/代码骨架提取（L0/L1）、`[[双链]]` 与实体标签 1 跳关联扩散，以及零 LLM 的基础记忆维护（`mem dream` Tier-1）。
2. **宿主 Agent 主导记忆整理**：优先利用调用方编码 Agent（Claude Code、Cursor、Codex、Antigravity 等）自身的前沿推理能力，通过 7 个高正交 MCP 工具、原生单二进制生命周期 Hook 与精简 `SKILL.md` 完成记忆提炼与增量修补；`cyrene` 服务端负责确定性格式校验、双时间线软失效、防膨胀、抗绕过脱敏与防提示词注入围栏。
3. **按需渐进增强**：通过极简配置接入本机 **Ollama Embedding**（或兼容 OpenAI Embeddings 接口）即可无感升级为「BM25 + Int8 向量 + 1-Hop 图」三路混合召回；**Rerank API 与 Chat API 均为纯可选增强项**，任何外接服务超时或离线均 100% Fail-Open 退化，绝不阻断宿主 Agent。
4. **本地真实 Markdown 为唯一真相源**：支持原地双向挂载本地笔记目录（Obsidian Vault / Git 仓库 / 项目 `docs/`），人类可读可编辑；全部 SQLite 索引、向量缓存与快照均为可随时 `100%` 从磁盘重建的派生数据。

### 1.2 范围界定（In-Scope vs. Out-of-Scope）

| 维度 | 首期个人版必做（Must-Have） | 首期可选增强（Opt-In） | 明确砍掉/延后至企业版（Out-of-Scope） |
| :--- | :--- | :--- | :--- |
| **运行与接入** | 单二进制 CLI + Stdio MCP + 自动唤醒单实例本地 HTTP Daemon + 原生 `mem hook` | 局域网绑定 + 静态 Bearer Token | 多租户账户体系、RBAC、目录级 ACL、OIDC/LDAP/OAuth 2.1 |
| **存储与同步** | 原地真实 `.md` 目录双向同步 + 单文件 SQLite WAL（含 FTS5）+ 两轮删档熔断 | `.mempack` ZIP64 单文件导出备份 | PostgreSQL `pgvector`、Redis、S3 对象存储、按租户 HKDF 信封加密 |
| **检索与意图** | `Gelisi/moonsearch` 中英分词 + 容错 FTS5/BM25 + 宿主多子查询 `queries[]` + 1-Hop 扩散 + 时间热力 | Ollama / API 向量混合检索（加权 RRF）、外部 Rerank API（位置感知融合）、CLI 可选 Chat 扩展 | 本地内置重型意图识别 LLM、跨节点分布式向量分片 |
| **记忆与分层** | 3 层认知记忆（Core / Episodic / Semantic）+ 确定性 L0/L1 骨架 + 双时间线全量/局部软失效 + 零 LLM Tier-1 维护 | 空闲后台 Chat API 整理（`mem dream` Tier-2） | 9 类繁琐记忆模板、服务端多轮 ReAct 脚本沙箱、RL 训练管线 |
| **关联与图谱** | 零 LLM 显式 `[[Wikilink]]` + 有向/对称关系边 + Hub-IDF 抑制 1-Hop 激活扩散 | 接入 Chat API 时的长文档轻量实体-关系 JSON 抽取 | 重型 Leiden/Louvain 全图社区摘要 GraphRAG、外部 Neo4j/FalkorDB |
| **安全与防呆** | 类型级抗绕过脱敏（零宽/JSON 转义影子视图 + Aho-Corasick + 正则）、防记忆投毒 `origin`/`trust_class` 与围栏、50 步 `Undo Journal`、Loopback DNS 重绑定拦截 | `mem privacy run` 子进程凭据注入与输出遮罩 | 分布式审计 Kafka 投递、按租户密钥轮换 KMS |

---

## 2. 功能性需求（Functional Requirements）

### FR-1：虚拟路径 `mem://`、原地真实目录挂载与安全双向同步
- **FR-1.1 命名空间**：收敛为三个直观作用域，磁盘保持人类可读目录（拒绝 UUID 乱码目录名）：
  - `mem://~/memories/...`：个人全局与跨项目长期记忆（默认落盘于 `~/.herta-ai/cyrene/memories/`，支持通过 `--home`、`$CYRENE_HOME` 或 `config.toml` `[storage].memories_dir` 自定义至任意盘符/Obsidian 目录）；
  - `mem://resources/<alias>/...`：通过 `mem mount <local_path> <alias>` 原地挂载的本地笔记库（Obsidian / Git 仓库 / 项目 `docs/`），**绝不复制原文件**；
  - `mem://~/skills/...`：个人可复用 Agent 技能片段（`SKILL.md`）。
  - 同时为每份文档生成 6 位十六进制短标识 `#<sha256[0..6]>`（`#docid`），支持 `mem_read` 快捷引用与防拼写错误。
- **FR-1.2 零污染派生存储**：所有派生索引（`cyrene.sqlite`）、锁文件、撤销栈（`journal/`）与日志统一存放于 `~/.herta-ai/cyrene/data/`（可通过 `[storage].data_dir` 自定义至 D 盘等非系统盘），严禁在用户干净的笔记目录散落元数据文件。
- **FR-1.3 安全增量对账与防误删保护**：
  - 启动及周期对账采用读取前采样 `(mtime_ns, byte_size)` 快路径，叠加 **2–5 秒 racily-clean 窗口**（新近修改文件强制重算 SHA-256）；
  - 遵循 `.gitignore` 与 `.memignore`（`moonbitstack/moonglob`），默认忽略 `.git/`、`target/`、`_build/`、`node_modules/` 及 `> 10 MiB` 超大文件；
  - **严格防误删（Fail-Closed）**：挂载根目录缺失（`ROOT_MISSING`）、单次 `stat` 瞬时错误或数据库读异常必须中止删除；文件消失须经**连续两轮对账确认 + 实时 FS 复核 + 熔断保护**（单次消失超过 `max(3, 50%)` 或非空挂载返回 0 文件时中止清理）；
  - 路径组件级校验拒绝符号链接、Windows 重解析点、`..` 穿越与 Win32 保留文件名（`CON`/`NUL`/`PRN`/`AUX`/`COM1..9`/`LPT1..9`）。

### FR-2：三层认知记忆模型、双时间线软失效与血缘追踪
- **FR-2.1 精简三层结构**：
  1. **Core 常驻层**（`mem://~/memories/profile.md` 及项目级 `active_context.md`）：总预算硬限制 `<= 1,500 tokens`，免衰减，`SessionStart` 确定性注入。
  2. **Episodic 情景流水层**（`mem://~/memories/events/YYYY-MM.md`）：按时间顺序追加调试结论、决策变更与里程碑，受半衰期时间热力调控。
  3. **Semantic 长期知识与经验层**（`mem://~/memories/{preferences,entities,experiences}/*.md`）：默认免衰减，支持安全块级修补（`mem_patch`）与版本演进。
- **FR-2.2 全量/局部双时间线软失效与反向血缘（Bi-Temporal & Lineage）**：
  - Frontmatter 原生支持：`summary`（必填 L0）、`category`、`entities: [...]`、`links: [{rel, target}]`、`pinned`、`created_at`、`valid_from`、`superseded_at`、`superseded_by`。
  - **全量软失效**：`mem_remember(..., supersedes="mem://...")` 自动为旧记忆原子写入 `superseded_at` 与 `superseded_by`，检索默认降权（`× 0.15`）除非显式要求 `include_superseded: true` 或按时间点回溯。
  - **局部修订**：支持有向边 `partially_superseded_by` 附带简短说明，允许修正长文档的局部过时段落而不必整篇废弃。
  - **无幽灵血缘清理**：删除或改写源文件时，在同一 SQLite 事务中同步清理 `chunks`、`chunks_fts`（通过触发器）、`edges`、`entity_mentions`；若 `memory_lineage` 中某派生卡片失去全部源文档则标记 `ungrounded`，仅部分变更则标记 `needs_rebuild = 1`。

### FR-3：去 LLM 保底的 L0 / L1 / L2 分层视图与多格式解析
- **FR-3.1 零模型确定性分层**：
  - **L0（Abstract，`<= 256` 字符）**：优先读取 Frontmatter `summary`；无 Frontmatter 外部文档提取标题 + 首段前 200 字符（支持为挂载目录配置轻量静态路径上下文描述）。
  - **L1（Overview，`<= 3,000` 字符）**：Markdown 由 `yuxuan-fan/moonmark` AST 屏蔽代码块后提取标题层级树 + 各节首句 + 行号索引 + 关键保真词（路径/错误码/代码标识）；代码文件提取顶层函数/结构体/Trait 签名骨架；目录节点聚合子项 L0。
  - **L2（Full / Slice）**：原始正文，支持按 `start_line..end_line` 行号区间精确切片并附带 `@@ -start,count @@` 定位头。
- **FR-3.2 纯 MoonBit 多格式入库**：原生解析 Markdown（CRLF/UTF-8 BOM 无损 + 平方衰减断点分块器，严禁切开代码围栏）、纯文本/代码、PDF（`moonbitlang/office`）、Office（DOCX/XLSX/PPTX，`ZSeanYves/markitdown`）及中文网页正文（`fatedawn/readability`）；预留可选外部 HTTP 解析 Webhook 应对扫描件 OCR。

### FR-4：四级自适应混合检索与 Coverage-First 预算组装
- **FR-4.1 四级自适应管线**：
  1. **容错词法召回（必开）**：`Gelisi/moonsearch` 中英与代码标识符预分词 + SQLite FTS5 `MATERIALIZED` CTE 护栏 + 符号对称复合词短语 + 永不语法报错的查询构造；
  2. **语义向量召回（配置 Ollama/API 时自动激活）**：`FileHash → ChunkHash` 内容寻址增量缓存 + 对称 Int8/FP32 本地向量检索（与 BM25 加权 RRF 融合，含 Top-Rank 与校准共识加分）；
  3. **有界 1-Hop 关联扩散（必开，零 LLM）**：作用域优先漏斗 + 有向/对称边优先于共享实体 + Hub 实体 IDF 抑制 + 单种子候选封顶 + 多源收敛加分 + 严格可见性对齐；
  4. **权威度/信任度/时间热力调制与可选 Rerank**：有界权威度乘数 `[0.55, 1.50]`、情景记忆半衰期热力（检索计数绝不修改 `updated_at`）；可选外部 Rerank API 仅对 Top-40 的最佳单分块精排，按 RRF 排名做位置感知融合（`0.75/0.60/0.40`），超时/异常/常值哨兵一律 Fail-Open。
- **FR-4.2 宿主侧意图承接**：`mem_context` 原生接收 `queries: Array[String]`（1–3 条由宿主 Agent 拆解的多视角查询），主查询 `2.0x` 权重，其余 `1.0x`。
- **FR-4.3 Coverage-First 精确渲染组装器（`ContextAssembler`）**：先扣不可协商固定开销与安全围栏，按整块原子单位逐级深化（`L0 → L1 → L2`），支持超长分块防阻塞回填、有界标题面包屑（`H1 > … > H_leaf`）、跨轮 `SessionRecallLedger` 折叠与 `[truncated: X of Y]` 明确回执。

### FR-5：宿主 Agent 协作、7 个核心 MCP 工具、安全硬护栏与运维命令
- **FR-5.1 7 个高正交 MCP 工具（严格扁平 Portable JSON Schema，只读工具排在写工具前）**：
  1. `mem_context`：多子查询一步返回预算化上下文块（含行号、关系与信任围栏）；
  2. `mem_search`：轻量命中清单（URI、`#docid`、L0、行号区间、得分与可选 `--explain` 诊断）；
  3. `mem_read`：单/多 URI（或 `#docid`）按 `l0/l1/l2` 与 `start_line..end_line` 精确读取，未命中返回忽略规则或模糊建议；
  4. `mem_ls`：浏览挂载点与目录树（附 L0 摘要与更新时间）；
  5. `mem_remember`：结构化写入/更新记忆（强制校验 `summary`/`category`、支持 `supersedes` 与启用向量时的两段式相似去重提示）；
  6. `mem_patch`：基于唯一上下文锚点（及可选节哈希）安全修补，失败返回精确附近行号预览；
  7. `mem_undo`：从 `.mem/journal/` 原子回滚写操作并同步刷新索引。
- **FR-5.2 服务端确定性硬护栏与防提示词注入**：
  - 写前强制经过类型级 `Sanitized[T]` 脱敏管线（零宽/JSON 转义影子视图 + ANSI/Bidi 清除 + 残缺 PEM/PGP 检测 + Aho-Corasick + 线性正则，不误杀 Git SHA）；
  - 服务端强制标记 `origin`（`agent_remember` | `resource_mount` | `web_import` | `dream_derived`）与 `trust_class`，外部文档内容中和伪造 `Origin:` 行并包裹 `untrusted-data` 围栏；
  - Core 层单文件 Token 上限检查；写前自动记录 50 步环形 `Undo Journal`；本地 HTTP 端点启用 Loopback DNS 重绑定拦截。
- **FR-5.3 一键接入、原生 Hook 与诊断命令**：
  - `mem init`（`unmbt/clack` 向导）：配置宿主 MCP、写入代码围栏感知的 `<!-- cyrene:start/end -->` 受控块、精简 `<400`-token `SKILL.md` 及原生单二进制 Hook；
  - `mem hook --event <session-start|pre-compact|stop> --agent <claude-code|cursor|codex|antigravity>`：零 `.sh`/`.ps1` 胶水脚本，支持 `SessionStart(source=compact)` 压缩后重锚定，严格 **exit 0 Fail-Open**；
  - `mem doctor`（SQLite `integrity_check` + WAL 自愈、配置与模型指纹校验、Hook 干跑）与 `mem cleanup`（孤儿缓存 GC + FTS5 `optimize` + `VACUUM`）。

---

## 3. 非功能性需求与性能硬指标（Non-Functional Requirements）

1. **多窗口零冲突并发（Auto-Daemon 架构）**：同时开启 `>= 5` 个 IDE/CLI 窗口调用 `mem.exe mcp` 时，通过 Sidecar SQLite `BEGIN EXCLUSIVE` 锁 + 认证 `/healthz` 自动复用同一个后台守护进程，SQLite `SQLITE_BUSY` 报错率为 `0`，内存仅驻留单份索引；Stdio 转发代理内存 `< 3 MB` 且 `stdout` 零日志污染。
2. **资源占用基线**：
   - 单可执行文件体积 `<= 15 MB`（不捆绑 GGUF 权重）；
   - 常驻内存：纯 BM25 模式空载 `< 25 MB`；加载 50,000 条 1024 维 Int8 量化向量后 `< 120 MB`。
3. **响应延迟与事件循环不饥饿**：
   - 10,000 篇 Markdown 规模下，纯 BM25 + 1-Hop 检索 P95 `< 15 ms`；叠加热态 Ollama Embedding 后 P95 `< 120 ms`；
   - 批量建库/解析/向量扫描经 `YieldBudget`（单时间片 `<= 8 ms` 调用 `@async.pause()`）且 SQLite 写事务每 500 文件/250ms 提交一次、绝不跨 `await` 持锁，确保在线 MCP 心跳零抖动。
4. **Windows 一等公民健壮性**：支持盘符与 UNC 路径、CJK 路径无损保留、抗杀毒/编辑器锁冲突退避原子替换、`CREATE_NO_WINDOW` 后台拉起与认证 `/shutdown` 优雅停机，零孤儿僵尸进程与零 POSIX `ps`/`SIGTERM` 依赖。
5. **100% Fail-Open 可降级性**：Ollama Embedding、可选 Rerank API、可选 Chat API 任意断开、超时或返回退化哨兵时，系统在 `<= 1.5 s` 内自动无错退化回纯 BM25 + 1-Hop 模式并在元数据中标注 `degraded_mode`。
