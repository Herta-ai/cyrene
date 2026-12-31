# Cyrene Personal Edition — 技术架构与底层代码实施计划（IMPLEMENTATION_PLAN.md）

本实施计划面向开发者与本地编码 AI Agent，完整定义 **`herta-ai/cyrene` 个人本地单 `.exe` 版**的工作区模块拓扑、已核验的 `unmbt/ciallo@0.5.0` 接入契约、SQLite WAL 数据库 Schema、七大底层核心机制实现规约、MCP 工具契约与配置文件规范。

> 本规范已融合对 `unmbt/ciallo@0.5.0` / `cac@0.1.3` / `clack@0.4.1` 的源码实测核验（见 [INFRASTRUCTURE_AUDIT.md](./INFRASTRUCTURE_AUDIT.md)）及 4 个宽松协议外部参考仓库的工程经验（见 [references/README.md](./references/README.md)），可直接用于 Milestone 0–3 落地实现。

---

## 1. 技术底座与异步运行时防火墙

1. **工具链与清单规范**：
   - MoonBit `v1.0.0-rc3+`，全部使用新版 DSL（根目录 `moon.work`、模块 `moon.mod`、包 `moon.pkg`），严禁生成遗留 `moon.mod.json` / `moon.pkg.json`；
   - 可执行包使用 `pkgtype(kind: "executable")`；使用 `moonbitlang/core/async*` 必须在 `moon.pkg` 中声明 `options("allow-experimental-packages": [...])`；
   - 统一使用 `Int32`、`UInt32`、`UInt64`、`T?`；协议字节长度使用 `@utf8.encode(s).length()`；主构建目标 `--target native`。
2. **`core/async` 依赖防火墙（最高红线）**：
   - 全工作区基于 `unmbt/ciallo@0.5.0` 与标准库 `moonbitlang/core/async*`；
   - **绝对禁止引入直接或传递依赖第三方 `moonbitlang/async` 的外部包**；
   - Stdio MCP 模式下，`stdout` 仅允许输出 JSON-RPC 2.0 帧，所有日志一律绑定 `@ciallo_log.Logger::stderr(...)`（底层同步 `fwrite(..., stderr)`）或后台 `RollingFileSink`。

### 已核验零冲突依赖选型表

| 职责域 | 选用包（已核验版本） | 接入要点 |
| :--- | :--- | :--- |
| **HTTP / MCP / SQLite / 配置 / 弹性** | `unmbt/ciallo@0.5.0`（`ciallo`、`ciallo-native`、`ciallo-mcp` 4 包栈、`ciallo-driver-sqlite`、`ciallo-orm/driver+schema`、`ciallo-data/codec`、`ciallo-config`、`ciallo-log`、`ciallo-resilience`、`ciallo-testing`） | SQLite `3.45.1` 已内置 FTS5+JSON1；`ciallo-mcp/http` 内置 Loopback DNS 重绑定防护；`mem-ai` 围绕 `NativeHttpClient::send_with_options` 组合 `@resilience`（绕开 `ResilientHttpClient` 不重试 429 的限制） |
| **CLI 与交互向导** | `unmbt/cac@0.1.3` + `unmbt/clack@0.4.1` | `cac` 用 `cli.parse(run=false)` 适配 `async fn main`；`clack` 用 `run_wizard` / `tasks` / `VirtualTerminal` |
| **分词、BM25 与本地向量** | `Gelisi/moonsearch@0.9.0` + `huanguan-Q/roaring@0.1.3` | 均 `deps=[]`；CJK/EN 与代码标识符分词、BM25/HNSW 及 Roaring Bitmap 作用域位图过滤 |
| **文档与网页解析** | `yuxuan-fan/moonmark@0.37.0`、`moonbitlang/office@0.3.12`、`ZSeanYves/markitdown@0.11.0`、`fatedawn/readability@0.2.1` | 均无 `moonbitlang/async`；AST 标题树提取、PDF/Office 转 MD 与中文网页正文抽取 |
| **YAML / Diff / Glob / 脱敏 / JSON 修复** | `bobzhang/yaml@0.1.3`、`bobzhang/difflib@0.2.3`、`moonbitstack/moonglob@0.4.0`、`helios-house/aho-corasick@0.4.0`、`moonbitlang/regexp@0.3.7`、`ZSY2221/json_repair@0.5.0` | Frontmatter 解析、锚点 Patch、`.gitignore` 剪枝、抗绕过脱敏、可选 `mem dream` 输出修复 |
| **备份与离线回归** | `hustcer/fzip@0.10.0`、`weopqrst/mooncassette@0.10.0` | `.mempack` ZIP64 流式打包；Ollama/Rerank HTTP 录制回放单测 |

---

## 2. 精简工作区拓扑（`moon.work`）

收敛为 **9 个高内聚库包 + 2 个薄壳可执行入口（`mem.exe` / `cyrene.exe`）**：

