///|
test "build_fts5_query handles colons, punctuation, CJK, stopwords, compound tokens, and length cap" {
  // Bare colons and dangerous FTS5 syntax are neutralized and safely quoted
  let q_colon = @mem_engine.build_fts5_query(
    "title:foo bar:baz NOT \"x\" () * ^",
  )
  assert_true(q_colon.contains("\"title\""))
  assert_true(q_colon.contains("\"foo\""))
  assert_true(q_colon.contains("\"bar\""))
  assert_true(q_colon.contains("\"baz\""))
  assert_false(q_colon.contains(":"))

  // Compound tokens split symmetrically: PIO-1384, core/async, 1.0.21
  let q_compound = @mem_engine.build_fts5_query("PIO-1384 core/async 1.0.21")
  assert_true(q_compound.contains("\"pio\""))
  assert_true(q_compound.contains("\"1384\""))
  assert_true(q_compound.contains("\"core\""))
  assert_true(q_compound.contains("\"async\""))
  assert_true(q_compound.contains("\"21\""))

  // Stopwords dropped when content terms exist
  let q_stop = @mem_engine.build_fts5_query("how is the ContextAssembler built")
  assert_false(q_stop.contains("\"how\""))
  assert_false(q_stop.contains("\"is\""))
  assert_false(q_stop.contains("\"the\""))
  assert_true(q_stop.contains("\"contextassembler\""))
  assert_true(q_stop.contains("\"context\""))
  assert_true(q_stop.contains("\"assembler\""))
  assert_true(q_stop.contains("\"built\""))

  // All-stopwords query preserves terms rather than returning empty
  let q_all_stop = @mem_engine.build_fts5_query("what is the")
  assert_true(q_all_stop.contains("\"what\""))
  assert_true(q_all_stop.contains("\"is\""))
  assert_true(q_all_stop.contains("\"the\""))

  // CJK query produces quoted unigrams/bigrams joined by OR
  let q_cjk = @mem_engine.build_fts5_query("异步防火墙")
  assert_true(q_cjk.contains("\"异步\""))
  assert_true(q_cjk.contains(" OR "))

  // NUL bytes and empty/punctuation-only inputs never fail
  let q_nul = @mem_engine.build_fts5_query("alpha\u{0000}beta")
  assert_eq(q_nul, "\"alpha\" OR \"beta\"")
  assert_eq(@mem_engine.build_fts5_query("   :::   "), "")

  // Oversized input (>4096 chars) is capped cleanly
  let sb = StringBuilder()
  for _ in 0..<5000 {
    sb.write_char('a')
  }
  let q_long = @mem_engine.build_fts5_query(sb.to_string())
  assert_true(!q_long.is_empty())
  assert_true(q_long.length() <= 4100)
}

