# 基础设施实盘核验：`unmbt/ciallo` + `cac` + `clack` 与 `mooncakes.io` 生态审计

本文档汇总了对本机 **`unmbt/ciallo@0.5.0`**、**`unmbt/cac@0.1.3`**、**`unmbt/clack@0.4.1`** 源码的实盘核验，以及 **`mooncakes.io`**（4,854 个活跃模块，`moonc v1.0.0-rc3+`）零冲突基础库的选型结论，为 `herta-ai/cyrene` Milestone 0–3 编码提供精确、无猜测的 API 与避坑参考。

---

## 1. 最高红线：`moonbitlang/core/async` 运行时防火墙

- `unmbt/ciallo@0.5.0` 全栈严格绑定标准库 **`moonbitlang/core/async*`**（需在 `moon.pkg` 的 `options("allow-experimental-packages": [...])` 中显式声明）。
- **严禁引入任何直接或传递依赖第三方 `moonbitlang/async` 的包**（例如 `moonbitstack/moonmuse`、`moonbitstack/moonrag`、`moonbitstack/moonsync`、`trkbt10/vcdb`、`NaIWaniubi/moonseek`、`bobzhang/minijinja`、`moonbit-community/sqlite3`、`DC-Z-lab/moonllm` 等）。
- **选型铁律**：第三方库仅限 **`deps=[]`（零依赖）或纯同步包**；全部异步 I/O（HTTP Server/Client、SQLite WAL、配置、日志、弹性重试）一律走 `unmbt/ciallo@0.5.0`。

---

## 2. `unmbt/ciallo@0.5.0` 实盘 API 与关键避坑清单

### 2.1 清单与语言规范（MoonBit `v1.0.0-rc3+`）
- **新版 DSL（禁用 `.json`）**：根目录 `moon.work`（`members = [...]`）、模块 `moon.mod`（`preferred_target = "native"`, `supported_targets = "-all+native"`）、包 `moon.pkg`。
- **可执行入口**：使用 `pkgtype(kind: "executable")`（非旧版 `is-main: true`）。
- **类型与字符串**：规范使用 `Int32`、`UInt32`、`UInt64`、`T?`；HTTP/协议字节长度一律用 `@utf8.encode(s).length()`（禁止用 UTF-16 `String::length()`）；黑盒 `_test.mbt` 显式导入并用 `@pkg.sym` 限定。
- **取消与超时铁律**：
  - `@async.Cond` 必须在同步 `while` 循环中检查谓词（谓词检查与 `cond.wait()` 间不可有挂起点）；
  - 优雅停机清理必须包在 `defer @async.protect_from_cancel(() => ...)` 中；
  - **死锁陷阱**：`protect_from_cancel` 会置 `shielded = true`，导致同一协程内 `@async.with_timeout_opt` 失效！所有带超时的清理（如关闭 DB、排空连接）必须在内部派生一个**未屏蔽的子协程**执行。

### 2.2 `unmbt/ciallo-driver-sqlite@0.5.0`（Pre-1 核验结论）
- **内置版本与编译开关**：内置 **SQLite `3.45.1`**（`packages/driver-sqlite/sqlite/sqlite3.c`）。
  - ✅ **`SQLITE_ENABLE_FTS5` 已启用**（`sqlite3.c:25-27` 已 `#define SQLITE_ENABLE_FTS5 1`）；
  - ✅ **JSON1 已默认内置**（SQLite 3.38+ 默认启用，未定义 `SQLITE_OMIT_JSON`）；
  - ⚠️ **Pre-1 待补项**：尚无 FTS5 / `bm25()` / `json_extract()` / `SqlValue::Bytes` 回归单测，且建议在 `packages/driver-sqlite/moon.pkg` 显式声明 `cc-flags: ["-DSQLITE_ENABLE_FTS5"]` 防止后续升级 `sqlite3.c` 意外丢失。