```text
herta-ai/cyrene/
├── moon.work
├── README.md
├── AGENTS.md
├── docs/
│   ├── README.md
│   ├── REQUIREMENTS.md
│   ├── IMPLEMENTATION_PLAN.md
│   ├── ROADMAP.md
│   ├── INFRASTRUCTURE_AUDIT.md
│   └── references/              # 4 个 MIT/Apache-2.0 参考仓库洁净室提炼笔记
├── packages/
│   ├── mem-core/        # [纯逻辑 0-IO] mem:// URI、#docid、Frontmatter 编解码、双时间线、TrustClass/Origin、YieldBudget、${ENV} 配置插值
│   ├── mem-redact/      # [纯逻辑 0-IO] 类型级 Sanitized[T]、零宽/JSON转义影子视图、ANSI/Bidi清除、残缺PEM检测、Aho-Corasick+Regexp 脱敏
│   ├── mem-vfs/         # 原地挂载表 (MountTable)、路径安全/Win32保留名校验、5s racily-clean 快对账、两轮删档熔断、Windows退避原子写、50步 Undo Journal
│   ├── mem-parse/       # CRLF/BOM 预处理、代码块屏蔽提取、平方衰减断点分块器、确定性 L0/L1/保真词骨架、@@ 行号片段、PDF/Office/Readability 多格式
│   ├── mem-store/       # SQLite WAL + FTS5 触发器、900参数分片、strict_reads 保护、Int8 向量缓存与 GC、有向/对称边表、entity_mentions、memory_lineage
│   ├── mem-ai/          # 基于 NativeHttpClient::send_with_options + @resilience (含429重试与熔断)：可选 EmbeddingClient、RerankClient、ChatClient
│   ├── mem-engine/      # 容错 FTS5 + 加权 RRF + 作用域优先 1-Hop (Hub-IDF/收敛/可见性对齐) + 位置感知 Rerank + Coverage-First 精确渲染 ContextAssembler
│   ├── mem-mcp/         # 基于 ciallo-mcp Portable Schema 拍平、7 个核心工具（只读前置）、Origin 防投毒中和与服务端硬护栏
│   └── mem-cli/         # 共享 CLI / clack init+doctor 向导 / Auto-Daemon (C native-stub + RollingFileSink) / Stdio↔HTTP 桥 / 原生 hook
└── cmd/
    ├── mem/             # 薄壳单二进制入口 mem.exe（@mem_cli.run(bin_name="mem")）
    └── cyrene/          # 备选防撞名入口 cyrene.exe（@mem_cli.run(bin_name="cyrene")）
```

---

## 3. SQLite WAL 核心数据库 Schema 设计（v1 加固版）

`unmbt/ciallo-driver-sqlite@0.5.0` 内置 SQLite `3.45.1`（已启用 FTS5 与 JSON1），采用 1-Writer + N-Readers 连接池，自动执行 WAL、`synchronous=NORMAL`、`foreign_keys=ON` 与协作式 `busy_timeout = 0` + `@async.sleep` 重试。

**数据库铁律**：
1. 冷启动 `PRAGMA journal_mode = WAL` 与 `PRAGMA user_version` 迁移须在 `BEGIN IMMEDIATE` 中双重检查并容错重试；
2. 任何 `IN (...)` 批量查询必须按 `<= 500` 参数分片（避免 `SQLITE_MAX_VARIABLE_NUMBER` 崩溃）；
3. 批量写事务（`scanWriteBatch`）每 **500 文件或 250 ms** 提交一次，**严禁跨越 `await` 或 `@async.pause()` 持有未提交写事务**；
4. 对账与删除路径必须开启 `strict_reads`（DB 读错立刻抛错中止，绝不当成“空库”误删）。

