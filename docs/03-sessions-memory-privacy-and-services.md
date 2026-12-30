# 03. 会话生命周期、记忆自演化、隐私凭据库与后台服务层

本文档拆解 OpenViking 的会话与工作记忆管理、V3 记忆抽取与 Agent 自演化机制、隐私凭据库与信封加密、核心 Service 分层、任务追踪、分布式定时调度以及动态配置体系。

---

## 1. 会话与消息管理（`session/` & `message/`）

核心源码：`message/part.py`、`session/session.py`、`session/retention.py`、`session/working_memory.py`、`session/history.py`。

### 1.1 消息模型与超大工具输出外置化
- **多形态 `Part` 联合类型**：`TextPart`、`ContextPart`（记录消息引用的 URI 与 L0 摘要）、`ImagePart`、`ToolPart`（含执行耗时、Token 消耗及 **15 个外置化元数据字段**）。
- **工具输出外置化**（`ToolOutputExternalizer`）：超大工具返回结果自动落盘到 `sessions/<id>/tool-results/<tool_result_id>/output.txt`，消息体中仅保留截断预览、SHA-256 与引用路径，防止长会话上下文爆炸。
- **存储目录结构**（位于 `viking://user/<uid>/sessions/<session_id>/`）：
  - `messages.jsonl`（活跃尾部消息）
  - `.meta.json`（含 Token 账本、提交次数、记忆抽取统计、保留策略与自动提交策略）
  - `tool-results/<id>/output.txt`
  - `history/archive_NNN/`（含 `messages.jsonl`、`.meta.json`、`.overview.md`、`.abstract.md`、`memory_diff.json`、终态标记 `.done` 或 `.failed.json`）

### 1.2 Turn-Aware 保留与 Working Memory v2
- **轮次感知保留（`retention.py`）**：将消息按 `UserTurn(anchor, steps)` 分组，支持 `turn_budget` 模式（保留最近轮数 + Token 预算 + 最小原始尾部步数），以及长轮次中间切分时的累积检查点（`checkpoints.py`）。
- **Working Memory v2（`working_memory.py`）**：将归档摘要组织为固定 7 节的 Markdown 文档（`Session Title` / `Current State` / `Task & Goals` / `Key Facts & Decisions` / `Files & Context` / `Errors & Corrections` / `Open Issues`）。
  - 首次提交创建全量，后续提交通过 `update_working_memory` 工具对各节输出 `KEEP | UPDATE | APPEND` 操作。
  - 服务端硬守卫：`Errors & Corrections` 严格只追加不删除；`Key Facts & Decisions` 校验最小压缩比、≥70% 词法锚点覆盖率与防膨胀阈值（>25 条或 >1500 tokens）；内置原始文本正则修复畸形工具 JSON。

### 1.3 两阶段提交、自动提交与 `session_history`
1. **消息写入（`add_message_async`）**：加精确 PathLock → 会话隐私脱敏入库 → 持久化图片 → 外置超大工具输出 → 追加 `messages.jsonl` → 上报 `SessionExpiryReporter` 刷新空闲计时器。
2. **两阶段提交（`commit_async`）**：
   - **Phase 1（同步加锁）**：按保留策略切分出 `archive_NNN/messages.jsonl` 并计算 `messages_sha256` → 重写活跃尾部 → 创建 `TaskTracker` 任务并投递 `SessionCommitMsg` 到持久化 QueueFS。
   - **Phase 2（后台异步 `SessionCommitProcessor`）**：自动捞起前序失败归档 → 回填外置工具输出 → 并发执行 **Working Memory 摘要** 与 **V3 长期记忆抽取**（按步检查点支持幂等重试）→ 等待下游队列完成 → 写 `.done` 或 `.failed.json`。
3. **自动提交（`AutoCommitPolicy`）**：支持三大阈值触发——待处理 Token（默认 150,000）、消息条数（默认 100）以及空闲超时（默认 24 小时，由本地扫描器或分布式 `ExpiryScheduler` 驱动）。
4. **只读历史检视工具（`session_history`）**：支持跨最多 10 个会话的 `search`/`read`/`overview`，稳定编号 `<6位sha256句柄>#<n>`，按需回填外置工具输出并过 `FSService.make_visible` 隐私脱敏，严格限制响应 Token（4k）与扫描字符上限（32M）。

---

## 2. 记忆体系、V3 抽取引擎与 Agent 自演化

核心源码：`compressor_v3.py`、`memory/extract_loop.py`、`memory/memory_updater.py`、`session/train/`、`service/rule/`。

### 2.1 九大模板化记忆类型（`system_assets/memory/memory_templates/builtin/`）

