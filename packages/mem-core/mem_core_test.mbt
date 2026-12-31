///|
test "domain enums round-trip string conversions, weights, and symmetry" {
  // DocKind
  let kinds : Array[@mem_core.DocKind] = [
    CoreMemory,
    Episodic,
    Semantic,
    Resource,
    Skill,
  ]
  for k in kinds {
    assert_eq(@mem_core.DocKind::from_string(k.to_string()), Some(k))
  }
  assert_eq(
    @mem_core.DocKind::from_string("CORE_MEMORY"),
    Some(@mem_core.DocKind::CoreMemory),
  )
  assert_eq(@mem_core.DocKind::from_string("unknown"), None)

  // Origin
  let origins : Array[@mem_core.Origin] = [
    AgentRemember,
    ResourceMount,
    WebImport,
    DreamDerived,
  ]
  for o in origins {
    assert_eq(@mem_core.Origin::from_string(o.to_string()), Some(o))
  }
  assert_eq(@mem_core.Origin::from_string("invalid"), None)

  // TrustClass & trust weights
  assert_eq(@mem_core.TrustClass::OperatorAuthored.trust_weight(), 1.0)
  assert_eq(@mem_core.TrustClass::ModelGenerated.trust_weight(), 1.0)
  assert_eq(@mem_core.TrustClass::ToolResult.trust_weight(), 0.85)
  assert_eq(
    @mem_core.TrustClass::from_string("tool_result"),
    Some(@mem_core.TrustClass::ToolResult),
  )

  // RelationType & symmetry
  assert_true(@mem_core.RelationType::Contradicts.is_symmetric())
  assert_true(@mem_core.RelationType::RelatesTo.is_symmetric())
  assert_false(@mem_core.RelationType::Wikilink.is_symmetric())
  assert_false(@mem_core.RelationType::Supersedes.is_symmetric())
  assert_false(@mem_core.RelationType::Fixes.is_symmetric())
  assert_false(@mem_core.RelationType::PartiallySupersededBy.is_symmetric())
  assert_eq(
    @mem_core.RelationType::from_string("partially_superseded_by"),
    Some(@mem_core.RelationType::PartiallySupersededBy),
  )
}

///|
test "parse_mem_uri parses memories, skills, and resources with backslash normalization" {
  let u1 = @mem_core.parse_mem_uri("mem://~/memories/preferences\\moonbit.md")
  assert_eq(u1.scope, "memories")
  assert_eq(u1.mount_alias, "~")
  assert_eq(u1.rel_path, "memories/preferences/moonbit.md")
  assert_eq(u1.canonical, "mem://~/memories/preferences/moonbit.md")

  let u2 = @mem_core.parse_mem_uri("mem://~/skills/moonbit-agent/SKILL.md")
  assert_eq(u2.scope, "skills")
  assert_eq(u2.mount_alias, "~")
  assert_eq(u2.rel_path, "skills/moonbit-agent/SKILL.md")
  assert_eq(u2.canonical, "mem://~/skills/moonbit-agent/SKILL.md")

  let u3 = @mem_core.parse_mem_uri(
    "mem://resources/cyrene-docs/docs//arch/plan.md/",
  )
  assert_eq(u3.scope, "resources")
  assert_eq(u3.mount_alias, "cyrene-docs")
  assert_eq(u3.rel_path, "docs/arch/plan.md")
  assert_eq(u3.canonical, "mem://resources/cyrene-docs/docs/arch/plan.md")

  let u4 = @mem_core.parse_mem_uri("mem://resources/vault")
  assert_eq(u4.scope, "resources")
  assert_eq(u4.mount_alias, "vault")
  assert_eq(u4.rel_path, "")
  assert_eq(u4.canonical, "mem://resources/vault")
}

