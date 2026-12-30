# 04. HTTP 服务端、REST API 全景、多租户鉴权、Gateway 与运维部署

本文档梳理 OpenViking 的 HTTP 服务端实现、完整 API 表面、多租户认证与隔离机制、Context API Gateway、多语言 SDK、可观测性体系以及 Web Studio 与部署方案。

---

## 1. HTTP 服务端架构与响应规范

核心源码：`server/app.py`、`server/bootstrap.py`、`server/runtime.py`、`server/models.py`。

- **运行框架**：FastAPI + Starlette + Uvicorn，默认监听 `1933` 端口；支持 `--workers` 多进程、`--roles (api,queue_worker,scheduler)` 角色拆分、`--with-bot` 托管拉起 `vikingbot` 子进程、单 Worker 下 `POST /api/v1/admin/restart` 通过 `os.execv` 原地热重启。
- **7 层中间件链（外 → 内）**：`CORSMiddleware` → `RequestIdMiddleware` → `ExceptionMiddleware`（统一错误映射）→ `RequestTimingMiddleware` → `ProfileMiddleware` → `HTTPObservabilityMiddleware`（指标 + OTel Span + 分片并发计数）→ 可选 `dump_http_body`。
- **统一响应信封**：
  ```json
  {
    "status": "ok | error",
    "result": {},
    "error": { "code": "NOT_FOUND", "message": "...", "details": {} },
    "telemetry": { "id": "...", "summary": {} },
    "profile": []
  }
  ```
  `ListingResponse` 附带 `has_more`；`ReadResponse` 附带 `meta.timestamp_version`（乐观锁版本）。共定义 **37 个标准错误码** 精确映射 HTTP 400/401/403/404/409/410/412/429/500/501/503/504。

---

## 2. 完整 REST & 协议端点全景

| 分组 | 前缀 / 路径 | 核心接口 |
| :--- | :--- | :--- |
| **系统与健康** | `/health`, `/ready`, `/metrics`, `/api/v1/system/*`, `/api/v1/debug/*` | 探活（可回显当前鉴权身份）、K8s 就绪检查、Prometheus 指标、系统状态/等待队列/一致性校验、底层向量表 scroll/count |
| **文件系统** | `/api/v1/fs/*` | `ls`、`tree`、`stat`、`attrs`、`attrs/set_tags`、`attrs/metadata`、`mkdir`、`DELETE /fs`、`cp`、`mv` |
| **内容读写** | `/api/v1/content/*` | `read`（支持 Live Context 执行）、`abstract`(L0)、`overview`(L1)、`download`（支持单次签名 `?token=`）、`write`、`batch-write`、`set_tags`、`batch_set_tags`、`reindex` |
| **WebDAV** | `/webdav/resources/{path}` | `OPTIONS`、`PROPFIND`、`GET`/`HEAD`、`PUT`、`DELETE`、`MKCOL`、`MOVE` |
| **检索与规则** | `/api/v1/search/*`, `/api/v1/rules/*` | `find`、`search`（`list`/`context`）、`grep`、`glob`、`rules/search` |
| **资源与技能** | `/api/v1/resources*`, `/api/v1/skills*`, `/api/v1/openviking-assets/*` | 资源入库、`temp_upload`（Multipart 或签名 Token 自动入库）、资源 scoped `cp/mv/delete`、技能 CRUD/语义检索/校验/审计、资产解析与预检 |
| **会话与演化** | `/api/v1/sessions/*`, `/api/v1/stats/*`, `/api/v1/agent-evolution/*` | 会话 CRUD、配置更新、单条/批量写入消息、`commit`、`context`、`history`、归档查询与重试、外置 `tool-results` 查询/搜索、会话统计、经验轨迹与结果分布 |
| **快照与 ACL** | `/api/v1/snapshot/*`, `/api/v1/acl*` | Git 快照 `commit/log/versions/restore/show/diff/diff-paths/ignore`；ACL 查询/设置/删除/授权/撤销 |
| **Watch & Compile** | `/api/v1/watches/*`, `/api/v1/compile/*` | Watch 任务 CRUD/启停/触发；Compile 配置、触发、运行记录与输出产物、向量编译 |
| **外部 MCP 注册** | `/api/v1/mcps/*` | 外部 MCP 服务注册/同步/校验/状态、`find`/`invoke`、Live Context `mount`/`unmount`/`mounts` |
| **打包与备份** | `/api/v1/pack/*`, `/api/v1/admin/full-backup*` | `.ovpack` 导出/导入/备份/恢复、流式分卷下载（`StreamingResponse`）、ROOT 全库备份与恢复 |
| **任务与控制台** | `/api/v1/tasks/*`, `/api/v1/observer/*`, `/api/v1/console/*` | 任务发射/汇总/列表/取消；7 个子系统实时 Observer（table/json）；Admin 控制台 BFF（仪表盘/Token/提交热力/审计） |
| **隐私与用户配置** | `/api/v1/privacy-configs/*`, `/api/v1/user-settings/*` | 隐私凭据 CRUD/树/版本激活/`scan`/`seal`/`resolve`、用户默认保存位置 |
| **多租户管理** | `/api/v1/admin/*` | 账户/用户/用户组/角色/Key 轮换/文件冻结/记忆模板 CRUD、集群与账户动态配置、模型连通测试、`metric-inventory` 流式导出、迁移与热重启 |
| **MCP & OAuth 2.1** | `/mcp`, `/.well-known/*`, `/authorize`, `/token`, `/register`, `/revoke` | **Streamable HTTP `/mcp`（18 工具）** + RFC 9728 / OAuth 2.1 动态客户端注册与授权同意页 |
| **Bot / Gateway / UI** | `/bot/v1/*`, `/context/*`, `/studio/*` | VikingBot 聊天（含 **SSE `/bot/v1/chat/stream`**）与中断/引导、内嵌 Context Gateway、Web Studio SPA |