```sql
-- 1. 系统元信息、单调语料版本与 Fail-Closed 模型指纹锁
CREATE TABLE IF NOT EXISTS sys_meta (
  key   TEXT PRIMARY KEY,
  value TEXT NOT NULL
);
-- 典型键值:
--   schema_version = '1'
--   corpus_version = '0'                             -- 任何写入/删除原子递增，使缓存快照即时失效
--   active_embed_fingerprint = ''                    -- Fail-Closed: 仅空库或显式重建后写入，格式 sha256(base_url|model|dim|prompt_fmt|chunk_cfg|quant)，不含 API Key

-- 2. 挂载点注册表 (Real-Dir Mounts)
CREATE TABLE IF NOT EXISTS mounts (
  mount_alias TEXT PRIMARY KEY,                      -- 如 '~' 或 'resources/cyrene-docs'
  local_path  TEXT NOT NULL UNIQUE,                  -- 正斜杠规范化绝对路径，如 'D:/notes/vault'
  writable    INTEGER NOT NULL DEFAULT 1,
  context_desc TEXT NOT NULL DEFAULT '',             -- 零 LLM 静态目录上下文说明
  created_at  INTEGER NOT NULL
);

-- 3. 文件主表 (双时间线软失效 + 信任来源 + 缺失计数 + 血缘标脏)
CREATE TABLE IF NOT EXISTS files (
  uri            TEXT PRIMARY KEY,                   -- 'mem://~/memories/preferences/moonbit.md'
  doc_id         TEXT NOT NULL,                      -- 6-hex 短标识: substr(file_sha256, 1, 6)
  mount_alias    TEXT NOT NULL REFERENCES mounts(mount_alias) ON DELETE CASCADE,
  rel_path       TEXT NOT NULL,
  file_sha256    TEXT NOT NULL,
  mtime_ns       INTEGER NOT NULL,                   -- 2-5s racily-clean 窗口内暂存 -1 强制下轮复核
  byte_size      INTEGER NOT NULL,
  doc_kind       TEXT NOT NULL,                      -- 'core_memory' | 'episodic' | 'semantic' | 'resource' | 'skill'
  category       TEXT,
  origin         TEXT NOT NULL DEFAULT 'resource_mount', -- 'agent_remember' | 'resource_mount' | 'web_import' | 'dream_derived'
  trust_class    TEXT NOT NULL DEFAULT 'model_generated',-- 'operator_authored' | 'model_generated' | 'tool_result'
  pinned         INTEGER NOT NULL DEFAULT 0,
  l0_abstract    TEXT NOT NULL,                      -- <= 256 字符摘要
  l1_overview    TEXT NOT NULL,                      -- 确定性标题大纲树 / 代码签名骨架 / 保真词
  valid_from     INTEGER,                            -- 陈述生效时间 (秒，用于冲突先后判定)
  superseded_at  INTEGER,                            -- 非 NULL 表示已被软失效
  superseded_by  TEXT,                               -- 取代它的新记忆 URI
  active_count   INTEGER NOT NULL DEFAULT 0,         -- 检索命中计数 (更新时严禁修改 updated_at!)
  last_recalled_at INTEGER,                          -- 独立记录最近召回时间 (与 updated_at 隔离)
  needs_rebuild  INTEGER NOT NULL DEFAULT 0,         -- 派生卡片源文档变更时置 1
  missing_strikes INTEGER NOT NULL DEFAULT 0,        -- 两轮对账缺失计数 (>=2 才允许清理)
  updated_at     INTEGER NOT NULL
);
CREATE INDEX IF NOT EXISTS idx_files_mount_kind ON files(mount_alias, doc_kind, superseded_at);
CREATE INDEX IF NOT EXISTS idx_files_doc_id ON files(doc_id);

-- 4. 文档归属分块表 (主键与 chunk_sha256 严格解耦，避免跨文档共享分块误删)
CREATE TABLE IF NOT EXISTS chunks (
  chunk_id       INTEGER PRIMARY KEY AUTOINCREMENT,
  uri            TEXT NOT NULL REFERENCES files(uri) ON DELETE CASCADE,
  seq            INTEGER NOT NULL,
  heading_path   TEXT NOT NULL,                      -- 有界清理后面包屑，如 '# 架构 > ## 异步防火墙'
  start_line     INTEGER NOT NULL,                   -- 1-based 起始行号
  end_line       INTEGER NOT NULL,                   -- 1-based 结束行号
  token_est      INTEGER NOT NULL,
  chunk_sha256   TEXT NOT NULL,                      -- 仅用于穿透查询 embedding_cache
  content        TEXT NOT NULL,
  heading_tokens TEXT NOT NULL,                      -- 经 moonsearch + 符号对称预分词的标题词元
  body_tokens    TEXT NOT NULL,                      -- 经 moonsearch 预分词的正文词元
  UNIQUE(uri, seq)
);
CREATE INDEX IF NOT EXISTS idx_chunks_sha ON chunks(chunk_sha256);
CREATE INDEX IF NOT EXISTS idx_chunks_uri ON chunks(uri);

-- 5. SQLite FTS5 外部内容全文索引 + 自动级联同步触发器 (核心防幽灵残留!)
CREATE VIRTUAL TABLE IF NOT EXISTS chunks_fts USING fts5(
  uri_path,                                          -- 列权 1.5
  heading_tokens,                                    -- 列权 4.0
  body_tokens,                                       -- 列权 1.0
  content='chunks',
  content_rowid='chunk_id',
  tokenize='unicode61 remove_diacritics 2'
);

CREATE TRIGGER IF NOT EXISTS trg_chunks_ai AFTER INSERT ON chunks BEGIN
  INSERT INTO chunks_fts(rowid, uri_path, heading_tokens, body_tokens)
  VALUES (new.chunk_id, new.uri, new.heading_tokens, new.body_tokens);
END;

CREATE TRIGGER IF NOT EXISTS trg_chunks_ad AFTER DELETE ON chunks BEGIN
  INSERT INTO chunks_fts(chunks_fts, rowid, uri_path, heading_tokens, body_tokens)
  VALUES ('delete', old.chunk_id, old.uri, old.heading_tokens, old.body_tokens);
END;

CREATE TRIGGER IF NOT EXISTS trg_chunks_au AFTER UPDATE ON chunks BEGIN
  INSERT INTO chunks_fts(chunks_fts, rowid, uri_path, heading_tokens, body_tokens)
  VALUES ('delete', old.chunk_id, old.uri, old.heading_tokens, old.body_tokens);
  INSERT INTO chunks_fts(rowid, uri_path, heading_tokens, body_tokens)
  VALUES (new.chunk_id, new.uri, new.heading_tokens, new.body_tokens);
END;

-- 6. 内容寻址向量缓存表 (改 1 段话仅重算 1 个 Chunk；支持对称 Int8 量化与覆盖索引)
CREATE TABLE IF NOT EXISTS embedding_cache (
  model_fingerprint TEXT NOT NULL,
  chunk_sha256      TEXT NOT NULL,
  quant_type        TEXT NOT NULL,                   -- 'int8_sym' | 'f32_le'
  scale_factor      REAL NOT NULL DEFAULT 1.0,       -- Int8 反量化系数: max_abs / 127.0
  vec_blob          BLOB NOT NULL,
  created_at        INTEGER NOT NULL,
  PRIMARY KEY (model_fingerprint, chunk_sha256)
);
-- 维护期 GC: DELETE FROM embedding_cache WHERE chunk_sha256 NOT IN (SELECT DISTINCT chunk_sha256 FROM chunks);

-- 7. 零 LLM 显式关系边表 (严格区分有向边与对称边)
--   有向边 (单向存储 src -> dst): 'wikilink' | 'supersedes' | 'fixes' | 'partially_superseded_by'
--   对称边 (双向查询):            'contradicts' | 'relates_to'
--   注意: 检索展开必须 INNER JOIN files 验证 dst_target 仍存在且符合当前可见性!
CREATE TABLE IF NOT EXISTS edges (
  src_uri    TEXT NOT NULL REFERENCES files(uri) ON DELETE CASCADE,
  rel_type   TEXT NOT NULL,
  dst_target TEXT NOT NULL,                          -- 规范化 URI 或未消解的 [[WikiTitle]]
  weight     REAL NOT NULL DEFAULT 1.0,
  detail     TEXT NOT NULL DEFAULT '',               -- 如 partially_superseded_by 的局部修正说明 (<=500B)
  PRIMARY KEY (src_uri, rel_type, dst_target)
);
CREATE INDEX IF NOT EXISTS idx_edges_dst ON edges(dst_target, rel_type);

-- 8. 实体锚点倒排表 (NFKC/小写保留 CJK 与代码标识，配合 IDF 防止 Hub 爆炸)
CREATE TABLE IF NOT EXISTS entity_mentions (
  entity_norm TEXT NOT NULL,                         -- 如 'core/async'、'ciallo-mcp'、'异步防火墙'
  uri         TEXT NOT NULL REFERENCES files(uri) ON DELETE CASCADE,
  source      TEXT NOT NULL,                         -- 'agent_tag' | 'wikilink' | 'code_symbol'
  PRIMARY KEY (entity_norm, uri)
);
CREATE INDEX IF NOT EXISTS idx_entity_uri ON entity_mentions(uri);

-- 9. 反向血缘表 (支撑 Milestone 3 mem dream 派生卡片：源全删 -> ungrounded，源部分变 -> needs_rebuild=1)
CREATE TABLE IF NOT EXISTS memory_lineage (
  source_uri  TEXT NOT NULL REFERENCES files(uri) ON DELETE CASCADE,
  derived_uri TEXT NOT NULL REFERENCES files(uri) ON DELETE CASCADE,
  PRIMARY KEY (source_uri, derived_uri)
);
CREATE INDEX IF NOT EXISTS idx_lineage_derived ON memory_lineage(derived_uri);

-- 10. 可选 LLM 缓存表 (Milestone 2/3，按需启用，外键关联源文件或按 1% 概率自动裁剪至 1000 条)
CREATE TABLE IF NOT EXISTS llm_cache (
  cache_key   TEXT PRIMARY KEY,                      -- sha256(op|provider|model|base_url|prompt_ver|input)
  source_uri  TEXT REFERENCES files(uri) ON DELETE CASCADE,
  result_json TEXT NOT NULL,
  created_at  INTEGER NOT NULL
);
```