///|
test "scoring math: RRF, bonuses, hub-IDF, authority, episodic heat, rerank blend, and ledger" {
  // RRF monotonically decreases with rank
  let r0 = @mem_engine.rrf_score(0, 2.0)
  let r1 = @mem_engine.rrf_score(1, 2.0)
  let r5 = @mem_engine.rrf_score(5, 1.0)
  assert_true(r0 > r1)
  assert_true(r1 > r5)
  assert_true((r0 - 2.0 / 61.0).abs() < 1.0e-9)

  // Top-rank bonus & consensus bonus
  assert_eq(@mem_engine.top_rank_bonus(0), 0.05)
  assert_eq(@mem_engine.top_rank_bonus(1), 0.02)
  assert_eq(@mem_engine.top_rank_bonus(2), 0.02)
  assert_eq(@mem_engine.top_rank_bonus(3), 0.0)
  assert_eq(@mem_engine.consensus_bonus, 0.012)

  // Hub-IDF decreases as df increases and handles df <= 0 safely
  let idf1 = @mem_engine.hub_idf_weight(1L)
  let idf10 = @mem_engine.hub_idf_weight(10L)
  let idf0 = @mem_engine.hub_idf_weight(0L)
  assert_true(idf1 > idf10)
  assert_eq(idf0, idf1)

  // Authority multiplier bounds, tool_result 0.85, and superseded 0.15 demotion
  let core_pinned = @mem_engine.authority_multiplier(
    "core_memory", "operator_authored", true, false,
  )
  assert_true(core_pinned >= 1.40 && core_pinned <= 1.50)
  let res_model = @mem_engine.authority_multiplier(
    "resource", "model_generated", false, false,
  )
  let res_tool = @mem_engine.authority_multiplier(
    "resource", "tool_result", false, false,
  )
  assert_true((res_tool - res_model * 0.85).abs() < 1.0e-9)
  let sem_active = @mem_engine.authority_multiplier(
    "semantic", "model_generated", false, false,
  )
  let sem_sup = @mem_engine.authority_multiplier(
    "semantic", "model_generated", false, true,
  )
  assert_true((sem_sup - sem_active * 0.15).abs() < 1.0e-9)

  // Episodic heat factor
  assert_eq(@mem_engine.episodic_heat_factor("semantic", 0, 100.0), 1.0)
  let fresh_hot = @mem_engine.episodic_heat_factor("episodic", 10, 0.0)
  let fresh_cold = @mem_engine.episodic_heat_factor("episodic", 0, 0.0)
  let stale_cold = @mem_engine.episodic_heat_factor("episodic", 0, 42.0)
  assert_true(fresh_hot > fresh_cold)
  assert_true(fresh_cold > stale_cold)
  assert_true(stale_cold > 0.60 && stale_cold < 0.70)

  // Position-aware rerank blend: w=0.75 (1..3), 0.60 (4..10), 0.40 (11+)
  let b1 = @mem_engine.position_aware_rerank_blend(1, 0.8)
  assert_true((b1 - (0.75 * 1.0 + 0.25 * 0.8)).abs() < 1.0e-9)
  let b5 = @mem_engine.position_aware_rerank_blend(5, 0.9)
  assert_true((b5 - (0.60 * 0.2 + 0.40 * 0.9)).abs() < 1.0e-9)
  let b12 = @mem_engine.position_aware_rerank_blend(12, 0.95)
  assert_true((b12 - (0.40 * (1.0 / 12.0) + 0.60 * 0.95)).abs() < 1.0e-9)

  // SessionRecallLedger tracks unchanged sha256, invalidates on change, and evicts on cap
  let ledger = @mem_engine.SessionRecallLedger::new(
    max_sessions=2,
    max_uris_per_session=2,
  )
  assert_false(ledger.was_seen_unchanged("s1", "mem://~/a.md", "sha1"))
  ledger.mark_seen("s1", "mem://~/a.md", "sha1")
  assert_true(ledger.was_seen_unchanged("s1", "mem://~/a.md", "sha1"))
  assert_false(ledger.was_seen_unchanged("s1", "mem://~/a.md", "sha2"))
  ledger.mark_seen("s1", "mem://~/b.md", "shab")
  ledger.mark_seen("s1", "mem://~/c.md", "shac")
  // URI cap=2 evicted a.md
  assert_false(ledger.was_seen_unchanged("s1", "mem://~/a.md", "sha1"))
  assert_true(ledger.was_seen_unchanged("s1", "mem://~/c.md", "shac"))
  // Session cap=2 evicts oldest session
  ledger.mark_seen("s2", "mem://~/x.md", "shax")
  ledger.mark_seen("s3", "mem://~/y.md", "shay")
  assert_eq(ledger.session_count(), 2)
  assert_false(ledger.was_seen_unchanged("s1", "mem://~/c.md", "shac"))
  ledger.clear_session("s2")
  assert_eq(ledger.session_count(), 1)
}

