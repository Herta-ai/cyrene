///|
/// Maximum allowed token budget for Core Memory files (`profile.md`, `active_context.md`).
pub let core_memory_token_limit : Int32 = 1500

///|
/// Unified error type raised by `CyreneEngine` operations.
#derive(Eq, Debug)
pub(all) suberror EngineError {
  Core(String)
  Vfs(String)
  Store(String)
  Validation(String)
  CoreBudgetExceeded(tokens~ : Int32, limit~ : Int32)
}

///|
pub fn EngineError::message(self : EngineError) -> String {
  match self {
    Core(msg) => "core error: \{msg}"
    Vfs(msg) => "vfs error: \{msg}"
    Store(msg) => "store error: \{msg}"
    Validation(msg) => "validation error: \{msg}"
    CoreBudgetExceeded(tokens~, limit~) =>
      "core memory token budget exceeded: \{tokens} > \{limit} tokens"
  }
}

///|
pub impl Show for EngineError with fn output(self, logger) -> Unit {
  logger.write_string(self.message())
}

///|
fn format_uri_err(err : @mem_core.UriError) -> String {
  match err {
    @mem_core.UriError::InvalidScheme(s) => "invalid URI scheme: \{s}"
    @mem_core.UriError::InvalidScope(s) => "invalid URI scope: \{s}"
    @mem_core.UriError::EmptyPath => "empty URI path"
    @mem_core.UriError::PathTraversal(s) => "path traversal: \{s}"
    @mem_core.UriError::ControlChar(s) => "control character in URI: \{s}"
    @mem_core.UriError::ReservedWin32Name(s) => "Win32 reserved name: \{s}"
    @mem_core.UriError::InvalidMountAlias(s) => "invalid mount alias: \{s}"
  }
}

///|
fn map_store_err(err : @mem_store.StoreError) -> EngineError {
  EngineError::Store(err.message())
}

///|
fn map_vfs_err(err : @mem_vfs.VfsError) -> EngineError {
  EngineError::Vfs("\{err}")
}

///|
/// Structured lightweight search hit returned by `CyreneEngine::search`.
#derive(Eq, Debug)
pub(all) struct SearchHitItem {
  uri : String
  doc_id : String
  l0_abstract : String
  start_line : Int32
  end_line : Int32
  heading_path : String
  snippet : String
  score : Double
  origin : String
  superseded : Bool
  explain : String
}

///|
/// Result item returned by `CyreneEngine::read` for a requested URI or `#docid`.
#derive(Eq, Debug)
pub(all) struct ReadResultItem {
  requested : String
  uri : String
  doc_id : String
  found : Bool
  level : String
  origin : String
  content : String
  start_line : Int32
  end_line : Int32
  total_lines : Int32
  excluded_by_ignore : String?
  similar_uris : Array[String]
  error_message : String
}

///|
/// Directory or file listing entry returned by `CyreneEngine::ls`.
#derive(Eq, Debug)
pub(all) struct LsEntry {
  uri : String
  name : String
  is_dir : Bool
  l0_abstract : String
  updated_at : Int64
  child_count : Int32
}

///|
/// Result returned by `CyreneEngine::remember` and `CyreneEngine::add_url_html`.
#derive(Eq, Debug)
pub(all) struct RememberResult {
  uri : String
  doc_id : String
  local_path : String
  redacted_count : Int32
  superseded_uri : String?
  duplicate_warning : String?
  similar_uris : Array[String]
}

///|
/// Result returned by `CyreneEngine::patch`.
#derive(Eq, Debug)
pub(all) struct PatchOpResult {
  uri : String
  doc_id : String
  replaced_start_line : Int32
  replaced_end_line : Int32
  redacted_count : Int32
}

///|
/// Result returned by `CyreneEngine::undo`.
#derive(Eq, Debug)
pub(all) struct UndoOpResult {
  undone_count : Int32
  restored_uris : Array[String]
  removed_uris : Array[String]
}

///|
/// Candidate missing graph link discovered during `CyreneEngine::dream`.
#derive(Eq, Debug)
pub(all) struct DreamLinkCandidate {
  uri_a : String
  uri_b : String
  reason : String
  score : Double
}

///|
/// Candidate near-duplicate memory pair discovered during `CyreneEngine::dream`.
#derive(Eq, Debug)
pub(all) struct DreamDuplicateCandidate {
  uri_a : String
  uri_b : String
  similarity : Double
}

///|
/// Diagnostic and consolidation report returned by `CyreneEngine::dream`.
#derive(Eq, Debug)
pub(all) struct DreamReport {
  dry_run : Bool
  stale_episodic_uris : Array[String]
  missing_link_candidates : Array[DreamLinkCandidate]
  duplicate_candidates : Array[DreamDuplicateCandidate]
  dirty_derived_uris : Array[String]
  tier2_summaries : Array[String]
}

///|
/// Health diagnostic report returned by `CyreneEngine::doctor`.
#derive(Eq, Debug)
pub(all) struct DoctorReport {
  integrity_ok : Bool
  orphan_temps_found : Int32
  mounts_ok : Array[String]
  mounts_missing : Array[String]
  embed_fingerprint : String
  embed_configured : Bool
  rerank_configured : Bool
  chat_configured : Bool
  stats : @mem_store.StoreStats
}

///|
/// Unified local AI memory and hybrid RAG engine facade for Cyrene Personal Edition.
pub struct CyreneEngine {
  home_dir : String
  config : @mem_core.CyreneConfig
  store : @mem_store.MemStore
  mounts : @mem_vfs.MountTable
  ignore : @mem_vfs.IgnoreMatcher
  journal : @mem_vfs.UndoJournal
  redactor : @mem_redact.Redactor
  ledger : SessionRecallLedger
  embed_client : @mem_ai.EmbeddingClient?
  rerank_client : @mem_ai.RerankClient?
  chat_client : @mem_ai.ChatClient?
}

///|
fn resolve_embed_client(
  config : @mem_core.CyreneConfig,
  override_client : @mem_ai.EmbeddingClient?,
) -> @mem_ai.EmbeddingClient? {
  match override_client {
    Some(c) => Some(c)
    None =>
      if config.embedding.enabled &&
        !config.embedding.base_url.trim().is_empty() {
        Some(
          @mem_ai.EmbeddingClient::EmbeddingClient(
            @mem_ai.EmbeddingClientConfig::EmbeddingClientConfig(
              base_url=config.embedding.base_url,
              api_key=config.embedding.api_key,
              model=config.embedding.model,
              dimension=config.embedding.dimension,
              quantization=config.embedding.quantization,
              timeout_ms=config.embedding.timeout_ms,
            ),
          ),
        )
      } else {
        None
      }
  }
}

///|
fn resolve_rerank_client(
  config : @mem_core.CyreneConfig,
  override_client : @mem_ai.RerankClient?,
) -> @mem_ai.RerankClient? {
  match override_client {
    Some(c) => Some(c)
    None =>
      if config.rerank.enabled && !config.rerank.base_url.trim().is_empty() {
        Some(
          @mem_ai.RerankClient::RerankClient(
            @mem_ai.RerankClientConfig::RerankClientConfig(
              base_url=config.rerank.base_url,
              api_key=config.rerank.api_key,
              model=config.rerank.model,
              timeout_ms=config.rerank.timeout_ms,
            ),
          ),
        )
      } else {
        None
      }
  }
}

///|
fn resolve_chat_client(
  config : @mem_core.CyreneConfig,
  override_client : @mem_ai.ChatClient?,
) -> @mem_ai.ChatClient? {
  match override_client {
    Some(c) => Some(c)
    None =>
      if config.chat.enabled && !config.chat.base_url.trim().is_empty() {
        Some(
          @mem_ai.ChatClient::ChatClient(
            @mem_ai.ChatClientConfig::ChatClientConfig(
              base_url=config.chat.base_url,
              api_key=config.chat.api_key,
              model=config.chat.model,
              timeout_ms=config.chat.timeout_ms,
            ),
          ),
        )
      } else {
        None
      }
  }
}

///|
fn journal_dir_for_config(
  home_dir : String,
  config : @mem_core.CyreneConfig,
) -> String {
  let data_dir = @mem_vfs.normalize_local_path(
    config.resolve_data_dir(home_dir),
  )
  if data_dir.has_suffix("/") {
    data_dir + "journal"
  } else {
    data_dir + "/journal"
  }
}

///|
async fn register_mounts_in_store(
  store : @mem_store.MemStore,
  mounts : @mem_vfs.MountTable,
  now_sec : Int64,
) -> Unit raise EngineError {
  for entry in mounts.list_mounts() {
    store.upsert_mount({
      mount_alias: entry.mount_alias,
      local_path: entry.local_path,
      writable: entry.writable,
      context_desc: entry.context_desc,
      created_at: now_sec,
    }) catch {
      err => raise map_store_err(err)
    }
  }
}

///|
/// Opens a file-backed `CyreneEngine` with SQLite WAL storage at `db_path`.
pub async fn CyreneEngine::open(
  home_dir : String,
  db_path : String,
  config : @mem_core.CyreneConfig,
  now_sec~ : Int64 = 0L,
  embed_client? : @mem_ai.EmbeddingClient,
  rerank_client? : @mem_ai.RerankClient,
  chat_client? : @mem_ai.ChatClient,
) -> CyreneEngine raise EngineError {
  let norm_home = @mem_vfs.normalize_local_path(home_dir)
  let store = @mem_store.MemStore::open(db_path) catch {
    err => raise map_store_err(err)
  }
  errdefer (@async.protect_from_cancel(() => store.close()) catch { _ => () })
  let mounts = @mem_vfs.MountTable::from_config(
    norm_home,
    config.mounts,
    memories_dir=config.storage.memories_dir,
  )
  register_mounts_in_store(store, mounts, now_sec)
  if now_sec > 3600L {
    ignore(
      @mem_vfs.cleanup_orphan_temps(norm_home, min_age_sec=3600L, now_sec~),
    )
    if !config.storage.memories_dir.trim().is_empty() {
      ignore(
        @mem_vfs.cleanup_orphan_temps(
          config.resolve_memories_dir(norm_home),
          min_age_sec=3600L,
          now_sec~,
        ),
      )
    }
  }
  {
    home_dir: norm_home,
    config,
    store,
    mounts,
    ignore: @mem_vfs.IgnoreMatcher::default(),
    journal: @mem_vfs.UndoJournal::new(
      journal_dir_for_config(norm_home, config),
    ),
    redactor: @mem_redact.Redactor::default(),
    ledger: SessionRecallLedger::new(),
    embed_client: resolve_embed_client(config, embed_client),
    rerank_client: resolve_rerank_client(config, rerank_client),
    chat_client: resolve_chat_client(config, chat_client),
  }
}

