# 02. 检索引擎、文档解析入库流水线与模型/连接器层

本文档详细拆解 OpenViking 的检索与上下文组装引擎、文档与代码解析入库架构、本地编码 Agent 日志回放、多模态模型抽象层、提示词管理及外部连接器机制。

---

## 1. 检索引擎与单次请求上下文组装

核心源码：`search/service.py`、`hierarchical_retriever.py`、`intent_analyzer.py`、`context_assembler/pipeline.py`。

### 1.1 架构现状说明
尽管类名仍叫 `HierarchicalRetriever`，**当前版本不再执行多层目录递归优先队列搜索与目录分数传播**，而是演进为：
1. **全局租户+ACL 作用域内的向量/关键词一步召回**（覆盖已索引的 L0/L1/L2 记录）；
2. 可选的 **LLM 意图分析**（`IntentAnalyzer`）与 **跨编码器重排**（`RerankClient`）；
3. 向量引擎内置的 **事件时间衰减乘法融合**（`scale=7d, decay=0.5`，支持 `events_time_decay_protection` 保护期）；
4. 面向 Agent Hook 与 MCP 的 **单次请求服务端 `ContextAssembler`**。

### 1.2 三种检索模式对比

| 入口 | 定位 | 意图规划 | Rerank | 典型特性 |
| :--- | :--- | :---: | :---: | :--- |
| **`find()`** | 无状态快速检索 | 否 | 否（`QUICK`） | 支持纯标量 `filter` 过滤、多模态 `image_url`（支持 `data:image`/`http(s)`/`viking://`）、关键词全文检索（`search_type="keywords"`）、商业版 `search_as_item` 分组检索 |
| **`search(mode="list")`** | 会话感知检索 | 是（有 `session` 时） | 可选（`THINKING`） | 读取会话最新归档概览 + 当前消息 + 目标目录 L0，调用 `IntentAnalyzer` 生成多个 `TypedQuery` 并并发向量化与召回，汇总为 `FindResult(memories, resources, skills, query_plan, query_results)` |
| **`search(mode="context")`** | **单次请求上下文组装** | 可选（上限 3 路） | 可选批量重排 | 通过 `ContextAssembler` 一次返回可直接注入 Prompt 的预算化上下文块，替代多轮 `search + read` 工具调用 |

- **技能包检索**：`SkillPackageRetriever`（`skill_package_retriever.py`）对 `context_type="skill"` 分页拉取并去重解析为完整技能包，不做重排。

### 1.3 `HierarchicalRetriever` 检索流水线
1. **模式决策**：若配置了 Reranker 且非 `QUICK`/图片查询，则使用 `THINKING` 模式，召回倍率 `RERANK_CANDIDATE_MULTIPLIER = 2`。
2. **租户与衰减参数**：通过 `VikingDBManagerProxy` 强绑定 `account_id`/ACL/目标目录范围；若传入 `events_time_decay_protection`（如 `"7d"`），在向量引擎内对 `updated_at` 施加指数衰减。
3. **召回与去重**：走 `search_by_keywords_in_tenant`（BM25 全文，限于 `volcengine`/`vikingdb`/`opengauss`）或 `search_in_tenant`（稠密 + 稀疏混合），按 URI 保留最高分。
4. **重排与阈值过滤**（`rerank_scoring.py`）：对候选 `abstract` 批量重排（单条或整批失败时 Fail-Open 回退向量分）；`rerank_config.threshold` 仅过滤重排产出的分数，显式 `score_threshold` 过滤所有分数。
5. **层级还原**：`level=0` 拼回 `/.abstract.md`，`level=1` 拼回 `/.overview.md`，剥离 OKF Frontmatter 后输出并上报 `RetrievalStatsCollector`。

### 1.4 服务端 `ContextAssembler` 五阶段流水线
```mermaid
flowchart LR
  A["1. Query Expansion<br/>会话意图扩展 (<=3路)"] --> B["2. Cross-Turn Ledger<br/>读取 .recall_log.json 冷却已召回 URI"]
  B --> C["3. Bucketed Gather<br/>按 purpose(coding/chat) / context_quotas.json<br/>与 Peer 作用域(self/actor/other惩罚)并发召回+去重+重排"]
  C --> D["4. Tiered Budget<br/>uri < abstract < overview < full<br/>广度铺底 + 深度按 Token 预算升级"]
  D --> E["5. Optional Rewrite<br/>LLM 摘要改写 + URI 溯源校验"]
```
- **不同内容类型的 `overview` 预取策略**（`tiers.py`）：目录读 `.overview.md`；代码文件用 Tree-sitter 提取符号骨架；记忆文件提取 `# Summary` 段；普通文档提取标题大纲 + 首段。