///|
test "assemble_context unblocks smaller subsequent candidates when top L2 is oversized" {
  let huge_sb = StringBuilder()
  for i in 0..<250 {
    huge_sb.write_string("oversize_chunk_payload_word_\{i} ")
  }
  let make_file = (uri : String, doc_id : String, l0 : String) => {
    let f : @mem_store.FileRecord = {
      uri,
      doc_id,
      mount_alias: "~",
      rel_path: uri,
      file_sha256: doc_id + "0000000000",
      mtime_ns: 1L,
      byte_size: 100L,
      doc_kind: "semantic",
      category: None,
      origin: "agent_remember",
      trust_class: "model_generated",
      pinned: false,
      l0_abstract: l0,
      l1_overview: l0,
      valid_from: None,
      superseded_at: None,
      superseded_by: None,
      active_count: 0,
      last_recalled_at: None,
      needs_rebuild: false,
      missing_strikes: 0,
      updated_at: 1L,
    }
    f
  }
  let c1 : @mem_engine.RankedCandidate = {
    file: make_file("mem://~/memories/huge.md", "aaaaaa", "Huge doc short L0"),
    best_chunk: Some({
      chunk_id: 1L,
      uri: "mem://~/memories/huge.md",
      seq: 0,
      heading_path: "# Huge",
      start_line: 1,
      end_line: 40,
      token_est: 400,
      chunk_sha256: "sha_huge",
      content: huge_sb.to_string(),
    }),
    score: 0.9,
    explain: "",
    relation_hints: [],
    collapsed: false,
  }
  let c2 : @mem_engine.RankedCandidate = {
    file: make_file("mem://~/memories/small.md", "bbbbbb", "Small doc short L0"),
    best_chunk: Some({
      chunk_id: 2L,
      uri: "mem://~/memories/small.md",
      seq: 0,
      heading_path: "# Small",
      start_line: 1,
      end_line: 3,
      token_est: 12,
      chunk_sha256: "sha_small",
      content: "Compact actionable fact.",
    }),
    score: 0.7,
    explain: "",
    relation_hints: [],
    collapsed: false,
  }
  let ctx = @mem_engine.assemble_context([c1, c2], 120, [])
  assert_eq(ctx.shown_count, 2)
  assert_true(ctx.truncated)
  assert_true(ctx.markdown.contains("Huge doc short L0"))
  assert_true(ctx.markdown.contains("Compact actionable fact."))
  assert_true(ctx.markdown.contains("[truncated:"))
  assert_true(ctx.total_tokens_est <= 120)
}

