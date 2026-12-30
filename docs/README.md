# `herta-ai/cyrene` 架构调研、选型与实施文档索引

本目录汇总了启动 **`herta-ai/cyrene`（昔涟 · 如我所书）** 前的全部前期范式调研、`unmbt/ciallo` 适配评估、`mooncakes.io` 基础库全量盘点以及洁净室实施路线图。

---

## 一、文档总览

| 编号 | 文档 | 核心内容 |
| :---: | :--- | :--- |
| 01 | [01-architecture-and-storage.md](./01-architecture-and-storage.md) | 行业参考架构拆解：多语言边界、URI 命名空间与 L0/L1/L2 侧车刷新策略、嵌入式 VFS/PathLock/QueueFS、Flat+Int8+CRoaring+DirIndex 本地向量引擎 |
| 02 | [02-retrieval-parsing-and-models.md](./02-retrieval-parsing-and-models.md) | 检索引擎（`find`/`search`/单次请求 `ContextAssembler`）、两层文档解析与自底向上语义 DAG、Watch 订阅、模型层与外部 Connector 委托模式 |
| 03 | [03-sessions-memory-privacy-and-services.md](./03-sessions-memory-privacy-and-services.md) | 会话两阶段提交与 Working Memory、9 大记忆类型与 ReAct+PatchMerge 抽取循环、Agent 自演化、Privacy Vault 与信封加密、任务追踪与分片定时调度 |
| 04 | [04-server-api-auth-gateway-and-ops.md](./04-server-api-auth-gateway-and-ops.md) | HTTP 服务端架构、REST API 全景、5 种鉴权与双层多租户隔离、Context Gateway、多语言 SDK、可观测性、Web Studio 与部署拓扑 |
| 05 | [05-cli-mcp-plugins-and-ecosystem.md](./05-cli-mcp-plugins-and-ecosystem.md) | CLI 生态、Streamable HTTP `/mcp` 与 Stdio 代理、外部 MCP Broker 与 Live Context、多宿主 Hook 插件体系、生态分层裁剪建议 |
| 06 | [06-ciallo-feasibility-and-gap-analysis.md](./06-ciallo-feasibility-and-gap-analysis.md) | **`unmbt/ciallo` 适配评估**：36 模块能力复盘、逐项映射矩阵、5 大架构约束与三层能力缺口清单 |
| 07 | [07-mooncakes-ecosystem-audit.md](./07-mooncakes-ecosystem-audit.md) | **`mooncakes.io` 全量实盘调研**（4,854 活跃模块）：`core/async` vs `moonbitlang/async` 兼容性红线、零依赖现成基础库清单与避坑指南 |
| 08 | [08-implementation-roadmap.md](./08-implementation-roadmap.md) | **`herta-ai/cyrene` 实施蓝图**：Clean-Room 模块拓扑、`mem://` 独立契约、`ciallo` 前置增强、Phase 0–3 实施路线图、风险预案与开放议题 |

---

## 二、核心结论速览

1. **命名与定位**：主仓库/品牌 **`herta-ai/cyrene`**（昔涟 · 如我所书 *As I've Written*），高频 URI 协议 **`mem://`**，客户端 CLI **`mem`**（迷迷）。
2. **严格洁净室（Strict Clean-Room）**：01–05 号文档完成了前期范式与功能边界的抽象提炼；本仓库内不含任何第三方参考源码，进入编码阶段后严禁读取外部参考实现。
3. **极高基础设施复用率**：`unmbt/ciallo`（Native / `core/async`）覆盖约 65%–70% 的 Web/MCP/数据/治理基础设施；`mooncakes.io` 零依赖/纯同步生态已覆盖向量检索、Roaring Bitmap、PDF/Office/HTML/Markdown 解析、YAML、Jinja、ZIP、JSON 修复与 Aho-Corasick。真正需要自建的基础组件收敛为 **基于 `ciallo` 的统一 AI 协议客户端** 与 **多租户路径感知向量过滤层**。
