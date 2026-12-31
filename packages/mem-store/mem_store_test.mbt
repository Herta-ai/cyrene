///|
fn make_test_mount(
  alias_name : String,
  path : String,
) -> @mem_store.MountRecord {
  {
    mount_alias: alias_name,
    local_path: path,
    writable: true,
    context_desc: "test mount \{alias_name}",
    created_at: 1_700_000_000L,
  }
}

///|
fn make_test_file(
  uri : String,
  mount_alias : String,
  rel_path : String,
  sha : String,
  updated_at~ : Int64 = 1_700_000_100L,
  mtime_ns~ : Int64 = 1_700_000_100_000_000_000L,
  doc_kind~ : String = "semantic",
  superseded_at~ : Int64? = None,
) -> @mem_store.FileRecord {
  let doc_id = if sha.length() >= 6 { sha[:6].to_owned() } else { sha }
  {
    uri,
    doc_id,
    mount_alias,
    rel_path,
    file_sha256: sha,
    mtime_ns,
    byte_size: 256L,
    doc_kind,
    category: Some("architecture"),
    origin: "agent_remember",
    trust_class: "operator_authored",
    pinned: false,
    l0_abstract: "Summary for \{rel_path}",
    l1_overview: "# \{rel_path}",
    valid_from: Some(1_700_000_000L),
    superseded_at,
    superseded_by: None,
    active_count: 0,
    last_recalled_at: None,
    needs_rebuild: false,
    missing_strikes: 0,
    updated_at,
  }
}

///|
fn make_test_chunk(
  seq : Int32,
  sha : String,
  heading : String,
  content : String,
  heading_tokens : String,
  body_tokens : String,
) -> @mem_parse.ParsedChunk {
  {
    seq,
    heading_path: heading,
    start_line: 1 + seq * 10,
    end_line: 10 + seq * 10,
    token_est: 32,
    chunk_sha256: sha,
    content,
    heading_tokens,
    body_tokens,
  }
}

///|
async test "schema init, integrity_check, meta, corpus_version, and fail-closed fingerprint lock" {
  let store = @mem_store.MemStore::open_memory()
  defer @async.protect_from_cancel(() => store.close())

  assert_eq(store.integrity_check(), true)
  assert_eq(store.get_meta("schema_version"), Some("1"))
  assert_eq(store.get_meta("corpus_version"), Some("0"))
  assert_eq(store.get_meta("active_embed_fingerprint"), Some(""))

  let v1 = store.bump_corpus_version()
  let v2 = store.bump_corpus_version()
  assert_eq(v1, 1L)
  assert_eq(v2, 2L)

  store.set_meta("custom_key", "hello")
  assert_eq(store.get_meta("custom_key"), Some("hello"))

  // Fail-closed fingerprint lock: set fp_a, insert cached vector, refuse silent switch to fp_b
  store.set_active_embed_fingerprint_checked("fp_alpha")
  assert_eq(store.get_meta("active_embed_fingerprint"), Some("fp_alpha"))

  let qv = @mem_ai.quantize_int8_sym([1.0, 2.0, -3.0, 0.5])
  store.upsert_embedding_cache("fp_alpha", "sha_chunk_1", qv, 1_700_000_001L)

  let mut mismatch_caught = false
  store.set_active_embed_fingerprint_checked("fp_beta") catch {
    @mem_store.StoreError::FingerprintMismatch(expected~, actual~) =>
      mismatch_caught = expected == "fp_alpha" && actual == "fp_beta"
    _ => ()
  }
  assert_eq(mismatch_caught, true)
  assert_eq(store.get_meta("active_embed_fingerprint"), Some("fp_alpha"))

  // Explicit force=true succeeds and clears stale mismatched cache entries
  store.set_active_embed_fingerprint_checked("fp_beta", force=true)
  assert_eq(store.get_meta("active_embed_fingerprint"), Some("fp_beta"))
  assert_eq(store.get_cached_embedding("fp_alpha", "sha_chunk_1"), None)

  // cleanup_and_optimize succeeds cleanly on empty corpus
  let gced = store.cleanup_and_optimize()
  assert_eq(gced, 0L)
}