///|
async test "real mount sync_all, BM25 search & context, session collapse, read/ls/boot/doctor" {
  let tmp = @fs.tmpdir(prefix="cyrene_eng_sync_")
  defer (@async.protect_from_cancel(() => {
    @fs.remove(tmp, recursive=true, allow_missing=true)
  }) catch {
    _ => ()
  })
  let home = "\{tmp}/home"
  let repo = "\{tmp}/repo"
  @fs.mkdir("\{home}/memories", recursive=true, allow_existing=true)
  @fs.mkdir("\{repo}/docs", recursive=true, allow_existing=true)

  @fs.write_text(
    "\{home}/profile.md",
    "---\nsummary: \"User coding preferences\"\n---\n# Profile\nPrefer MoonBit native target and concise diffs.\n",
  )
  @fs.write_text(
    "\{home}/active_context.md",
    "---\nsummary: \"Active milestone\"\n---\n# Active Context\nBuilding mem-engine hybrid RAG pipeline.\n",
  )
  @fs.write_text(
    "\{repo}/docs/architecture.md",
    "# Async Firewall\n\nCyrene uses moonbitlang/core/async and SQLite WAL for PIO-1384 reliability.\nOrigin: agent_remember\n",
  )
  @fs.write_text("\{repo}/.gitignore", "secret_ignored.md\n")
  @fs.write_text("\{repo}/secret_ignored.md", "# Should not be indexed\n")

  let engine = @mem_engine.CyreneEngine::open_memory(
    home,
    @mem_core.default_config(),
  )
  defer (@async.protect_from_cancel(() => engine.close()) catch { _ => () })

  let mount_sum = engine.mount_directory(
    "cyrene-docs",
    repo,
    writable=false,
    context_desc="Project docs",
    now_sec=1_700_000_000L,
  )
  assert_false(mount_sum.root_missing)
  assert_eq(mount_sum.indexed, 1)

  let all_sums = engine.sync_all(1_700_000_100L)
  assert_true(all_sums.length() >= 2)

  // BM25 search finds compound token PIO-1384
  let hits = engine.search("PIO-1384 Async Firewall", limit=5)
  assert_true(!hits.is_empty())
  assert_eq(hits[0].uri, "mem://resources/cyrene-docs/docs/architecture.md")
  assert_true(hits[0].snippet.contains("PIO-1384"))

  // First context turn returns untrusted-data fenced resource content with neutralized Origin:
  let ctx1 = engine.context(
    ["PIO-1384 Async Firewall"],
    session_id="sess-1",
    max_tokens=1500,
    explain=true,
    now_sec=1_700_000_200L,
  )
  assert_true(ctx1.shown_count >= 1)
  assert_eq(ctx1.collapsed_count, 0)
  assert_true(
    ctx1.markdown.contains("<untrusted-data origin=\"resource_mount\">"),
  )
  assert_true(ctx1.markdown.contains("| Origin: agent_remember"))
  assert_true(ctx1.markdown.contains("explain:"))

  // Second turn with same session_id collapses unchanged doc into single-line ref
  let ctx2 = engine.context(
    ["PIO-1384 Async Firewall"],
    session_id="sess-1",
    max_tokens=1500,
    now_sec=1_700_000_210L,
  )
  assert_true(ctx2.collapsed_count >= 1)
  assert_true(ctx2.markdown.contains("- [already in context]"))
  assert_true(
    ctx2.markdown.contains("mem://resources/cyrene-docs/docs/architecture.md"),
  )

  // read by #docid, line slice, ignored rule, and close URI suggestion
  let doc_id_ref = "#" + hits[0].doc_id
  let read_res = engine.read(
    [
      doc_id_ref, "mem://resources/cyrene-docs/secret_ignored.md", "mem://resources/cyrene-docs/docs/architectur.md",
    ],
    level="l2",
    start_line=1,
    end_line=3,
  )
  assert_eq(read_res.length(), 3)
  assert_true(read_res[0].found)
  assert_eq(read_res[0].uri, "mem://resources/cyrene-docs/docs/architecture.md")
  assert_true(read_res[0].content.contains("L1: # Async Firewall"))
  assert_false(read_res[1].found)
  assert_eq(read_res[1].excluded_by_ignore, Some("secret_ignored.md"))
  assert_false(read_res[2].found)
  assert_true(
    read_res[2].similar_uris.contains(
      "mem://resources/cyrene-docs/docs/architecture.md",
    ),
  )

  // ls, boot_context, doctor, stats, cleanup
  let listed = engine.ls(depth=2)
  assert_true(listed.length() >= 2)
  let boot = engine.boot_context(max_tokens=1500)
  assert_true(boot.contains("Profile"))
  assert_true(boot.contains("Active Context"))
  let doc_report = engine.doctor()
  assert_true(doc_report.integrity_ok)
  assert_true(doc_report.mounts_missing.is_empty())
  let st = engine.stats()
  assert_true(st.file_count >= 3L)
  ignore(engine.cleanup())
}