---

## 4. 七大底层核心机制实现规约

### 4.1 `Stdio ↔ Auto-Daemon` 单实例唤醒与 Windows 守护生命周期（`cmd/mem`）
1. **跨平台单实例锁（彻底避开 POSIX `ps` 在 Windows 失效陷阱）**：
   - 使用 Sidecar SQLite 锁文件 `~/.mem/daemon.lock.sqlite`（守护进程持有 `BEGIN EXCLUSIVE` 事务；进程崩溃由操作系统自动释放锁，Windows/macOS/Linux 100% 行为一致）；
   - 状态元数据 `~/.mem/daemon.json`（权限 `0600`）：`{ "pid": 12345, "port": 51933, "token": "<32B-hex>", "exe_path": "...", "started_at": ... }`。
2. **动态端口绑定与原子发布**：
   - 守护进程调用 `@ciallo_native.serve(app, options=NativeServerOptions(host="127.0.0.1", port=0), on_listen=port => write_daemon_json_atomic(port))`；
   - HTTP 路由层启用 Loopback DNS 重绑定防护（仅放行 `localhost`/`127.0.0.1`/`[::1]`，绝不将 `0.0.0.0` 视为 loopback）。
   - 分级健康端点：未认证 `GET /healthz` 仅返回 `200 {"status":"ok"}`（零信息泄露）；认证 `GET /healthz/detail` 返回索引统计与模型指纹；认证 `POST /shutdown` 用于 Windows 优雅停机（代替 POSIX `SIGTERM`，执行 5s 排空 + WAL Checkpoint）。