- **已核验核心 API**：
  - `SqliteConfig::SqliteConfig(path?, wal_mode?=true, synchronous?="NORMAL", foreign_keys?=true, busy_timeout_ms?=5000, reader_pool_size?=4, acquire_timeout_ms?=5000, create_parent_dirs?=true)`
  - 文件库自动启用 **1-Writer + N-Readers WAL 连接池**（`SQLITE_OPEN_READONLY` 读池 + `acquire_tx_lock()` 单写者串行化），内置 64 项 LRU 语句缓存（DDL 自动失效）。
  - **协作式 `busy_timeout`**：底层显式设 `PRAGMA busy_timeout = 0`，避免 C `usleep` 阻塞 `core/async` 事件循环，由 MoonBit 侧通过 `@async.sleep`（`1→2→5→10ms` 退避至 `busy_timeout_ms`）协作重试。
  - **直接执行手写 SQL（无需 ORM 代码生成）**：导入 `unmbt/ciallo-driver-sqlite`、`unmbt/ciallo-orm/driver`、`unmbt/ciallo-orm/schema`、`unmbt/ciallo-data/codec`，通过 `SqlDriver::query_rows(sql, params)`、`execute(sql, params)`、`begin_tx()`（`BEGIN IMMEDIATE` + 取消安全）操作数据库。
  - **BLOB 原生支持**：`SqlValue::Bytes(Bytes)` 直接走 `sqlite3_bind_blob` / `sqlite3_column_blob`，开箱支撑 Int8/FP32 向量缓存读写。
  - **生命周期**：守护进程启动时调用 `driver.start_background(group)`，停机时在 `Lifecycle::on_stop` 调用 `driver.close()`。

### 2.3 `unmbt/ciallo-mcp@0.5.0`（Pre-2 核验结论）
- **4 包架构**：
  1. `unmbt/ciallo-mcp/protocol`（4-target 纯同步无 I/O）：`McpTool`、`ToolAnnotations`、`CallToolResult`、`validate_tool_arguments`、`compile_x_mcp_headers`。
  2. `unmbt/ciallo-mcp`：`McpServer::McpServer(info~, protocol_version?, instructions?, max_response_bytes?, page_size?)`、`register_tool(name~, description~, input_schema?, output_schema?, annotations?, handler~)`、`set_validate_tool_inputs(Bool)`。同时支持 `2025-11-25` 与 `2026-07-28` 双代 MCP 协议。
  3. `unmbt/ciallo-mcp/http`：`mount_http(server, app, path?="/mcp", options?)` — **默认内置 Fail-Closed Loopback DNS 重绑定防护**（仅允许 `localhost`/`127.0.0.1`/`[::1]`，拒绝非 `POST` 与非 `application/json`）。
  4. `unmbt/ciallo-mcp/stdio`：`serve_stdio(server, options?, env?)` — 单读协程 + 有界并发 Worker 信号量 + 单写协程（`@aqueue.Queue[Bytes]`），天然零 `stdout` 帧交错，内置 `McpLogSink`。
- **Pre-2 `flatten_portable_schema` 精确落点**：
  - 当前 `protocol/schema_export.mbt` 会生成 `anyOf: [inner, {"type":"null"}]`、`$defs`/`$ref` 与 `x-ciallo-schema-id`，而 `protocol/validation_2026.mbt` 尚不求值 `anyOf`/`oneOf`/`allOf`（仅支持 `type: String | Array[String]`）。
  - 在 **`packages/mcp/protocol/schema_export.mbt`** 新增纯函数 `pub fn flatten_portable_schema(schema : Json) -> Json`（内联非循环 `#/$defs/`、拍平可空 `anyOf`、合并对象 `allOf`、剥离 `x-ciallo-schema-id`），并在 `packages/mcp` 根包 re-export。
  - 在 `McpServer::register_tool` 入口中（在 `compile_x_mcp_headers` 与存储 `RegisteredTool.input_schema` **之前**）可选应用拍平，确保 `tools/list` 广播的 Schema 与服务端参数校验完全一致。