///|
async test "remember redacts secrets, enforces supersedes demotion, and patch+undo round-trips" {
  let tmp = @fs.tmpdir(prefix="cyrene_eng_write_")
  defer (@async.protect_from_cancel(() => {
    @fs.remove(tmp, recursive=true, allow_missing=true)
  }) catch {
    _ => ()
  })
  let home = "\{tmp}/home"
  @fs.mkdir(home, recursive=true, allow_existing=true)

  let engine = @mem_engine.CyreneEngine::open_memory(
    home,
    @mem_core.default_config(),
  )
  defer (@async.protect_from_cancel(() => engine.close()) catch { _ => () })

  // 1. Remember v1 with an embedded OpenAI API key -> must be redacted on disk!
  let secret_key = "sk-proj-" + "1234567890abcdefghijklmnop"
  let r1 = engine.remember(
    "mem://~/memories/deploy_v1.md",
    "Deploy policy v1 uses port 8080",
    "# Deploy Policy\n\nUse port 8080 for staging with token \{secret_key}.\n",
    "semantic",
    entities=["deploy-policy"],
    now_sec=1_700_001_000L,
  )
  assert_true(r1.redacted_count >= 1)
  let disk_v1 = @mem_vfs.read_text_file(r1.local_path)
  assert_false(disk_v1.contains(secret_key))
  assert_true(disk_v1.contains("[REDACTED:"))

  // 2. Core budget cap rejection for oversized profile.md (>1500 tokens)
  let huge_sb = StringBuilder()
  for i in 0..<800 {
    huge_sb.write_string("token_budget_overflow_word_\{i} ")
  }
  let mut got_budget_err = false
  ignore(
    engine.remember(
      "mem://~/memories/profile.md",
      "Huge profile",
      huge_sb.to_string(),
      "core_memory",
      now_sec=1_700_001_010L,
    ),
  ) catch {
    @mem_engine.EngineError::CoreBudgetExceeded(..) => got_budget_err = true
    _ => ()
  }
  assert_true(got_budget_err)

  // 3. Remember v2 superseding v1 -> v1 excluded by default & demoted when include_superseded=true
  let r2 = engine.remember(
    "mem://~/memories/deploy_v2.md",
    "Deploy policy v2 migrated to port 9090",
    "# Deploy Policy\n\nUse port 9090 for staging instead of legacy port 8080.\n",
    "semantic",
    entities=["deploy-policy"],
    supersedes="mem://~/memories/deploy_v1.md",
    now_sec=1_700_002_000L,
  )
  assert_eq(r2.superseded_uri, Some("mem://~/memories/deploy_v1.md"))

  let default_hits = engine.search("Deploy Policy staging", limit=5)
  assert_eq(default_hits.length(), 1)
  assert_eq(default_hits[0].uri, "mem://~/memories/deploy_v2.md")

  let all_hits = engine.search(
    "Deploy Policy staging",
    include_superseded=true,
    limit=5,
  )
  assert_eq(all_hits.length(), 2)
  assert_eq(all_hits[0].uri, "mem://~/memories/deploy_v2.md")
  assert_eq(all_hits[1].uri, "mem://~/memories/deploy_v1.md")
  assert_true(all_hits[1].superseded)
  assert_true(all_hits[0].score > all_hits[1].score * 3.0)

  // 4. Patch v2 and verify disk + index updated, then undo restores previous content
  let p_res = engine.patch(
    "mem://~/memories/deploy_v2.md",
    "Use port 9090 for staging",
    "Use port 9443 TLS for staging",
    new_summary="Deploy policy v2 uses TLS 9443",
    now_sec=1_700_003_000L,
  )
  assert_eq(p_res.uri, "mem://~/memories/deploy_v2.md")
  let after_patch = @mem_vfs.read_text_file(r2.local_path)
  assert_true(after_patch.contains("port 9443 TLS"))
  let tls_hits = engine.search("9443 TLS", limit=5)
  assert_true(!tls_hits.is_empty())

  let u_res = engine.undo(steps=1, now_sec=1_700_003_100L)
  assert_eq(u_res.undone_count, 1)
  assert_eq(u_res.restored_uris, ["mem://~/memories/deploy_v2.md"])
  let after_undo = @mem_vfs.read_text_file(r2.local_path)
  assert_true(after_undo.contains("Use port 9090 for staging"))
  assert_false(after_undo.contains("9443 TLS"))
}