3. **启动判定流（当 IDE 执行 `mem.exe mcp` 时）**：
   - 读 `daemon.json`，携 `Authorization: Bearer <token>` 探活 `GET http://127.0.0.1:<port>/healthz/detail`（超时 `300 ms`）；
   - **存活**：不打开 SQLite、不加载向量，直接进入极轻量 **Stdio JSON-RPC ↔ HTTP POST `/mcp` 流式转发桥**（内存 `< 3 MB`，日志强制走 `Logger::stderr`）；
   - **未运行**：调用极小 C `native-stub` 以 Detached 模式后台拉起 `mem.exe daemon --idle-timeout 1800`（Windows 传 `CREATE_NO_WINDOW | DETACHED_PROCESS`、`stdin=NUL` 并在父进程立即关闭日志句柄；POSIX 走 `posix_spawn`/`fork`+`setsid`），轮询等待 `daemon.json` 更新并探活（上限 `3 s`）后进入转发桥；
   - **沙箱兜底**：若受极端沙箱禁止监听 `127.0.0.1`，自动退化为进程内直连 SQLite WAL 模式（带协作 `busy_timeout = 5000`）。

### 4.2 `YieldBudget` 协作让出器与 SQLite 事务边界（`mem-core` & `mem-store`）
- `struct YieldBudget { mut ops : Int32; threshold : Int32 }`；
- 在分块循环（每 `1` 文件或 `8` 分块）、向量扫描循环（每 `2,048` 次点积）和目录遍历（每 `256` 次 `stat`）中调用 `budget.tick()`，达到阈值触发 `@async.pause()`；
- **事务纪律**：文件对账与批量建库每 `500` 文件或 `250 ms` 提交一个 `SqlTx`，**绝不在未提交事务内调用 `await` 或 `@async.pause()`**；
- 后台 `EmbeddingWorker` 并发度固定为 `1`（每批 `16–32` 分块），每批提交前检查是否存在挂起的在线 MCP 查询并优先让行。

### 4.3 Windows 安全文件同步、防误删熔断与 50 步 `Undo Journal`（`mem-vfs`）
1. **启动与增量对账**：
   - 先校验挂载根目录存在，若 `ENOENT`/`ENOTDIR` 立即返回 `ROOT_MISSING` 并中止该挂载点对账；
   - `moonbitstack/moonglob` 遵循 `.gitignore`/`.memignore` 剪枝；跳过符号链接、Windows 重解析点、Win32 保留名与 `> 10 MiB` 文件；
   - **读前采样 + 5s Racily-Clean**：在读取文件前采样 `(mtime_ns, byte_size)`；若 `mtime_ns` 与 `byte_size` 全匹配且距当前时间 `>= 5s` 直接跳过；若 `< 5s` 则存 `mtime_ns = -1` 强制下轮复核；
   - 若内容变动才算 `sha256`，仅 `sha256 != old_sha256` 时重解析并在单事务内差量更新 `chunks`/`edges`/`entity_mentions` 并递增 `corpus_version`；
   - **两轮缺失 + 熔断保护**：单轮扫描未见的文件先 `missing_strikes += 1`；仅当 `missing_strikes >= 2` 且实时 `stat` 确认 `FileNotFound`、且本轮拟删文件数未超过 `max(3, 50% * total)`（且非空挂载未跌为 0）时，才在事务内 `DELETE FROM files`（同时按血缘规则更新 `memory_lineage` 派生项）。
2. **Windows 抗冲突原子写**：
   - 写盘先落同目录唯一临时文件 `.<name>.memtmp.<pid>.<nonce>`，刷盘后原子替换目标文件；
   - 遇 Windows `ERROR_SHARING_VIOLATION (32)` / `ERROR_LOCK_VIOLATION (33)` 按 `10ms -> 25ms -> 50ms -> 100ms -> 150ms` 异步退避重试最多 5 次；启动时清扫超过 1 小时的孤儿 `.memtmp.*`。
3. **50 步 `Undo Journal`**：
   - 每次通过 `mem_remember` / `mem_patch` / `mem dream --apply` 改写或删除真实 `.md` 文件前，在 `~/.mem/data/journal/<ts>_<seq>.json` 保存操作元数据与旧文件快照，环形保留最近 `50` 步；`mem undo` 原子回滚磁盘并同步重索引。

### 4.4 抗绕过写前脱敏（`mem-redact`）
- **类型级边界**：定义 `struct Sanitized { inner : String }`，所有落盘路径（`mem_remember`、`mem_patch`、`mem hook`）只接收 `Sanitized` 值，从编译期防止绕过脱敏。
- **对抗绕过预处理**：
  1. 剥离 ANSI/VT 控制序列与 Unicode Bidi 双向覆盖字符（`U+202A..202E`, `U+2066..2069`）；
  2. 构造**影子文本视图**：过滤 `Default_Ignorable_Code_Point`（如零宽空格 `\u200b`、软连字符）并解码一层 JSON 字符串转义，记录影子下标到原始字节区间的映射，在影子视图匹配命中后按原始字节区间整段替换为 `[REDACTED:<TYPE>]`（无害正文保持字节不变）；
  3. **多级识别**：`helios-house/aho-corasick` 极速扫描高频凭据前缀（`sk-`、`sk-ant-`、`ghp_`、`github_pat_`、`AKIA`、`xoxb-`、`AIza`、`-----BEGIN`）→ `moonbitlang/regexp` 线性校验长度与字符集；显式拦截残缺/截断的 PEM/PGP 私钥块；**刻意不做无差别高熵 Hex 替换**以免误杀 Git Commit SHA。

