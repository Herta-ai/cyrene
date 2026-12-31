# 设计参考笔记：`akitaonrails/ai-memory`（MIT）

> **来源**：`../cyrene-refs/ai-memory`（MIT License，Rust 单二进制工作区）。本笔记仅提炼 Clean-Room 架构模式与工程经验，不涉及任何源码拷贝。

## 1. 核心理念与记忆分类

- **Markdown 为唯一真相源 + 零 LLM 基线**：所有持久记忆为普通 `.md` 文件（带 YAML 1.2 Frontmatter）；SQLite WAL 严格作为 100% 可重建派生索引。捕获、脱敏、FTS5+CJK+实体+图检索、分级 Brief 与冷页抽取式压缩在**零 API Key / 零模型**下即可完整运行。
- **语义路径族驱动权威度与衰减策略**：
  - `sessions/`（Episodic 情景，按半衰期衰减）
  - `_rules/`、`_slots/`、`decisions/`、`concepts/`、`gotchas/`（Semantic 长期知识，默认免衰减；`decisions` 支持 `superseded by [[...]]`）
  - `profile/`（跨项目个人偏好，按技术栈过滤注入）
  - 追加式原始日志 `log-YYYY-MM.md` 不纳入索引与版本归档，避免膨胀。

## 2. 宿主 Agent 集成与防遗忘 Hook 设计

- **原生单二进制 Hook 入口（关键借鉴）**：`ai-memory` 早期为 15+ 宿主维护 `.sh` + `.ps1` 胶水脚本，在 Windows 上饱受 PowerShell `-EncodedCommand`、`CLIXML` 噪音、UTF-8 BOM、8.3 短路径之苦。Cyrene 直接采用单二进制 **`mem hook --event <ev> --agent <ag>`**，彻底消灭跨平台脚本维护负担。
- **Hook 生命周期与输出规约**：
  - **`SessionStart`**：同步拉取开场上下文，向 Claude Code stdout 输出标准 JSON `{"hookSpecificOutput":{"hookEventName":"SessionStart","additionalContext":"..."}}`（无输出时输出 `{}`，避免纯文本触发警告）。
  - **压缩后重锚定（Post-Compaction Anchor）**：当 `SessionStart` 的 `source == "compact"` 时，自动重注入本会话最早与最近的原始用户需求，防止上下文压缩丢失核心约束。
  - **防多窗口串线**：支持按 `session_id` / `CYRENE_LINEAGE` 隔离同一目录下的并发终端会话；项目标识优先由 `.mem.toml` → 规范化 `git remote` → 仓库根目录 → `basename(cwd)` 确定，防止进入子目录产生幽灵项目。
- **指令与技能管理**：
  - 宿主 `CLAUDE.md` / `AGENTS.md` 采用单源受控标记块 `<!-- cyrene:start -->` / `<!-- cyrene:end -->`，扫描器必须**跳过闭合 Markdown 代码围栏内部的标记文本**，避免误破坏引用了该标记的文档。
  - MCP `initialize` 的 `instructions` 核心契约控制在 `<= 2,048` UTF-16 字符内（适配 Claude Code 延迟工具搜索截断边界）。

## 3. Markdown 解析、原子写与文件对账

- **无损 CRLF / UTF-8 BOM Frontmatter**：显式剥离文件首 UTF-8 BOM（`\u{FEFF}`），兼容 LF 与 CRLF 的 `---` 分隔符，序列化时关闭自动折行以确保相同内容 SHA-256 严格一致。
- **代码块感知的链接与标题提取**：在提取 H1、标题树、节级 SHA-256 与 `[[Wikilink]]` 前，先屏蔽 fenced code block、缩进代码块、行内反引号与 HTML 注释，杜绝示例代码污染关系图。
- **延迟目标消解**：未指向现存文件的前向 `[[Wikilink]]` 允许先入边表，待目标文件后续创建时自动生效。
- **Windows 原子写退避**：同目录临时文件 → 刷盘 → 原子重命名；遇到 Windows `ERROR_SHARING_VIOLATION (32)` / `ERROR_LOCK_VIOLATION (33)`（杀毒软件或编辑器短时占锁）按 `10–50ms` 退避重试最多 5 次。
- **5 秒 Racily-Clean 窗口 + 安全删档熔断**：
  - 快速 `(mtime, size)` 对账时，修改时间距今 `< 5s` 的文件一律强制重算 SHA-256，防止同秒同长改写漏检。
  - 自动删除磁盘消失文件时，要求**连续两轮对账均缺失 + 实时 FS 复核 + 熔断保护**（若消失数 `> max(3, 50%)` 或非空挂载返回 0 文件则直接中止删除），防止移动硬盘掉线或 `git checkout` 误清空索引。

## 4. 容错 FTS5、权威度调制与 Coverage-First 装配

- **永不报错的 FTS5 查询构建器**：限制查询长度 `<= 4 KiB`，清理 NUL 与裸冒号（避免 `foo: bar` 被 FTS5 误判为列名报错），对自然语言多词查询移除停用词并用 **`OR`** 连接（保留显式引号与布尔操作符），语法校验失败时自动降级为引号词袋。
- **分离「检索相关性」与「保留/衰减评分」**：
  - 检索排序由多路 RRF (`k=60`) 主导，再乘以有界权威度乘数 **`[0.55, 1.50]`**（规则/决策 `+0.15`、经验/避坑 `+0.12`、情景 `-0.15`、`superseded` 上限 `0.65`、`tool_result` 来源乘 `0.85`）。
  - 读取路径上的 `active_count` 强化异步节流（同文件 60s 内最多 +1）且不触发 FTS 重建。
- **Coverage-First 多遍预算装配（`brief_tiers`）**：
  1. 先扣除不可协商固定开销（安全围栏、页眉页脚、省略计数行）；
  2. **Pass 1（广度优先）**：所有入围条目先给 L0（若全文 L2 比 L0 还短则直接给 L2）；
  3. **Pass 2（高优加深）**：优先将 Core/Pinned/Top 命中升级到 L1 → L2；
  4. **Pass 3（余量加深）**：其余条目先全部升至 L1，再按字节成本从低到高整块升级为 L2（绝不中段腰斩句子），挤出的条目列为省略 URI 指针。

## 5. 抗绕过脱敏与防记忆投毒

- **类型级 `Sanitized[T]` 脱敏边界 + 影子视图**：构造剥离 Unicode `Default_Ignorable_Code_Point`（零宽空格/连字符等）并解码一层 JSON 转义的影子文本执行匹配，再映射回原始字节区间整段替换，防止密钥被插入 `\u200b` 绕过；同时剥离 ANSI 转义序列与 Bidi 控制符；识别残缺 PEM/PGP 私钥块；**刻意不做无差别高熵 Hex 替换**以免误杀 Git Commit SHA。
- **来源信任分级（`TrustClass`）**：追踪 `operator_authored > model_generated > tool_result`，禁止仅来自 `tool_result` 的内容被自动提权为常驻规则；所有注入给宿主 Agent 的记忆必须包裹在 `untrusted-data` 围栏中并转义内嵌围栏标记。
- **Cyrene 规避的短板**：不采用 `ai-memory` 的 UUID 目录名（保持人类/Obsidian 可直接阅读的目录树），不引入其 27 工具与 129 次迁移的膨胀复杂度。