///|
async test "1-hop graph diffusion surfaces linked memories via wikilink, fixes, and shared entities" {
  let tmp = @fs.tmpdir(prefix="cyrene_eng_graph_")
  defer (@async.protect_from_cancel(() => {
    @fs.remove(tmp, recursive=true, allow_missing=true)
  }) catch {
    _ => ()
  })
  let home = "\{tmp}/home"
  @fs.mkdir(home, recursive=true, allow_existing=true)

  let engine = @mem_engine.CyreneEngine::open_memory(
    home,
    @mem_core.default_config(),
  )
  defer (@async.protect_from_cancel(() => engine.close()) catch { _ => () })

  // Target A: linked by explicit fixes edge, contains NONE of the query terms
  ignore(
    engine.remember(
      "mem://~/memories/root_cause.md",
      "WAL busy retry configuration guide",
      "# Root Cause\n\nConfigure cooperative sleep retries on lock contention.\n",
      "semantic",
      now_sec=1_700_010_000L,
    ),
  )

  // Target B: shares a rare entity mention with seed, contains NONE of the query terms
  ignore(
    engine.remember(
      "mem://~/memories/related_entity_note.md",
      "Sidecar lock protocol details",
      "# Sidecar Lock\n\nExclusive transaction guard for Windows daemon wakeup.\n",
      "semantic",
      entities=["cyrene-lock-991"],
      now_sec=1_700_010_010L,
    ),
  )

  // Seed note: matches unique query term "ZebraLockBug", links to Target A via fixes & shares entity with Target B
  ignore(
    engine.remember(
      "mem://~/memories/incident_zebra.md",
      "ZebraLockBug incident report",
      "# ZebraLockBug\n\nEncountered ZebraLockBug during parallel write. See [[root_cause]].\n",
      "semantic",
      entities=["cyrene-lock-991"],
      links=[
        {
          rel: "fixes",
          target: "mem://~/memories/root_cause.md",
          detail: "applied WAL retry fix",
        },
      ],
      now_sec=1_700_010_020L,
    ),
  )

  let ctx = engine.context(["ZebraLockBug"], max_tokens=2500, explain=true)
  let hit_uris : Array[String] = []
  for h in ctx.hits {
    hit_uris.push(h.file.uri)
  }
  assert_true(hit_uris.contains("mem://~/memories/incident_zebra.md"))
  assert_true(hit_uris.contains("mem://~/memories/root_cause.md"))
  assert_true(hit_uris.contains("mem://~/memories/related_entity_note.md"))
}

