# 07. `mooncakes.io` 生态基础库全量调研与选型清单

本文档基于本机 MoonBit 注册表索引（本地 MoonBit 注册表索引，扫描全量 **4,854 个活跃模块**，工具链 `moonc v1.0.0-rc3`）对构建 `ciallo-memory` 所需的全部第二层基础库进行实盘盘点，明确哪些已有成熟现成包可直接复用，哪些因运行时冲突需避坑，以及哪些仍需自建。

---

## 1. 最关键的兼容性红线：`moonbitlang/async` vs `moonbitlang/core/async`

在选型 `mooncakes.io` 第三方包时，必须严守一条依赖防火墙：

- **`unmbt/ciallo` 严格使用标准库 `moonbitlang/core/async*`**（且保持 Tier 0/1 零第三方运行时依赖）。
- 注册表上有一大批生态库（如 `moonbitstack/*` 下的 `moonmuse`/`moonrag`/`moonskill`/`moonpug`/`moonsync`，以及 `trkbt10/vcdb`、`bobzhang/minijinja`、`NaIWaniubi/moonseek`、`moonbit-community/sqlite3`）依赖第三方 **`moonbitlang/async`**。在同一个 Native 服务端进程内混用两套异步运行时会导致事件循环冲突或引入庞大冗余依赖树。
- **选型铁律**：优先选用 **`deps=[]`（零依赖）或仅依赖纯同步包** 的库；涉及异步 I/O（HTTP/SQLite/Redis/FS/Queue）的组件一律走 **`unmbt/ciallo`** 自身生态！

---

## 2. 全类别实盘盘点（是否需要自建？）

### 总览结论表