### 4.5 零模型 Markdown 分块器与确定性 L0/L1 提取（`mem-parse`）
1. **CRLF & UTF-8 BOM 无损 Frontmatter**：剥离文件首 `\u{FEFF}`，兼容 `\n` 与 `\r\n` 的 `---` 围栏，用 `bobzhang/yaml` 严格解析（防畸形限制：Frontmatter `<= 64 KiB`、`<= 64` 键）；写回时禁用自动折行以稳定 SHA-256。
2. **代码块屏蔽提取**：借助 `yuxuan-fan/moonmark` AST 先屏蔽 fenced/indented code block、行内反引号与 HTML 注释，再提取标题树、节级哈希（支撑 `mem_patch`）、`[[Wikilink]]` 与 Frontmatter `links`/`entities`。
3. **评分断点 + 平方距离衰减分块器**（目标 `900 tokens` / `~3,600 chars`，重叠 `15%`，向后回看窗口 `200 tokens`）：
   - 先配对扫描所有代码围栏，**跳过围栏内部任何断点**；
   - 断点基准分：`H1=100, H2=90, H3=80, CodeFence=80, H4=70, H5=60, HR=60, H6=50, Blank=20, List=5, Newline=1`；
   - 距目标位向后距离 $d \in [0, W]$ 的断点最终得分：$\text{score}_{\text{final}} = \text{score}_{\text{base}} \times \left(1 - 0.7 \times (d / W)^2\right)$；
   - 严格在 UTF-8 标量边界切分并记录精确 `start_line..end_line`（1-based）；对超密单行文本兜底对半切分保证终止。
4. **零模型 L0 / L1 与 Diff 定位片段**：
   - L0 优先 Frontmatter `summary`，否则取首标题 + 首段前 200 字符；
   - L1 输出标题大纲树（带行号）+ 各节首句 + 关键保真词（文件路径、错误码、代码标识符）；
   - 命中预览输出 `@@ -<start>,<count> @@ (<before> before, <after> after)` 锚定头（若语义命中 `chunkPos > 0` 但词法分为 0，仍严格锚定在该分块）。

### 4.6 四路自适应检索与 Coverage-First 精确渲染组装器（`mem-engine`）
给定宿主 Agent 传入的 `queries: Array[String]`（1–3 条）、可选 `scope`、`max_tokens`（默认 `3,000`）与 `session_id`：

1. **Road A — 容错 FTS5/BM25（必跑）**：
   - 查询清洗：截断 `<= 4 KiB`，剥离 NUL 与裸冒号，符号对称拆分复合词（`PIO-1384`、`1.0.21`、`src/foo/bar.mbt` → 紧邻短语），去停用词后自然语言多词以 `OR` 连接，解析失败自动降级引号词袋；
   - SQLite 计划护栏：无 `scope` 时使用 CTE `LIMIT`；**有 `scope`/过滤条件时必须使用 `WITH fts_matches AS MATERIALIZED (...)` 且不在 CTE 内提前 `LIMIT`**（避免全表扫描与域内漏召回）；
   - 列权 `(uri_path=1.5, heading_tokens=4.0, body_tokens=1.0)`，单调归一化 $s_{\text{BM25}} = \frac{\max(0, -\text{bm25})}{1 + \max(0, -\text{bm25})} \in [0, 1)$；
   - 强信号检测：若单查询无歧义且 Top-1 $\ge 0.85$、与 Top-2 差 $\ge 0.15$，可跳过可选扩展。
2. **Road B — 本地 Int8/FP32 向量召回（仅当 `active_embed_fingerprint` 就绪且 Ollama 在线时跑）**：
   - 对 `queries[]` 去重后单次批量请求 `EmbeddingClient`（超时 `1,500 ms` + 熔断器，离线/超时立刻 Fail-Open 跳过并标注 `degraded_mode`）；
   - 作用域过滤经 `huanguan-Q/roaring` 预过滤候选分块 ID，配合 `YieldBudget` 扫描内存热驻留 Int8 量化向量取 Top-30。
