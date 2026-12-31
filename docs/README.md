# `herta-ai/cyrene` 文档索引（Cyrene Personal Edition）

本目录是 **`herta-ai/cyrene`（昔涟 · 如我所书 *As I've Written*）** 个人本地单二进制版（`mem.exe` / `mem`）的完整规格、技术架构、实盘核验、路线图与参考调研文档总集。

---

## 一、推荐阅读顺序

| 序号 | 文档 | 定位与核心内容 |
| :---: | :--- | :--- |
| 1 | [REQUIREMENTS.md](./REQUIREMENTS.md) | **产品与系统需求规格说明书**：个人单 `.exe` 边界、零模型基线、三层记忆、双时间线软失效、7 工具 MCP、防投毒与性能指标 |
| 2 | [IMPLEMENTATION_PLAN.md](./IMPLEMENTATION_PLAN.md) | **技术架构与底层代码实施计划**：8 包 + `cmd/mem` 拓扑、10 表 SQLite WAL+FTS5 Schema（含级联触发器）、七大底层核心机制规约、`config.toml` 规范 |
| 3 | [ROADMAP.md](./ROADMAP.md) | **分阶段路线图与执行手册**：`unmbt/ciallo` Pre-1/Pre-2 前置补丁、Milestone 0–3 交付清单与验收标准（DoD）、架构升维触发器 |
| 4 | [INFRASTRUCTURE_AUDIT.md](./INFRASTRUCTURE_AUDIT.md) | **基础设施实盘核验与生态审计**：`unmbt/ciallo@0.5.0` / `cac@0.1.2` / `clack@0.4.1` 源码实测 API 与避坑清单 + `mooncakes.io` 零冲突依赖表 |
| 5 | [references/README.md](./references/README.md) | **外部白名单参考汇总（MIT / Apache-2.0）**：`ai-memory`、`qmd`、`LightRAG`、`mcp-memory-service` 的洁净室模式拆解与融合决策矩阵 |

---

## 二、核心设计定稿速览

1. **产品与形态**：单可执行文件 `mem.exe`（`<= 15 MB`），Windows 一等公民，无 Python/Node/Docker 依赖；开箱零模型即具备中英分词 + FTS5/BM25 + 确定性 L0/L1 + 1-Hop 关联图检索，按需开启 Ollama 向量 / Rerank / Chat API 且 100% Fail-Open 降级。
2. **真相源与存储**：本地真实人类可读 Markdown 目录为唯一真相源（支持 `mem mount` 原地双向挂载）；单文件 SQLite WAL（`unmbt/ciallo-driver-sqlite@0.5.0`，SQLite `3.45.1` 已内置 FTS5 + JSON1）为 100% 可重建派生索引。
3. **精简工作区**：8 个高内聚库包（`mem-core`、`mem-redact`、`mem-vfs`、`mem-parse`、`mem-store`、`mem-ai`、`mem-engine`、`mem-mcp`）+ 1 个统一入口（`cmd/mem`），严守 `moonbitlang/core/async` 依赖防火墙与新版 `moon.work`/`moon.mod`/`moon.pkg` DSL。
4. **合规开发边界**：遵循 [`AGENTS.md`](../AGENTS.md) 分级白名单制度——严禁接触任何 AGPL-3.0 源码，仅允许只读借鉴 `../cyrene-refs/` 中的 MIT/Apache-2.0 架构模式与本组织基础设施，所有代码以地道 MoonBit 原生风格独立编写。
