# 05. CLI、MCP 生态、Agent 插件体系、VikingBot 与 SuperAgent

本文档梳理 OpenViking 面向终端用户与外部 AI Agent 的全部接入面，并给出 MoonBit 复刻时的生态分层裁剪建议。

---

## 1. CLI 工具生态（Rust `ov` 与多入口分工）

核心源码：`crates/ov_cli/`、`openviking_cli/`、`npm/cli/`。

OpenViking 已废弃旧版 Python CLI，核心命令行 `ov` 全面使用 **Rust** 重写（`clap` + `reqwest` + `tokio` + `ratatui` + `viuer`），Python 包（`rust_cli.py`）与 npm 包（`@openviking/cli`）仅作为薄分发壳层调用预编译的 `ov` 二进制；`openviking_cli/` 在 Python 侧退化为共享配置/启动引导/诊断库。

| 可执行命令 | 实现语言 | 职责 |
| :--- | :--- | :--- |
| `ov` / `openviking` | **Rust**（`crates/ov_cli`） | 主客户端 CLI、交互式 TUI 文件浏览器（支持终端图片预览）、配置向导、Bot 对话、隐私注入执行 |
| `openviking-server` | Python | 启动主服务、交互初始化（`init`）、环境体检（`doctor`）、本地日志回放（`ingest`） |
| `openviking-gateway` | Python | 启动独立 LLM Context Gateway |
| `vikingbot` | Python (Typer) | 独立运行 VikingBot（`gateway`/`chat`/`channels`/`cron`） |
| `ovsa` | Node.js (ESM) | SuperAgent 守护进程与通道管理器 |
| `ragfs-shell` | Rust | 内部 RAGFS 调试 Shell |

### `ov` CLI 14 大命令族
1. **文件与内容**：`ls`、`tree`、`mkdir`、`rm`、`cp`、`mv`、`stat`、`read`、`abstract`、`overview`、`write`（支持乐观锁版本）、`get`、`attrs`、`acl`
2. **检索**：`find`、`search`（`list`/`context`）、`grep`、`glob`
3. **资源入库**：`add-resource`（支持本地路径/URL/资产清单/连接器/Watch/ACL）
4. **技能管理**：`add-skill`、`skills [add|list|find|show|update|remove|validate]`
5. **外部 MCP 与 Live Context**：`mcps [add|remove|list|find|validate|show|sync|status|mount|unmount|mounts|invoke]`
6. **会话与记忆**：`session [new|list|get|get-session-context|get-session-archive|delete|add-message|add-messages|config set|commit]`、`add-memory`
7. **隐私凭据库**：`privacy [categories|tree|list|get|reference|resolve|run|upsert|versions|version|activate|delete|scan]`
8. **导入导出与备份**：`export`、`import`、`backup [--full]`、`restore [--full]`
9. **Git 快照**：`snapshot [commit|restore|show|log|diff|diff-paths|ignore-*]`
10. **交互与编译**：`tui`、`chat`、`compile [create|list|get|update|runs|memory|rules]`
11. **任务与订阅**：`wait`、`task [status|cancel|list|emit|watch ...]`
12. **状态与观测**：`health`、`status`、`version`、`language`、`observer [queue|vikingdb|models|retrieval|filesystem|system]`、`config`
13. **多租户管理与系统**：`admin [account/user/group/frozen-file ...]`、`system [wait|status|health|consistency|crypto init-key]`、`reindex`
14. **本地日志回放**（经 `openviking-server ingest`）：`list-sources`、`status`、`backfill`、`watch`、`run`

---

## 2. MCP 服务端、代理与 Live Context Broker

核心源码：`server/mcp_endpoint.py`、`examples/agent-hook-plugin/lib/mcp-proxy-core.mjs`、`service/mcp/service.py`。

### 2.1 服务端 `/mcp`（Streamable HTTP）
- 直接挂载于主服务 `/mcp`（`GET`/`POST`/`DELETE`，`stateless_http=True`），复用 REST 身份解析中间件；开启 OAuth 2.1 时在 401 响应附带 RFC 9728 `WWW-Authenticate: Bearer resource_metadata=...`，支持 Claude Desktop / Claude.ai 自动发现登录。
- **Portable JSON Schema 改写（`_apply_portable_schemas`）**：自动内联 `$ref`/`$defs` 并将可空 `anyOf` 拍平为单一 `type`，确保兼容 Gemini 等严格 Function Calling 模型。
- **暴露的 18 个标准 MCP 工具**：
  - **外部 MCP 代理（2）**：`find_mcp_tools`、`invoke_mcp_tool`
  - **语义与文件系统检索（4）**：`find`、`search`（含 `mode="context"` 预算组装）、`grep`、`glob`
  - **内容读写与管理（8）**：`read`（支持批量 URI 与 Live Context 实时执行）、`download`、`list`(`ls`)、`tree`、`write`、`edit`、`rm`、`mv`
  - **记忆、资源与技能（4）**：`remember`、`session_history`、`add_resource`、`add_skill`

### 2.2 零依赖 Stdio ↔ Streamable HTTP 代理
- `mcp-proxy-core.mjs`（Node 18+ 原生 `fetch`，零 npm 依赖）：供仅支持 Stdio MCP 的本地宿主连接远端 `/mcp`，支持 `application/json` 与 SSE 双模式、凭据文件热重载、400/404/401 自动重建会话、`Mcp-Session-Id` 生命周期管理以及为 `session_history` 自动注入当前会话句柄。