| 基础库领域 | 是否需要从零自建？ | 推荐 `mooncakes.io` 现成方案（无 `moonbitlang/async` 冲突） | 仍需自建/薄封装部分 |
| :--- | :---: | :--- | :--- |
| **嵌入式混合检索 / BM25 / 向量索引** | **❌ 无需从零造** | `Gelisi/moonsearch@0.9.0`（零依赖） / `duobei/pounce@0.2.0`（零依赖+SIMD） / `yiwnagmolu/moonhnsw@0.12.5`（零依赖） / `colmugx/sqlite-vec@0.2.4`（零依赖） | 只需薄封装「多租户 `account_id` + 路径前缀 `DirIndex` + ACL 位图预过滤 + 时间衰减」业务编排层 |
| **Roaring Bitmap 压缩位图** | **❌ 无需自建** | `huanguan-Q/roaring@0.1.3`（零依赖，Apache-2.0） | 直接复用 |
| **LLM JSON 修复（`json_repair`）** | **❌ 无需自建** | `ZSY2221/json_repair@0.5.0`（零依赖） / `zhanshishan/liwenjson@0.16.0`（零依赖） | 直接复用 |
| **Aho-Corasick 多模式隐私脱敏** | **❌ 无需自建** | `helios-house/aho-corasick@0.4.0`（零依赖） / `dsyuuii/moonlexicon@0.3.0`（零依赖） | 仅需外层封装 JSON/YAML 结构化替换与密钥正则规则 |
| **YAML 1.2 & Frontmatter** | **❌ 无需自建** | `bobzhang/yaml@0.1.3`（零依赖） / `Pratricia/yaml12@0.1.0`（零依赖） / `moonbit-community/yaml@0.0.10`（零依赖） | 结合 Markdown 切分器封装 OKF Frontmatter 编解码 |
| **Markdown 解析与结构切分** | **❌ 无需自建** | `yuxuan-fan/moonmark@0.37.0`（零依赖，含 GFM + HTML 转 MD + TOC/搜索索引） / `moonrockz/mdc@0.20.0` | 在其 AST 上写几十行标题层级切分器即可 |
| **Jinja / Liquid / Mustache 模板** | **❌ 无需自建** | `ZSeanYves/moonjinja@0.5.1`（纯同步依赖！） / `moonbit-community/liquid@0.2.0`（零依赖） / `Lyllyl789/mustache@0.1.6`（零依赖） | 直接复用（避开依赖 `moonbitlang/async` 的 `minijinja`/`moonpug`） |
| **PDF / Office / HTML 文档转 MD** | **❌ 无需急着上 Python Sidecar** | **`moonbitlang/office@0.3.12`**（含 `pdflite`/`pdf2md`/`ooxml`/`mbtexcel`）、`ZSeanYves/markitdown@0.11.0`、`fatedawn/readability@0.2.1`（零依赖+CJK 优化）、`hustcer/html2md@0.3.0` | 纯 MoonBit 已覆盖主流 PDF/DOCX/XLSX/PPTX/HTML！仅对扫描件 OCR/复杂排版保留可选外部 Sidecar 接口 |
| **ZIP 容器与压缩（`.ovpack`）** | **❌ 无需自建** | `hustcer/fzip@0.10.0`（零依赖，流式 ZIP64 + 防 zip-bomb/路径穿越） / `bobzhang/zip@0.1.5`（零依赖） | 直接用于 `.ovpack` 打包解包与 OOXML |
| **Regex / Glob / `.gitignore` / Diff** | **❌ 无需自建** | `moonbitlang/regexp@0.3.7` / `jiujitong/moonbit-regexp@0.1.1`（RE2 线性）、`Lxxbv/glob@0.2.6` / `moonbitstack/moonglob@0.4.0`（纯同步含 `.gitignore`）、`bobzhang/difflib@0.2.3` / `mizchi/bit_diff_core@0.50.0` | 直接复用 |
| **Tree-sitter 代码 AST** | **❌ 无需自建** | `tonyfettes/tree_sitter@0.4.7`（C 绑定） / `moonbit-community/treesitter@0.4.0`（零依赖纯 MoonBit） | 按需引入核心语言语法包提取代码骨架 |
| **Git 快照引擎** | **❌ 无需自建** | `mizchi/bit@0.50.1`（纯 MoonBit Git 实现） | 后期若做工作区 Git 快照可直接评估接入 |
| **Tokenizer（BPE / 精确 Token 预算）** | **❌ 无需自建** | `moonbitstack/moontoken@0.3.8`（纯同步，无 `moonbitlang/async`） | 直接复用（或前期用 CJK 启发式估算） |
| **嵌入式 LSM-KV（若替代 LevelDB）** | **❌ 无需自建** | `QYF795/regolith@0.5.2` / `PingGuoMiaoMiao/moonlsm@0.3.2`（零依赖） / `amor2025/bitcask@0.1.4` | **优先仍直接用 `ciallo-driver-sqlite` WAL**，统一事务与元数据存储 |
| **多模型 LLM / Embedding / Rerank HTTP 客户端** | **✅ 需要薄自建（适配 `ciallo`）** | 仅协议层可参考 `morning-start/prism@0.1.4`、`posoco/kit-chat-completions@0.1.0` | **必须基于 `ciallo` 的 `ResilientHttpClient` + `SseDecoder` 自建轻量 `ciallo-ai` 客户端**（现有完整客户端均绑死 `moonbitlang/async` 或 `gaato/mttp_core`，且 Rerank 基本空白） |
| **Native 多核 CPU 卸载** | **⚠️ 按需评估** | `moonbit-community/parallel@0.1.0`（零依赖多进程 Worker） / `graft-contrib/braid@0.1.0` / `graft-contrib/simd@0.1.0` | 需实测与 `ciallo` Native（`core/async`）在 Windows/Linux 下的集成方式 |

---

## 3. 重点候选包详细档案（已核验版本、协议与依赖）