| 记忆类型 | 归属 | 默认启用 | 操作模式 | 存储路径模板（`viking://user/{{uid}}/memories/...`） | 关键字段与合并算子 |
| :--- | :--- | :---: | :--- | :--- | :--- |
| **`profile`** | User | 是 | `upsert` | `profile.md`（单例） | `content`（`patch`），带 `(as of YYYY-MM-DD)` 时间戳事实 |
| **`preferences`** | User | 是 | `upsert` | `preferences/{{user}}/{{topic}}.md` | `content`（`patch`），支持按 `user` 目录整理 |
| **`entities`** | User | 是 | `upsert` | `entities/{{category}}/{{name}}.md` | `content`（`patch`），支持按 `category` 目录整理 |
| **`events`** | User | 是 | `add_only` | `events/{{year}}/{{month}}/{{day}}/{{event_name}}.md` | `goal`/`summary`/`ranges`，支持自定义 `event_search_tags` |
| **`cases`** | User | 是 | `upsert` | `cases/{{case_name}}.md` | `task_signature`/`input`/`rubric`/`evidence` + `Linked Experiences` |
| **`trajectories`** | Agent | 是 | `add_only` | `trajectories/{{name}}_{{ts}}{{suffix}}.md` | `outcome`（success/failure/partial/...）、`related_case_ids`、`content`（`patch`） |
| **`experiences`** | Agent | 是 | `upsert` | `experiences/{{name}}.md` | `reasoning`、`content`（Situation/Procedure/Anti-pattern）、`supersedes` |
| **`tools`** | User | 否 | `upsert` | `tools/{{tool_name}}.md` | `call_count`/`success_time`（`sum` 累加）、使用指南（`patch`） |
| **`skills`** | User | 否 | `upsert` | `skills/{{skill_name}}.md` | 执行/成功/失败计数（`sum`）、最佳实践（`patch`） |

- **已退役类型**：`soul`、`identity` 被显式过滤。
- **两类独立产物**：
  - **Session Skills（`session/skill/`）**：从会话中自动提炼可复用技能，按正文签名去重。
  - **Rules（`service/rule/`）**：`openviking.rule/v1` 与场景文档，支持 9 种编译操作（`NOOP/UPDATE/REPLACE/NEW/UNCERTAIN/REJECT/PAUSE/ARCHIVE/RESTORE`），检索时走场景召回 + JEV 适用性打分（默认概率阈值 `0.65`）。

### 2.2 V3 单循环 ReAct + PatchMerge 抽取架构
取代旧版逐条 `SKIP/CREATE/MERGE/DELETE` 分类器，核心流程如下：
1. **预取与页号映射**：`ExtractContextProvider` 预取已有目录、`.overview.md` 与相似记忆，为每个已读 URI 分配短整数 `page_id`。
2. **协议与工具循环**（默认最多 3 轮）：模型可调用只读工具（`ls`/`read`/`search`/`find`/`grep`/`glob`）探查现状，然后按 **Python SDK 受限 AST 协议**（默认，`sdk.create_*`/`obj.content.replace(...)`/`sdk.link(...)`/`sdk.merge_directory(...)`）或 **JSON 协议** 批量输出修改指令。
3. **自动修复与验证**：对未读目标文件自动补读，对失败的 `SEARCH/REPLACE` 补丁与无效事件区间给予 1 轮自动修复机会；由 `MemoryIsolationHandler` 严格隔离 `self` 与 `peers/<peer_id>/` 命名空间。
4. **字段级 `MergeOp` 落盘与双向链接**：
   - 支持 `PATCH`（精确唯一 `SearchReplaceBlock`/`DeleteBlock`）、`REPLACE`、`SUM`、`IMMUTABLE`。
   - 原生维护双向 `links`/`backlinks`（`related_to`/`belongs_to`/`caused_by`/`derived_from`/`contradicts`/`evolved_from`），在 1:1 替换删除或 1:N 拆分时自动重映射/扇出链接。
   - 生成 `archive_NNN/memory_diff.json`，同一套 `ExtractLoop` 也复用于 `ov compile --skill memory` 离线记忆整理。

### 2.3 Agent 自演化训练流水线（`session/train/`）与热力公式
- **在线/离线策略优化**：`cases` → `RolloutExecutor` → `TrajectoryRolloutAnalyzer`（产出 `trajectories`）→ `ExperienceGradientEstimator`（计算 `SemanticGradient`）→ `PatchMergePolicyOptimizer` → 更新 `experiences/*.md` 或技能，并以 Git 快照提交（携带 `OpenViking-Experience-Trajectory-Map` Trailer），由 `AgentEvolutionService` 统计经验对应的轨迹成功/失败分布。
- **记忆热力评分**（`memory_lifecycle.py`）：
  $$\text{hotness} = \sigma(\ln(1 + \text{active\_count})) \times \exp\left(-\frac{\ln 2}{\text{half\_life\_days}} \cdot \text{age\_days}\right)$$