///|
/// Opens an in-memory SQLite `CyreneEngine` rooted at `home_dir` (ideal for tests and ephemeral runs).
pub async fn CyreneEngine::open_memory(
  home_dir : String,
  config : @mem_core.CyreneConfig,
  embed_client? : @mem_ai.EmbeddingClient,
  rerank_client? : @mem_ai.RerankClient,
  chat_client? : @mem_ai.ChatClient,
) -> CyreneEngine raise EngineError {
  let norm_home = @mem_vfs.normalize_local_path(home_dir)
  let store = @mem_store.MemStore::open_memory() catch {
    err => raise map_store_err(err)
  }
  errdefer (@async.protect_from_cancel(() => store.close()) catch { _ => () })
  let mounts = @mem_vfs.MountTable::from_config(
    norm_home,
    config.mounts,
    memories_dir=config.storage.memories_dir,
  )
  register_mounts_in_store(store, mounts, 0L)
  {
    home_dir: norm_home,
    config,
    store,
    mounts,
    ignore: @mem_vfs.IgnoreMatcher::default(),
    journal: @mem_vfs.UndoJournal::new(
      journal_dir_for_config(norm_home, config),
    ),
    redactor: @mem_redact.Redactor::default(),
    ledger: SessionRecallLedger::new(),
    embed_client: resolve_embed_client(config, embed_client),
    rerank_client: resolve_rerank_client(config, rerank_client),
    chat_client: resolve_chat_client(config, chat_client),
  }
}

///|
/// Cleanly closes the underlying SQLite connection pools.
pub async fn CyreneEngine::close(self : CyreneEngine) -> Unit {
  self.store.close()
}

///|
/// Reconciles all registered mounts against the SQLite store.
pub async fn CyreneEngine::sync_all(
  self : CyreneEngine,
  now_sec : Int64,
) -> Array[SyncSummary] raise EngineError {
  let summaries : Array[SyncSummary] = []
  let budget = @mem_core.YieldBudget::new(threshold=16)
  for entry in self.mounts.list_mounts() {
    let mem_override = if entry.mount_alias == "~" {
      self.mounts.memories_override()
    } else {
      ""
    }
    let summary = sync_mount_files(
      self.store,
      entry,
      self.ignore,
      now_sec,
      budget,
      memories_dir=mem_override,
    ) catch {
      err => raise map_store_err(err)
    }
    summaries.push(summary)
  }
  summaries
}

///|
/// Runs incremental embedding backfill for chunks missing from `embedding_cache`.
/// Returns an empty zero-op summary when no `EmbeddingClient` is configured.
pub async fn CyreneEngine::sync_embeddings(
  self : CyreneEngine,
  now_sec : Int64,
  batch_size~ : Int32 = 4,
  max_batches~ : Int32 = 64,
) -> EmbedSummary raise EngineError {
  match self.embed_client {
    None => { processed: 0, cached_skipped: 0, failed: false, }
    Some(client) =>
      sync_missing_embeddings(
        self.store,
        client,
        now_sec,
        batch_size~,
        max_batches~,
      ) catch {
        err => raise map_store_err(err)
      }
  }
}

///|
/// Registers (or updates) a local directory mount and immediately indexes its files.
pub async fn CyreneEngine::mount_directory(
  self : CyreneEngine,
  mount_alias : String,
  local_path : String,
  writable~ : Bool = true,
  context_desc~ : String = "",
  now_sec~ : Int64 = 0L,
) -> SyncSummary raise EngineError {
  let clean_alias = mount_alias.trim().to_owned()
  if clean_alias.is_empty() ||
    clean_alias.contains("/") ||
    clean_alias.contains("\\") ||
    clean_alias == ".." ||
    clean_alias == "." {
    raise EngineError::Validation("invalid mount alias: '\{mount_alias}'")
  }
  let entry : @mem_vfs.MountEntry = {
    mount_alias: clean_alias,
    local_path: @mem_vfs.normalize_local_path(local_path),
    writable,
    context_desc,
  }
  self.mounts.add_mount(entry)
  let budget = @mem_core.YieldBudget::new(threshold=16)
  sync_mount_files(self.store, entry, self.ignore, now_sec, budget) catch {
    err => raise map_store_err(err)
  }
}

///|
fn normalize_scope_prefix(scope : String) -> String {
  let trimmed = scope.trim().to_owned()
  if trimmed.is_empty() {
    return ""
  }
  if trimmed.has_prefix("mem://") {
    return trimmed
  }
  if trimmed == "~" {
    return "mem://~/"
  }
  if trimmed.has_prefix("~/") {
    return "mem://" + trimmed
  }
  if trimmed.has_prefix("resources/") {
    return "mem://" + trimmed
  }
  trimmed
}

///|
fn infer_quant_dim(quant_type : String, blob : Bytes) -> Int32 {
  if quant_type == @mem_ai.quant_type_f32_le {
    blob.length() / 4
  } else {
    blob.length()
  }
}

///|
fn fmt_fixed(v : Double, decimals : Int32) -> String {
  if v.is_nan() {
    return "0.00"
  }
  let scale = if decimals == 3 { 1000.0 } else { 100.0 }
  let neg = v < 0.0
  let abs_v = if neg { -v } else { v }
  let scaled = (abs_v * scale).round().to_int64()
  let div : Int64 = if decimals == 3 { 1000L } else { 100L }
  let whole = scaled / div
  let frac = scaled % div
  let frac_str = frac.to_string().pad_start(decimals, '0')
  let sign = if neg { "-" } else { "" }
  "\{sign}\{whole}.\{frac_str}"
}

///|
fn push_unique_str(arr : Array[String], value : String) -> Unit {
  if !value.is_empty() && !arr.contains(value) {
    arr.push(value)
  }
}

///|
fn push_map_str(
  m : Map[String, Array[String]],
  key : String,
  value : String,
) -> Unit {
  if value.is_empty() {
    return
  }
  match m.get(key) {
    Some(arr) => push_unique_str(arr, value)
    None => m[key] = [value]
  }
}

///|
fn join_strings(items : Array[String], sep : String) -> String {
  let sb = StringBuilder()
  for i in 0..<items.length() {
    if i > 0 {
      sb.write_string(sep)
    }
    sb.write_string(items[i])
  }
  sb.to_string()
}

///|
priv struct ScorePair {
  uri : String
  score : Double
}

///|
priv struct VecUriBest {
  uri : String
  chunk_id : Int64
  sim : Double
}

