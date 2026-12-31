# AGENTS.md — `herta-ai/cyrene` 工程规范与合规防火墙

本文件定义了所有开发者与 AI Agent 在 **`herta-ai/cyrene`（Cyrene Personal Edition）** 仓库中必须严格遵守的版权合规红线、MoonBit 工具链规范、`unmbt/ciallo` 异步纪律与领域不变量。

---

## 1. 分级合规白名单制度（版权与洁净室红线 — 最高优先级）

本项目坚持独立原创开发，同时采用**分级白名单制度**管理外部参考资料，在死守版权红线的前提下允许合法借鉴宽松协议设计模式：

1. **❌ 严格封禁名单（绝对禁止下载、打开、检索或读取）**：
   - 严禁接触任何 **AGPL-3.0**、强 Copyleft 或附加反改写条款的项目源码、提示词原文或配置文件（包括但不限于 `OpenViking` / `OpenViking-main`、`basic-memory`、`khoj` 等）。
2. **✅ 允许参考的外部只读白名单（仅存放于本仓库外的兄弟目录，如 `../cyrene-refs/`）**：
   - **本仓库自有权威规格**：[`docs/`](./docs/README.md) 下的 `REQUIREMENTS.md`、`IMPLEMENTATION_PLAN.md`、`ROADMAP.md`、`INFRASTRUCTURE_AUDIT.md` 及 `docs/references/`；
   - **本组织基础设施与已声明依赖**：`unmbt/ciallo`、`unmbt/cac`、`unmbt/clack`、`unmbt/kaguya` 以及 `mooncakes.io` 已声明引入的零冲突开源包源码；
   - **已核验宽松协议（MIT / Apache-2.0）只读设计参考**：
     - `../cyrene-refs/ai-memory`（`akitaonrails/ai-memory`，MIT）
     - `../cyrene-refs/qmd`（`tobi/qmd`，MIT）
     - `../cyrene-refs/mcp-memory-service`（`doobidoo/mcp-memory-service`，Apache-2.0）
     - `../cyrene-refs/LightRAG`（`HKUDS/LightRAG`，MIT）
   - **公开行业标准**：HTTP/1.1、RFC 9110、RFC 9457、MCP 规范、YAML 1.2 / CommonMark / GFM / ZIP64 标准。
3. **🛡️ 参考铁律**：
   - 仅借鉴架构模式、SQL/Schema 设计、Hook 触发流、Windows 避坑经验与数学公式；
   - **严禁跨语言逐文件机械翻译或直接拷贝代码/提示词原文**；所有实现必须以地道 MoonBit 原生风格编写并配备独立单测。
   - **物理隔离**：严禁将任何外部参考仓库克隆或拷贝进入 `herta-ai/cyrene/` 目录内。

---

## 2. MoonBit 工具链与清单规范

- **工具链**：MoonBit `v1.0.0-rc3+`，主目标 `--target native`（Windows x86_64 为一等公民，同步覆盖 Linux / macOS）。
- **清单格式**：严格使用新版 DSL——根目录 `moon.work`、模块 `moon.mod`、包 `moon.pkg`；**严禁**生成遗留的 `moon.mod.json` / `moon.pkg.json`。
- **可执行与实验包声明**：
  - 可执行入口包（`cmd/mem`）使用 `pkgtype(kind: "executable")`（禁止使用旧版 `is-main: true`）；
  - 使用 `moonbitlang/core/async*` 必须在对应 `moon.pkg` 中显式配置 `options("allow-experimental-packages": [...])`。
- **类型与编码约定**：
  - 统一使用规范类型名 `Int32`、`UInt32`、`UInt64`、`T?`（避免旧名 `Int`/`UInt`/`Option[T]`）；
  - HTTP / 协议 / 磁盘字节长度计算一律使用 `@utf8.encode(s).length()`，**禁止**使用 UTF-16 `String::length()`；
  - 黑盒测试文件 `*_test.mbt` 显式导入并使用 `@pkg.sym` 限定引用。

---

## 3. `unmbt/ciallo@0.5.0` 与 `core/async` 工程红线

1. **严禁混用异步运行时**：
   - 全工作区统一基于 `unmbt/ciallo@0.5.0` 与标准库 **`moonbitlang/core/async*`**；
   - **严禁引入任何直接或传递依赖第三方 `moonbitlang/async` 的外部包**（新增依赖前必须核查传递依赖树，详见 [docs/INFRASTRUCTURE_AUDIT.md](./docs/INFRASTRUCTURE_AUDIT.md)）。
