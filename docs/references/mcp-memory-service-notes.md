# 设计参考笔记：`doobidoo/mcp-memory-service`（Apache-2.0）

> **来源**：`../cyrene-refs/mcp-memory-service`（Apache-2.0 License）。本笔记提炼其在双时间线关系图、衰减/质量打分、零模型 Dreaming、防提示词注入与 Windows 守护进程上的实战模式。

## 1. 存储层与有向/对称知识图谱不变量

- **严格区分有向边与对称边**：
  - **有向边（单向存储 `A → B`）**：`supersedes`、`fixes`、`wikilink`、`partially_superseded_by`（反转 `fixes` 或 `supersedes` 会制造错误事实）。
  - **对称边（双向查询或双写）**：`contradicts`、`relates_to`。
  - 实体归属（`entity_mentions`）与语义关系边（`edges`）分表存放，防止高密度实体共现淹没强语义边。
- **全量取代 vs. 局部修订（`partially_superseded_by`）**：
  - 除了整篇软失效（`files.superseded_at` + `superseded_by`），支持 `edges(rel_type='partially_superseded_by')` 附带简短说明，允许 Agent 修正长文档中的单条过时结论而无需废弃整篇笔记，并在检索结果中附加内联提示。
- **SQLite 工程防呆**：
  - **900 参数 `IN (...)` 分片**：任何批量 `WHERE uri IN (...)` / `chunk_sha256 IN (...)` 查询按 `<= 500–900` 参数分批，避免触碰 `SQLITE_MAX_VARIABLE_NUMBER` 上限崩溃。
  - **严格读策略（`strict_reads`）**：对账与删档维护前开启严格读模式，数据库 I/O 异常必须向上抛出并中止操作，绝不静默返回空列表 `[]` 触发误删。
  - **快速健康检查与自愈**：启动及 `mem doctor` 执行 `PRAGMA integrity_check`（~3–5ms），若发现 WAL 轻度异常先执行 `PRAGMA wal_checkpoint(TRUNCATE)` 复检，极端损坏时可从真实 Markdown 目录 100% 重建。
- **多语言实体规范化**：`entity_norm` 不可简单剔除非 ASCII 字符，须统一 NFKC/NFKD + 小写折叠并保留 CJK 与代码符号（如 `core/async`、`ciallo-mcp`、`异步防火墙`）。

## 2. 检索融合、衰减公式与 1-Hop 防噪护栏

- **绝不在检索读取时修改 `updated_at`（核心避坑）**：增加 `active_count` 或记录 `last_recalled_at` 时严禁推进 `updated_at` 或文件 `mtime`，否则会重置文件年龄导致半衰期衰减失效并引发文件对账抖动。
- **RRF 共识加分校准**：当一条结果同时命中 BM25 与向量两路时给予共识奖励；须按 RRF 量级（$1/60 \approx 0.0167$）校准为 `+0.010 ~ +0.015`，确保共识用于打破平局而不压倒精确词法 Top-1。
- **1-Hop 扩散护栏**：
  - 显式关系边（`supersedes`/`fixes`/`contradicts`/`wikilink`）严格优先于共享 `entity_mentions`；
  - 单种子硬上限：`MAX_CANDIDATES_PER_HIT = 50`、`MAX_RELATED_PER_HIT = 5`；
  - 严格可见性对齐：每跳邻居必须通过与主检索相同的 `scope`、`superseded` 过滤条件。
- **可选 Reranker / Embedding 失败熔断与哨兵检测**：
  - 除短超时（`1,500ms`）外，叠加熔断器与每窗口仅打一次降级告警，避免离线 Ollama 反复拖慢每次查询；
  - 检测外部 Rerank 返回值是否全为退化常值哨兵（如全 `0.5`），若是则整阶段 Fail-Open 保留 RRF 排序。
- **两段式语义去重提示（Milestone 2）**：启用向量后，`mem_remember` 若发现余弦相似度 `>= 0.96` 提示重复；在 `[0.85, 0.96)` 且未传 `supersedes` 时返回非阻塞相似 URI 提示，由宿主 Agent 决定改用 `mem_patch` 或传入 `supersedes`。

## 3. 两级 Dreaming（零模型 Tier-1 + 可选 Chat API Tier-2）

- **Tier-1（零 LLM，开箱可用）**：重算情景热力与过期报告；基于共享实体与可选向量 `[0.35, 0.70]` 甜点相似度带 + 跨文本共享领域词护栏，发现遗漏的 `[[Wikilink]]`/`relates_to` 候选与疑似重复项；清理失效 `memory_lineage` 派生项。
- **Tier-2（可选 Chat API）**：对积压的 `events/YYYY-MM.md` 做原子卡片归纳并写入 `memory_lineage`。
- **防回声室与安全默认**：
  - 排除自身生成的派生汇总与运行日志作为下一轮整理输入；
  - 冲突时间先后严格依据 Frontmatter `valid_from`（陈述时间）而非文件写入时间；
  - `mem dream` 默认 `--dry-run`（展示至多 100 项明细 + 总数），`--apply` 全部经由 50 步 `Undo Journal` 落盘，可一键 `mem undo`。

## 4. MCP 安全防呆、高质量 `SKILL.md` 与 Windows 细节

- **防提示词注入（Origin 不可伪造 + 伪造行中和）**：
  - 服务端强制标记 `origin`（`agent_remember` | `resource_mount` | `web_import` | `dream_derived`）；
  - 对外部网页/挂载资源正文中的 `Origin:` / `**Origin:**` 等类似元数据行添加 `| ` 前缀中和，防止外部文档伪造高信任头；
  - 只读工具排序严格位于写/回滚工具之前；严格遵守 JSON-RPC 2.0 `exclude_none` 帧格式，并容忍客户端发送的未知 `notifications/cancelled` 通知（如 LM Studio）。
- **高质量原子记忆写入规范（融入 Cyrene `<400`-token `SKILL.md`）**：
  1. 首句直给结论 + 精确路径/符号/Issue 标识；
  2. 单条原子记忆控制紧凑（建议 `<= 1,500` 字符，避免超长被 Embedding 模型截断）；
  3. 仅用绝对日期 `YYYY-MM-DD`，禁用「今天/昨天/这个 PR」；
  4. 重复具体名词少用代词，确保单分块独立召回时语义自洽；
  5. 写前先检，推翻旧结论必传 `supersedes`。
- **Windows 守护进程与 Hook 实战要点**：
  - Windows 后台拉起必须使用 `CREATE_NO_WINDOW (0x08000000)` + `stdin = NUL`，且父进程拉起后立即关闭日志文件句柄（否则阻挡日志轮转）；
  - 任何 Hook 严格 **exit 0 Fail-Open**（永不阻塞 IDE 会话启动）；
  - 解析 Claude Code JSONL 对话日志时，容忍畸形行，且须将**最后一条助手消息**与**其紧邻前一条非 tool_result 用户消息**配对（不可独立倒序扫描两次导致错配）。