///|
async fn CyreneEngine::retrieve_ranked(
  self : CyreneEngine,
  queries : Array[String],
  scope~ : String = "",
  include_superseded~ : Bool = false,
  now_sec~ : Int64 = 0L,
) -> (Array[RankedCandidate], Array[String]) raise EngineError {
  let clean_queries : Array[String] = []
  for q in queries {
    let t = q.trim().to_owned()
    if !t.is_empty() && !clean_queries.contains(t) {
      clean_queries.push(t)
      if clean_queries.length() >= 3 {
        break
      }
    }
  }
  if clean_queries.is_empty() {
    return ([], [])
  }

  let scope_prefix = normalize_scope_prefix(scope)
  let degraded_mode : Array[String] = []

  let rrf_scores : Map[String, Double] = Map([])
  let best_rank : Map[String, Int32] = Map([])
  let hit_bm25 : Map[String, Bool] = Map([])
  let hit_vec : Map[String, Bool] = Map([])
  let best_chunk_id : Map[String, Int64] = Map([])
  let best_chunk_bm25 : Map[String, Double] = Map([])
  let explain_map : Map[String, Array[String]] = Map([])
  let hints_map : Map[String, Array[String]] = Map([])

  // Road A: Error-proof FTS5 / BM25 (always runs)
  for q_idx in 0..<clean_queries.length() {
    let fts_q = build_fts5_query(clean_queries[q_idx])
    if fts_q.is_empty() {
      continue
    }
    let hits = self.store.search_fts(
      fts_q,
      scope_prefix~,
      include_superseded~,
      limit=40,
    ) catch {
      err => raise map_store_err(err)
    }
    let weight = if q_idx == 0 { 2.0 } else { 1.0 }
    let seen_in_q : Map[String, Bool] = Map([])
    let mut rank : Int32 = 0
    for hit in hits {
      if seen_in_q.contains(hit.uri) {
        continue
      }
      seen_in_q[hit.uri] = true
      let add = rrf_score(rank, weight)
      rrf_scores[hit.uri] = rrf_scores.get(hit.uri).unwrap_or(0.0) + add
      match best_rank.get(hit.uri) {
        Some(prev) => if rank < prev { best_rank[hit.uri] = rank }
        None => best_rank[hit.uri] = rank
      }
      hit_bm25[hit.uri] = true
      match best_chunk_bm25.get(hit.uri) {
        Some(prev_s) =>
          if hit.bm25_norm > prev_s {
            best_chunk_bm25[hit.uri] = hit.bm25_norm
            best_chunk_id[hit.uri] = hit.chunk_id
          }
        None => {
          best_chunk_bm25[hit.uri] = hit.bm25_norm
          best_chunk_id[hit.uri] = hit.chunk_id
        }
      }
      push_map_str(
        explain_map,
        hit.uri,
        "bm25(q\{q_idx}:r\{rank + 1},s=\{fmt_fixed(hit.bm25_norm, 2)})",
      )
      rank += 1
    }
  }

  // Road B: Optional local Int8/FP32 vector recall (Fail-Open)
  match self.embed_client {
    Some(client) => {
      let active_fp = match
        (self.store.get_meta("active_embed_fingerprint") catch {
          err => raise map_store_err(err)
        }) {
        Some(v) => v
        None => ""
      }
      let client_fp = client.fingerprint()
      if !active_fp.is_empty() && active_fp != client_fp {
        push_unique_str(degraded_mode, "embedding_fingerprint_mismatch")
      } else {
        match client.embed_batch_fail_open(clean_queries) {
          None => push_unique_str(degraded_mode, "embedding_unavailable")
          Some(q_vecs) =>
            if !active_fp.is_empty() &&
              q_vecs.length() == clean_queries.length() {
              let scope_bm : @roaring.Roaring = self.store.build_scope_bitmap(
                scope_prefix~,
                include_superseded~,
              ) catch {
                err => raise map_store_err(err)
              }
              let scope_vecs = self.store.load_scope_vectors(
                active_fp,
                scope_prefix~,
                include_superseded~,
              ) catch {
                err => raise map_store_err(err)
              }
              let budget = @mem_core.YieldBudget::new(threshold=2048)
              for q_idx in 0..<clean_queries.length() {
                let q_norm = @mem_ai.l2_normalize(q_vecs[q_idx])
                let best_by_uri : Map[String, VecUriBest] = Map([])
                for entry in scope_vecs {
                  if entry.chunk_id >= 0L && entry.chunk_id <= 0xFFFFFFFFL {
                    if !scope_bm.contains(
                        entry.chunk_id.to_int().reinterpret_as_uint(),
                      ) {
                      continue
                    }
                  }
                  let qv : @mem_ai.QuantizedVec = {
                    quant_type: entry.quant_type,
                    scale_factor: entry.scale_factor,
                    vec_blob: entry.vec_blob,
                    dim: infer_quant_dim(entry.quant_type, entry.vec_blob),
                  }
                  let sim = @mem_ai.dot_quantized(q_norm, qv)
                  budget.tick()
                  if sim > 0.0 {
                    match best_by_uri.get(entry.uri) {
                      Some(prev) =>
                        if sim > prev.sim {
                          best_by_uri[entry.uri] = {
                            uri: entry.uri,
                            chunk_id: entry.chunk_id,
                            sim,
                          }
                        }
                      None =>
                        best_by_uri[entry.uri] = {
                          uri: entry.uri,
                          chunk_id: entry.chunk_id,
                          sim,
                        }
                    }
                  }
                }
                let ranked_vec : Array[VecUriBest] = []
                best_by_uri.each((_k, v) => ranked_vec.push(v))
                ranked_vec.sort_by((a, b) => {
                  if a.sim > b.sim {
                    -1
                  } else if a.sim < b.sim {
                    1
                  } else {
                    a.uri.lexical_compare(b.uri)
                  }
                })
                let weight = if q_idx == 0 { 2.0 } else { 1.0 }
                let top_n = if ranked_vec.length() > 30 {
                  30
                } else {
                  ranked_vec.length()
                }
                for rank in 0..<top_n {
                  let item = ranked_vec[rank]
                  let add = rrf_score(rank, weight)
                  rrf_scores[item.uri] = rrf_scores.get(item.uri).unwrap_or(0.0) +
                    add
                  match best_rank.get(item.uri) {
                    Some(prev) => if rank < prev { best_rank[item.uri] = rank }
                    None => best_rank[item.uri] = rank
                  }
                  hit_vec[item.uri] = true
                  if !best_chunk_id.contains(item.uri) {
                    best_chunk_id[item.uri] = item.chunk_id
                  }
                  push_map_str(
                    explain_map,
                    item.uri,
                    "vec(q\{q_idx}:r\{rank + 1},sim=\{fmt_fixed(item.sim, 2)})",
                  )
                }
              }
            }
        }
      }
    }
    None => ()
  }

  if rrf_scores.is_empty() {
    return ([], degraded_mode)
  }

  // Weighted RRF + Top-Rank Bonus + Cross-Modality Consensus Bonus
  let base_scores : Map[String, Double] = Map([])
  let base_pairs : Array[ScorePair] = []
  rrf_scores.each((uri, rrf_val) => {
    let br = best_rank.get(uri).unwrap_or(999)
    let trb = top_rank_bonus(br)
    let cb = if hit_bm25.get(uri).unwrap_or(false) &&
      hit_vec.get(uri).unwrap_or(false) {
      consensus_bonus
    } else {
      0.0
    }
    let total = rrf_val + trb + cb
    base_scores[uri] = total
    base_pairs.push({ uri, score: total, })
  })
  base_pairs.sort_by((a, b) => {
    if a.score > b.score {
      -1
    } else if a.score < b.score {
      1
    } else {
      a.uri.lexical_compare(b.uri)
    }
  })

  // Scope-first 1-Hop Graph Diffusion from Top-10 seeds
  let seed_count = if base_pairs.length() > 10 {
    10
  } else {
    base_pairs.length()
  }
  let seed_uris : Array[String] = Array(capacity=seed_count)
  for i in 0..<seed_count {
    seed_uris.push(base_pairs[i].uri)
  }
  let s_top = base_pairs[0].score
  let max_graph_boost = 0.5 * s_top

  let graph_boost : Map[String, Double] = Map([])
  let superseded_demote : Map[String, Bool] = Map([])
  let promoted_per_seed : Map[String, Int32] = Map([])

  // 1. Explicit edges (strictly higher priority than shared entities)
  let edge_pairs = self.store.get_1hop_edges(
    seed_uris,
    scope_prefix~,
    include_superseded~,
    per_seed_limit=32,
  ) catch {
    err => raise map_store_err(err)
  }
  for pair in edge_pairs {
    let seed = pair.0
    let edge = pair.1
    let seed_score = base_scores.get(seed).unwrap_or(0.0)
    match edge.rel_type {
      "supersedes" => {
        superseded_demote[edge.dst_target] = true
        push_map_str(hints_map, seed, "[Supersedes: \{edge.dst_target}]")
        push_map_str(
          explain_map,
          edge.dst_target,
          "demoted(superseded_by:\{seed})",
        )
      }
      "partially_superseded_by" => {
        let hint = if edge.detail.is_empty() {
          "[Partially superseded by: \{edge.dst_target}]"
        } else {
          "[Partially superseded by \{edge.dst_target}: \{edge.detail}]"
        }
        push_map_str(hints_map, seed, hint)
        let used = promoted_per_seed.get(seed).unwrap_or(0)
        if used < 5 {
          let add = 0.25 * edge.weight * seed_score
          graph_boost[edge.dst_target] = graph_boost
            .get(edge.dst_target)
            .unwrap_or(0.0) +
            add
          promoted_per_seed[seed] = used + 1
          push_map_str(
            explain_map,
            edge.dst_target,
            "edge(partially_superseded_by:\{seed})",
          )
        }
      }
      _ => {
        let used = promoted_per_seed.get(seed).unwrap_or(0)
        if used < 5 {
          let add = 0.25 * edge.weight * seed_score
          graph_boost[edge.dst_target] = graph_boost
            .get(edge.dst_target)
            .unwrap_or(0.0) +
            add
          promoted_per_seed[seed] = used + 1
          push_map_str(
            hints_map,
            edge.dst_target,
            "[\{edge.rel_type} from \{seed}]",
          )
          push_map_str(
            explain_map,
            edge.dst_target,
            "edge(\{edge.rel_type}:\{seed})",
          )
        }
      }
    }
  }

  // 2. Shared entity mentions with Hub-IDF attenuation
  let ent_neighbors = self.store.get_1hop_entity_neighbors(
    seed_uris,
    scope_prefix~,
    include_superseded~,
    max_df_ratio=0.20,
  ) catch {
    err => raise map_store_err(err)
  }
  for item in ent_neighbors {
    let seed = item.0
    let neighbor = item.1
    let entity_norm = item.2
    let df = item.3
    let used = promoted_per_seed.get(seed).unwrap_or(0)
    let already_boosted = graph_boost.contains(neighbor)
    if used < 5 || already_boosted {
      let seed_score = base_scores.get(seed).unwrap_or(0.0)
      let add = 0.15 * hub_idf_weight(df) * seed_score
      graph_boost[neighbor] = graph_boost.get(neighbor).unwrap_or(0.0) + add
      if !already_boosted {
        promoted_per_seed[seed] = used + 1
      }
      let existing_hints = hints_map.get(neighbor)
      let hint_count = match existing_hints {
        Some(arr) => arr.length()
        None => 0
      }
      if hint_count < 6 {
        push_map_str(hints_map, neighbor, "[Shared entity: \{entity_norm}]")
      }
      let exp_count = match explain_map.get(neighbor) {
        Some(arr) => arr.length()
        None => 0
      }
      if exp_count < 6 {
        push_map_str(explain_map, neighbor, "entity(\{entity_norm},df=\{df})")
      }
    }
  }

  // Combine base + capped graph diffusion scores across all candidate URIs
  let all_uris : Array[String] = []
  let uri_seen : Map[String, Bool] = Map([])
  base_scores.each((u, _s) => {
    if !uri_seen.contains(u) {
      uri_seen[u] = true
      all_uris.push(u)
    }
  })
  graph_boost.each((u, _s) => {
    if !uri_seen.contains(u) {
      uri_seen[u] = true
      all_uris.push(u)
    }
  })

  // Load FileRecords & apply Authority + Trust + Episodic Heat + Supersedes
  let pre_rerank : Array[RankedCandidate] = []
  for uri in all_uris {
    let file_opt = self.store.get_file(uri) catch {
      err => raise map_store_err(err)
    }
    match file_opt {
      None => continue
      Some(file) => {
        if !include_superseded && file.superseded_at is Some(_) {
          continue
        }
        let b_score = base_scores.get(uri).unwrap_or(0.0)
        let raw_boost = graph_boost.get(uri).unwrap_or(0.0)
        let capped_boost = if raw_boost > max_graph_boost {
          max_graph_boost
        } else {
          raw_boost
        }
        let is_sup = file.superseded_at is Some(_) ||
          superseded_demote.get(uri).unwrap_or(false)
        let auth = authority_multiplier(
          file.doc_kind,
          file.trust_class,
          file.pinned,
          is_sup,
        )
        let age_days = if now_sec > file.updated_at && file.updated_at > 0L {
          (now_sec - file.updated_at).to_double() / 86400.0
        } else {
          0.0
        }
        let heat = episodic_heat_factor(
          file.doc_kind,
          file.active_count,
          age_days,
        )
        let score = (b_score + capped_boost) * auth * heat
        let exp_list = explain_map.get(uri).unwrap_or([])
        exp_list.push(
          "auth=\{fmt_fixed(auth, 2)},heat=\{fmt_fixed(heat, 2)},score=\{fmt_fixed(score, 3)}",
        )
        pre_rerank.push({
          file,
          best_chunk: None,
          score,
          explain: join_strings(exp_list, "; "),
          relation_hints: hints_map.get(uri).unwrap_or([]),
          collapsed: false,
        })
      }
    }
  }

  pre_rerank.sort_by((a, b) => {
    if a.score > b.score {
      -1
    } else if a.score < b.score {
      1
    } else {
      a.file.uri.lexical_compare(b.file.uri)
    }
  })

  // Hydrate best chunk for top 40 candidates
  let hydrate_count = if pre_rerank.length() > 40 {
    40
  } else {
    pre_rerank.length()
  }
  let needed_chunk_ids : Array[Int64] = []
  for i in 0..<hydrate_count {
    match best_chunk_id.get(pre_rerank[i].file.uri) {
      Some(cid) => needed_chunk_ids.push(cid)
      None => ()
    }
  }
  let chunk_map = self.store.get_chunks_by_ids(needed_chunk_ids) catch {
    err => raise map_store_err(err)
  }

  let hydrated : Array[RankedCandidate] = Array(capacity=pre_rerank.length())
  for i in 0..<pre_rerank.length() {
    let cand = pre_rerank[i]
    let chunk_opt : @mem_store.ChunkRecord? = if i < hydrate_count {
      match best_chunk_id.get(cand.file.uri) {
        Some(cid) =>
          match chunk_map.get(cid) {
            Some(ch) => Some(ch)
            None => {
              let chs = self.store.get_chunks_for_uri(cand.file.uri) catch {
                err => raise map_store_err(err)
              }
              if chs.is_empty() {
                None
              } else {
                Some(chs[0])
              }
            }
          }
        None => {
          let chs = self.store.get_chunks_for_uri(cand.file.uri) catch {
            err => raise map_store_err(err)
          }
          if chs.is_empty() {
            None
          } else {
            Some(chs[0])
          }
        }
      }
    } else {
      None
    }
    hydrated.push({
      file: cand.file,
      best_chunk: chunk_opt,
      score: cand.score,
      explain: cand.explain,
      relation_hints: cand.relation_hints,
      collapsed: false,
    })
  }

  // Optional Position-Aware Rerank (Top-40 best chunks, Fail-Open)
  match self.rerank_client {
    Some(rr) =>
      if !hydrated.is_empty() {
        let rr_n = if hydrated.length() > 40 { 40 } else { hydrated.length() }
        let docs : Array[String] = Array(capacity=rr_n)
        for i in 0..<rr_n {
          let text = match hydrated[i].best_chunk {
            Some(ch) => ch.content
            None => hydrated[i].file.l0_abstract
          }
          docs.push(text)
        }
        match rr.rerank_fail_open(clean_queries[0], docs) {
          None => push_unique_str(degraded_mode, "rerank_unavailable")
          Some(rr_scores) =>
            if rr_scores.length() == rr_n {
              let reranked_head : Array[RankedCandidate] = Array(capacity=rr_n)
              for i in 0..<rr_n {
                let c = hydrated[i]
                let blended = position_aware_rerank_blend(i + 1, rr_scores[i])
                let new_exp = if c.explain.is_empty() {
                  "rerank(r\{i + 1},rr=\{fmt_fixed(rr_scores[i], 2)},blend=\{fmt_fixed(blended, 3)})"
                } else {
                  "\{c.explain}; rerank(r\{i + 1},rr=\{fmt_fixed(rr_scores[i], 2)},blend=\{fmt_fixed(blended, 3)})"
                }
                reranked_head.push({
                  file: c.file,
                  best_chunk: c.best_chunk,
                  score: blended,
                  explain: new_exp,
                  relation_hints: c.relation_hints,
                  collapsed: c.collapsed,
                })
              }
              reranked_head.sort_by((a, b) => {
                if a.score > b.score {
                  -1
                } else if a.score < b.score {
                  1
                } else {
                  a.file.uri.lexical_compare(b.file.uri)
                }
              })
              for i in 0..<rr_n {
                hydrated[i] = reranked_head[i]
              }
            }
        }
      }
    None => ()
  }

  (hydrated, degraded_mode)
}

