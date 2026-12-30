# AGENTS.md — `herta-ai/cyrene` 工程与洁净室规范

本文件定义了所有开发者与 AI Agent 在 **`herta-ai/cyrene`** 仓库中必须严格遵守的工程红线与架构约定。

---

## 1. 严格洁净室禁令（Strict Clean-Room Firewall — 最高优先级）

本项目采用 **Strict Clean-Room（洁净室）** 模式独立原创开发。任何在本仓库中编写代码、设计数据结构、撰写提示词或编写测试的开发者与 AI Agent **必须无条件遵守以下禁令**：

- ❌ **绝对禁止**读取、打开、检索、引用或参考磁盘上或网络中的任何第三方参考实现源码（包括但不限于 `OpenViking` / `OpenViking-main` 及其任意子目录、源码文件、提示词 YAML/Jinja 原文、配置文件或测试代码）。
- ❌ **绝对禁止**对第三方项目进行逐文件翻译、结构照搬、提示词复制或私有二进制格式逆向照抄。
- ✅ **允许的唯一输入来源**：
  1. 本仓库自有文档 [`docs/`](./docs/README.md) 中的抽象需求规格、架构设计与路线图；
  2. 公开的行业标准与协议（HTTP/1.1、RFC 9110、RFC 9457、RFC 9728、OpenAPI 3.1、MCP 规范、YAML/Markdown/ZIP 标准）；
  3. 本项目合法声明引入的开源依赖（`unmbt/ciallo` 系列及经 `docs/07-mooncakes-ecosystem-audit.md` 核验的 `mooncakes.io` 开源库）。

---

## 2. MoonBit 工具链与清单规范

- **工具链**：MoonBit `v1.0.0-rc1+`（开发基线 `moonc v1.0.0-rc3+`）。
- **清单格式**：严格使用新 DSL——工作区 `moon.work`、模块 `moon.mod`、包 `moon.pkg`；**禁止**生成遗留的 `moon.mod.json` / `moon.pkg.json`。
- **类型命名**：统一使用规范类型名 `Int32`、`UInt32`、`T?`。
- **命令规范**：构建、检查与测试使用 `moon check`、`moon test`、`moon build`；Native 目标作为服务端与 CLI 主目标。

---

## 3. `unmbt/ciallo` 与异步运行时防火墙

1. **禁止混用异步运行时**：
   - 本项目基于 `unmbt/ciallo` 与标准库 **`moonbitlang/core/async*`**。
   - **严禁引入依赖第三方 `moonbitlang/async` 的外部包**（新增依赖前必须先核查其传递依赖树）。
2. **保护单线程协作事件循环**：
   - `core/async` 在 Native 目标下运行于单 OS 线程。
   - 批量向量计算、大规模文件扫描、重解析或长循环必须按批次调用 `@async.pause()` 让出调度，或交由异步队列/受控 Worker 机制处理，禁止长时间同步阻塞主事件循环。
3. **遵循 `core/async` 取消语义**：
   - 异步资源释放与优雅停机清理必须使用 `defer @async.protect_from_cancel(...)`；带超时边界的清理逻辑需在子任务中执行，避免被外层保护屏蔽。
4. **MCP Stdio 零污染纪律**：
   - 运行 Stdio MCP 模式时，`stdout` 仅允许输出合法 JSON-RPC 帧；所有日志必须路由至 `StderrSink` 或 MCP `notifications/message`。

---

## 4. 命名与契约规范

- **组织与主模块**：`herta-ai/cyrene`（CLI/轻量客户端包可为 `herta-ai/mem`）。
- **虚拟路径协议**：`mem://{scope}/{path}`（请求别名为 `mem://~`，永不持久化未展开的 `~`）。
- **隐私占位符**：`{{mem_privacy:...}}`。
- **归档格式**：`.mempack`；配置文件：`cyrene.toml` / `mem.toml`。
- **业务模块化**：所有核心子系统应封装为 `unmbt/ciallo` 的 `CapabilityBundle` 与拓扑 `Lifecycle`，通过 `App::use_bundle` 装配，保持各领域低耦合、可独立单测。