2. **单线程事件循环与 SQLite 事务纪律**：
   - `core/async` Native 运行于单 OS 线程。分块解析、向量扫描、目录对账等循环必须接入 `YieldBudget`（每批 `<= 8 ms` 调用 `@async.pause()`）；
   - **绝对禁止跨越 `await` 或 `@async.pause()` 持有未提交的 SQLite 写事务**！批量写入每 `500` 文件或 `250 ms` 提交一次；批量 `IN (...)` 参数按 `<= 500` 分片；
   - `chunks_fts` 必须通过 SQLite `AFTER INSERT / UPDATE / DELETE` 触发器（或同事务同步）维护，不可依赖 `ON DELETE CASCADE` 自动清理虚拟表。
3. **`core/async` 取消与超时陷阱**：
   - `@async.Cond` 必须在同步 `while` 循环内检查条件，检查与 `wait()` 间不可出现挂起点；
   - 异步资源释放与优雅停机必须使用 `defer @async.protect_from_cancel(() => ...)`；因 `protect_from_cancel` 会置 `shielded = true` 导致同协程 `with_timeout_opt` 失效，**带超时边界的清理必须在内部派生未屏蔽子协程执行**。
4. **已核验的 `ciallo@0.5.0` / `cac@0.1.3` 接口注意点**：
   - **Stdio MCP 零污染**：`mem mcp` 模式 `stdout` 仅输出合法 JSON-RPC 2.0 帧（省略 `null` `result`/`error`），日志必须走 `@ciallo_log.Logger::stderr(...)`；守护进程使用自定义 `RollingFileSink` 实现 `@ciallo_log.LogSink`；
   - **TOML 配置子集**：`ciallo-config@0.5.0` 不支持 `[[array_of_tables]]` 与 `${ENV}` 插值，配置统一用 `[mounts.<alias>]` 命名子表并经由 `mem-core` 执行 `${ENV}` 字符串展开；
   - **出站 AI HTTP**：`mem-ai` 围绕 `NativeHttpClient::send_with_options` 组合 `@resilience.retry_with_jitter` + `CircuitBreaker` + `ConcurrencyLimiter`（显式重试 HTTP `429` 与 `5xx`，短超时 Fail-Open），不要把需要自定义超时或 `429` 重试的请求直接交给 `ResilientHttpClient::send`；
   - **CLI 异步分发**：`unmbt/cac` 动作回调为同步函数，在 `async fn main` 中一律调用 `cli.parse(run=false)` 后按 `ParseOutcome` 手动分发异步子命令；
   - **后台进程拉起**：因 stdlib 暂无 `core/async/process`，Auto-Daemon 后台拉起通过 `cmd/mem` 极小 C `native-stub`（Windows `CreateProcessW` + `CREATE_NO_WINDOW | DETACHED_PROCESS`，POSIX `posix_spawn`/`fork`+`setsid`）实现，且父进程须立刻关闭日志句柄。

---

## 4. Personal Edition 命名、安全与架构不变量

- **模块边界**：严格遵循 `docs/IMPLEMENTATION_PLAN.md` 的 **9 个高内聚库包**（`mem-core`、`mem-redact`、`mem-vfs`、`mem-parse`、`mem-store`、`mem-ai`、`mem-engine`、`mem-mcp`、`mem-cli`）+ **双薄壳入口** `cmd/mem`（`mem.exe`）与 `cmd/cyrene`（`cyrene.exe`）。
- **命名空间与产物**：
  - 虚拟路径：`mem://~/memories/...`、`mem://resources/<alias>/...`、`mem://~/skills/...` 及 6-hex `#docid`；
  - 默认主目录：`~/.herta-ai/cyrene/`（可通过 `--home` / `$CYRENE_HOME` / `$MEM_HOME` 覆盖，且可在 `config.toml` `[storage]` 中独立指定 `memories_dir` 与 `data_dir`）；
  - 配置文件：`~/.herta-ai/cyrene/config.toml`；数据与撤销栈：`~/.herta-ai/cyrene/data/`；归档：`.mempack`；脱敏占位符：`[REDACTED:<TYPE>]`。
- **关键安全与数据不变量**：
  - **Markdown 为唯一真相源**：人类可读目录，SQLite 随时可 `100%` 重建；
  - **Fail-Closed 删档**：挂载根目录缺失（`ROOT_MISSING`）、瞬时 `stat` 错误或 DB 读异常一律中止删除；文件消失需两轮确认 + 熔断保护；
  - **Fail-Open AI**：Embedding / Rerank / Chat 任一超时、离线或返回退化哨兵均在 `<= 1.5s` 内退化回纯 BM25 + 1-Hop，永不阻断宿主 Agent；
  - **检索绝不改 `updated_at`**：更新 `active_count` / `last_recalled_at` 严禁触碰 `files.updated_at` 或文件 `mtime`；
  - **类型级脱敏与防注入**：所有落盘写入必须经 `mem-redact` 产出 `Sanitized` 值；外部资源与网页正文须中和 `Origin:` 伪造行并包裹 `untrusted-data` 围栏；本地 HTTP 强制启用 Loopback DNS 重绑定拦截。