///|
/// Primary hybrid retrieval & Coverage-First context assembly entry point (`mem_context`).
pub async fn CyreneEngine::context(
  self : CyreneEngine,
  queries : Array[String],
  scope~ : String = "",
  max_tokens~ : Int32 = 3000,
  session_id~ : String = "",
  include_superseded~ : Bool = false,
  explain~ : Bool = false,
  now_sec~ : Int64 = 0L,
) -> AssembledContext raise EngineError {
  let (ranked, degraded_mode) = self.retrieve_ranked(
    queries,
    scope~,
    include_superseded~,
    now_sec~,
  )
  let with_collapse : Array[RankedCandidate] = Array(capacity=ranked.length())
  for cand in ranked {
    let is_collapsed = !session_id.is_empty() &&
      self.ledger.was_seen_unchanged(
        session_id,
        cand.file.uri,
        cand.file.file_sha256,
      )
    with_collapse.push({
      file: cand.file,
      best_chunk: cand.best_chunk,
      score: cand.score,
      explain: cand.explain,
      relation_hints: cand.relation_hints,
      collapsed: is_collapsed,
    })
  }
  let assembled = assemble_context(
    with_collapse,
    max_tokens,
    degraded_mode,
    explain~,
  )

  let recalled_uris : Array[String] = []
  for hit in assembled.hits {
    if !hit.collapsed {
      recalled_uris.push(hit.file.uri)
      if !session_id.is_empty() {
        self.ledger.mark_seen(session_id, hit.file.uri, hit.file.file_sha256)
      }
    }
  }
  if !recalled_uris.is_empty() {
    self.store.record_recall_hit(recalled_uris, now_sec) catch {
      err => raise map_store_err(err)
    }
  }
  assembled
}

///|
/// Lightweight structured search returning ranked `SearchHitItem`s (`mem_search`).
pub async fn CyreneEngine::search(
  self : CyreneEngine,
  query : String,
  path_prefix~ : String = "",
  include_superseded~ : Bool = false,
  limit~ : Int32 = 10,
  explain~ : Bool = false,
  now_sec~ : Int64 = 0L,
) -> Array[SearchHitItem] raise EngineError {
  if limit <= 0 || query.trim().is_empty() {
    return []
  }
  let (ranked, _degraded) = self.retrieve_ranked(
    [query],
    scope=path_prefix,
    include_superseded~,
    now_sec~,
  )
  let terms = @mem_parse.tokenize_query_terms(query)
  let take = if ranked.length() > limit { limit } else { ranked.length() }
  let out : Array[SearchHitItem] = Array(capacity=take)
  for i in 0..<take {
    let cand = ranked[i]
    let (start_line, end_line, heading_path, snippet) = match cand.best_chunk {
      Some(ch) => {
        let sn = @mem_parse.extract_snippet(
          ch.content,
          terms,
          ch.start_line,
          ch.end_line,
          max_lines=6,
        )
        (ch.start_line, ch.end_line, ch.heading_path, sn)
      }
      None => (1, 1, "", cand.file.l0_abstract)
    }
    out.push({
      uri: cand.file.uri,
      doc_id: cand.file.doc_id,
      l0_abstract: cand.file.l0_abstract,
      start_line,
      end_line,
      heading_path,
      snippet,
      score: cand.score,
      origin: cand.file.origin,
      superseded: cand.file.superseded_at is Some(_),
      explain: if explain {
        cand.explain
      } else {
        ""
      },
    })
  }
  out
}

///|
fn split_lines_exact(text : String) -> Array[String] {
  let norm = text
    .replace_all(old="\r\n", new="\n")
    .replace_all(old="\r", new="\n")
  let lines : Array[String] = []
  for part in norm.split("\n") {
    lines.push(part.to_owned())
  }
  lines
}

///|
fn slice_numbered_lines(
  full_text : String,
  start_line : Int32?,
  end_line : Int32?,
) -> (String, Int32, Int32, Int32) {
  let lines = split_lines_exact(full_text)
  let total = lines.length()
  if total == 0 {
    return ("", 1, 1, 0)
  }
  let s_raw = match start_line {
    Some(v) => v
    None => 1
  }
  let e_raw = match end_line {
    Some(v) => v
    None => total
  }
  let s = if s_raw < 1 { 1 } else if s_raw > total { total } else { s_raw }
  let e = if e_raw < s { s } else if e_raw > total { total } else { e_raw }
  let sb = StringBuilder()
  for ln in s..<=e {
    if ln > s {
      sb.write_char('\n')
    }
    sb.write_string("L\{ln}: ")
    sb.write_string(lines[ln - 1])
  }
  (sb.to_string(), s, e, total)
}

///|
async fn CyreneEngine::check_ignored_for_uri(
  self : CyreneEngine,
  uri : String,
) -> String? {
  let parsed = @mem_core.parse_mem_uri(uri) catch { _ => return None }
  if parsed.rel_path.is_empty() {
    return None
  }
  match self.ignore.is_ignored(parsed.rel_path, false) {
    Some(rule) => return Some(rule)
    None => ()
  }
  // Also check root `.gitignore` / `.memignore` of the target mount if present on disk.
  match self.mounts.get_mount(parsed.mount_alias) {
    Some(entry) => {
      let local_matcher = self.ignore.clone()
      let root = @mem_vfs.normalize_local_path(entry.local_path)
      for ig_name in [".gitignore", ".memignore"] {
        let ig_path = if root.has_suffix("/") {
          root + ig_name
        } else {
          root + "/" + ig_name
        }
        let exists = @fs.exists(ig_path) catch { _ => false }
        if exists {
          let ig_text = @mem_vfs.read_text_file(ig_path) catch { _ => "" }
          if !ig_text.is_empty() {
            local_matcher.add_gitignore_text(ig_text)
          }
        }
      }
      local_matcher.is_ignored(parsed.rel_path, false)
    }
    None => None
  }
}