### 2.4 `unmbt/ciallo-native@0.5.0` & `unmbt/ciallo-resilience@0.5.0`
- **本地随机端口服务与优雅停机**：
  - `serve(app, options=NativeServerOptions(host="127.0.0.1", port=0, ...), on_listen=port => ...)` **原生支持 `port = 0` 随机可用端口分配**，并在进入 Accept 循环前触发 `on_listen(actual_port)`——完美契合 Auto-Daemon 启动后原子写入 `~/.mem/daemon.json`！
  - 内置 `SIGINT`/`SIGTERM` 监听、空闲 Keep-Alive 立即断开、`shutdown_timeout_ms`（默认 5s）未屏蔽子协程优雅排空。
- **出站 HTTP 客户端（`mem-ai` 关键避坑！）**：
  - `NativeHttpClient`（`native_http_client(...)`）支持 HTTPS、Keep-Alive 连接池、SSE/NDJSON 流式及 `send_with_options(req, HttpSendOptions(total_timeout_ms?, idle_read_timeout_ms?, max_response_bytes?, follow_redirects?))`。
  - ⚠️ **实盘发现的 2 个局限**：`ResilientHttpClient` (1) **不透传 `send_with_options`**，(2) **不重试 HTTP `429 Too Many Requests`**（仅将 `>= 500` 视为可重试错误）。
  - ✅ **`mem-ai` 正确用法**：直接围绕 `NativeHttpClient::send_with_options` 组合 `@resilience.retry_with_jitter` + `CircuitBreaker` + `ConcurrencyLimiter`，显式处理 `429`（遵循 `Retry-After`）与 `5xx`，并保证所有 AI 接口短超时 Fail-Open。
- **子进程拉起（`Auto-Daemon` 关键注意）**：
  - 当前 `moonbitlang/core/async/*` 标准库**不包含 `core/async/process`**。
  - `cmd/mem` 后台自动拉起 `mem.exe daemon` 需配置一个极小 C `native-stub`（Windows 使用 `CreateProcessW` + `CREATE_NO_WINDOW | DETACHED_PROCESS`，POSIX 使用 `posix_spawn`/`fork`+`setsid`），并在父进程立即关闭日志文件句柄。

### 2.5 `unmbt/ciallo-config@0.5.0` & `unmbt/ciallo-log@0.5.0`
- **⚠️ `kit-config` TOML 实盘限制（重要修正！）**：
  1. `parse_toml` 为轻量实现，支持 `[section]`、`[a.b]`、点分键、单行字符串、数字、布尔与单行数组 `[...]`，**不支持 `[[array_of_tables]]`、内联表 `{ a = 1 }` 与多行 `"""..."""` 字符串**；
  2. `ConfigLoader` **不内置字符串内 `${ENV}` 插值**（仅支持 `with_env_vars(prefix="MEM_")` 双下划线覆盖）。
  - ✅ **Cyrene 适配方案**：`~/.mem/config.toml` 改用受原生支持的命名子表 **`[mounts.<alias>]`**（代替 `[[mounts]]`），并在配置加载后增加 20 行递归 JSON 字符串 `${ENV}` 插值函数（使用 `read_process_env()`）。
- **`kit-log`**：
  - `Logger::stderr(min_level?, format?=Jsonl|Pretty)` 走同步 C `fwrite(..., stderr)` + `fflush`，**100% 保证 Stdio MCP 模式下 `stdout` 零污染**，内置常见密钥键名自动脱敏。
  - ⚠️ `kit-log` 无内置滚动文件 Sink；因 `pub(open) trait LogSink { fn write(Self, String) -> Unit }` 为开放同步 Trait，`cmd/mem` 在守护进程模式实现一个轻量 `RollingFileSink`（按大小轮转保留 3 份）即可。

---

## 3. `unmbt/cac@0.1.3` 与 `unmbt/clack@0.4.1` 实盘 API

