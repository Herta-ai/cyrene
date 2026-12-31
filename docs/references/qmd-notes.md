# 设计参考笔记：`tobi/qmd`（MIT）

> **来源**：`../cyrene-refs/qmd`（MIT License，v2.9.0）。本笔记仅提炼 Clean-Room 架构模式、SQLite/FTS5 调优公式与 Windows 避坑经验，不涉及任何源码拷贝。

## 1. 本地挂载、增量同步与 SQLite WAL 工程化

- **内容寻址存储（CAS）+ 6 字符短 `#docid`**：正文内容按 SHA-256 去重，文件路径/挂载与内容解耦；每个文档拥有 `#<sha[0..6]>` 短标识，方便 Agent 在 `read` 时零拼写错误引用。
- **安全对账与事务批处理**：
  - 2s **racily-clean 哨兵**（`mtime` 距今 `< 2000ms` 记为 `-1`，下轮强制复核）；
  - **`ROOT_MISSING` 保护**：挂载根目录不存在时直接中止对账，严禁将空列表误判为全量删除；
  - 单文件 `10 MiB` 上限与纯空白文件过滤；
  - **有界写事务批（`scanWriteBatch`）**：每 **500 文件或 250 ms** 提交一次 SQLite 事务，且**严禁跨越 `await` / `@async.pause()` 持有未提交写事务**，避免饥饿读请求与 WAL 锁死。
- **SQLite WAL 细节加固**：
  - 冷启动执行 `PRAGMA journal_mode = WAL` 需做有界重试（模式切换绕过 `busy_timeout`）；
  - Schema 迁移用 `PRAGMA user_version` + 双重检查 `BEGIN IMMEDIATE`；
  - 定期维护 `cleanup` 必须执行 `INSERT INTO <fts_table>(<fts_table>) VALUES('optimize')`（单纯 `VACUUM` 不会整理 FTS5 删除空洞！）再执行 `VACUUM`。

## 2. 评分断点 + 平方距离衰减 Markdown 分块器

QMD 的分块器在无模型条件下即可产高质量语义分块，非常契合 `mem-parse`：

- **默认窗口**：目标 `900 tokens`（字符近似 `3600`），重叠 `15%`（`135 tokens` / `540 chars`），向后回看搜索窗口 `200 tokens`（`800 chars`）。
- **断点权重阶梯**（同位置取最高分）：
  `H1 = 100` | `H2 = 90` | `H3 = 80` | `CodeFence (\n\`\`\`) = 80` | `H4 = 70` | `H5 = 60` | `HR = 60` | `H6 = 50` | `空行 = 20` | `列表项 = 5` | `换行 = 1`。
- **代码围栏保护**：先配对扫描所有 ` ``` ` 围栏区间，**跳过围栏内部的任何候选断点**，杜绝把代码块从中间腰斩。
- **平方距离衰减公式**：对距目标切点向后距离为 $d \in [0, W]$ 的断点：
  $$\text{score}_{\text{final}} = \text{score}_{\text{base}} \times \left(1 - 0.7 \times \left(\frac{d}{W}\right)^2\right)$$
  衰减前缓后陡（50% 处仍保留 `0.825` 倍，边缘保留 `0.30` 倍），确保稍靠前的标题稳赢目标位旁的普通换行。
- **Diff 风格锚定片段**：对命中分块周边计算 1-based 行号，输出 `@@ -<start>,<count> @@ (<before> before, <after> after)` 定位头；若语义命中在 `chunkPos > 0` 但词法得分为 0，仍严格锚定在该分块位置而非回退文件头。

## 3. FTS5 性能护栏与混合检索精排公式

- **SQLite FTS5 查询计划器护栏（核心避坑！）**：
  - 无作用域过滤：`WITH fts_matches AS (SELECT rowid, bm25(chunks_fts, ...) AS s FROM chunks_fts WHERE chunks_fts MATCH ? ORDER BY s ASC LIMIT ?)`
  - 有挂载/分类过滤：**必须使用 `WITH fts_matches AS MATERIALIZED (...)` 且不在 CTE 内提前 `LIMIT`**。不加 CTE 会导致 SQLite 退化为全表扫描（`8ms → 17s`）；在作用域过滤前加 `LIMIT` 则会丢掉域内真实命中。
- **符号对称复合词解析**：将含连字符/点号/斜杠的复合词（如 `PIO-1384`、`1.0.21`、`src/lib/i18n.ts`、`multi-agent`）按 `unicode61` 分词对称性转为 FTS5 紧邻短语 `"pio 1384"`，避免删除标点导致 `1.0.21` 误拼为 `1021`。
- **BM25 列权与单调归一化**：推荐列权 `path = 1.5, heading/title = 4.0, body = 1.0`；SQLite `bm25()` 为负值（越负越好），通过 query 无关的单调函数映射到 $[0, 1)$：
  $$s_{\text{BM25}} = \frac{|\text{bm25}|}{1 + |\text{bm25}|}$$
- **强信号短路**：当无歧义 `intent` 且 BM25 Top-1 $\ge 0.85$ 且与 Top-2 差值 $\ge 0.15$ 时，可直接跳过昂贵的额外扩展步骤。
- **加权 RRF + Top-Rank 奖励 + 位置感知 Rerank 融合**：
  - RRF 常数 $k = 60$，主查询列表权重 `2.0`，扩展/副查询权重 `1.0`；
  - Top-Rank 一次性加分：任意路排第 `#1` 加 `+0.05`，排 `#2–#3` 加 `+0.02`；
  - 候选池截断至 **Top-40** 后，**只挑每个候选文档的最佳单分块**送入可选 Rerank API（严禁传全文！）；
  - 位置感知融合（$r \in \{1..40\}$ 为 RRF 排名）：
    $$s_{\text{final}} = w(r) \cdot \frac{1}{r} + (1 - w(r)) \cdot s_{\text{rerank}}, \quad w(r) = \begin{cases} 0.75 & r \in [1, 3] \\ 0.60 & r \in [4, 10] \\ 0.40 & r \ge 11 \end{cases}$$
    既保护高共识精确命中不被 Reranker 幻觉拉下马，又允许 Reranker 把深层语义命中捞到前列。

## 4. 向量指纹、缓存与 HTTP/Windows 安全教训

- **完整空间指纹（排除密钥）**：`model_fingerprint` 哈希 `(base_url, model, dim, prompt_format, chunk_params, quant)`，**显式排除 API Key**（轮换密钥不废除向量），并拒绝在单次检索中混算两个不同指纹的向量空间。
- **HTTP DNS 重绑定防护**：本地 HTTP `/mcp` 与 REST 端点在路由前校验 `Origin`（仅允许 loopback `localhost`/`127.0.0.1`/`[::1]`，**绝不将 `0.0.0.0` 视为 loopback**）与 `Host`，拦截浏览器跨站 DNS 重绑定攻击（`ciallo-mcp/http` 已内置类似校验）。
- **QMD 的 Windows 踩坑（Cyrene 直接规避）**：
  1. QMD 通过 `/proc/<pid>/cmdline` 与 `ps` 检测守护进程存活，在原生 Windows 上直接失效；Cyrene 改用 **Sidecar SQLite `BEGIN EXCLUSIVE` 锁 + 携带 Bearer Token 的 `GET /healthz` 探活**，跨平台 100% 一致且崩溃由 OS 自动释放锁。
  2. Windows 无优雅 `SIGTERM`；Cyrene 守护进程提供认证回环 `POST /shutdown` 端点执行 5s 优雅排空与 WAL Checkpoint。
  3. 路径统一正斜杠规范化，但不做数据库层面的隐式大小写折叠，避免冲突。