///|
/// Reads documents by canonical `mem://` URI or 6-hex `#docid` at level `l0`, `l1`, or `l2`
/// (with optional 1-based line slicing), returning ignore-rule diagnostics or `@difflib` close
/// URI suggestions when a requested target is not found (`mem_read`).
pub async fn CyreneEngine::read(
  self : CyreneEngine,
  uris : Array[String],
  level~ : String = "l2",
  start_line? : Int32,
  end_line? : Int32,
) -> Array[ReadResultItem] raise EngineError {
  let norm_level = match level.trim().to_owned().to_lower() {
    "l0" => "l0"
    "l1" => "l1"
    _ => "l2"
  }
  let mut cached_all_uris : Array[String]? = None
  let out : Array[ReadResultItem] = Array(capacity=uris.length())

  for raw_req in uris {
    let req = raw_req.trim().to_owned()
    if req.is_empty() {
      continue
    }
    let mut resolved_file : @mem_store.FileRecord? = None
    let mut custom_err = ""
    let extra_similar : Array[String] = []

    if req.has_prefix("#") || @mem_core.is_short_doc_id(req) {
      let matches = self.store.resolve_doc_id(req) catch {
        err => raise map_store_err(err)
      }
      if matches.length() == 1 {
        resolved_file = Some(matches[0])
      } else if matches.length() > 1 {
        custom_err = "ambiguous doc_id '\{req}' matched \{matches.length()} files"
        for m in matches {
          extra_similar.push(m.uri)
        }
      }
    } else {
      let canonical_opt : String? = try {
        let parsed = @mem_core.parse_mem_uri(req)
        Some(parsed.canonical)
      } catch {
        err => {
          custom_err = format_uri_err(err)
          None
        }
      }
      match canonical_opt {
        Some(canon) =>
          resolved_file = self.store.get_file(canon) catch {
            err => raise map_store_err(err)
          }
        None => ()
      }
    }

    match resolved_file {
      Some(file) => {
        let (body_raw, sl, el, total_lines) = match norm_level {
          "l0" => (file.l0_abstract, 1, 1, 1)
          "l1" =>
            (
              if !file.l1_overview.is_empty() {
                file.l1_overview
              } else {
                file.l0_abstract
              },
              1,
              1,
              1,
            )
          _ => {
            let full_text = try {
              let (_entry, _parsed, local_path) = self.mounts.resolve_uri(
                file.uri,
              )
              @mem_vfs.read_text_file(local_path)
            } catch {
              _ => {
                let chs = self.store.get_chunks_for_uri(file.uri) catch {
                  err => raise map_store_err(err)
                }
                let sb = StringBuilder()
                for i in 0..<chs.length() {
                  if i > 0 {
                    sb.write_char('\n')
                  }
                  sb.write_string(chs[i].content)
                }
                sb.to_string()
              }
            }
            let safe_full = if is_untrusted_origin(file.origin) {
              @mem_redact.neutralize_origin_lines(full_text)
            } else {
              full_text
            }
            if start_line is Some(_) || end_line is Some(_) {
              slice_numbered_lines(safe_full, start_line, end_line)
            } else {
              let lines = split_lines_exact(safe_full)
              let tot = lines.length()
              let (numbered, s, e, t) = slice_numbered_lines(
                safe_full,
                Some(1),
                Some(tot),
              )
              (numbered, s, e, t)
            }
          }
        }
        let safe_content = wrap_origin_content(file.origin, body_raw)
        out.push({
          requested: req,
          uri: file.uri,
          doc_id: file.doc_id,
          found: true,
          level: norm_level,
          origin: file.origin,
          content: safe_content,
          start_line: sl,
          end_line: el,
          total_lines,
          excluded_by_ignore: None,
          similar_uris: [],
          error_message: "",
        })
      }
      None => {
        let ignored_rule = self.check_ignored_for_uri(req) catch { _ => None }
        let similar = if !extra_similar.is_empty() {
          extra_similar
        } else {
          let all_uris = match cached_all_uris {
            Some(u) => u
            None => {
              let files = self.store.list_files(
                include_superseded=true,
                limit=500,
              ) catch {
                err => raise map_store_err(err)
              }
              let list : Array[String] = Array(capacity=files.length())
              for f in files {
                list.push(f.uri)
              }
              cached_all_uris = Some(list)
              list
            }
          }
          @difflib.get_close_matches(req, all_uris, n=3, cutoff=0.4) catch {
            _ => []
          }
        }
        let msg = if !custom_err.is_empty() {
          custom_err
        } else {
          match ignored_rule {
            Some(r) => "excluded by ignore rule '\{r}': \{req}"
            None => "not found: \{req}"
          }
        }
        out.push({
          requested: req,
          uri: "",
          doc_id: "",
          found: false,
          level: norm_level,
          origin: "",
          content: "",
          start_line: 0,
          end_line: 0,
          total_lines: 0,
          excluded_by_ignore: ignored_rule,
          similar_uris: similar,
          error_message: msg,
        })
      }
    }
  }
  out
}

///|
/// Lists registered mounts or indexed files/directories under `uri_prefix` up to `depth` (`mem_ls`).
pub async fn CyreneEngine::ls(
  self : CyreneEngine,
  uri_prefix~ : String = "",
  depth~ : Int32 = 2,
) -> Array[LsEntry] raise EngineError {
  let safe_depth = if depth <= 0 { 1 } else { depth }
  let norm_prefix = normalize_scope_prefix(uri_prefix)
  let out : Array[LsEntry] = []

  if norm_prefix.is_empty() {
    for mount in self.mounts.list_mounts() {
      let m_uri = mount_uri_prefix(mount.mount_alias)
      let files = self.store.list_files(
        prefix=m_uri,
        include_superseded=false,
        limit=500,
      ) catch {
        err => raise map_store_err(err)
      }
      let mut latest : Int64 = 0L
      for f in files {
        if f.updated_at > latest {
          latest = f.updated_at
        }
      }
      out.push({
        uri: m_uri,
        name: mount.mount_alias,
        is_dir: true,
        l0_abstract: mount.context_desc,
        updated_at: latest,
        child_count: files.length(),
      })
      if safe_depth >= 2 {
        let sub = self.ls(uri_prefix=m_uri, depth=safe_depth - 1)
        for item in sub {
          out.push(item)
        }
      }
    }
    return out
  }

  let dir_prefix = if norm_prefix.has_suffix("/") {
    norm_prefix
  } else {
    norm_prefix + "/"
  }
  let files = self.store.list_files(
    prefix=dir_prefix,
    include_superseded=false,
    limit=500,
  ) catch {
    err => raise map_store_err(err)
  }

  let dir_counts : Map[String, Int32] = Map([])
  let dir_updated : Map[String, Int64] = Map([])
  let dir_names : Map[String, String] = Map([])
  let file_entries : Array[LsEntry] = []

  for f in files {
    let rel = match f.uri.strip_prefix(dir_prefix) {
      Some(rest) => rest.to_owned()
      None => continue
    }
    if rel.is_empty() {
      continue
    }
    let segs : Array[String] = []
    for s in rel.split("/") {
      let part = s.to_owned()
      if !part.is_empty() {
        segs.push(part)
      }
    }
    if segs.is_empty() {
      continue
    }
    if segs.length() <= safe_depth {
      file_entries.push({
        uri: f.uri,
        name: segs[segs.length() - 1],
        is_dir: false,
        l0_abstract: f.l0_abstract,
        updated_at: f.updated_at,
        child_count: 0,
      })
    }
    // Register ancestor directories up to safe_depth
    let max_dir_level = if segs.length() - 1 < safe_depth {
      segs.length() - 1
    } else {
      safe_depth
    }
    let sb = StringBuilder()
    sb.write_string(dir_prefix)
    for d in 0..<max_dir_level {
      sb.write_string(segs[d])
      sb.write_char('/')
      let d_uri = sb.to_string()
      dir_counts[d_uri] = dir_counts.get(d_uri).unwrap_or(0) + 1
      let prev_u = dir_updated.get(d_uri).unwrap_or(0L)
      if f.updated_at > prev_u {
        dir_updated[d_uri] = f.updated_at
      }
      dir_names[d_uri] = segs[d]
    }
  }

  dir_counts.each((d_uri, cnt) => {
    out.push({
      uri: d_uri,
      name: dir_names.get(d_uri).unwrap_or(d_uri),
      is_dir: true,
      l0_abstract: "",
      updated_at: dir_updated.get(d_uri).unwrap_or(0L),
      child_count: cnt,
    })
  })
  for fe in file_entries {
    out.push(fe)
  }
  out.sort_by((a, b) => a.uri.lexical_compare(b.uri))
  out
}

///|
/// Builds compact session-boot context (`profile.md` + `active_context.md` + 3 most recent
/// memory titles) strictly bounded by `max_tokens` (`mem context --boot`).
pub async fn CyreneEngine::boot_context(
  self : CyreneEngine,
  max_tokens~ : Int32 = 1500,
  now_sec~ : Int64 = 0L,
) -> String raise EngineError {
  ignore(now_sec)
  let budget = if max_tokens <= 0 { 1500 } else { max_tokens }
  let sb = StringBuilder()
  sb.write_string("# Cyrene Boot Context")

  for
    core_uri in [
      "mem://~/memories/profile.md", "mem://~/memories/active_context.md", "mem://~/profile.md",
      "mem://~/active_context.md",
    ] {
    let text_opt : String? = match
      (self.store.get_file(core_uri) catch { err => raise map_store_err(err) }) {
      Some(_f) => {
        let content = try {
          let (_e, _p, lp) = self.mounts.resolve_uri(core_uri)
          @mem_vfs.read_text_file(lp)
        } catch {
          _ => {
            let chs = self.store.get_chunks_for_uri(core_uri) catch {
              err => raise map_store_err(err)
            }
            let csb = StringBuilder()
            for i in 0..<chs.length() {
              if i > 0 {
                csb.write_char('\n')
              }
              csb.write_string(chs[i].content)
            }
            csb.to_string()
          }
        }
        Some(content)
      }
      None =>
        try {
          let (_e, _p, lp) = self.mounts.resolve_uri(core_uri)
          if @fs.exists(lp) {
            Some(@mem_vfs.read_text_file(lp))
          } else {
            None
          }
        } catch {
          _ => None
        }
    }
    match text_opt {
      Some(body) => {
        let section = "\n\n## \{core_uri}\n\{body}"
        let candidate = sb.to_string() + section
        if @mem_core.estimate_tokens(candidate) <= budget {
          sb.write_string(section)
        } else {
          // Include truncated prefix within remaining budget
          let remaining_tok = budget - @mem_core.estimate_tokens(sb.to_string())
          if remaining_tok > 20 {
            let trunc = truncate_inline_text(body, remaining_tok * 3)
            sb.write_string("\n\n## \{core_uri}\n\{trunc}")
          }
        }
      }
      None => ()
    }
  }

  let recent_files = self.store.list_files(
    prefix="mem://~/",
    include_superseded=false,
    limit=200,
  ) catch {
    err => raise map_store_err(err)
  }
  let non_core : Array[@mem_store.FileRecord] = []
  for f in recent_files {
    if !is_core_budget_uri(f.uri) {
      non_core.push(f)
    }
  }
  non_core.sort_by((a, b) => {
    if a.updated_at > b.updated_at {
      -1
    } else if a.updated_at < b.updated_at {
      1
    } else {
      a.uri.lexical_compare(b.uri)
    }
  })
  let take = if non_core.length() > 3 { 3 } else { non_core.length() }
  if take > 0 {
    let rsb = StringBuilder()
    rsb.write_string("\n\n## Recent Memories")
    for i in 0..<take {
      let f = non_core[i]
      let title_l0 = truncate_inline_text(f.l0_abstract, 100)
      rsb.write_string("\n- \{f.uri} (#\{f.doc_id}): \{title_l0}")
    }
    let rec_block = rsb.to_string()
    if @mem_core.estimate_tokens(sb.to_string() + rec_block) <= budget {
      sb.write_string(rec_block)
    }
  }
  sb.to_string()
}