### 3.1 向量检索、全文搜索与位图
- **`Gelisi/moonsearch@0.9.0`**（`2026-12-27`，Apache-2.0，`deps=[]`）
  - 零依赖纯 MoonBit 嵌入式混合检索与 RAG 引擎：内置中英分词（`CjkDict`）、Markdown 分块、BM25F/BM25+（Block-Max WAND + PrefixTrie）、HNSW/VP-Tree 向量检索、RRF/MMR 重排与紧凑二进制编解码。
  - **评价**：与 `ciallo` 零冲突，**极高优先级首选评估**，可一次解决 MVP 阶段混合检索与中英文分词！
- **`duobei/pounce@0.2.0`**（`2026-12-11`，Apache-2.0，`deps=[]`）
  - 零依赖图增强向量检索，自带 C11 Native SIMD（AVX2+FMA / ARM NEON）距离核与纯 MoonBit 回退及增量持久化。
  - **评价**：当向量规模突破数万条需要 SIMD 加速时，是极佳的底层引擎候选。
- **`yiwnagmolu/moonhnsw@0.12.5`**（`2026-11-11`，MIT，`deps=[]`）
  - 轻量纯 MoonBit `f32` HNSW（L2 / IP / Cosine + 二进制持久化）。
- **`colmugx/sqlite-vec@0.2.4`**（`2026-05-19`，Apache-2.0，`deps=[]`）
  - SQLite3 + `sqlite-vec` 扩展绑定（注意若与 `ciallo-driver-sqlite` 同进程使用，需避免重复链接两份 `sqlite3.c` 符号冲突，或将 `sqlite-vec` 合并进 `driver-sqlite` 编译选项）。
- **`huanguan-Q/roaring@0.1.3`**（`2026-11-12`，Apache-2.0，`deps=[]`）
  - 纯 MoonBit Roaring Bitmap（Run/Array/Bitset 容器编码），可直接用于标量过滤与 `DirIndex` 目录位图交并运算。

### 3.2 文档解析（PDF / Office / HTML / Markdown）
- **`moonbitlang/office@0.3.12`**（`2026-12-21`，Apache-2.0，官方维护）及其子包：
  - `moonbitlang/pdflite@0.4.15` + `moonbitlang/pdf2md@0.1.7`（官方 PDF 解析与 PDF→Markdown）
  - `moonbitlang/ooxml@0.1.7` + `moonbitlang/mbtexcel@0.4.1` + `moonbitlang/docx2html`（官方 Office 套件）
  - **全部零 `moonbitlang/async` 依赖！**
- **`ZSeanYves/markitdown@0.11.0`**（`2026-12-27`，Apache-2.0）
  - 原生多格式文档转 Markdown（依赖 `pdflite`/`moonxls`/`moonmsg`/`xml`/`html`/`mbchardet`/`toml`/`yaml`，全为纯同步包）。
- **`fatedawn/readability@0.2.1`**（`2026-12-23`，Apache-2.0，`deps=[]`）
  - 零依赖纯 MoonBit Mozilla Readability + LLM-Ready Markdown 正文抽取，**专门针对中文/CJK 网页（微信/知乎等）做了密度与标点调优**。
- **`yuxuan-fan/moonmark@0.37.0`**（`2026-12-28`，MIT，`deps=[]`）
  - 零依赖 CommonMark + GFM + HTML-to-Markdown + TOC/搜索索引 + 流式渲染。
- **`hustcer/html2md@0.3.0`**（`2026-11-18`，Apache-2.0，`deps=[]`）与 **`hnlyxiaobing/moonbitmark@0.6.0`**（`2026-12-28`，Apache-2.0，`deps=[]`）。