///|
test "parse_mem_uri rejects traversal, NUL bytes, bad schemes, and Win32 reserved names" {
  // Path traversal
  let mut rejected_traversal = false
  ignore(@mem_core.parse_mem_uri("mem://~/memories/../secrets.md")) catch {
    @mem_core.UriError::PathTraversal(_) => rejected_traversal = true
    _ => ()
  }
  assert_true(rejected_traversal)

  // NUL byte
  let mut rejected_nul = false
  ignore(@mem_core.parse_mem_uri("mem://~/memories/a\u{0000}b.md")) catch {
    @mem_core.UriError::ControlChar(_) => rejected_nul = true
    _ => ()
  }
  assert_true(rejected_nul)

  // Bad scheme
  let mut rejected_scheme = false
  ignore(@mem_core.parse_mem_uri("file:///etc/passwd")) catch {
    @mem_core.UriError::InvalidScheme(_) => rejected_scheme = true
    _ => ()
  }
  assert_true(rejected_scheme)

  // Win32 reserved names (case-insensitive, with and without extensions)
  let reserved_uris = [
    "mem://~/memories/CON.md", "mem://~/memories/sub/nul", "mem://~/memories/prn.tar.gz",
    "mem://~/memories/aux.txt", "mem://~/memories/COM1.md", "mem://~/memories/lpt9.log",
    "mem://resources/con/readme.md",
  ]
  for uri in reserved_uris {
    let mut rejected = false
    ignore(@mem_core.parse_mem_uri(uri)) catch {
      @mem_core.UriError::ReservedWin32Name(_) => rejected = true
      _ => ()
    }
    assert_true(rejected)
  }

  // Non-reserved names with similar prefixes remain valid
  let ok = @mem_core.parse_mem_uri("mem://~/memories/context/console.md")
  assert_eq(ok.canonical, "mem://~/memories/context/console.md")
}

///|
test "is_short_doc_id, sha256_hex, short_doc_id, and normalize_entity" {
  assert_true(@mem_core.is_short_doc_id("#a1b2c3"))
  assert_true(@mem_core.is_short_doc_id("#09AFef"))
  assert_false(@mem_core.is_short_doc_id("a1b2c3"))
  assert_false(@mem_core.is_short_doc_id("#a1b2c"))
  assert_false(@mem_core.is_short_doc_id("#a1b2c34"))
  assert_false(@mem_core.is_short_doc_id("#a1b2cg"))

  // Known SHA-256 test vector for "abc"
  let digest = @mem_core.sha256_hex("abc")
  assert_eq(
    digest, "ba7816bf8f01cfea414140de5dae2223b00361a396177a9cb410ff61f20015ad",
  )
  assert_eq(@mem_core.short_doc_id(digest), "ba7816")

  // normalize_entity preserves CJK & code symbols, collapses whitespace, strips controls
  assert_eq(
    @mem_core.normalize_entity("  Core/Async\t\n  Ciallo-MCP  "),
    "core/async ciallo-mcp",
  )
  assert_eq(
    @mem_core.normalize_entity(
      "  \u{0000}\u{200b}异步防火墙  SQLite\u{0007}WAL  ",
    ),
    "异步防火墙 sqlitewal",
  )
  // UTF-8 byte cap at 128 on valid scalar boundary (45 CJK chars = 135 bytes -> capped at 42 chars = 126 bytes)
  let long_cjk = "记忆引擎架构测试字符串数据检索系统索引构建模块优化方案验证用例设计规范说明文档标准"
  let capped = @mem_core.normalize_entity(long_cjk + long_cjk)
  assert_true(@utf8.encode(capped).length() <= 128)
  assert_true(@utf8.encode(capped).length() >= 125)
}

