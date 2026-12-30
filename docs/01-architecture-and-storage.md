# 01. 核心架构、虚拟文件系统（RAGFS）与向量存储引擎

本文档梳理 `OpenViking-main` 的整体多语言技术栈、`viking://` 上下文数据模型、RAGFS 虚拟文件系统以及本地/云端向量存储引擎实现。

---

## 1. 多语言技术架构与边界

OpenViking 采用 **Python 主服务编排 + Rust/C++17 原生内嵌扩展（均基于 CPython Stable ABI `abi3` / `Py_LIMITED_API >= 3.10`）** 的混合架构，同时提供独立的 Rust CLI 与 TypeScript Web Studio。

```mermaid
flowchart TB
  CLI["ov CLI (Rust: crates/ov_cli)"] -->|HTTP REST| API
  Web["Web Studio (React/Vite -> /studio)"] -->|HTTP REST| API
  Plugins["Agent Plugins / MCP Clients"] -->|Streamable HTTP /mcp| API
  SDK["SDKs (Python / TS / Go)"] -->|HTTP REST| API

  subgraph Server["openviking-server (Python 3.10+ / FastAPI + Uvicorn)"]
    API["HTTP Routers & /mcp Endpoint"]
    SVC["Service Layer (FS / Search / Session / Resource / MCP / Privacy...)"]
    VFS["VikingFS (URI 映射 / ACL / L0-L1 / 向量同步)"]
    QM["QueueManager (后台工作线程)"]
    API --> SVC
    SVC --> VFS
    SVC --> QM
  end

  subgraph RustInProc["Rust 原生内嵌扩展 (PyO3 abi3)"]
    RAGFS["crates/ragfs-python -> ragfs<br/>VFS / PathLock / QueueFS / Git / Encryption / Privacy / Grep"]
    OVSVR["crates/ov_svr-python -> ov_svr<br/>Volcengine SigV4 + 连接池 HTTP 客户端"]
  end

  subgraph CppInProc["C++17 原生内嵌扩展 (Limited C API)"]
    VDB["src/ 本地向量引擎<br/>Flat+Int8+SIMD / CRoaring / DirIndex / LevelDB"]
  end

  VFS --> RAGFS
  QM --> RAGFS
  SVC --> VDB
  SVC --> OVSVR
```

| 语言 | 模块与源码路径 | 集成方式与职责 |
| :--- | :--- | :--- |
| **Python 3.10+** | `openviking/server/`、`openviking/service/`、`openviking/storage/`、`openviking/retrieve/`、`openviking/session/`、`openviking/parse/`、`openviking_gateway/`、`bot/` | 进程内编排所有业务逻辑，提供 FastAPI REST、`/mcp`、Gateway 与 VikingBot；直接通过 Python import 加载 Rust/C++ 动态库（不使用 `ctypes`）。 |
| **Rust** (`Cargo.toml`) | `crates/ragfs`、`crates/ragfs-python`、`crates/ov_svr/volcengine`、`crates/ov_svr-python`、`crates/ov_cli` | `ragfs` 替代了早期的 Go 版 AGFS（`third_party/agfs` 已彻底移除）；通过 PyO3（`maturin`）编译为 `abi3` 扩展内嵌运行；`AsyncAGFSClient`（`async_client.py`）对高频操作暴露原生 Tokio Future，其余走 `asyncio.to_thread`。`ov_cli` 编译为独立二进制 `ov`。 |
| **C++17** (`src/CMakeLists.txt`) | `src/index/`、`src/store/`、`src/abi3_engine_backend.cpp` | **直接手写 CPython Limited C API（非 pybind11）**，调用时释放 GIL（`PyEval_SaveThread`）并用 `PyCapsule` 托管对象句柄；x86_64 构建 3 份 SIMD 变体（SSE3/AVX2/AVX-512）+ `_x86_caps` 运行时分发，ARM64 链接 `krl` NEON 核。 |
| **TypeScript / Go** | `web-studio/`、`agent-plugins/`、`superagent/`、`sdk/typescript/`、`sdk/go/` | Web 控制台、Agent 插件、SuperAgent 与多语言 HTTP 客户端 SDK。 |