///|
fn is_core_budget_uri(canonical_uri : String) -> Bool {
  canonical_uri == "mem://~/memories/profile.md" ||
  canonical_uri == "mem://~/memories/active_context.md" ||
  canonical_uri == "mem://~/profile.md" ||
  canonical_uri == "mem://~/active_context.md"
}

///|
async fn CyreneEngine::index_written_file(
  self : CyreneEngine,
  uri : String,
  mount_alias : String,
  rel_path : String,
  local_path : String,
  content : String,
  default_origin : String,
  default_trust : String,
  now_sec : Int64,
) -> @mem_store.FileRecord raise EngineError {
  let byte_size = @fs.file_size(local_path) catch {
    _ => content.length().to_int64()
  }
  let mtime_ns = try {
    let ts = @fs.mtime(local_path, follow_symlink=false)
    let m_sec = ts.sec()
    if now_sec - m_sec < @mem_vfs.racy_window_sec {
      -1L
    } else {
      m_sec * 1_000_000_000L + ts.subsec_nanos().to_int64()
    }
  } catch {
    _ => -1L
  }
  let prev = self.store.get_file(uri) catch { err => raise map_store_err(err) }
  let (pres_at, pres_by) = match prev {
    Some(pf) => (pf.superseded_at, pf.superseded_by)
    None => (None, None)
  }
  // Build stem map from existing indexed files in the same mount
  let mount_files = self.store.list_files(
    prefix=mount_uri_prefix(mount_alias),
    include_superseded=true,
    limit=500,
  ) catch {
    err => raise map_store_err(err)
  }
  let stem_to_uri : Map[String, String] = Map([])
  for mf in mount_files {
    let st = file_stem_lower(mf.rel_path)
    if !st.is_empty() && !stem_to_uri.contains(st) {
      stem_to_uri[st] = mf.uri
    }
  }
  let (file_rec, chunks, edges, entities) = build_file_bundle(
    uri, mount_alias, rel_path, content, mtime_ns, byte_size, now_sec, default_origin,
    default_trust, stem_to_uri, pres_at, pres_by,
  )
  self.store.upsert_file_bundle(file_rec, chunks, edges, entities) catch {
    err => raise map_store_err(err)
  }
  file_rec
}

///|
/// Persists a redacted memory Markdown document (`mem_remember`):
/// - Enforces `Redactor::redact` -> type-level `@mem_redact.Sanitized`.
/// - Enforces Core memory token cap (`<= 1500` tokens for `profile.md` / `active_context.md`).
/// - Optionally checks two-band semantic similarity (`>= 0.96` duplicate warning, `[0.85, 0.96)`
///   non-blocking similar URI hints) when embeddings are active.
/// - Snapshots previous state in `UndoJournal`, writes atomically, re-indexes, and soft-supersedes
///   `supersedes` if provided.
pub async fn CyreneEngine::remember(
  self : CyreneEngine,
  uri : String,
  summary : String,
  content : String,
  category : String,
  entities~ : Array[String] = [],
  links~ : Array[@mem_core.FrontmatterLink] = [],
  supersedes? : String,
  valid_from? : Int64,
  now_sec~ : Int64 = 0L,
) -> RememberResult raise EngineError {
  let (mount_entry, parsed, local_path) = self.mounts.resolve_writable_uri(uri) catch {
    err => raise map_vfs_err(err)
  }
  if parsed.rel_path.is_empty() {
    raise EngineError::Validation(
      "remember requires a file path in URI: \{uri}",
    )
  }

  let red_summary = self.redactor.redact(summary)
  let red_content = self.redactor.redact(content)
  let mut total_redacted = red_summary.redacted_count +
    red_content.redacted_count

  let all_links : Array[@mem_core.FrontmatterLink] = links.copy()
  let superseded_canonical : String? = match supersedes {
    Some(old_raw) => {
      let trimmed = old_raw.trim().to_owned()
      if trimmed.is_empty() {
        None
      } else {
        let canon = if trimmed.has_prefix("mem://") {
          let p = @mem_core.parse_mem_uri(trimmed) catch {
            err => raise EngineError::Core(format_uri_err(err))
          }
          p.canonical
        } else {
          resolve_link_target(
            trimmed,
            mount_entry.mount_alias,
            parsed.rel_path,
            Map([]),
          )
        }
        let mut already_has = false
        for lnk in all_links {
          if lnk.rel == "supersedes" && lnk.target == canon {
            already_has = true
            break
          }
        }
        if !already_has {
          all_links.push({ rel: "supersedes", target: canon, detail: "", })
        }
        Some(canon)
      }
    }
    None => None
  }

  let cat_opt = if category.trim().is_empty() {
    None
  } else {
    Some(category.trim().to_owned())
  }
  let inferred_kind_str = infer_doc_kind(
    mount_entry.mount_alias,
    parsed.rel_path,
    None,
    cat_opt,
  )
  let inferred_kind = @mem_core.DocKind::from_string(inferred_kind_str)

  let norm_entities : Array[String] = []
  for e in entities {
    let ne = @mem_core.normalize_entity(e)
    if !ne.is_empty() && !norm_entities.contains(ne) {
      norm_entities.push(ne)
    }
  }

  let extra : Map[String, String] = Map([])
  extra["origin"] = @mem_core.Origin::AgentRemember.to_string()
  extra["trust_class"] = @mem_core.TrustClass::ModelGenerated.to_string()

  let fm : @mem_core.Frontmatter = {
    summary: red_summary.sanitized.as_str(),
    category: cat_opt,
    doc_kind: inferred_kind,
    entities: norm_entities,
    links: all_links,
    pinned: is_core_budget_uri(parsed.canonical),
    created_at: None,
    valid_from,
    superseded_at: None,
    superseded_by: None,
    extra,
  }

  let rendered = @mem_core.upsert_frontmatter(
    red_content.sanitized.as_str(),
    fm,
  )
  let final_red = self.redactor.redact(rendered)
  total_redacted += final_red.redacted_count
  let final_text = final_red.sanitized.as_str()

  if is_core_budget_uri(parsed.canonical) {
    let tok = @mem_core.estimate_tokens(final_text)
    if tok > core_memory_token_limit {
      raise EngineError::CoreBudgetExceeded(
        tokens=tok,
        limit=core_memory_token_limit,
      )
    }
  }

  // Two-band semantic similarity check when embeddings are active (Fail-Open)
  let mut duplicate_warning : String? = None
  let similar_uris : Array[String] = []
  match self.embed_client {
    Some(client) => {
      let active_fp = match
        (self.store.get_meta("active_embed_fingerprint") catch {
          err => raise map_store_err(err)
        }) {
        Some(v) => v
        None => ""
      }
      if !active_fp.is_empty() && active_fp == client.fingerprint() {
        let probe_text = "\{red_summary.sanitized.as_str()}\n\{red_content.sanitized.as_str()}"
        match client.embed_one_fail_open(probe_text) {
          Some(vec) => {
            let q_norm = @mem_ai.l2_normalize(vec)
            let existing_vecs = self.store.load_scope_vectors(
              active_fp,
              include_superseded=false,
            ) catch {
              err => raise map_store_err(err)
            }
            let best_sim_by_uri : Map[String, Double] = Map([])
            for entry in existing_vecs {
              if entry.uri == parsed.canonical {
                continue
              }
              match superseded_canonical {
                Some(sup_u) => if entry.uri == sup_u { continue }
                None => ()
              }
              let qv : @mem_ai.QuantizedVec = {
                quant_type: entry.quant_type,
                scale_factor: entry.scale_factor,
                vec_blob: entry.vec_blob,
                dim: infer_quant_dim(entry.quant_type, entry.vec_blob),
              }
              let sim = @mem_ai.dot_quantized(q_norm, qv)
              let prev = best_sim_by_uri.get(entry.uri).unwrap_or(-1.0)
              if sim > prev {
                best_sim_by_uri[entry.uri] = sim
              }
            }
            let pairs : Array[ScorePair] = []
            best_sim_by_uri.each((u, s) => {
              if s >= 0.85 {
                pairs.push({ uri: u, score: s, })
              }
            })
            pairs.sort_by((a, b) => {
              if a.score > b.score {
                -1
              } else if a.score < b.score {
                1
              } else {
                a.uri.lexical_compare(b.uri)
              }
            })
            for p in pairs {
              if p.score >= 0.96 && duplicate_warning is None {
                duplicate_warning = Some(
                  "Near-duplicate (\{fmt_fixed(p.score, 2)}) of \{p.uri}",
                )
              } else if p.score >= 0.85 && p.score < 0.96 {
                if similar_uris.length() < 3 {
                  similar_uris.push(p.uri)
                }
              }
            }
          }
          None => ()
        }
      }
    }
    None => ()
  }

  ignore(
    self.journal.record_before_write(parsed.canonical, local_path, now_sec) catch {
      err => raise map_vfs_err(err)
    },
  )
  let nonce = "rem_\{now_sec}_\{@mem_core.short_doc_id(@mem_core.sha256_hex(final_text))}"
  @mem_vfs.atomic_write_sanitized(local_path, final_red.sanitized, nonce) catch {
    err => raise map_vfs_err(err)
  }

  let file_rec = self.index_written_file(
    parsed.canonical,
    mount_entry.mount_alias,
    parsed.rel_path,
    local_path,
    final_text,
    @mem_core.Origin::AgentRemember.to_string(),
    @mem_core.TrustClass::ModelGenerated.to_string(),
    now_sec,
  )

  match superseded_canonical {
    Some(old_uri) =>
      match
        (self.store.get_file(old_uri) catch { err => raise map_store_err(err) }) {
        Some(_) =>
          self.store.mark_superseded(old_uri, parsed.canonical, now_sec) catch {
            err => raise map_store_err(err)
          }
        None => ()
      }
    None => ()
  }

  {
    uri: parsed.canonical,
    doc_id: file_rec.doc_id,
    local_path,
    redacted_count: total_redacted,
    superseded_uri: superseded_canonical,
    duplicate_warning,
    similar_uris,
  }
}