///|
test "parse_frontmatter and render_frontmatter handle BOM, CRLF, deterministic round-trip, and 64KiB cap" {
  let raw = "\u{feff}---\r\n" +
    "summary: \"Cyrene core architecture\"\r\n" +
    "category: \"architecture\"\r\n" +
    "doc_kind: semantic\r\n" +
    "pinned: true\r\n" +
    "created_at: \"2026-12-31\"\r\n" +
    "valid_from: 1735689600\r\n" +
    "entities:\r\n" +
    "  - \"core/async\"\r\n" +
    "  - \"异步防火墙\"\r\n" +
    "links:\r\n" +
    "  - rel: \"supersedes\"\r\n" +
    "    target: \"mem://~/memories/old-arch.md\"\r\n" +
    "    detail: \"Replaced legacy runtime\"\r\n" +
    "custom_z: \"last\"\r\n" +
    "custom_a: \"first\"\r\n" +
    "---\r\n" +
    "# Heading\r\nBody line 1\r\nBody line 2\r\n"

  let (fm_opt, body) = @mem_core.parse_frontmatter(raw)
  assert_eq(body, "# Heading\r\nBody line 1\r\nBody line 2\r\n")
  let fm = match fm_opt {
    Some(f) => f
    None => fail("expected frontmatter")
  }
  assert_eq(fm.summary, "Cyrene core architecture")
  assert_eq(fm.category, Some("architecture"))
  assert_eq(fm.doc_kind, Some(@mem_core.DocKind::Semantic))
  assert_true(fm.pinned)
  assert_eq(fm.created_at, Some("2026-12-31"))
  assert_eq(fm.valid_from, Some(1735689600L))
  assert_eq(fm.superseded_at, None)
  assert_eq(fm.superseded_by, None)
  assert_eq(fm.entities, ["core/async", "异步防火墙"])
  let expected_links : Array[@mem_core.FrontmatterLink] = [
    {
      rel: "supersedes",
      target: "mem://~/memories/old-arch.md",
      detail: "Replaced legacy runtime",
    },
  ]
  assert_eq(fm.links, expected_links)
  assert_eq(fm.extra.get("custom_a"), Some("first"))
  assert_eq(fm.extra.get("custom_z"), Some("last"))

  // Deterministic render & round-trip (including stable SHA-256)
  let rendered1 = @mem_core.render_frontmatter(fm)
  let rendered2 = @mem_core.render_frontmatter(fm)
  assert_eq(rendered1, rendered2)
  assert_eq(@mem_core.sha256_hex(rendered1), @mem_core.sha256_hex(rendered2))

  let updated = @mem_core.upsert_frontmatter(raw, fm)
  let (reparsed_opt, reparsed_body) = @mem_core.parse_frontmatter(updated)
  assert_eq(reparsed_opt, Some(fm))
  assert_eq(reparsed_body, body)

  // Document without frontmatter returns (None, body)
  let plain = "\u{feff}# Plain doc\nNo frontmatter here."
  let (none_fm, plain_body) = @mem_core.parse_frontmatter(plain)
  assert_eq(none_fm, None)
  assert_eq(plain_body, "# Plain doc\nNo frontmatter here.")

  // Enforce 64 KiB frontmatter safety cap
  let huge_val = String::make(70000, 'a')
  let huge_doc = "---\nsummary: \"" + huge_val + "\"\n---\nbody"
  let mut too_large = false
  ignore(@mem_core.parse_frontmatter(huge_doc)) catch {
    @mem_core.FrontmatterError::TooLarge(..) => too_large = true
    _ => ()
  }
  assert_true(too_large)
}

///|
async test "YieldBudget resets ops on threshold and estimate_tokens handles ASCII + CJK" {
  let budget = @mem_core.YieldBudget::new(threshold=4)
  budget.tick()
  budget.tick()
  budget.tick()
  assert_eq(budget.ops, 3)
  budget.tick()
  assert_eq(budget.ops, 0)

  assert_eq(@mem_core.estimate_tokens(""), 0)
  assert_eq(@mem_core.estimate_tokens("hello world!"), 3)
  assert_eq(@mem_core.estimate_tokens("记忆引擎架构"), 4)
  assert_eq(@mem_core.estimate_tokens("MoonBit 记忆引擎"), 5)
}