### 2.3 外部 MCP Broker 与 Live Context 挂载
- 支持在 `/api/v1/mcps` 注册外部 Streamable HTTP MCP 服务，将其工具定义存为 `viking://.../tools/<server>/<tool>.json` 并向量化，服务端自动解析请求头中的 `{{ov_privacy:...}}` 凭据。
- **Live Context 挂载**：将外部 MCP 工具 + 预设参数绑定为带 `node_type=live_context` 标记的 `viking://` Markdown 节点（附带 Schema 漂移状态机 `VALID|REVIEW|INVALID|REMOVED|UNKNOWN`），Agent 调用 `read(uri)` 时实时执行工具返回最新数据。

---

## 3. Agent 插件体系与框架集成

### 3.1 通用 Agent Plugins 1.0（`agent-plugins/`）
无钩子（纯声明式），包含 `plugin.json` + `mcp.json` + `mcp-proxy.mjs` + **7 个内置技能**（`openviking-memory`、`ov-memory-troubleshoot`、`ov-experience-memory`、`openviking-skills`、`openviking-rule-search`、`ov-kanban`、`ov-resources`）。

### 3.2 统一 Hook 插件（`examples/agent-hook-plugin/`，覆盖 11 个宿主）
通过单一共享流程引擎 `lib/flow/` + 极薄声明式宿主适配器支持 **11 个主流 AI 编码工具**：`claude-code`、`codex`、`cursor`、`trae`/`trae-cn`、`antigravity`、`zcode`、`kimicode`、`codebuddy`、`qoder`、`copilot`、`mcode`。

- **`SessionStart`**：重放离线重试队列，注入 `<openviking-context>`（用户画像、记忆目录索引、`<available-skills>` 与归档概览）。
- **`UserPromptSubmit`**：每轮用户输入前自动调用 `search(mode="context")` 注入最相关记忆。
- **`PreToolUse`（URI Guard）**：拦截模型试图用本地 `Read`/`Grep`/`Bash` 访问 `viking://` 路径的行为，引导改用 OpenViking MCP 工具。
- **`PostToolUse`**：回传技能/经验使用信号。
- **`Stop` / `SubagentStop`**：按游标增量解码本轮对话并推送至 OpenViking Session（支持后台分离防宿主超时），配置服务端自动提交策略。
- **`PreCompact` / `SessionEnd`**：冲刷剩余轮次并提交会话。

### 3.3 专用宿主插件与框架集成
- **专用插件**：`openclaw-plugin`、`opencode-plugin`、`pi-coding-agent-extension`、`dsh-memory-plugin`、`magpie-memory-plugin`、`hermes-plugin`、`openwebui-plugin`（独立 FastAPI OpenAPI 工具服务器）。
- **框架适配**：`integrations/frameworks/langchain`（LangChain/LangGraph 检索器、中间件、历史、Store 与工具）和 `microsoft-agent-framework`（`OpenVikingContextProvider`）。

---

## 4. VikingBot 与 SuperAgent

- **VikingBot（`bot/vikingbot/`）**：多渠道 Python AI Agent（参考 `nanobot`），支持 Telegram / 飞书 / Discord / WhatsApp（Node 桥接）/ Slack / 钉钉 / QQ / Email / HTTP OpenAPI（`/bot/v1/chat` SSE），内置沙箱（`direct`/`srt`/`opensandbox`/`aiosandbox`）、子智能体、`croniter` 定时任务、30 分钟 `HEARTBEAT.md` 周期唤醒、**多阶段 Map/Reduce/Shuffle Agentic Compile 引擎**（驱动 `ov compile`）与 Langfuse 追踪。
- **SuperAgent（`superagent/`）**：独立 Node.js（ESM）个人 Agent IM 编排器（CLI `ovsa` + `:3737` 本地控制台），通过子进程连接器接入飞书（含会议插件）/微信/Slack/Telegram/QQ/钉钉/邮件，后端驱动本机各类编码 CLI（`claude`/`codex`/`agy`/`opencode`/`copilot` 等），将 OpenViking 作为统一大脑实现跨运行时会话接续、智能群唤醒路由与 `SOUL.md` 持久化。

---

## 5. MoonBit 复刻时的生态裁剪建议

| 分层 | 范围 | 定位与策略 |
| :--- | :--- | :--- |
| **Tier 0 — 核心上下文数据库（必做）** | `viking://` VFS + L0/L1/L2、混合检索 + Context Assembler、会话与记忆抽取、资源/技能入库 + 后台队列、隐私库、多租户鉴权与核心 `/api/v1/*` | MoonViking 的核心价值所在，用 MoonBit Native 构建高性能单二进制服务 |
| **Tier 1 — 高杠杆访问面（强建议做）** | 服务端 `/mcp`（Streamable HTTP 18 工具 + Portable Schema）+ 原生单二进制 `mv`/`ov` CLI（含 `privacy run` 与可选内置 `mcp-proxy`） | **只要兼容 `/api/v1/*` 与 `/mcp` 协议，现有 11 个 Agent 插件与第三方客户端可直接零改动复用！** |
| **Tier 2 — 可选服务端扩展（按需迭代）** | 外部 MCP Broker & Live Context、Context Gateway、本地日志回放器、Web Studio（可直接复用前端静态产物）、WebDAV、OIDC/LDAP/OAuth 2.1 | 模块化封装为 `ciallo` `CapabilityBundle`，按需启用 |
| **Tier 3 — 独立上层应用（无需重写）** | 11 宿主 Hook 插件、LangChain/MAF 适配、VikingBot、SuperAgent | 保持外部消费关系，无需移植到 MoonBit |