///|
async test "upsert_file_bundle -> FTS5 search -> delete_files_cascade leaves zero FTS ghost hits" {
  let store = @mem_store.MemStore::open_memory()
  defer @async.protect_from_cancel(() => store.close())

  store.upsert_mount(make_test_mount("~", "D:/vault/home"))
  let mounts = store.list_mounts()
  assert_eq(mounts.length(), 1)
  assert_eq(mounts[0].mount_alias, "~")

  let uri = "mem://~/memories/async_firewall.md"
  let file = make_test_file(
    uri, "~", "memories/async_firewall.md", "abcdef1234567890",
  )
  let chunks = [
    make_test_chunk(
      0, "chunk_sha_fw_0", "# Async Firewall", "Always use moonbitlang core async exclusively.",
      "async firewall", "always use moonbitlang core async exclusively",
    ),
  ]
  store.upsert_file_bundle(file, chunks, [], [])

  // File lookup & #docid lookup
  let loaded = store.get_file(uri)
  assert_true(loaded is Some(_))
  let by_id = store.resolve_doc_id("#abcdef")
  assert_eq(by_id.length(), 1)
  assert_eq(by_id[0].uri, uri)

  // FTS5 search hits the inserted chunk
  let hits = store.search_fts("firewall")
  assert_eq(hits.length(), 1)
  assert_eq(hits[0].uri, uri)
  assert_true(hits[0].bm25_norm > 0.0 && hits[0].bm25_norm < 1.0)

  // get_chunks_by_ids round-trip
  let chunk_map = store.get_chunks_by_ids([hits[0].chunk_id])
  let looked_up = match chunk_map.get(hits[0].chunk_id) {
    Some(c) => c
    None => fail("expected chunk in map")
  }
  assert_eq(looked_up.uri, uri)

  // Cascade delete MUST fire trg_chunks_ad and leave 0 ghost hits in chunks_fts
  let deleted = store.delete_files_cascade([uri])
  assert_eq(deleted, 1)
  assert_eq(store.get_file(uri), None)
  assert_eq(store.get_chunks_for_uri(uri).length(), 0)
  let ghost_hits = store.search_fts("firewall")
  assert_eq(ghost_hits.length(), 0)
}

///|
async test "scoped search_fts uses MATERIALIZED CTE so out-of-scope docs never starve in-scope hits" {
  let store = @mem_store.MemStore::open_memory()
  defer @async.protect_from_cancel(() => store.close())

  store.upsert_mount(make_test_mount("~", "D:/vault/home"))
  store.upsert_mount(make_test_mount("resources/ext", "D:/vault/ext"))

  // Insert 8 high-scoring out-of-scope documents packed with "quantum" in heading & body
  for i in 0..<8 {
    let ext_uri = "mem://resources/ext/doc_\{i}.md"
    let ext_file = make_test_file(
      ext_uri,
      "resources/ext",
      "doc_\{i}.md",
      "extsha000\{i}",
    )
    let ext_chunks = [
      make_test_chunk(
        0,
        "ext_c_\{i}",
        "# Quantum Quantum Quantum",
        "quantum quantum quantum quantum architecture",
        "quantum quantum quantum",
        "quantum quantum quantum quantum architecture",
      ),
    ]
    store.upsert_file_bundle(ext_file, ext_chunks, [], [])
  }

  // Insert 1 lower-frequency in-scope document mentioning "quantum" once in body
  let target_uri = "mem://~/memories/local_note.md"
  let target_file = make_test_file(
    target_uri, "~", "memories/local_note.md", "locsha111111",
  )
  let target_chunks = [
    make_test_chunk(
      0, "loc_c_0", "# Personal Notes", "A brief mention of quantum computing inside a long note about gardening and cooking.",
      "personal notes", "a brief mention of quantum computing inside a long note about gardening and cooking",
    ),
  ]
  store.upsert_file_bundle(target_file, target_chunks, [], [])

  // Unscoped limit=2 returns out-of-scope docs first
  let unscoped = store.search_fts("quantum", limit=2)
  assert_eq(unscoped.length(), 2)
  assert_true(unscoped[0].uri.has_prefix("mem://resources/ext/"))

  // Scoped query with limit=2 MUST still find the in-scope hit via MATERIALIZED CTE
  let scoped = store.search_fts(
    "quantum",
    scope_prefix="mem://~/memories/",
    limit=2,
  )
  assert_eq(scoped.length(), 1)
  assert_eq(scoped[0].uri, target_uri)
}