///|
/// Applies a unique search-and-replace patch to a writable memory file (`mem_patch`):
/// - Optionally verifies `expected_section_sha` against extracted Markdown section hashes.
/// - Redacts `replace_block` (and optional `new_summary`), applies `@mem_vfs.apply_unique_patch`,
///   enforces Core memory token budget, records `UndoJournal`, atomic writes `Sanitized`, and re-indexes.
pub async fn CyreneEngine::patch(
  self : CyreneEngine,
  uri : String,
  search_block : String,
  replace_block : String,
  expected_section_sha? : String,
  new_summary? : String,
  now_sec~ : Int64 = 0L,
) -> PatchOpResult raise EngineError {
  let (mount_entry, parsed, local_path) = self.mounts.resolve_writable_uri(uri) catch {
    err => raise map_vfs_err(err)
  }
  let original = @mem_vfs.read_text_file(local_path) catch {
    err => raise map_vfs_err(err)
  }

  match expected_section_sha {
    Some(expected_sha) => {
      let clean_sha = expected_sha.trim().to_owned()
      if !clean_sha.is_empty() {
        let (_fm, body) = @mem_core.parse_frontmatter(original) catch {
          _ => (None, original)
        }
        let doc = @mem_parse.extract_markdown_doc(body)
        let mut matched = false
        for h in doc.headings {
          if h.section_sha256 == clean_sha {
            matched = true
            break
          }
        }
        if !matched {
          raise EngineError::Validation(
            "expected_section_sha '\{clean_sha}' did not match any section in \{parsed.canonical}",
          )
        }
      }
    }
    None => ()
  }

  let red_replace = self.redactor.redact(replace_block)
  let mut total_redacted = red_replace.redacted_count

  let patch_res = @mem_vfs.apply_unique_patch(
    original,
    search_block,
    red_replace.sanitized.as_str(),
  ) catch {
    err => raise map_vfs_err(err)
  }

  let updated_raw = match new_summary {
    Some(ns) => {
      let red_ns = self.redactor.redact(ns)
      total_redacted += red_ns.redacted_count
      let (fm_opt, body) = @mem_core.parse_frontmatter(
        patch_res.patched_content,
      ) catch {
        _ => (None, patch_res.patched_content)
      }
      let base_fm = match fm_opt {
        Some(f) => f
        None => @mem_core.Frontmatter::empty()
      }
      let next_fm : @mem_core.Frontmatter = {
        summary: red_ns.sanitized.as_str(),
        category: base_fm.category,
        doc_kind: base_fm.doc_kind,
        entities: base_fm.entities,
        links: base_fm.links,
        pinned: base_fm.pinned,
        created_at: base_fm.created_at,
        valid_from: base_fm.valid_from,
        superseded_at: base_fm.superseded_at,
        superseded_by: base_fm.superseded_by,
        extra: base_fm.extra,
      }
      @mem_core.upsert_frontmatter(body, next_fm)
    }
    None => patch_res.patched_content
  }

  let final_red = self.redactor.redact(updated_raw)
  total_redacted += final_red.redacted_count
  let final_text = final_red.sanitized.as_str()

  if is_core_budget_uri(parsed.canonical) {
    let tok = @mem_core.estimate_tokens(final_text)
    if tok > core_memory_token_limit {
      raise EngineError::CoreBudgetExceeded(
        tokens=tok,
        limit=core_memory_token_limit,
      )
    }
  }

  ignore(
    self.journal.record_before_write(parsed.canonical, local_path, now_sec) catch {
      err => raise map_vfs_err(err)
    },
  )
  let nonce = "pat_\{now_sec}_\{@mem_core.short_doc_id(@mem_core.sha256_hex(final_text))}"
  @mem_vfs.atomic_write_sanitized(local_path, final_red.sanitized, nonce) catch {
    err => raise map_vfs_err(err)
  }

  let file_rec = self.index_written_file(
    parsed.canonical,
    mount_entry.mount_alias,
    parsed.rel_path,
    local_path,
    final_text,
    @mem_core.Origin::AgentRemember.to_string(),
    @mem_core.TrustClass::ModelGenerated.to_string(),
    now_sec,
  )

  {
    uri: parsed.canonical,
    doc_id: file_rec.doc_id,
    replaced_start_line: patch_res.replaced_start_line,
    replaced_end_line: patch_res.replaced_end_line,
    redacted_count: total_redacted,
  }
}

///|
/// Rolls back up to `steps` recent write mutations via `UndoJournal` and synchronizes SQLite (`mem_undo`).
pub async fn CyreneEngine::undo(
  self : CyreneEngine,
  steps~ : Int32 = 1,
  now_sec~ : Int64 = 0L,
) -> UndoOpResult raise EngineError {
  let entries = self.journal.undo_last(steps~) catch {
    err => raise map_vfs_err(err)
  }
  let restored_uris : Array[String] = []
  let removed_uris : Array[String] = []
  for entry in entries {
    if entry.had_previous {
      let content = @mem_vfs.read_text_file(entry.local_path) catch {
        err => raise map_vfs_err(err)
      }
      let parsed = @mem_core.parse_mem_uri(entry.uri) catch {
        err => raise EngineError::Core(format_uri_err(err))
      }
      ignore(
        self.index_written_file(
          parsed.canonical,
          parsed.mount_alias,
          parsed.rel_path,
          entry.local_path,
          content,
          @mem_core.Origin::AgentRemember.to_string(),
          @mem_core.TrustClass::ModelGenerated.to_string(),
          now_sec,
        ),
      )
      restored_uris.push(parsed.canonical)
    } else {
      ignore(
        self.store.delete_files_cascade([entry.uri], now_sec~) catch {
          err => raise map_store_err(err)
        },
      )
      removed_uris.push(entry.uri)
    }
  }
  { undone_count: entries.length(), restored_uris, removed_uris, }
}

///|
/// Extracts readable Markdown from HTML, neutralizes forged `Origin:` lines, redacts secrets,
/// persists with `origin = "web_import"` and `trust_class = "tool_result"`, and indexes it.
pub async fn CyreneEngine::add_url_html(
  self : CyreneEngine,
  url : String,
  html : String,
  target_uri : String,
  now_sec~ : Int64 = 0L,
) -> RememberResult raise EngineError {
  let (mount_entry, parsed, local_path) = self.mounts.resolve_writable_uri(
    target_uri,
  ) catch {
    err => raise map_vfs_err(err)
  }
  if parsed.rel_path.is_empty() {
    raise EngineError::Validation(
      "add_url_html requires a file path in target_uri: \{target_uri}",
    )
  }

  let (raw_title, raw_md) = @mem_parse.extract_web_markdown(html, url~)
  let neutralized_md = @mem_redact.neutralize_origin_lines(raw_md)
  let red_title = self.redactor.redact(
    if raw_title.trim().is_empty() {
      url
    } else {
      raw_title
    },
  )
  let red_body = self.redactor.redact(neutralized_md)
  let mut total_redacted = red_title.redacted_count + red_body.redacted_count

  let extra : Map[String, String] = Map([])
  extra["origin"] = @mem_core.Origin::WebImport.to_string()
  extra["trust_class"] = @mem_core.TrustClass::ToolResult.to_string()
  extra["source_url"] = url

  let fm : @mem_core.Frontmatter = {
    summary: red_title.sanitized.as_str(),
    category: Some("web_import"),
    doc_kind: Some(@mem_core.DocKind::Resource),
    entities: [],
    links: [],
    pinned: false,
    created_at: None,
    valid_from: None,
    superseded_at: None,
    superseded_by: None,
    extra,
  }
  let rendered = @mem_core.upsert_frontmatter(red_body.sanitized.as_str(), fm)
  let final_red = self.redactor.redact(rendered)
  total_redacted += final_red.redacted_count
  let final_text = final_red.sanitized.as_str()

  ignore(
    self.journal.record_before_write(parsed.canonical, local_path, now_sec) catch {
      err => raise map_vfs_err(err)
    },
  )
  let nonce = "web_\{now_sec}_\{@mem_core.short_doc_id(@mem_core.sha256_hex(final_text))}"
  @mem_vfs.atomic_write_sanitized(local_path, final_red.sanitized, nonce) catch {
    err => raise map_vfs_err(err)
  }

  let file_rec = self.index_written_file(
    parsed.canonical,
    mount_entry.mount_alias,
    parsed.rel_path,
    local_path,
    final_text,
    @mem_core.Origin::WebImport.to_string(),
    @mem_core.TrustClass::ToolResult.to_string(),
    now_sec,
  )

  {
    uri: parsed.canonical,
    doc_id: file_rec.doc_id,
    local_path,
    redacted_count: total_redacted,
    superseded_uri: None,
    duplicate_warning: None,
    similar_uris: [],
  }
}

///|
fn canonical_pair_key(a : String, b : String) -> (String, String, String) {
  if a.lexical_compare(b) <= 0 {
    (a, b, a + "||" + b)
  } else {
    (b, a, b + "||" + a)
  }
}