3. **加权 RRF 融合 + 有界 1-Hop 图扩散**：
   - 加权 RRF（$k = 60$）：主查询（`queries[0]`）各路权重 **`2.0`**，其余子查询 **`1.0`**；
   - Top-Rank 一次性奖励：任一路排 `#1` 加 `+0.05`，`#2–#3` 加 `+0.02`；
   - 跨模态共识奖励：同时命中 BM25 与向量加 `+0.012`（校准于 $1/60$ 量级）；
   - **作用域优先 1-Hop 扩散**：从 Top-10 种子出发（受相同 `scope` 与 `superseded` 可见性约束，且 `INNER JOIN files` 防幽灵目标）：
     - 显式边优先级严格高于共享实体；单种子检查上限 `K_edge = 32`、最多提升 `5` 个邻居；
     - `u --supersedes--> old`：对 `old` 强力降权 `× 0.15` 并在 `u` 附注 `[Supersedes: old]`；
     - `partially_superseded_by`：保留主文件并在头部注入内联修正提示；
     - `fixes` / `contradicts` / `wikilink` / `relates_to`（对称查询）注入 `0.25 * weight * S_base(u)`；
     - 共享 `entity_mentions` 乘以 Hub-IDF 衰减 $\frac{1}{\ln(1 + \text{df}(e))}$（出现于 `> 20%` 文档的超高频标签直接跳过）；多条种子汇聚指向同一邻居时累加收敛加分（封顶 `0.5 * S_top`）。
4. **权威度、信任度、热力衰减与可选位置感知 Rerank**：
   - 乘以有界权威度乘数 `[0.55, 1.50]`（`core_memory`/`semantic` 正偏置，`episodic` 微负偏置，`tool_result` 信任权重 `× 0.85`）；
   - 对 `doc_kind = 'episodic'` 乘热力因子：$0.6 + 0.4 \cdot \sigma(\ln(1 + \text{active\_count})) \cdot 2^{-\text{age\_days} / 21.0}$；
   - 检索命中对 `active_count` / `last_recalled_at` 执行 60s 节流异步更新，**严禁修改 `files.updated_at`**；
   - 若启用可选 `RerankClient`：取 Top-40 候选的**最佳单分块**精排，若遇常值哨兵（如全 `0.5`）或超时则整阶段 Fail-Open；成功时按 RRF 排名 $r$ 做位置感知融合：$s_{\text{final}} = w(r) \cdot \frac{1}{r} + (1 - w(r)) \cdot s_{\text{rerank}}$（$w(1..3)=0.75,\; w(4..10)=0.60,\; w(11+)=0.40$）。
5. **Coverage-First 精确渲染组装器（`ContextAssembler`）**：
   - 检查 `SessionRecallLedger`：同 `session_id` 已注入且 `file_sha256` 未变的文件折叠为单行引用（`~15 tokens`）；
   - 清洗并折叠深层标题面包屑为 `H1 > … > H_leaf`（每级 `<= 80` 字符、总计 `<= 128 tokens`）；
   - 扣除固定开销（`untrusted-data` 围栏、折叠引用与页脚）后，采用 **Coverage-First 多遍分配 + 整块原子降级**（`L2 → L1 → L0 → 省略指针`）：
     1. **Pass 1（广度）**：所有入围条目先给 L0（若全文短于 L0 则直出 L2）；
     2. **Pass 2（高优加深）**：Top 命中升级为 L2 分块（带 `L{start}-L{end}`）；
     3. **Pass 3（超长防阻塞回填）**：若单条超大 L2 撞线，继续尝试独立回填后续较小的 L0/L1 关联卡，绝不让巨型分块饿死所有邻居；
   - 用单请求 `token_memo` 验证**真实渲染后的完整 Markdown**（含围栏、行号头与引用徽章）不超 `max_tokens`，永远保证至少输出 1 条命中，并在截断时附 `[truncated: X of Y hits shown; call mem_read(uri, start_line, end_line)]`。

### 4.7 7 个核心 MCP 工具、防投毒护栏与原生 Hook（`mem-mcp` & `mem init`）
- **工具注册顺序与 Portable Schema**：严格扁平（经 `flatten_portable_schema`，禁用 `$ref`/`oneOf`/`anyOf`/`if-then`）；**4 个只读工具严格排在 3 个写/回滚工具之前**；JSON-RPC 2.0 响应省略 `null` `result`/`error`，并静默容忍客户端非标准 `notifications/cancelled` 通知。
- **防提示词注入**：
  - `mem_context` / `mem_read` 输出中由服务端强制标注 `origin`（不可由正文伪造），对 `resource_mount`/`web_import` 内容中和伪造 `Origin:` 行（加 `| ` 前缀）并包裹 `untrusted-data` 围栏；
  - `mcp` 握手 `instructions` 核心契约控制在 `<= 2,048` UTF-16 字符以内，兼容 Claude Code 延迟工具加载截断。