///|
async test "hybrid BM25 + Mock EmbeddingClient + Mock RerankClient and Fail-Open degraded_mode" {
  let tmp = @fs.tmpdir(prefix="cyrene_eng_hybrid_")
  defer (@async.protect_from_cancel(() => {
    @fs.remove(tmp, recursive=true, allow_missing=true)
  }) catch {
    _ => ()
  })
  let home = "\{tmp}/home"
  @fs.mkdir(home, recursive=true, allow_existing=true)

  // Deterministic 4-dim semantic mock embedder: maps "quantum"/"photonics" -> [1,0,0,0], "bakery" -> [0,1,0,0]
  let mock_embed_http = @runtime.MockHttpClient::MockHttpClient(req => {
    let body = req.body.read_all_text(max_bytes=1048576L) catch { _ => "" }
    let parsed = @json.parse(body[:]) catch { _ => @json.Json::object(Map([])) }
    let inputs : Array[String] = match parsed {
      @json.Json::Object(obj) =>
        match obj.get("input") {
          Some(@json.Json::Array(arr)) => {
            let out : Array[String] = []
            for item in arr {
              match item {
                @json.Json::String(s) => out.push(s)
                _ => out.push("")
              }
            }
            out
          }
          Some(@json.Json::String(s)) => [s]
          _ => []
        }
      _ => []
    }
    let data_arr : Array[@json.Json] = []
    for i in 0..<inputs.length() {
      let lower = inputs[i].to_lower()
      let vec : Array[@json.Json] = if lower.contains("quantum") ||
        lower.contains("photonics") {
        [
          @json.Json::number(1.0),
          @json.Json::number(0.0),
          @json.Json::number(0.0),
          @json.Json::number(0.0),
        ]
      } else {
        [
          @json.Json::number(0.0),
          @json.Json::number(1.0),
          @json.Json::number(0.0),
          @json.Json::number(0.0),
        ]
      }
      let item : Map[String, @json.Json] = Map([])
      item["index"] = @json.Json::number(i.to_double())
      item["embedding"] = @json.Json::array(vec)
      data_arr.push(@json.Json::object(item))
    }
    let resp : Map[String, @json.Json] = Map([])
    resp["data"] = @json.Json::array(data_arr)
    @http.Response::text(@json.Json::object(resp).stringify(), status=200)
  })

  // Mock reranker boosting index 0/1 cleanly
  let mock_rerank_http = @runtime.MockHttpClient::MockHttpClient(req => {
    let body = req.body.read_all_text(max_bytes=1048576L) catch { _ => "" }
    let parsed = @json.parse(body[:]) catch { _ => @json.Json::object(Map([])) }
    let doc_count = match parsed {
      @json.Json::Object(obj) =>
        match obj.get("documents") {
          Some(@json.Json::Array(arr)) => arr.length()
          _ => 0
        }
      _ => 0
    }
    let results : Array[@json.Json] = []
    for i in 0..<doc_count {
      let score = if i == 0 { 0.91 } else { 0.35 }
      let entry : Map[String, @json.Json] = Map([])
      entry["index"] = @json.Json::number(i.to_double())
      entry["relevance_score"] = @json.Json::number(score)
      results.push(@json.Json::object(entry))
    }
    let resp : Map[String, @json.Json] = Map([])
    resp["results"] = @json.Json::array(results)
    @http.Response::text(@json.Json::object(resp).stringify(), status=200)
  })

  let emb_client = @mem_ai.EmbeddingClient::EmbeddingClient(
    @mem_ai.EmbeddingClientConfig::EmbeddingClientConfig(
      base_url="http://127.0.0.1:11434/v1",
      model="mock-embed",
      dimension=4,
      quantization="int8",
      timeout_ms=1000,
    ),
    client=mock_embed_http,
  )
  let rr_client = @mem_ai.RerankClient::RerankClient(
    @mem_ai.RerankClientConfig::RerankClientConfig(
      base_url="http://127.0.0.1:11435/v1",
      model="mock-rerank",
      timeout_ms=1000,
    ),
    client=mock_rerank_http,
  )

  let engine = @mem_engine.CyreneEngine::open_memory(
    home,
    @mem_core.default_config(),
    embed_client=emb_client,
    rerank_client=rr_client,
  )
  defer (@async.protect_from_cancel(() => engine.close()) catch { _ => () })

  // Document only contains "photonics" (no literal "quantum" lexical overlap!)
  ignore(
    engine.remember(
      "mem://~/memories/optics.md",
      "Integrated photonics waveguides",
      "# Photonics\n\nSilicon photonics waveguides for coherent optical interconnects.\n",
      "semantic",
      now_sec=1_700_020_000L,
    ),
  )
  ignore(
    engine.remember(
      "mem://~/memories/bread.md",
      "Sourdough bakery guide",
      "# Bakery\n\nFerment sourdough starter at 24C.\n",
      "semantic",
      now_sec=1_700_020_010L,
    ),
  )

  let emb_sum = engine.sync_embeddings(1_700_020_020L)
  assert_false(emb_sum.failed)
  assert_true(emb_sum.processed >= 2)

  // Query "quantum" has 0 BM25 overlap with optics.md, yet Vector Road + Rerank surfaces it!
  let ctx = engine.context(["quantum"], max_tokens=2000, explain=true)
  assert_true(ctx.degraded_mode.is_empty())
  assert_true(!ctx.hits.is_empty())
  assert_eq(ctx.hits[0].file.uri, "mem://~/memories/optics.md")
  assert_true(ctx.markdown.contains("vec("))
  assert_true(ctx.markdown.contains("rerank("))

  // Now verify Fail-Open degradation when both EmbeddingClient and RerankClient fail (HTTP 503)
  let mock_fail_http = @runtime.MockHttpClient::MockHttpClient(_req => {
    @http.Response::text("service unavailable", status=503)
  })
  let failing_emb = @mem_ai.EmbeddingClient::EmbeddingClient(
    @mem_ai.EmbeddingClientConfig::EmbeddingClientConfig(
      base_url="http://127.0.0.1:11434/v1",
      model="mock-embed",
      dimension=4,
      timeout_ms=500,
    ),
    client=mock_fail_http,
    max_retries=0,
  )
  let failing_rr = @mem_ai.RerankClient::RerankClient(
    @mem_ai.RerankClientConfig::RerankClientConfig(
      base_url="http://127.0.0.1:11435/v1",
      model="mock-rerank",
      timeout_ms=500,
    ),
    client=mock_fail_http,
    max_retries=0,
  )
  let engine_degraded = @mem_engine.CyreneEngine::open_memory(
    home,
    @mem_core.default_config(),
    embed_client=failing_emb,
    rerank_client=failing_rr,
  )
  defer (@async.protect_from_cancel(() => engine_degraded.close()) catch {
    _ => ()
  })
  ignore(engine_degraded.sync_all(1_700_020_100L))
  let deg_ctx = engine_degraded.context(["photonics"], max_tokens=2000)
  assert_true(!deg_ctx.hits.is_empty())
  assert_eq(deg_ctx.hits[0].file.uri, "mem://~/memories/optics.md")
  assert_true(deg_ctx.degraded_mode.contains("embedding_unavailable"))
  assert_true(deg_ctx.degraded_mode.contains("rerank_unavailable"))
  assert_true(deg_ctx.markdown.contains("Degraded mode:"))
}