///|
/// Offline memory consolidation & hygiene pass (`mem dream`):
/// - **Tier-1 (Zero-LLM)**: identifies stale episodic memories, dirty/ungrounded derived cards,
///   missing-link candidates (via shared entities or vector sweet-spot `[0.35, 0.70]`), and
///   duplicate candidates (identical hashes or vector similarity `[0.85, 0.97)`).
/// - **Tier-2 (Optional ChatClient)**: when `dry_run == false` and `chat_client` is configured,
///   produces consolidation summaries with Fail-Open error handling.
pub async fn CyreneEngine::dream(
  self : CyreneEngine,
  dry_run~ : Bool = true,
  now_sec~ : Int64 = 0L,
) -> DreamReport raise EngineError {
  let files = self.store.list_files(include_superseded=false, limit=500) catch {
    err => raise map_store_err(err)
  }

  let stale_episodic_uris : Array[String] = []
  let all_uris : Array[String] = Array(capacity=files.length())
  let sha_groups : Map[String, Array[String]] = Map([])
  let file_by_uri : Map[String, @mem_store.FileRecord] = Map([])

  for f in files {
    all_uris.push(f.uri)
    file_by_uri[f.uri] = f
    if f.doc_kind == "episodic" && now_sec > f.updated_at && f.updated_at > 0L {
      let age_sec = now_sec - f.updated_at
      if age_sec >= 30L * 86400L ||
        (f.active_count == 0 && age_sec >= 14L * 86400L) {
        stale_episodic_uris.push(f.uri)
      }
    }
    match sha_groups.get(f.file_sha256) {
      Some(arr) => arr.push(f.uri)
      None => sha_groups[f.file_sha256] = [f.uri]
    }
  }

  let dirty_files = self.store.list_dirty_derived() catch {
    err => raise map_store_err(err)
  }
  let dirty_derived_uris : Array[String] = Array(capacity=dirty_files.length())
  for df in dirty_files {
    dirty_derived_uris.push(df.uri)
  }

  // Track existing explicit edge pairs so we only report genuinely missing links.
  let existing_edge_pairs : Map[String, Bool] = Map([])
  if !all_uris.is_empty() {
    let edges = self.store.get_1hop_edges(
      all_uris,
      include_superseded=false,
      per_seed_limit=32,
    ) catch {
      err => raise map_store_err(err)
    }
    for pair in edges {
      let (_, _, pkey) = canonical_pair_key(pair.0, pair.1.dst_target)
      existing_edge_pairs[pkey] = true
    }
  }

  let missing_link_candidates : Array[DreamLinkCandidate] = []
  let link_pair_seen : Map[String, Bool] = Map([])

  // Missing-link candidates via shared entities
  if !all_uris.is_empty() {
    let shared_ents = self.store.get_1hop_entity_neighbors(
      all_uris,
      include_superseded=false,
      max_df_ratio=0.25,
    ) catch {
      err => raise map_store_err(err)
    }
    for item in shared_ents {
      let (ua, ub, pkey) = canonical_pair_key(item.0, item.1)
      if ua == ub ||
        existing_edge_pairs.contains(pkey) ||
        link_pair_seen.contains(pkey) {
        continue
      }
      link_pair_seen[pkey] = true
      missing_link_candidates.push({
        uri_a: ua,
        uri_b: ub,
        reason: "shared_entity:\{item.2}",
        score: hub_idf_weight(item.3),
      })
    }
  }

  // Duplicate candidates from identical file hashes
  let duplicate_candidates : Array[DreamDuplicateCandidate] = []
  let dup_pair_seen : Map[String, Bool] = Map([])
  sha_groups.each((_sha, uris) => {
    if uris.length() >= 2 {
      for i in 0..<uris.length() {
        for j in (i + 1)..<uris.length() {
          let (ua, ub, pkey) = canonical_pair_key(uris[i], uris[j])
          if !dup_pair_seen.contains(pkey) {
            dup_pair_seen[pkey] = true
            duplicate_candidates.push({ uri_a: ua, uri_b: ub, similarity: 1.0, })
          }
        }
      }
    }
  })

  // Optional vector-based sweet-spot [0.35, 0.70] links & [0.85, 0.97) duplicates
  let active_fp = match
    (self.store.get_meta("active_embed_fingerprint") catch {
      err => raise map_store_err(err)
    }) {
    Some(v) => v
    None => ""
  }
  if !active_fp.is_empty() {
    let scope_vecs = self.store.load_scope_vectors(
      active_fp,
      include_superseded=false,
    ) catch {
      err => raise map_store_err(err)
    }
    // Keep the first chunk vector per URI (capped at 100 docs to bound O(N^2))
    let doc_vecs : Array[(String, Array[Double])] = []
    let vec_seen : Map[String, Bool] = Map([])
    for entry in scope_vecs {
      if vec_seen.contains(entry.uri) {
        continue
      }
      vec_seen[entry.uri] = true
      let qv : @mem_ai.QuantizedVec = {
        quant_type: entry.quant_type,
        scale_factor: entry.scale_factor,
        vec_blob: entry.vec_blob,
        dim: infer_quant_dim(entry.quant_type, entry.vec_blob),
      }
      doc_vecs.push((entry.uri, @mem_ai.decode_quantized(qv)))
      if doc_vecs.length() >= 100 {
        break
      }
    }
    let budget = @mem_core.YieldBudget::new(threshold=1024)
    for i in 0..<doc_vecs.length() {
      for j in (i + 1)..<doc_vecs.length() {
        let sim = @mem_ai.cosine_similarity(doc_vecs[i].1, doc_vecs[j].1)
        budget.tick()
        let (ua, ub, pkey) = canonical_pair_key(doc_vecs[i].0, doc_vecs[j].0)
        if sim >= 0.85 && sim < 0.97 {
          if !dup_pair_seen.contains(pkey) {
            dup_pair_seen[pkey] = true
            duplicate_candidates.push({ uri_a: ua, uri_b: ub, similarity: sim, })
          }
        } else if sim >= 0.35 && sim <= 0.70 {
          if !existing_edge_pairs.contains(pkey) &&
            !link_pair_seen.contains(pkey) {
            link_pair_seen[pkey] = true
            missing_link_candidates.push({
              uri_a: ua,
              uri_b: ub,
              reason: "vector_sweet_spot",
              score: sim,
            })
          }
        }
      }
    }
  }

  // Tier-2 optional ChatClient summarization when !dry_run
  let tier2_summaries : Array[String] = []
  if !dry_run {
    match self.chat_client {
      Some(chat) => {
        let target_uris : Array[String] = []
        for u in stale_episodic_uris {
          if target_uris.length() < 5 {
            target_uris.push(u)
          }
        }
        for u in dirty_derived_uris {
          if target_uris.length() < 5 && !target_uris.contains(u) {
            target_uris.push(u)
          }
        }
        if !target_uris.is_empty() {
          let psb = StringBuilder()
          psb.write_string(
            "Consolidate the following stale or dirty memory notes into concise bullets. Return JSON: {\"summaries\": [\"...\"]}.\n",
          )
          for u in target_uris {
            let l0 = match file_by_uri.get(u) {
              Some(f) => f.l0_abstract
              None => u
            }
            psb.write_string("- \{u}: \{l0}\n")
          }
          let chat_res : @json.Json? = chat.complete_json_fail_open(
            "You are Cyrene memory consolidator. Respond with strict JSON only.",
            psb.to_string(),
          )
          match chat_res {
            Some(@json.Json::Object(obj)) =>
              match obj.get("summaries") {
                Some(@json.Json::Array(items)) =>
                  for it in items {
                    match it {
                      @json.Json::String(s) =>
                        if !s.trim().is_empty() {
                          tier2_summaries.push(s.trim().to_owned())
                        }
                      _ => ()
                    }
                  }
                _ =>
                  match obj.get("summary") {
                    Some(@json.Json::String(s)) =>
                      if !s.trim().is_empty() {
                        tier2_summaries.push(s.trim().to_owned())
                      }
                    _ => ()
                  }
              }
            _ => ()
          }
        }
      }
      None => ()
    }
  }

  {
    dry_run,
    stale_episodic_uris,
    missing_link_candidates,
    duplicate_candidates,
    dirty_derived_uris,
    tier2_summaries,
  }
}

///|
async fn count_orphan_temps_readonly(dir : String) -> Int32 noraise {
  let root = @mem_vfs.normalize_local_path(dir)
  let exists = @fs.exists(root) catch { _ => false }
  if !exists {
    return 0
  }
  let mut count : Int32 = 0
  let stack : Array[String] = [root]
  while !stack.is_empty() {
    let curr = match stack.pop() {
      Some(d) => d
      None => break
    }
    let names = @fs.readdir(
      curr,
      include_hidden=true,
      include_special=false,
      sort=false,
    ) catch {
      _ => continue
    }
    for name in names {
      if name == "." || name == ".." {
        continue
      }
      let child = if curr.has_suffix("/") {
        curr + name
      } else {
        curr + "/" + name
      }
      let fkind = @fs.kind(child, follow_symlink=false) catch { _ => continue }
      match fkind {
        @fs.FileKind::Directory => stack.push(child)
        @fs.FileKind::Regular => if name.contains(".memtmp.") { count += 1 }
        _ => ()
      }
    }
  }
  count
}

///|
/// Runs non-destructive health diagnostics across SQLite integrity, mounts, and temp files (`mem doctor`).
pub async fn CyreneEngine::doctor(
  self : CyreneEngine,
) -> DoctorReport raise EngineError {
  let integrity_ok = self.store.integrity_check() catch {
    err => raise map_store_err(err)
  }
  let mounts_ok : Array[String] = []
  let mounts_missing : Array[String] = []
  for entry in self.mounts.list_mounts() {
    let ok = try {
      if !@fs.exists(entry.local_path) {
        false
      } else {
        match @fs.kind(entry.local_path, follow_symlink=true) {
          @fs.FileKind::Directory => true
          _ => false
        }
      }
    } catch {
      _ => false
    }
    if ok {
      mounts_ok.push(entry.mount_alias)
    } else {
      mounts_missing.push(entry.mount_alias)
    }
  }
  let orphan_temps_found = count_orphan_temps_readonly(self.home_dir)
  let stats = self.store.get_stats() catch { err => raise map_store_err(err) }
  {
    integrity_ok,
    orphan_temps_found,
    mounts_ok,
    mounts_missing,
    embed_fingerprint: stats.active_embed_fingerprint,
    embed_configured: self.embed_client is Some(_),
    rerank_configured: self.rerank_client is Some(_),
    chat_configured: self.chat_client is Some(_),
    stats,
  }
}

///|
/// Sweeps orphan `.memtmp.*` files, GCs unreferenced `embedding_cache` rows, optimizes FTS5,
/// and runs SQLite `VACUUM`. Returns the count of GC'd embedding cache rows.
pub async fn CyreneEngine::cleanup(
  self : CyreneEngine,
) -> Int64 raise EngineError {
  ignore(@mem_vfs.cleanup_orphan_temps(self.home_dir))
  self.store.cleanup_and_optimize() catch {
    err => raise map_store_err(err)
  }
}

///|
/// Returns current corpus and index statistics from `MemStore`.
pub async fn CyreneEngine::stats(
  self : CyreneEngine,
) -> @mem_store.StoreStats raise EngineError {
  self.store.get_stats() catch {
    err => raise map_store_err(err)
  }
}