///|
async test "1-hop edges distinguish directed vs symmetric relations and filter deleted ghost nodes" {
  let store = @mem_store.MemStore::open_memory()
  defer @async.protect_from_cancel(() => store.close())

  store.upsert_mount(make_test_mount("~", "D:/vault/home"))

  let uri_a = "mem://~/memories/a.md"
  let uri_b = "mem://~/memories/b.md"
  let uri_c = "mem://~/memories/c.md"
  let uri_ghost = "mem://~/memories/ghost.md"

  store.upsert_file_bundle(
    make_test_file(uri_b, "~", "memories/b.md", "bbbbbb111"),
    [],
    [],
    [],
  )
  store.upsert_file_bundle(
    make_test_file(uri_c, "~", "memories/c.md", "cccccc111"),
    [],
    [],
    [],
  )
  store.upsert_file_bundle(
    make_test_file(uri_ghost, "~", "memories/ghost.md", "gggggg111"),
    [],
    [],
    [],
  )

  // A --fixes--> B (directed), A --contradicts--> C (symmetric), A --relates_to--> ghost (symmetric)
  let edges_a : Array[@mem_store.EdgeRecord] = [
    {
      src_uri: uri_a,
      rel_type: "fixes",
      dst_target: uri_b,
      weight: 1.0,
      detail: "fixes bug",
    },
    {
      src_uri: uri_a,
      rel_type: "contradicts",
      dst_target: uri_c,
      weight: 0.9,
      detail: "conflict",
    },
    {
      src_uri: uri_a,
      rel_type: "relates_to",
      dst_target: uri_ghost,
      weight: 0.8,
      detail: "",
    },
  ]
  store.upsert_file_bundle(
    make_test_file(uri_a, "~", "memories/a.md", "aaaaaa111"),
    [],
    edges_a,
    [],
  )

  // Directed `fixes`: visible from A -> B, NOT visible in reverse from B -> A
  let from_a = store.get_1hop_edges([uri_a])
  assert_eq(from_a.length(), 3)
  let from_b = store.get_1hop_edges([uri_b])
  assert_eq(from_b.length(), 0)

  // Symmetric `contradicts`: visible in reverse from C -> A
  let from_c = store.get_1hop_edges([uri_c])
  assert_eq(from_c.length(), 1)
  assert_eq(from_c[0].0, uri_c)
  assert_eq(from_c[0].1.rel_type, "contradicts")
  assert_eq(from_c[0].1.dst_target, uri_a)

  // Delete ghost target -> INNER JOIN files ensures 0 ghost nodes surface from A
  ignore(store.delete_files_cascade([uri_ghost]))
  let from_a_after = store.get_1hop_edges([uri_a])
  assert_eq(from_a_after.length(), 2)
  for pair in from_a_after {
    assert_true(pair.1.dst_target != uri_ghost)
  }
}