### 3.3 文本处理、JSON 修复、模板、压缩与正则
- **JSON 修复**：`ZSY2221/json_repair@0.5.0`（`deps=[]`）、`zhanshishan/liwenjson@0.16.0`（`deps=[]`）、`btlqql/moon_json_repair@0.2.0`（`deps=[]`）。
- **Aho-Corasick**：`helios-house/aho-corasick@0.4.0`（`deps=[]`）、`dsyuuii/moonlexicon@0.3.0`（`deps=[]`）。
- **YAML 1.2**：`bobzhang/yaml@0.1.3`（`deps=[]`）、`Pratricia/yaml12@0.1.0`（`deps=[]`）、`moonbit-community/yaml@0.0.10`（`deps=[]`）。
- **模板引擎**：`ZSeanYves/moonjinja@0.5.1`（纯同步 Jinja 引擎）、`moonbit-community/liquid@0.2.0`（`deps=[]`）、`Lyllyl789/mustache@0.1.6`（`deps=[]`）。
- **ZIP/压缩**：`hustcer/fzip@0.10.0`（`deps=[]`，DEFLATE/GZIP/Zlib/ZIP + ZIP64 + 安全防护）、`bobzhang/zip@0.1.5`（`deps=[]`）。
- **Regex / Glob / Diff**：`moonbitlang/regexp@0.3.7`（`deps=[]`）、`jiujitong/moonbit-regexp@0.1.1`（`deps=[]`）、`moonbitstack/moonglob@0.4.0`（纯同步含 `.gitignore`）、`bobzhang/difflib@0.2.3`（`deps=[]`）。
- **LLM 回归录制测试**：`weopqrst/mooncassette@0.10.0`（`deps=[moonbitlang/x]`，确定性录制回放 LLM 交互，非常适合记忆抽取与检索 CI 回归测试！）。

---

## 4. 避坑清单（明确不建议直接引入的包）

以下包本身质量不错，但**因依赖 `moonbitlang/async` 或独立的 HTTP/ORM 运行时，与 `unmbt/ciallo`（`core/async`）存在运行时重叠或冲突，建议避开**：
- `moonbitstack/moonmuse`、`moonbitstack/moonrag`、`moonbitstack/moonskill`、`moonbitstack/moonpug`、`moonbitstack/moonsync`、`moonbitstack/moonfetch`（强耦合 `moonbitlang/async` 及整套 `moonbitstack` 依赖树）。
- `trkbt10/vcdb`、`NaIWaniubi/moonseek`、`niuniu513-ask/MoonRetrieve`、`bobzhang/minijinja`、`howtomakeaname/tokenizers-moonbit`、`DC-Z-lab/moonllm`（均依赖 `moonbitlang/async`）。
- `gaato/openai` / `gaato/anthropic` / `gaato/gemini`（绑定 `gaato/mttp_core` HTTP 客户端，无法共享 `ciallo` 的 `ResilientHttpClient` / `TracingHttpClient` / `MockHttpClient` 连接池与追踪上下文）。
- `moonbit-community/sqlite3`（依赖 `moonbitlang/async` 且与 `ciallo-driver-sqlite` 重复 vendoring `sqlite3.c`）。
- `Milky2018/pthread`（作者已在描述中标注 `Don't use it in production!`）。

---

## 5. 结论修正：真正需要自建的基础组件骤减至 2 项

完成 `mooncakes.io` 实盘核验后，原先在 [06-ciallo-feasibility-and-gap-analysis.md](./06-ciallo-feasibility-and-gap-analysis.md) 中列出的 6 类第二层基础库，**有 5 类已在 `mooncakes.io` 上存在零依赖/纯同步的现成轮子**！

真正需要自建的基础设施收敛为极精简的 **2 项**（外加 `ciallo` 框架层的小幅增强）：
1. **基于 `ciallo` `ResilientHttpClient` + `SseDecoder` 的统一 AI 协议客户端（`ciallo-ai` / 内部模块）**：覆盖 OpenAI 兼容 Chat/Embeddings/Rerank、Anthropic Messages、Ollama 与 Cohere/DashScope Rerank（可按需复用 `morning-start/prism` 的协议转换或 `ZSY2221/json_repair` 的结构化修复）。
2. **多租户路径感知向量存储适配层**：在 `Gelisi/moonsearch`（或 `duobei/pounce`）+ `huanguan-Q/roaring` + `ciallo-driver-sqlite` 之上组装 `account_id` / `DirIndex` / ACL / 时间衰减过滤层。