---

## 2. v5.0 文档采集、解析与异步语义生成流水线

核心源码：`parse/`、`utils/resource_processor.py`、`storage/queuefs/semantic_executor.py`、`resource/watch_runtime.py`。

### 2.1 两层采集 + 解析架构
1. **Layer 1 — 数据采集器（`parse/accessors/`）**：按优先级将异构来源标准化为本地 `LocalResource`：
   - `GitAccessor`（优先级 80）：支持 `git@`/`ssh://`/GitHub/GitLab HTTPS 与本地仓库，支持分支/Commit 固定与鉴权。
   - `WebFeedAccessor`：支持 XML Sitemap、RSS 2.0、Atom 订阅（`feedparser` + `defusedxml` + `httpx`）。
   - `HTTPAccessor` + `Scrapy` 爬虫子进程：单页抓取或递归整站爬取。
   - `FeishuAccessor`（`feishu_accessor.py`，4,162 行）：深度集成 `lark-oapi`，覆盖飞书文档/Docx/知识库/电子表格/多维表格/思维笔记/幻灯片/画板与云盘，统一转为 Markdown。
   - `LocalAccessor`：本地文件与目录兜底。
2. **Layer 2 — 解析路由与格式解析器（`parse/parsers/`）**：
   - `ParserRouter` 支持走内部 `ParserRegistry` 或外部火山 **UnderstandingAPI**（`understanding_api.py`，通过 `/api/v3` Files + Responses 返回解析产物 ZIP）。
   - **内部解析器矩阵**：

| 格式 | 解析器与核心依赖 | 策略说明 |
| :--- | :--- | :--- |
| **Markdown** | `markdown.py`（纯 Python） | v5.0 核心切分器：`<=2000` 字符保留单文件；大文档按标题层级拆分为嵌套目录/文件，合并 `<512` 字符短节，超长节按段落/表格拆分，**解析期零 LLM 调用** |
| **PDF** | `pdf.py`（`pdfplumber`/`pdfminer.six` 或远端 MinerU） | 支持 `local` / `mineru` / `auto` 三模式，含 CJK 部首/ActualText 修复与书签注入，转 Markdown 后交由 `MarkdownParser` |
| **Office & EPUB** | `anydoc.py`（`firecrawl-anydoc`） | 统一支持 `.doc/.docx/.odt/.rtf/.ppt/.pptx/.odp/.xls/.xlsx/.ods/.csv/.epub` → Markdown |
| **HTML** | `html.py`（`trafilatura` + `BeautifulSoup`） | 正文抽取（含 SPA `<noscript>` 回退）→ Markdown |
| **代码仓库 / 目录** | `directory.py`、`code/ast/`（`pathspec`、`tree-sitter`、`grep-ast`） | 尊重 `.gitignore` 整树上传不切块；语义阶段用 Tree-sitter + `.scm` 查询提取 AST 骨架（失败回退 LLM） |
| **图片 / 音视频** | `media/`（`Pillow`、`cairosvg`） | 图片校验、SVG 栅格化与大图切片；音视频仅校验魔数入库，理解交由语义阶段 VLM 或 UnderstandingAPI |
| **ZIP / 纯文本** | `zip_parser.py`、`text.py`（`charset-normalizer`） | 安全防路径穿越解压；自动编码检测 |
| **Skills** | `skill_processor.py` | 校验名称与格式，执行隐私脱敏，元数据作 L0、指令作 L1，写入 `SKILL.md` 并向量化 |

### 2.2 解耦提交与自底向上语义 DAG
1. **解析期（零 LLM）**：写入临时 `ParseOutputStore` → `TreeBuilder.finalize_from_temp()` 确定最终 `viking://resources/...` 目标路径。
2. **原子提交**：执行隐私脱敏 → 短暂持有 AGFS 目录树锁原子写入正式路径 → 投递 `SemanticMsg` 到持久化 `SemanticQueue`（若 `processing_mode="vectors_only"` 则跳过语义摘要直接向量化）。
3. **自底向上 DAG 执行（`SemanticTreeExecutor`）**：带并发池与按账户熔断器（`CircuitBreaker`）并发摘要所有叶子文件；当目录所有子项完成（`pending == 0`）后，调用 LLM 生成 `.abstract.md`（超长时分批 Map-Reduce），再通过 Jinja2 模板 `directory_overview.md.j2` 确定性渲染 `.overview.md`，随后向量化写入 VikingDB。