### 内置 C/C++ 第三方库（`third_party/`）
1. **`leveldb-1.23`**：本地向量库持久化 KV 引擎（`PersistStore`），显式关闭 `tcmalloc` 以避免与 Python 分配器冲突。
2. **`croaring`**：压缩 Roaring Bitmaps，驱动标量过滤与 `DirIndex` 目录前缀位图集合运算。
3. **`rapidjson`**：Header-only JSON 解析器，用于解析过滤 DSL 与元数据。
4. **`spdlog-1.14.1`**：C++ 日志库。
5. **`krl`**：ARM64 NEON 向量距离计算核（`krl_L2sqr`、`krl_ipdis`）。

---

## 2. 上下文模型与 `viking://` URI 体系

核心源码：`uri.py`、`context.py`、`namespace_constants.py`、`uri_validation.py`、`abstract_overview.py`。

### 2.1 URI 命名空间与作用域
统一格式为 `viking://{scope}/{path}`，路径段经过 Win32 保留名校验（防 `CON`/`NUL` 等），保留 CJK 字符，语义段默认截断 50 字符。

| 作用域 | 类型 | 典型路径与用途 |
| :--- | :--- | :--- |
| `resources` | 公开可列举 | 账户共享知识库与文档资源：`viking://resources/{project}/...`（支持目录级 ACL） |
| `user` | 公开可列举 | 用户私有空间：`viking://user/{user_id}/memories/`、`resources/`、`skills/`、`tools/`、`privacy/`、`peers/{peer_id}/`、`sessions/{session_id}/` |
| `agent` | 公开可列举 | 账户共享 Agent 能力：`viking://agent/skills/`、`viking://agent/tools/` |
| `buckets` | 公开可列举 | 用户域临时桶：`viking://buckets/temp/{user_id}/...` |
| `system` | 公开可列举 | 系统资产：`viking://system/{compile,memory/memory_templates,semantic/templates,strategy/search/context_quotas.json}` |
| `~` | 服务端输入别名 | 请求时动态展开为 `viking://user/{user_id}`，**永不持久化或原样回显** |
| `temp` / `queue` / `upload` | 内部作用域 | 公开 API 校验层直接拒绝访问 |

- **服务端路径变量**（`path_variables.py`）：支持 `{calendar:today|yesterday|tomorrow|year|month|day|ym|quarter|yq|week|yw}` 服务端自动展开。
- **确定性记录 ID**（`vector_ids.py`）：普通 L2 文件向量主键为 `md5("{account_id}:{uri}")`，目录节点则分别存储 L0（`level=0`）与 L1（`level=1`）记录。

### 2.2 上下文类型与 L0 / L1 / L2 分层模型
- **核心类型枚举**：存储层 `ContextType` 包含 `resource`、`memory`、`skill`；概念层还扩展了 **Rule（规则）** 与 **Live Context（MCP 动态挂载节点）**。
- **三层渐进式内容**：
  - **L0（`.abstract.md`，默认预算 256 字符）**：目录级超短摘要，用于向量检索与快速筛选。
  - **L1（`.overview.md`，默认预算 4000 字符）**：目录结构导航与概览，用于重排与按需决策。
  - **L2（原始/解析后正文）**：按需加载的完整内容。
- **OKF Frontmatter 侧车协议**（`abstract_overview.py`）：
  - `.abstract.md` / `.overview.md` 携带结构化 YAML Frontmatter（`directory`、`source`、`generated_by`、`maintenance: manual`、`freshness: {total_entries, sampled_entries, unsampled_entries, pending_child_changes}`）。
  - 检索预览与 `abstract()`/`overview()` 自动剥离 Frontmatter，仅展示正文；直接 `read(".../.abstract.md")` 返回原始 OKF；向量化输入仅白名单提取 `directory` + 正文。
  - **刷新与冒泡策略**：子项超过 `overview_sample_limit`（32）时做确定性保序采样；大目录累积 `pending_child_changes` 直到变更比例 `>= 10%` 才触发父目录刷新。
  - **人工 L0 保护**：用户手动编辑 `.abstract.md` 正文时自动打标 `maintenance: manual`，后续自动刷新只更新 L1 而保留人工 L0。
