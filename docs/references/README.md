# 外部白名单开源参考调研汇总（Clean-Room 架构模式对照表）

本目录沉淀了对 4 个**宽松协议（MIT / Apache-2.0）**外部参考仓库（位于主仓库外的只读兄弟目录 `../cyrene-refs/`）的洁净室架构拆解笔记。

> [!IMPORTANT]
> **合规红线**：所有笔记仅提炼公开架构模式、SQLite/FTS5 工程经验、数学打分公式、安全防呆机制与 Windows 踩坑教训；严禁逐文件跨语言翻译。所有已采纳的设计决策均已糅合进上层 [`REQUIREMENTS.md`](../REQUIREMENTS.md)、[`IMPLEMENTATION_PLAN.md`](../IMPLEMENTATION_PLAN.md) 与 [`ROADMAP.md`](../ROADMAP.md)。

## 1. 参考仓库清单与协议核验

| 本地只读路径（`../cyrene-refs/`） | 上游仓库 | 核验协议 | 拆解笔记 | 核心借鉴领域 |
| :--- | :--- | :---: | :--- | :--- |
| `../cyrene-refs/ai-memory` | `akitaonrails/ai-memory` | **MIT** | [ai-memory-notes.md](./ai-memory-notes.md) | 零模型基线、原生单二进制 Hook、CRLF/BOM 无损 Frontmatter、5s racily-clean、两轮删档熔断、Coverage-First 上下文装配、抗绕过脱敏与防记忆投毒 |
| `../cyrene-refs/qmd` | `tobi/qmd` | **MIT** | [qmd-notes.md](./qmd-notes.md) | SQLite FTS5 `MATERIALIZED` CTE 计划护栏、平方衰减断点分块器、符号对称短语解析、RRF+TopRank+位置感知精排融合、事务分批提交、Sidecar SQLite 锁与 DNS 重绑定防护 |
| `../cyrene-refs/LightRAG` | `HKUDS/LightRAG` | **MIT** | [lightrag-notes.md](./lightrag-notes.md) | `chunks` 主键与 `chunk_sha256` 缓存解耦、FTS5 级联清理陷阱、Hub 实体 IDF 抑制与多源收敛、作用域优先检索漏斗、精确渲染二分预算拟合与 `memory_lineage` 脏标记 |
| `../cyrene-refs/mcp-memory-service` | `doobidoo/mcp-memory-service` | **Apache-2.0** | [mcp-memory-service-notes.md](./mcp-memory-service-notes.md) | 有向/对称边分离、`partially_superseded_by` 局部修订、检索绝不触碰 `updated_at`、900 参数 `IN` 分片、零模型 Tier-1 Dreaming、防回声室与 Windows 守护进程生命周期 |

## 2. 跨仓库融合决策矩阵（采纳 vs. 明确剔除）

| 维度 | Cyrene Personal Edition 融合采纳方案 | 明确剔除的重型/过时设计 |
| :--- | :--- | :--- |
| **真相源与磁盘布局** | 人类可读的真实 `.md` 目录（`~/.mem/memories/` + `mem mount` 原地挂载），SQLite WAL 为 100% 可重建派生索引（融合 `ai-memory` + `qmd`） | 剔除 `ai-memory` 的 UUID 磁盘目录布局；剔除 `LightRAG` 的多后端分散 KV/Graph/VDB 存储 |
| **文件同步与防误删** | 启动前采样 `(mtime_ns, byte_size)` + 2–5s racily-clean 哨兵 + `ROOT_MISSING` 检查 + 两轮缺失与 `> max(3, 50%)` 熔断 + 500 文件/250ms 事务批提交（绝不跨 `await` 持写锁） | 剔除对单次 `stat` 失败或目录未挂载直接级联清库的危险做法 |
| **Markdown 解析与切块** | UTF-8 BOM & CRLF 严格 YAML 1.2 Frontmatter + 代码块屏蔽双链提取 + 平方衰减断点分块（900 tokens / 15% 重叠，严禁切开代码围栏）+ `@@ -start,count @@` 锚定片段 | 剔除纯固定字符滑窗切块与强制 LLM 摘要切块 |
| **FTS5 与混合检索** | `MATERIALIZED` CTE 护栏 + 4 KiB 限长/冒号转义/符号对称短语/停用词 `OR` 兜底 + `bm25` 单调映射 `|s|/(1+|s|)` + 加权 RRF (`k=60`, 主查询 `2.0x`, TopRank `+0.05/+0.02`, 共识 `+0.012`) + 位置感知 Rerank 融合 (`0.75/0.60/0.40`) | 剔除在线热路径强制 LLM 查询扩展（由宿主 Agent `queries[]` 替代）；剔除 3 套独立实体/关系/分块向量库 |
| **1-Hop 关联图与血缘** | 有向边 (`supersedes`/`fixes`/`wikilink`/`partially_superseded_by`) 与对称边 (`contradicts`/`relates_to`) 分离；Hub 实体 IDF 抑制 + 单点封顶 (`K=32`/`MAX_RELATED=5`) + 多源收敛加分 + 严格可见性对齐；`chunks_fts` 触发器防幽灵残留；`memory_lineage` 同事务标记 `stale`/`needs_rebuild` | 剔除 Leiden/Louvain 全图社区聚类与外部图数据库（Neo4j/FalkorDB） |
| **上下文预算组装** | Coverage-First 多遍分配 + 整块原子降级（`L2 → L1 → L0 → 省略指针`）+ 超长条目防阻塞回填 + 有界标题面包屑（`H1 > … > H_leaf`）+ 精确渲染验证与单请求 `token_memo` + `SessionRecallLedger` 跨轮折叠 | 剔除粗暴中段截断与忽略包装/引用开销的估算 |
| **安全与防投毒** | 类型级 `Sanitized[T]` 脱敏边界 + 零宽/JSON 转义影子视图 + ANSI/Bidi 清除 + 残缺 PEM/PGP 检测；服务端强制打标 `origin`/`trust_class` + `untrusted-data` 围栏 + `Origin:` 伪造行中和；HTTP Loopback DNS 重绑定拦截 | 剔除按租户 HKDF 信封加密、多租户 RBAC/OIDC、以及会误杀 Git SHA 的盲目高熵 Hex 替换 |
| **Windows 守护与 Hook** | `adapter-native` `127.0.0.1:0` + `on_listen` 写 `daemon.json` + Sidecar SQLite `BEGIN EXCLUSIVE` 单实例锁 + C `native-stub` (`CREATE_NO_WINDOW`) 后台拉起 + 认证 `/shutdown` 优雅停机 + 原生单二进制 `mem hook`（零 `.sh`/`.ps1`，严格 `exit 0` Fail-Open） | 剔除 POSIX `ps`/PID 探测、`SIGTERM` 强依赖与脆弱的多宿主 Shell/PowerShell 胶水脚本 |