---

## 3. 隐私凭据库与信封加密（`privacy/` & `crypto/`）

核心源码：`openviking/privacy/`、`openviking/crypto/`、`crates/ov_cli/src/commands/privacy_run.rs`。

### 3.1 Privacy Vault 与无感注入
- **占位符规范**：
  - 绑定所有者的标准引用：`{{ov_privacy:<owner_user_id>:viking://~/privacy/<category>/<target_key>#/values/<field>}}`
  - 简写引用：`{{ov_privacy:session:...}}`、`{{ov_privacy:skill:...}}`、冲突标记 `{{ov_privacy:ambiguous}}`。
- **版本化凭据存储**：落盘于 `viking://user/<uid>/privacy/<category>/<target_key>/`（含 `.meta.json`、`current.json`、`history/v<N>.json`），支持 `credential` / `auto` / `session` / `skill` 四类，通过 `privacy_credential_revision.json` 跨 Worker 失效缓存。
- **原生高速检测与脱敏**：调用 Rust `PrivacyExtractor`（betterleaks 规则 + 自定义规则）与 `PrivacyMatcher`（Aho-Corasick），支持结构化 JSON/YAML 安全改写不破坏语法，提供 `off` / `registered` / `auto_strict` 三种模式。
- **`ov privacy run` 凭据注入**：CLI 并发向服务端解析 `{{ov_privacy:...}}`（支持 `--env`/`--env-file`/严格模式禁命令行参数）注入子进程环境变量，并用 `OutputMasker` 实时将子进程 `stdout`/`stderr` 中意外打印的明文秘钥重新脱敏回占位符。

### 3.2 `OVE1` 信封加密（`crypto/`）
- **二进制头格式**（12 字节大端 `!4sBBHHH`）：`b"OVE1"` | Version(`0x01`) | Provider(`0x01` Local / `0x02` Vault / `0x03` Volcengine KMS) | `EFK_Len` | `Key_IV_Len` | `Data_IV_Len` | `Encrypted_File_Key` | `Key_IV` | `Data_IV` | `AES-256-GCM Ciphertext`。未加密文件透传兼容。
- **密钥派生**：Account KEK 通过 **HKDF-SHA256** 从根密钥派生（`salt="openviking-kek-salt-v1"`，`info="openviking:kek:v1:" + account_id`）；每文件随机 32B File Key + 12B IV。

---

## 4. 核心 Service 层、任务追踪、分布式调度与动态配置

### 4.1 14 个核心 Service（`openviking/service/`）
由根容器 `OpenVikingService`（`core.py`）统一编排：
`FSService`、`SearchService`、`SessionService`、`ResourceService`、`RuleService`、`PackService`、`DebugService`/`ObserverService`、`DeletionService`、`AgentEvolutionService`、`CompileService`、`ExternalTaskService`、`MCPService`、`DirectoryTaskProcessor`（目录过期清理），以及 `TaskTracker`。

### 4.2 持久化任务追踪与分布式分片定时调度
- **`TaskTracker`**（`service/task/tracker.py`）：记录顶层 `TaskRecord` 与下游队列 `WorkRecord` 状态机，支持 File/SQLite/MySQL/Postgres 持久化、10 类可取消任务、已完成 24h / 失败 7d 自动清理。
- **分片租约 `ExpiryScheduler`**（`scheduling/expiry/`）：独立守护线程 + 隔离事件循环，支持 `IDLE_ONESHOT` 与 `FIXED` 两种模式（服务于 `session` 空闲提交、`compile_target` 定时编译、`snapshot_gc` 快照回收），支持 `report` / `publish` / `consume` 角色拆分；后端支持 **Redis/Cluster（10 个原子 Lua 脚本）** 与 **本地 SQLite**。

### 4.3 静态配置、动态两级配置与系统资产
- **静态配置**：`ov.conf` / `ovcli.conf` 四级路径解析（显式参数 → 环境变量 → `~/.openviking/` → `/etc/openviking/`），支持 `${VAR}` 环境变量展开。
- **动态运行期配置（`RuntimeConfigManager`）**：独立管理 **Cluster 级** 与 **Account 级**（懒加载 + 30s 刷新 + 24h 淘汰）两层覆盖，支持三态 JSON PATCH 合并、字段白名单校验与变更回调（如切换账户 Embedding/VectorDB 时自动驱逐缓存）。
- **系统资产（`system_assets/`）**：通过 SHA-256 `manifest.json` 在启动时幂等同步到各账户系统目录，包含 9 份记忆模板、2 份语义模板、`GLOBAL_POLICY.md.j2` 与 5 个内置 Compile 示例技能。