- **已废弃机制**：`.relations.json` 已被标记为遗留派生文件，不再向量化也不再暴露 `/relations` 服务接口（关联关系迁移至记忆文件内嵌 `links`/`backlinks`）。

---

## 3. RAGFS 虚拟文件系统与 VikingFS

核心源码：`crates/ragfs/src/core/builder.rs`、`crates/ragfs/src/plugins/mod.rs`、`openviking/storage/viking_fs/`。

### 3.1 分层包装栈（全进程内运行）

```text
VikingFS (Python: URI <-> /local/{account_id}/..., ACL, L0/L1, 向量同步, LRU 读缓存)
  └─ AsyncAGFSClient (openviking/pyagfs/async_client.py)
       └─ RAGFSBindingClient (PyO3, crates/ragfs-python)
            └─ StatsWrappedFS (OTel 延迟与操作计数)
                 └─ PathLockWrappedFS (自动获取精确锁/树锁)
                      └─ MountableFS (radix_trie 前缀路由)
                           ├─ [可选] CachedFileSystem (基于 CacheRuntime 查询缓存)
                           ├─ [可选] MultiWriteWrappedFS (V2 主库同步写 + 备库异步分区复制)
                           ├─ [可选] EncryptionWrappedFS (按后端 AES-256-GCM + HKDF-SHA256 信封加密)
                           └─ 具体插件后端 (LocalFS / S3FS / MemFS / SQLFS / KVFS / QueueFS / ServerInfoFS)
```

### 3.2 内置后端与原生子系统
- **7 种文件系统插件**：`localfs`（含进程内 ripgrep 引擎 `grep-searcher`/`grep-regex`/`ignore`）、`s3fs`（S3/TOS + 本地 stat/tree 缓存）、`memfs`、`sqlfs`（SQLite/MySQL/TiDB ACID 文件系统，单文件上限 5MB）、`kvfs`、`queuefs`（将队列暴露为控制文件 `enqueue/dequeue/peek/ack/retry`，支持 Memory / SQLite 默认 / PostgreSQL `FOR UPDATE SKIP LOCKED` / Redis）、`serverinfofs`。
- **PathLock 分布式/本地路径锁**（`crates/ragfs/src/lock/`）：替代了旧版 Python `storage/transaction/`（现为空壳），支持精确路径锁与目录树锁，以及跨队列交接（`handoff`/`adopt`/`refresh`/`abandon`），提供 5 种实现：`filesystem`（默认 `.ovlock`）、`memory`、`sqlite`、`postgres`、`cache`（Redis Lua）。
- **Git 快照引擎**（`crates/ragfs/src/git/`）：基于 `gitoxide`（`gix-object`/`gix-hash`），支持 local/S3 对象库与 SQLite/MySQL/Postgres 快照日志，实现工作区 `commit`/`log`/`diff`/`restore`/GC 与 `.ovgitignore`。
- **`.ovpack` 传输与备份格式**（`openviking/storage/ovpack/format.py`）：Format v3 ZIP 包（支持 256MB 分卷 `part-0001.ovpack`），包含 `_ovpack/manifest.json`（SHA-256）、`index_records.jsonl`（元数据与稀疏向量）、`dense.f32`（小端 float32 稠密向量打包）及 `files/` 实体文件。

---

## 4. 向量数据库引擎与异步队列

核心源码：`src/`、`openviking/storage/vectordb/`、`openviking/storage/vectordb_adapters/factory.py`、`openviking/storage/collection_schemas.py`。

### 4.1 本地 C++ 向量引擎内部设计
> **关键事实**：OpenViking 本地引擎**不使用 HNSW**，而是面向 Agent 上下文强过滤场景优化的 **Flat / BruteForce + 位图预过滤引擎**。