---

## 3. 鉴权体系、RBAC 与双层多租户隔离

核心源码：`server/auth/`、`server/identity.py`、`storage/viking_fs/_access.py`、`storage/viking_vector_index_backend.py`。

### 3.1 五种可插拔鉴权插件
1. **`dev`**：无鉴权，恒为 `Role.ROOT`，**强校验仅限本机回环访问**（`127.0.0.1`/`localhost`/`::1`）。
2. **`api_key`**：支持 `X-API-Key` 或 `Authorization: Bearer`。
   - **Root Key 仅限控制面**：显式拦截 ROOT 访问租户数据面接口（仅放行 `/admin`、`/observer`、`/console`、`/tasks` 等）。
   - **用户 Key 格式**：`<b64url(account_id)>.<b64url(user_id)>.<b64url(secret)>`，自动剥离客户端伪造的 `X-OpenViking-Account`/`X-OpenViking-User`。
   - **OAuth 2.1 Bearer Token**：校验 `OAuthStore` 并比对授权用户当前 API Key 指纹（轮换 Key 即刻吊销已发 OAuth Token）。
3. **`trusted`**：上游可信网关模式（验证 `root_api_key` + 信任 `X-OpenViking-Account/User/Role/Groups`），支持异步批量自动注册新身份。
4. **`oidc`**：OIDC Discovery + JWKS（仅允许非对称算法 `RS*/PS*/ES*/EdDSA`，拒绝 `HS*`），支持声明映射。
5. **`ldap`**：LDAPv3（AD/OpenLDAP，含 RFC 4514 DN 转义）。
- **单次签名上传/下载 Token**：允许 MCP 工具签发短时、绑定身份/角色/Peer/目标 URI 的 `?token=` 链接用于二进制文件上下传。

### 3.2 身份模型与隔离防线
- **身份上下文**：`RequestContext(user=(account_id, user_id), role, group_ids, actor_peer_id, from_oauth, data_access)`。请求头使用 `X-OpenViking-Actor-Peer` 筛选对等体视图（当前代码已不存在 `X-OpenViking-Agent`）。
- **角色模型**：内置 `ROOT`、`ADMIN`、`USER`、`GLOBAL`（正交于 ADMIN/USER，受 `DataAccessScope` + `GLOBAL_POLICY.md` 约束且防止部分拒绝子树泄露 L1 概览）。支持身份删除围栏（删除中返回 `412 FAILED_PRECONDITION`）。
- **账户存储**：支持 `file`/`sqlite`/`mysql`/`redis_mysql`/`postgres`/`redis_postgres`/`http`，可选 Argon2id 哈希或 AES-GCM 加密。
- **双层强隔离**：
  - **FS 层**：`viking://{path}` 物理映射为 `/local/{account_id}/{path}`，受保护容器根目录禁止非 ROOT 整树删除/移动，辅以基于服务端解析 `group_ids` 的目录级 ACL。
  - **VectorDB 层**：`_SingleAccountBackend` 写时强制打标 `account_id`，查时自动注入 `Eq("account_id", bound_account_id)` 并做读后纵深过滤。