| 包 | 版本与依赖 | 核验接入模式 |
| :--- | :--- | :--- |
| **`unmbt/cac`** | `0.1.3`（零第三方依赖，4-target） | `Command::action` 为同步回调；在 `cmd/mem` 的 `async fn main` 中**必须使用 `cli.parse(run=false)`**，对 `ParseOutcome::Help \| Version \| Matched(ctx)` 手动分发异步子命令；单测直接传 `argv=[...]` 零进程开销。 |
| **`unmbt/clack`** | `0.4.1`（零外部依赖，需 `core/async`） | `mem init` 使用 `run_wizard`（内置 `Shift+Tab`/`Esc` 退回上一步）+ `select`/`text`/`password`/`confirm`/`note`；`mem doctor` 使用 `tasks` + `with_spinner`；通过 `is_stdout_tty()` + `NonInteractivePolicy::UseDefaults` 兼容非交互 CI；单测用 `VirtualTerminal` 100% 确定性验证。 |

---

## 4. `mooncakes.io` 零冲突基础库清单（Personal Edition 精简版）

所有下表选型均已实盘核验**不含 `moonbitlang/async` 依赖**：

| 职责域 | 选用包与核验版本 | 协议 | 依赖特征 | 在 Cyrene 中的用途 |
| :--- | :--- | :---: | :---: | :--- |
| **分词 / BM25 / 向量** | `Gelisi/moonsearch@0.9.0` | Apache-2.0 | `deps=[]` | CJK/EN 分词、代码标识符拆分、本地 HNSW/向量检索 |
| **位图过滤** | `huanguan-Q/roaring@0.1.3` | Apache-2.0 | `deps=[]` | 挂载目录/分类/标签位图预过滤 |
| **Markdown 解析** | `yuxuan-fan/moonmark@0.37.0` | MIT | `deps=[]` | CommonMark/GFM AST、标题树 L1 骨架与代码块屏蔽 |
| **YAML 1.2** | `bobzhang/yaml@0.1.3` | Apache-2.0 | `deps=[]` | Frontmatter 严格编解码（配合 CRLF/BOM 预处理） |
| **Diff / Patch** | `bobzhang/difflib@0.2.3` | Apache-2.0 | `deps=[]` | `mem_patch` 唯一锚点比对与行号错误提示 |
| **Glob / Ignore** | `moonbitstack/moonglob@0.4.0` | Apache-2.0 | 纯同步 | `.gitignore` / `.memignore` 挂载目录剪枝 |
| **多模式脱敏与正则** | `helios-house/aho-corasick@0.4.0` + `moonbitlang/regexp@0.3.7` | Apache-2.0 | `deps=[]` | `mem-redact` 写前凭据前缀快速筛选 + 线性时间正则校验 |
| **PDF / Office / 网页** | `moonbitlang/office@0.3.12`、`ZSeanYves/markitdown@0.11.0`、`fatedawn/readability@0.2.1` | Apache-2.0 | 纯同步 / `deps=[]` | Milestone 2 纯 MoonBit 解析 PDF/DOCX/XLSX/PPTX 与中文网页正文 |
| **JSON 修复** | `ZSY2221/json_repair@0.5.0` | Apache-2.0 | `deps=[]` | Milestone 3 可选 `mem dream` Chat API 输出修复 |
| **ZIP64 打包** | `hustcer/fzip@0.10.0` | Apache-2.0 | `deps=[]` | Milestone 3 `.mempack` 流式导出导入（防 zip-bomb/路径穿越） |
| **离线 HTTP 回归** | `weopqrst/mooncassette@0.10.0` | Apache-2.0 | `moonbitlang/x` | 录制 Ollama Embedding / Rerank HTTP 桩，无模型 CI 100% 回归 |
| **高规模 SIMD 预备** | `duobei/pounce@0.2.0` | Apache-2.0 | `deps=[]` | 架构升维触发器：单库 `> 100,000` 分块时通过向量 Trait 热替换 |