///|
async test "1-hop entity neighbors return rare shared entities and suppress high-df hubs" {
  let store = @mem_store.MemStore::open_memory()
  defer @async.protect_from_cancel(() => store.close())

  store.upsert_mount(make_test_mount("~", "D:/vault/home"))

  // 7 files all share "hub_tag" (df=7 > max(5, 7*0.25)=5), only 2 share "core/async" (df=2)
  for i in 0..<7 {
    let u = "mem://~/memories/e_\{i}.md"
    let ents : Array[@mem_store.EntityMentionRecord] = [
      { entity_norm: "Hub_Tag", uri: u, source: "agent_tag", },
    ]
    if i == 0 || i == 1 {
      ents.push({ entity_norm: "core/async", uri: u, source: "code_symbol", })
    }
    store.upsert_file_bundle(
      make_test_file(u, "~", "memories/e_\{i}.md", "entsha00\{i}"),
      [],
      [],
      ents,
    )
  }

  let neighbors = store.get_1hop_entity_neighbors(["mem://~/memories/e_0.md"])
  assert_eq(neighbors.length(), 1)
  assert_eq(neighbors[0].0, "mem://~/memories/e_0.md")
  assert_eq(neighbors[0].1, "mem://~/memories/e_1.md")
  assert_eq(neighbors[0].2, "core/async")
  assert_eq(neighbors[0].3, 2L)
}

///|
async test "record_recall_hit increments active_count without altering updated_at and enforces 60s throttle" {
  let store = @mem_store.MemStore::open_memory()
  defer @async.protect_from_cancel(() => store.close())

  store.upsert_mount(make_test_mount("~", "D:/vault/home"))
  let uri = "mem://~/memories/hot.md"
  let orig_updated = 1_700_000_500L
  let orig_mtime = 1_700_000_500_123_456_789L
  store.upsert_file_bundle(
    make_test_file(
      uri,
      "~",
      "memories/hot.md",
      "hotsha123",
      updated_at=orig_updated,
      mtime_ns=orig_mtime,
    ),
    [],
    [],
    [],
  )

  // First recall at t = 2000
  store.record_recall_hit([uri], 2000L)
  let f1 = match store.get_file(uri) {
    Some(f) => f
    None => fail("expected file f1")
  }
  assert_eq(f1.active_count, 1)
  assert_eq(f1.last_recalled_at, Some(2000L))
  assert_eq(f1.updated_at, orig_updated)
  assert_eq(f1.mtime_ns, orig_mtime)

  // Second recall 30s later -> throttled (no increment)
  store.record_recall_hit([uri], 2030L)
  let f2 = match store.get_file(uri) {
    Some(f) => f
    None => fail("expected file f2")
  }
  assert_eq(f2.active_count, 1)
  assert_eq(f2.last_recalled_at, Some(2000L))
  assert_eq(f2.updated_at, orig_updated)

  // Third recall 60s later -> counted!
  store.record_recall_hit([uri], 2060L)
  let f3 = match store.get_file(uri) {
    Some(f) => f
    None => fail("expected file f3")
  }
  assert_eq(f3.active_count, 2)
  assert_eq(f3.last_recalled_at, Some(2060L))
  assert_eq(f3.updated_at, orig_updated)
  assert_eq(f3.mtime_ns, orig_mtime)
}

