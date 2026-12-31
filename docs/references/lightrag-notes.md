# 设计参考笔记：`HKUDS/LightRAG`（MIT）

> **来源**：`../cyrene-refs/LightRAG`（MIT License）。聚焦可轻量落地到 Cyrene Personal Edition（零模型默认 + SQLite WAL + 1-Hop 图扩散 + 可选 Milestone 3 `mem dream`）的工程不变量与避坑经验，主动剔除重型社区聚类与多后端分布式锁复杂度。

## 1. 增量分块、血缘与防幽灵残留核心不变量

1. **分块主键与内容哈希严格分离（核心避坑）**：
   - LightRAG 早期直接以内容哈希 `chunk-<md5>` 作为分块主键，导致两篇文档共享相同样板段落时，删除文档 A 破坏文档 B 的分块与归属。
   - **Cyrene 铁律**：`chunks` 表主键必须绑定文档与顺序（`chunk_id` + `UNIQUE(uri, seq)`）；`chunk_sha256` 仅用于只读穿透缓存表 `embedding_cache`，并配合闲时孤儿 GC 清理无引用缓存。
2. **SQLite `ON DELETE CASCADE` 的 FTS5 与反向边盲区**：
   - **FTS5 虚拟表盲区**：`chunks_fts` 是虚拟表，`chunks` 行的 `ON DELETE CASCADE` **不会**自动删除 `chunks_fts` 中的对应倒排条目！必须在 `chunks` 上配置 `AFTER INSERT / UPDATE / DELETE` SQLite 触发器（或在同事务内显式同步 `chunks_fts`），彻底杜绝幽灵全文命中。
   - **反向边盲区**：删除 `files(uri)` 时，以该 `uri` 为 `src_uri` 的出边会被级联删除，但指向该 `uri`（`dst_target`）的入边（如其他笔记中的 `[[Wikilink]]`）会保留；检索图扩散查询必须 `INNER JOIN files` 验证目标仍存在且可见。
3. **文件指纹采样时机与异常区分**：
   - 必须在**读取文件内容之前**采样 `(mtime_ns, byte_size)`，且排除 `st_ino`（原子替换后 inode 会被快速复用）。
   - 严禁把瞬时 `stat` 权限/锁错误当成 `FileNotFoundError` 触发删档。
4. **血缘派生项的「彻底删除 vs. 标脏重建」二分法**：
   - 当 `memory_lineage` 中的源文档被删或内容变更时：若某个派生卡片（如 `mem dream` 产出的汇总卡）已剩余 **0 个源文档**，直接标记 `ungrounded` / 软失效；若仍剩余 **$\ge 1$ 个源文档**，标记 `needs_rebuild = 1` 等待下次整理重建，绝不静默残留过期声明。
5. **单调 `corpus_version` 与 Fail-Closed 向量指纹锁**：
   - 任何写入或删除（含部分失败）都递增 `sys_meta['corpus_version']`，立刻使旧快照缓存失效。
   - `active_embed_fingerprint` 严格 Fail-Closed：仅允许在空库或显式重建后写入，严禁静默覆盖已有非空向量的模型标识。

## 2. 双层检索思想与 1-Hop 图扩散加固

LightRAG 证明无需重型多跳社区聚类，通过「种子召回 + 有界 1-Hop 扩散 + 多源收敛合并」即可获得极佳的多跳事实召回：

- **作用域优先漏斗（Chunk-First Funnel）**：
  - 传入 `scope`（如 `mem://resources/cyrene`）时，**严禁**先做全库图/向量 Top-K 再后置过滤（大库下极易过滤成 0 条）；必须先在 `scope` 内召回加宽分块池，再基于该子集展开 1-Hop `edges` 与 `entity_mentions`。
- **Hub 实体爆炸防护 + IDF 衰减**：
  - 高频泛化实体（如 `moonbit`、`sqlite`）可能连接数百篇文档。必须在存储查询层施加单种子候选上限（如 `K_edge = 32`），并对共享 `entity_mentions` 乘以逆文档频率衰减 $\frac{1}{\ln(1 + \text{df}(e))}$（出现于 `> 20%` 文档的超高频标签直接跳过扩散）。
- **多源收敛加分（Co-Occurrence Frequency）**：
  - 同一邻居文档 `v` 若被多条种子命中或多个查询实体共同指向，给予累加收敛增益（设合理上限），这是零模型模式下最强的相关性信号之一。
- **多路 Round-Robin 交错合并 + 顺序一致性**：
  - 跨查询文本在批量调用 Embedding 前先去重；合并多路结果时保持顺序一致性，确保下游分块选取与预算裁剪严格基于同一份排序结果。

## 3. 精确渲染驱动的 `ContextAssembler` 预算算法

- **整块原子截断（永不腰斩记录）**：按整个分块/条目为原子单位降级（`L2 → L1 → L0 → 省略`），绝不截断半个 Markdown 代码块或 Frontmatter。
- **测量真实渲染文本**：Token 预算必须计入实际输出的分隔符、URI 头、行号标签（`L12-L48`）、标题面包屑与引用尾注；配合单请求期 `token_memo` 缓存避免二分查找重复计费。
- **超长条目防阻塞回填（Oversize-Record Unblocking）**：当交错填入主分块与图关联卡时，若某一条超大 L2 分块撞到预算上限而提前停止，继续尝试独立回填后续较小的 L0/L1 图关联卡，避免单条巨型分块饿死所有高价值关联提示。
- **有界标题面包屑**：清洗每级标题控制符并转义 `>` / `→`，单级限长 `~60–80` 字符，深层路径折叠为 `H1 > … > H_leaf`（总计 `<= 128 tokens`），防止深嵌套文档标题挤占正文预算。
- **Fail-Open Rerank 阈值隔离**：若可选 Rerank 超时降级，同时跳过 `min_rerank_score` 过滤，原样保留上游 RRF+1-Hop 排序。

## 4. 可选 `mem dream`（Milestone 3）的极简抽取模式

- **JSON 优先 + `json_repair`**：放弃 LightRAG 历史遗留的 `<|#|>` 自定义分隔符协议，直接用 JSON 输出配合 `ZSY2221/json_repair` 与严格字段校验（过滤空实体/非字符串/自环）。
- **阈值化合并（零 LLM 快路径）**：待合并片段数 `< 5` 且总 Token 未超限时直接拼接整理，不调 Chat API；超限时才触发受控 Map-Reduce 摘要。
- **单 SQLite 事务绑定 `llm_cache` 与血缘**：缓存键包含 `(provider, model, base_url, prompt_version, input_hash)` 并在同事务绑定 `source_uri` 外键，删源文件时自动级联清理私有 Prompt 缓存。
- **明确跳过的重型机制**：跳过查询热路径 LLM 关键词提取、跳过独立的 `entities_vdb`/`relationships_vdb`（个人版保持单一分块向量索引即可）、跳过跨进程多后端 4 阶段崩溃日志（单 SQLite WAL 事务原生解决）。