---

## 4. Context API Gateway 与多语言 SDK

### 4.1 `openviking_gateway/`（LLM 上下文代理网关）
并非简单 HTTP 反代，而是面向大模型调用的 **有状态上下文与记忆中间层**：
- **支持协议**：Anthropic Messages（`/v1/messages`）、OpenAI Chat Completions（`/v1/chat/completions`）、OpenAI Responses（`/v1/responses`）及 `/api/v3/*`。
- **六大核心能力**：
  1. 请求前自动召回 OpenViking 记忆/知识并注入带溯源的上下文块；
  2. 不可变会话重放与上下文 Token 窗口压缩（`compaction.py`）；
  3. **隐藏 MCP 工具循环（`tool_loop.py`）**：服务端透明向上游 LLM 暴露 OpenViking MCP 工具并在网关内执行多轮调用；
  4. **隐私封存/解封（`sealing.py`）**：发往外部大模型前封存敏感词，流式响应返回时无缝还原；
  5. 异步对话捕获与超期自动 Commit；
  6. SSRF 出口防护（拒私有地址）、上游熔断、过载限流、费用估算与 `ovgw_*` 不可变网关密钥管理。
- **部署与存储**：可内嵌挂载在主服务 `/context`，也可独立运行于 `:1935`；单机用 SQLite，多副本水平扩展用 **Redis + 12 个原子 Lua 脚本**。

### 4.2 多语言 SDK（全面 HTTP 化）
代码库已移除嵌入式 `LocalClient`，所有客户端统一通过 HTTP 与服务端通信：
- **Python SDK**（`sdk/python/openviking_sdk`，Apache-2.0，`httpx`）：`AsyncHTTPClient`、`SyncHTTPClient`、`ContextArranger`、`use_actor_peer`。
- **TypeScript SDK**（`sdk/typescript/`，`@openviking/sdk`，Apache-2.0）：`OpenVikingClient`（ESM/CJS）。
- **Go SDK**（`sdk/go/`，Go 1.22，Apache-2.0）：不可变请求作用域 `Client.WithOptions(...)`，覆盖全部 16 个业务域。

---

## 5. 可观测性、Web Studio 与部署拓扑

- **可观测性**（`metrics/`、`observability/`、`telemetry/`、`usage_reporter/`）：
  - **Metrics**：基于 OTel SDK 的 15+ 采集器（HTTP/Queue/Task/RAGFS/VikingDB/ModelUsage/PathLock/Retrieval/Session 等），导出到 `GET /metrics`（Prometheus）或 OTLP gRPC/HTTP，支持基数受控的账户维度标签。
  - **Usage/Audit 异步投影**（`usage_audit/`）：将 VLM/Embedding/Rerank/HTTP 事件异步物化到 SQLite 或 PostgreSQL，驱动 `/api/v1/console/*` 分析面板。
  - **外部事件上报**：Kafka（SASL/TLS）与 JSONL 文件；**分布式追踪**：W3C `traceparent` + OTLP / 本地 `traces.jsonl`；**Inline Telemetry**：单次 API 请求传入 `telemetry: true` 即可在 JSON 响应中返回详细耗时与模型消耗摘要。
- **Web Studio**（`web-studio/` + `frontend/`）：React 19 + Vite 7 + TanStack Router/Query + Arco Design + CodeMirror 6 + xyflow，打包内嵌于 `/studio/`，提供文件与记忆工作台、检索实验室、可视化 Context Arranger、Agent 经验演化视图、VikingBot 对话、多租户与 Gateway 管理后台。
- **部署形态**：
  1. 单机独立进程（`openviking-server`，支持 `--with-bot` 与内嵌 Gateway）；
  2. Docker 4 阶段构建 + `docker-compose.yml` + `Caddyfile`（SSE `flush_interval -1` 与 HTTPS）；
  3. Kubernetes Helm Charts（`deploy/helm/openviking` 单副本 `Recreate` 保护 PVC；`deploy/helm/openviking-gateway` 支持 Redis 多副本 `RollingUpdate` + PDB）；
  4. 多实例分布式云架构（`--roles api/queue_worker/scheduler` 拆分 + 远端 VikingDB/pgvector + 共享 PG/MySQL/Redis + Kafka/OTLP）。