///|
async test "embedding_cache BLOB round-trip, incremental missing chunks, Roaring scope bitmap, and orphan GC" {
  let store = @mem_store.MemStore::open_memory()
  defer @async.protect_from_cancel(() => store.close())

  store.upsert_mount(make_test_mount("~", "D:/vault/home"))
  let uri1 = "mem://~/memories/v1.md"
  let uri2 = "mem://~/memories/v2.md"

  store.upsert_file_bundle(
    make_test_file(uri1, "~", "memories/v1.md", "v1sha111"),
    [
      make_test_chunk(
        0, "c_sha_1", "# V1", "vector content one", "v1", "vector content one",
      ),
    ],
    [],
    [],
  )
  store.upsert_file_bundle(
    make_test_file(uri2, "~", "memories/v2.md", "v2sha222"),
    [
      make_test_chunk(
        0, "c_sha_2", "# V2", "vector content two", "v2", "vector content two",
      ),
    ],
    [],
    [],
  )

  let fp = "fp_bge_m3_int8"
  // Initially both chunks are missing embeddings
  let missing1 = store.get_missing_embedding_chunks(fp)
  assert_eq(missing1.length(), 2)

  // Store quantized Int8 vector for chunk 1 and verify BLOB round-trip
  let raw_vec = [0.6, -0.8, 0.25, -0.1, 0.4, 0.9]
  let qv1 = @mem_ai.quantize_int8_sym(raw_vec)
  store.upsert_embedding_cache(fp, "c_sha_1", qv1, 1_700_000_010L)

  let cached = match store.get_cached_embedding(fp, "c_sha_1") {
    Some(c) => c
    None => fail("expected cached embedding")
  }
  assert_eq(cached.quant_type, "int8_sym")
  assert_eq(cached.vec_blob, qv1.vec_blob)
  let reconstructed : @mem_ai.QuantizedVec = {
    quant_type: cached.quant_type,
    scale_factor: cached.scale_factor,
    vec_blob: cached.vec_blob,
    dim: 6,
  }
  let decoded = @mem_ai.decode_quantized(reconstructed)
  assert_true(@mem_ai.cosine_similarity(raw_vec, decoded) > 0.999)

  // Only chunk 2 remains missing
  let missing2 = store.get_missing_embedding_chunks(fp)
  assert_eq(missing2.length(), 1)
  assert_eq(missing2[0].0, "c_sha_2")

  // load_scope_vectors + build_scope_bitmap consistency
  let vecs = store.load_scope_vectors(fp, scope_prefix="mem://~/memories/")
  assert_eq(vecs.length(), 1)
  assert_eq(vecs[0].uri, uri1)
  let bm = store.build_scope_bitmap(scope_prefix="mem://~/memories/")
  assert_eq(bm.contains(vecs[0].chunk_id.to_int().reinterpret_as_uint()), true)

  // Delete uri1 -> c_sha_1 becomes orphan -> cleanup_and_optimize GCs exactly 1 row
  ignore(store.delete_files_cascade([uri1]))
  let gced = store.cleanup_and_optimize()
  assert_eq(gced, 1L)
  assert_eq(store.get_cached_embedding(fp, "c_sha_1"), None)
}

///|
async test "memory_lineage marks needs_rebuild on partial change and supersedes derived card when all sources deleted" {
  let store = @mem_store.MemStore::open_memory()
  defer @async.protect_from_cancel(() => store.close())

  store.upsert_mount(make_test_mount("~", "D:/vault/home"))

  let src1 = "mem://~/memories/src1.md"
  let src2 = "mem://~/memories/src2.md"
  let derived = "mem://~/memories/derived_summary.md"

  store.upsert_file_bundle(
    make_test_file(src1, "~", "memories/src1.md", "src1sha"),
    [],
    [],
    [],
  )
  store.upsert_file_bundle(
    make_test_file(src2, "~", "memories/src2.md", "src2sha"),
    [],
    [],
    [],
  )
  store.upsert_file_bundle(
    make_test_file(derived, "~", "memories/derived_summary.md", "dersha"),
    [],
    [],
    [],
  )

  store.add_lineage(src1, derived)
  store.add_lineage(src2, derived)
  assert_eq(store.list_dirty_derived().length(), 0)

  // Updating src1 marks derived card as needs_rebuild = true (not superseded)
  store.upsert_file_bundle(
    make_test_file(src1, "~", "memories/src1.md", "src1sha_v2"),
    [],
    [],
    [],
  )
  let d_after_edit = match store.get_file(derived) {
    Some(f) => f
    None => fail("expected derived file after edit")
  }
  assert_eq(d_after_edit.needs_rebuild, true)
  assert_eq(d_after_edit.superseded_at, None)
  assert_eq(store.list_dirty_derived().length(), 1)

  // Reset derived needs_rebuild via re-upsert, then delete only src1 -> needs_rebuild = true, still grounded by src2
  store.upsert_file_bundle(
    make_test_file(derived, "~", "memories/derived_summary.md", "dersha_v2"),
    [],
    [],
    [],
  )
  let d_reset = match store.get_file(derived) {
    Some(f) => f
    None => fail("expected derived file after reset")
  }
  assert_eq(d_reset.needs_rebuild, false)
  ignore(store.delete_files_cascade([src1], now_sec=1_700_009_000L))
  let d_partial = match store.get_file(derived) {
    Some(f) => f
    None => fail("expected derived file after partial delete")
  }
  assert_eq(d_partial.needs_rebuild, true)
  assert_eq(d_partial.superseded_at, None)

  // Delete last remaining source src2 -> derived card becomes ungrounded (superseded_at set & needs_rebuild = true)
  ignore(store.delete_files_cascade([src2], now_sec=1_700_009_999L))
  let d_ungrounded = match store.get_file(derived) {
    Some(f) => f
    None => fail("expected derived file after all sources deleted")
  }
  assert_eq(d_ungrounded.needs_rebuild, true)
  assert_eq(d_ungrounded.superseded_at, Some(1_700_009_999L))
}