| 序号 | 工具名 | 核心扁平入参 | 核心行为与护栏 |
| :---: | :--- | :--- | :--- |
| 1 | `mem_context` | `queries: string[]` (1–3), `scope?: string`, `max_tokens?: int`, `session_id?: string`, `explain?: bool` | **主力检索**：Coverage-First 组装预算化 Markdown 上下文块（含行号、关系与 `degraded_mode` 元数据） |
| 2 | `mem_search` | `query: string`, `path_prefix?: string`, `include_superseded?: bool`, `limit?: int`, `explain?: bool` | 轻量结构化命中清单（URI、`#docid`、L0、行号区间、得分） |
| 3 | `mem_read` | `uris: string[]` (支持 `#docid`), `level?: "l0"\|"l1"\|"l2"`, `start_line?: int`, `end_line?: int` | 分层或按行切片读取；未命中时返回被哪条 `.gitignore` 规则排除或模糊路径建议 |
| 4 | `mem_ls` | `uri?: string`, `depth?: int` | 列出挂载点或目录树，附 L0 摘要与更新时间 |
| 5 | `mem_remember` | `uri: string`, `summary: string`, `content: string`, `category: string`, `entities?: string[]`, `links?: {rel,target}[]`, `supersedes?: string`, `valid_from?: string` | **主力沉淀**：强制 `Sanitized` 脱敏、校验 Frontmatter 与 Core 预算、自动软失效旧 URI、写 Journal；启用向量时对 `>=0.96` 警告重复、对 `[0.85, 0.96)` 返回非阻塞相似 URI 提示 |
| 6 | `mem_patch` | `uri: string`, `search_block: string`, `replace_block: string`, `expected_section_sha?: string`, `new_summary?: string` | 唯一锚点块安全修补（`difflib`）；不唯一/未命中时返回附近行号预览 |
| 7 | `mem_undo` | `steps?: int` (默认 1) | 从 `.mem/journal/` 原子回滚写操作并同步刷新索引（标记 `local_only`） |

- **原生单二进制 Hook（零 `.sh`/`.ps1`）与 `<400`-token `SKILL.md`**：
  - `mem init` 写入宿主 `CLAUDE.md`/`AGENTS.md` 时使用代码围栏感知的 `<!-- cyrene:start -->` / `<!-- cyrene:end -->` 标记块；
  - 宿主钩子直接调用 `mem.exe hook --event <session-start|pre-compact|stop> --agent <host>`，**严格 `exit 0` Fail-Open**（永不卡死 IDE 启动）；
  - `SessionStart`：正常启动注入 `mem context --boot --max-tokens 1500`；当 `source == "compact"` 时注入**压缩后重锚定**（最早 + 最近原始用户约束）；
  - `Stop` / `PreCompact`：解析 JSONL 对话日志时容忍畸形行，将**最后一条助手回复**与其**紧邻前一条非 `tool_result` 用户消息**配对，提醒或归档待整理事项；
  - 生成的 `<400`-token `SKILL.md` 固化 5 条高信噪比写入纪律：① 首句直给结论与精确路径/符号；② 单条原子卡 `<= 1,500` 字符；③ 仅用绝对日期 `YYYY-MM-DD`；④ 少用代词多用具体名词；⑤ 推翻旧决策必传 `supersedes`。

---

## 5. 配置文件样例（`~/.herta-ai/cyrene/config.toml` — 100% 兼容 `ciallo-config@0.5.0`）

> [!NOTE]
> 默认主目录为 **`~/.herta-ai/cyrene/`**（防与同名工具冲突；支持 `--home <dir>` > `$CYRENE_HOME` > `$MEM_HOME` 覆盖）。经实盘核验，`unmbt/ciallo-config@0.5.0` 的 `parse_toml` 支持 `[section]` / `[a.b]` 与单行数组，**不支持 `[[array_of_tables]]` 或内置 `${ENV}` 插值**。因此挂载点采用命名子表 **`[mounts.<alias>]`**，并在 `mem-core` 配置装配阶段对全部字符串叶节点执行 `${ENV}` 环境变量展开。

```toml
# 零模型默认态下，即使此文件完全不存在，mem.exe / cyrene.exe 也能以纯 BM25 + 1-Hop + 确定性分层满血运行

# 可选：自定义 Markdown 记忆库与 SQLite/日志派生数据路径（如迁至 D 盘或 Obsidian 同步盘）
[storage]
memories_dir = ""                   # 留空默认 <home>/memories
data_dir = ""                       # 留空默认 <home>/data

[daemon]
host = "127.0.0.1"
idle_exit_seconds = 1800

[mounts.cyrene]
path = "D:/project/moonbit/herta-ai/cyrene"
writable = false
context = "Cyrene Personal Edition MoonBit repository"

[mounts.vault]
path = "D:/notes/obsidian-vault"
writable = true
context = "Personal engineering & architecture notes"

# 【按需开启 1】接入本机 Ollama 向量模型（开启后自动激活 BM25 + 向量 RRF 混合检索）
[embedding]
enabled = false
provider = "openai_compat"          # 兼容 Ollama /v1/embeddings、OpenAI、SiliconFlow 等
base_url = "http://127.0.0.1:11434/v1"
model = "bge-m3"
dimension = 1024
quantization = "int8"               # 'int8' | 'f32'
timeout_ms = 1500

# 【按需开启 2】外部 Rerank API（不配或超时 Fail-Open 回退 RRF + 1-Hop + 时间热力排序）
[rerank]
enabled = false
base_url = ""
api_key = "${MEM_RERANK_API_KEY}"
model = "BAAI/bge-reranker-v2-m3"
timeout_ms = 2000

# 【按需开启 3】Chat API（仅用于 CLI 离线查询扩展或 Milestone 3 mem dream Tier-2，日常 MCP 无需开启）
[chat]
enabled = false
base_url = ""
api_key = "${MEM_CHAT_API_KEY}"
model = ""
timeout_ms = 15000
```