- **向量索引**（`bruteforce.h`）：连续内存数组存放 `[encoded_vector | uint64 label | uint32 logical_offset]`，采用 swap-with-last $O(1)$ 删除。支持 `ip` / `l2` / `cosine`（归一化后存 `ip`），支持 **FP32** 与对称 **Int8 标量量化**（`quantization_int8.h`），支持 `flat_hybrid`（稠密 + 稀疏 `SparseRowIndex` Logit Alpha 融合）。
- **标量索引与目录前缀树**：`ScalarIndex` 维护字段倒排位图（小集合 `std::set` 自动升级为 `CRoaring`）与数值 `RangedMap`；**`DirIndex`**（`dir_index.h`）使用路径段前缀树 `TrieHI`，在 $O(\text{路径段数})$ 内定位 `path_prefix + depth` 候选位图后再做向量打分。
- **过滤 DSL**（`filter_ops.cpp`）：`and`、`or`、`noop`、`must`、`must_not`、`range`、`geo_range`、`range_out`、`label_in`、`prefix`、`contains`、`regex` 及标量排序 `SortOps`。
- **LevelDB 三表持久化与快照恢复**（`store_manager.py`）：
  - **C 表（CANDIDATES）**：`label -> BytesRow`（自定义紧凑二进制行编码，含 `\0\1` 版本头支持 32 位大文本）。
  - **D 表（DELTA）**：`timestamp_label -> UPSERT/DELETE`，用于增量追平与崩溃恢复。
  - **T 表（TTL）**：`expire_timestamp_label`，用于后台过期清理。
  - 索引定期输出 `versions/{ts}/` 快照 + `.write_done` 标记，重启时加载最新快照并重放 D 表增量。

### 4.2 支持的 7 种向量后端适配器
1. **`local`**：嵌入式 C++ 引擎 + LevelDB（单机独占锁）。
2. **`cuvs`**：NVIDIA GPU 加速（BruteForce / CAGRA），叠加在本地存储与标量过滤之上，自动评估显存并可回退 CPU。
3. **`volcengine` / `vikingdb`**：火山引擎/BytePlus 云端 VikingDB（走 Rust `ov_svr_python` SigV4 客户端），支持稠密+稀疏混合、BM25 全文检索、Item Search 与远端 `path_glob`。
4. **`pgvector`**：PostgreSQL + `pgvector >= 0.8.0`（`psycopg` 3 读写分离连接池，≤2000 维 HNSW 或 Flat）。
5. **`opengauss`**：openGauss DataVec 7.0。
6. **`http`**：远端 FastAPI VectorDB 服务。
*(注：代码中**未内置** Milvus 或 Qdrant 适配器。)*

### 4.3 统一 `context` Collection Schema 与异步队列
- 所有 L0/L1/L2 记录共用单表 `context`，关键字段：`id`、`uri`、`type`、`context_type`、`vector`、`sparse_vector`、`level`（0/1/2）、`abstract`、`content`（全文分词）、`metadata`、`tags`/`search_tags`、`active_count`、`created_at`/`updated_at`、`md5`、`account_id`、`owner_user_id`、`acl_mode`、`acl_direct_grants`、`acl_inherited_grants`。
- Collection 描述尾部嵌入 `[openviking.embedding]` 元信息（provider/model/dimension/identity），切换不兼容 Embedding 模型时启动快速失败。
- **`QueueManager`**（`queue_manager.py`）：基于 RAGFS `/queue` 轮询 12 类队列：`Embedding`、`Semantic`（基于 `revision_allocate`/`revision_publish` 版本合并与 45s 记忆父目录去重）、`ExternalParse`、`AddResource`、`Reindex`、`Pack`、`ContentWrite`、`CompileTargetTag`、`SessionCommit`、`ExternalTask`、`DirectoryTask`、`UserDeletion`，统一接入 `TaskWorkQueueMiddleware` 追踪任务进度。