///|
async test "mark_missing_strikes, mark_superseded, llm_cache cascade, and strict load_mount_fingerprints" {
  let store = @mem_store.MemStore::open_memory()
  defer @async.protect_from_cancel(() => store.close())

  store.upsert_mount(make_test_mount("~", "D:/vault/home"))
  let uri1 = "mem://~/memories/old.md"
  let uri2 = "mem://~/memories/new.md"

  store.upsert_file_bundle(
    make_test_file(uri1, "~", "memories/old.md", "oldsha111"),
    [],
    [],
    [],
  )
  store.upsert_file_bundle(
    make_test_file(uri2, "~", "memories/new.md", "newsha222"),
    [],
    [],
    [],
  )

  // Two-round missing strikes
  let strike1 = store.mark_missing_strikes([uri1])
  assert_eq(strike1.length(), 0)
  let strike2 = store.mark_missing_strikes([uri1])
  assert_eq(strike2.length(), 1)
  assert_eq(strike2[0], uri1)

  // Fingerprints strict read reflects missing_strikes = 2
  let fps = store.load_mount_fingerprints("~")
  assert_eq(fps.length(), 2)
  let fp1 = match fps.get(uri1) {
    Some(fp) => fp
    None => fail("expected fingerprint for uri1")
  }
  assert_eq(fp1.missing_strikes, 2)

  // mark_superseded excludes old.md from default list_files
  store.mark_superseded(uri1, uri2, 1_700_010_000L)
  let active_list = store.list_files()
  assert_eq(active_list.length(), 1)
  assert_eq(active_list[0].uri, uri2)
  let all_list = store.list_files(include_superseded=true)
  assert_eq(all_list.length(), 2)

  // llm_cache round-trip & ON DELETE CASCADE when source file is deleted
  let payload = @json.Json::object(Map([("ok", @json.Json::boolean(true))]))
  store.put_llm_cache("cache_k1", Some(uri2), payload, 1_700_010_001L)
  assert_eq(store.get_llm_cache("cache_k1"), Some(payload))
  ignore(store.delete_files_cascade([uri2]))
  assert_eq(store.get_llm_cache("cache_k1"), None)

  // Stats check
  let stats = store.get_stats()
  assert_eq(stats.file_count, 1L)
  assert_true(stats.corpus_version > 0L)

  // Closing store makes load_mount_fingerprints raise StrictReadError (never returns empty map!)
  store.close()
  let mut strict_err_caught = false
  ignore(store.load_mount_fingerprints("~")) catch {
    @mem_store.StoreError::StrictReadError(_) => strict_err_caught = true
    _ => ()
  }
  assert_eq(strict_err_caught, true)
}