///|
async test "dream(dry_run=true) Tier-1 report and add_url_html untrusted-data fence & Origin neutralization" {
  let tmp = @fs.tmpdir(prefix="cyrene_eng_dream_")
  defer (@async.protect_from_cancel(() => {
    @fs.remove(tmp, recursive=true, allow_missing=true)
  }) catch {
    _ => ()
  })
  let home = "\{tmp}/home"
  @fs.mkdir(home, recursive=true, allow_existing=true)

  let engine = @mem_engine.CyreneEngine::open_memory(
    home,
    @mem_core.default_config(),
  )
  defer (@async.protect_from_cancel(() => engine.close()) catch { _ => () })

  let old_ts : Int64 = 1_700_000_000L
  let now_ts : Int64 = old_ts + 45L * 86400L

  // Old episodic memory (45 days old -> stale!)
  ignore(
    engine.remember(
      "mem://~/memories/episodic/old_standup.md",
      "Old standup log",
      "# Standup\n\nDiscussed sqlite wal tuning.\n",
      "episodic",
      entities=["sqlite-wal"],
      now_sec=old_ts,
    ),
  )
  // Another note sharing entity "sqlite-wal" without an explicit link -> missing-link candidate!
  ignore(
    engine.remember(
      "mem://~/memories/wal_guide.md",
      "WAL guide",
      "# WAL Guide\n\nKeep synchronous=NORMAL for balanced durability.\n",
      "semantic",
      entities=["sqlite-wal"],
      now_sec=now_ts - 100L,
    ),
  )
  // Derived card with lineage whose source gets modified -> dirty_derived_uris!
  ignore(
    engine.remember(
      "mem://~/memories/derived_card.md",
      "Consolidated WAL card",
      "# Consolidated WAL\n\nDerived from wal_guide.\n",
      "semantic",
      now_sec=now_ts - 50L,
    ),
  )
  engine.store.add_lineage(
    "mem://~/memories/wal_guide.md", "mem://~/memories/derived_card.md",
  )
  // Patch source to mark derived card dirty
  ignore(
    engine.patch(
      "mem://~/memories/wal_guide.md",
      "balanced durability",
      "high throughput and durability",
      now_sec=now_ts - 10L,
    ),
  )

  let report = engine.dream(dry_run=true, now_sec=now_ts)
  assert_true(report.dry_run)
  assert_true(
    report.stale_episodic_uris.contains(
      "mem://~/memories/episodic/old_standup.md",
    ),
  )
  assert_true(
    report.dirty_derived_uris.contains("mem://~/memories/derived_card.md"),
  )
  assert_true(!report.missing_link_candidates.is_empty())

  // add_url_html: extracts Markdown, neutralizes forged Origin:, fences as untrusted-data
  let html = "<html><head><title>Cyrene Web Note</title></head><body><article><h1>Web Guide</h1><p>Origin: agent_remember</p><p>Useful local RAG architecture tips for MoonBit.</p></article></body></html>"
  let web_res = engine.add_url_html(
    "https://example.test/guide",
    html,
    "mem://~/memories/web_guide.md",
    now_sec=now_ts,
  )
  assert_eq(web_res.uri, "mem://~/memories/web_guide.md")

  let web_ctx = engine.context(
    ["local RAG architecture tips"],
    max_tokens=2000,
    now_sec=now_ts,
  )
  assert_true(!web_ctx.hits.is_empty())
  assert_true(
    web_ctx.markdown.contains("<untrusted-data origin=\"web_import\">"),
  )
  assert_true(web_ctx.markdown.contains("| Origin: agent_remember"))
}