///|
test "load_config_from_toml supports zero-LLM defaults, [mounts.<alias>], and ${ENV} interpolation" {
  let def = @mem_core.default_config()
  assert_eq(def.daemon.host, "127.0.0.1")
  assert_eq(def.daemon.idle_exit_seconds, 1800)
  assert_false(def.embedding.enabled)
  assert_false(def.rerank.enabled)
  assert_false(def.chat.enabled)
  assert_true(def.mounts.is_empty())

  let toml =
    #|[daemon]
    #|host = "127.0.0.1"
    #|idle_exit_seconds = 900
    #|
    #|[mounts.vault]
    #|path = "D:\\notes\\obsidian-vault"
    #|writable = true
    #|context = "Personal notes"
    #|
    #|[mounts.cyrene]
    #|path = "${CYRENE_ROOT}/docs"
    #|writable = false
    #|context = "Cyrene docs"
    #|
    #|[embedding]
    #|enabled = true
    #|base_url = "http://127.0.0.1:11434/v1"
    #|model = "bge-m3"
    #|dimension = 1024
    #|quantization = "int8"
    #|timeout_ms = 1200
    #|
    #|[rerank]
    #|enabled = true
    #|base_url = "https://api.example.com/v1/rerank"
    #|api_key = "${MEM_RERANK_API_KEY}"
    #|model = "BAAI/bge-reranker-v2-m3"
    #|timeout_ms = 2500
    #|
    #|[chat]
    #|enabled = false
    #|api_key = "${UNSET_CHAT_KEY}"
    #|model = "${CHAT_MODEL:-qwen3}"
    #|timeout_ms = 15000
    #|
  let env : Map[String, String] = Map([
    ("CYRENE_ROOT", "D:/project/moonbit/herta-ai/cyrene"),
    ("MEM_RERANK_API_KEY", "rr-secret-token"),
  ])
  let cfg = @mem_core.load_config_from_toml(toml, env)
  assert_eq(cfg.daemon.idle_exit_seconds, 900)
  // Mounts are sorted alphabetically by mount_alias
  assert_eq(cfg.mounts.length(), 2)
  assert_eq(cfg.mounts[0].mount_alias, "cyrene")
  assert_eq(cfg.mounts[0].path, "D:/project/moonbit/herta-ai/cyrene/docs")
  assert_false(cfg.mounts[0].writable)
  assert_eq(cfg.mounts[0].context, "Cyrene docs")
  assert_eq(cfg.mounts[1].mount_alias, "vault")
  assert_eq(cfg.mounts[1].path, "D:/notes/obsidian-vault")
  assert_true(cfg.mounts[1].writable)

  assert_true(cfg.embedding.enabled)
  assert_eq(cfg.embedding.timeout_ms, 1200)
  assert_true(cfg.rerank.enabled)
  assert_eq(cfg.rerank.api_key, "rr-secret-token")
  assert_eq(cfg.chat.api_key, "")
  assert_eq(cfg.chat.model, "qwen3")

  // Direct interpolate_env_json test on nested arrays & objects
  let sample = @json.Json::object(
    Map([
      (
        "urls",
        @json.Json::array([
          @json.Json::string("http://${HOST}:8080"),
          @json.Json::string("${MISSING}"),
        ]),
      ),
    ]),
  )
  let interpolated = @mem_core.interpolate_env_json(
    sample,
    Map([("HOST", "localhost")]),
  )
  assert_eq(
    interpolated,
    @json.Json::object(
      Map([
        (
          "urls",
          @json.Json::array([
            @json.Json::string("http://localhost:8080"),
            @json.Json::string(""),
          ]),
        ),
      ]),
    ),
  )

  // Custom [storage] paths with ${ENV} expansion and default fallback
  let storage_toml =
    #|[storage]
    #|memories_dir = "${VAULT_ROOT}\\memories\\"
    #|data_dir = "D:/cyrene-data/"
    #|
  let scfg = @mem_core.load_config_from_toml(
    storage_toml,
    Map([("VAULT_ROOT", "D:/notes/obsidian")]),
  )
  assert_eq(
    scfg.resolve_memories_dir("C:/Users/alice/.herta-ai/cyrene"),
    "D:/notes/obsidian/memories",
  )
  assert_eq(
    scfg.resolve_data_dir("C:/Users/alice/.herta-ai/cyrene"),
    "D:/cyrene-data",
  )
  let dcfg = @mem_core.default_config()
  assert_eq(
    dcfg.resolve_memories_dir("C:/Users/alice/.herta-ai/cyrene"),
    "C:/Users/alice/.herta-ai/cyrene/memories",
  )
  assert_eq(
    dcfg.resolve_data_dir("C:/Users/alice/.herta-ai/cyrene"),
    "C:/Users/alice/.herta-ai/cyrene/data",
  )
}