### 2.3 Watch 定时刷新与本地编码 Agent 日志回放（`ingest/`）
- **Watch 增量更新**（`watch_manager.py`、`watch_runtime.py`）：通过 AGFS 选主（15s 轮询 / 45s 租约）扫描到期任务（持久化支持 File/SQLite/PG/MySQL），获取目标树锁执行 `refresh_resource()`（含 Git HEAD SHA 预检与加密凭据回放）。
- **本地 Agent 日志回放**（`openviking/ingest/`）：独立于文档入库，用于发现、增量 tail 与回填本地编码工具的会话日志并重放到 OpenViking Session（基于 `CursorStore` 去重）。内置 **8 个适配器**：`claude_code`、`codex`、`cursor`、`hermes`、`mimo`、`openclaw`、`opencode`、`workbuddy`。

---

## 3. 模型层、提示词与外部连接器

核心源码：`openviking/models/`、`openviking/prompts/`、`openviking/connector/`。

### 3.1 VLM / LLM、Embedder 与 Reranker 抽象
- **VLM / LLM（`models/vlm/`）**：
  - 统一基类 `VLMBase`：同步/异步文本、视觉、音视频理解、工具调用、`<think>` 标签剥离、`TokenUsageTracker` 与可观测性上报。
  - 弹性包装器：`RetryVLM`、`FailoverVLM`、`MultiCredentialVLM`（多凭据轮询 + 粘性回切 + 首 Token 前流式切换）、`StructuredVLM`（多阶段 JSON 修复含 `json_repair` + Pydantic 校验）。
  - 后端实现：`openai`/`azure`、`volcengine`（含 Ark 音视频理解）、`openai-codex`（Responses API 适配）、`kimi`、`glm`、以及兜底全协议的 `litellm`（覆盖 Anthropic/Ollama/Gemini/OpenRouter/vLLM/Bedrock）。
- **Embedding（`models/embedder/`）**：
  - 支持 `DenseEmbedderBase`、`SparseEmbedderBase`、`HybridEmbedderBase`、`CompositeHybridEmbedder`（并发组合任意稠密+稀疏）、`FailoverEmbedder`、`RetryEmbedder`。
  - **并发门控**：后台建索引受 `max_concurrent` 信号量限流，但 `is_query=True` 在线检索请求直接放行。
  - **稠密后端**：OpenAI/Azure、Cohere、DashScope、Gemini、Jina、LiteLLM、Minimax、Voyage、以及本地 GGUF 推理 **`LocalDenseEmbedder`**（`llama-cpp-python`，默认 `bge-small-zh-v1.5-f16.gguf`）。
  - **稀疏 / 混合后端**：仅 Volcengine Ark 与 VikingDB（**无本地 BM25/SPLADE/BGE-M3 稀疏模型**）。
- **Reranker（`models/rerank/`）**：全部为 HTTP/API 驱动（无本地交叉编码器），支持 `vikingdb`（SigV4）、`cohere`、`openai`/DashScope、`litellm`、以及 `jev`（TypeSafe System One 概率/对比模式，亦用于规则适用性判定）。

### 3.2 提示词模板体系（`prompts/`）
- 共 33 个 YAML 模板（另加 `system_assets/semantic/templates/builtin/` 中 2 个模板），按 `compression` / `indexing` / `parsing` / `processing` / `retrieval` / `semantic` / `skill` / `skill_extract` / `vision` 分类。
- 使用 Pydantic 校验元数据与变量约束，**Jinja2** 渲染；支持通过 `OPENVIKING_PROMPT_TEMPLATES_DIR` 或 `ov.conf` 运行时覆盖目录。
- 所有模板正文为英文，输出语种（如中英文）通过动态模板变量（`output_language`、`chinese`）控制。

### 3.3 外部连接器委托架构（`connector/`）
OpenViking 不在核心库内直接打包 Notion/Confluence/钉钉等重型 SDK，而是通过 `ConnectorClient` + `ConnectorDelegate` 将外部数据源委托给独立 Connector 微服务（`doc/add`、`task/info` + OAuth Token 代理），并用 `ExternalTaskService` 轮询持久化状态。内置路由与鉴权识别：`tos`（仅委托，无本地回退）、`git`（可退化至本地 `GitAccessor`）、`feishu`/`feishu_doc`/`feishu_project`、`confluence`、`dingtalk` 及自定义 `add_type`。
