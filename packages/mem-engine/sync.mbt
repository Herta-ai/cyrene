///|
/// Reconciliation summary produced by `sync_mount_files` for a single mounted directory.
#derive(Eq, Debug)
pub(all) struct SyncSummary {
  mount_alias : String
  scanned : Int32
  indexed : Int32
  unchanged : Int32
  deleted : Int32
  root_missing : Bool
  circuit_breaker_tripped : Bool
}

///|
/// Incremental embedding summary produced by `sync_missing_embeddings`.
#derive(Eq, Debug)
pub(all) struct EmbedSummary {
  processed : Int32
  cached_skipped : Int32
  failed : Bool
}

///|
fn is_markdown_rel_path(rel_path : String) -> Bool {
  let lower = rel_path.to_lower()
  lower.has_suffix(".md") ||
  lower.has_suffix(".markdown") ||
  lower.has_suffix(".txt")
}

///|
fn file_stem_lower(rel_path : String) -> String {
  let norm = rel_path.replace_all(old="\\", new="/")
  let base = match norm.rev_find("/") {
    Some(idx) => norm[idx + 1:].to_owned()
    None => norm
  }
  let stem = match base.rev_find(".") {
    Some(dot) => if dot > 0 { base[:dot].to_owned() } else { base }
    None => base
  }
  stem.to_lower()
}

///|
fn parent_dir_of_rel(rel_path : String) -> String {
  let norm = rel_path.replace_all(old="\\", new="/")
  match norm.rev_find("/") {
    Some(idx) => norm[:idx].to_owned()
    None => ""
  }
}

///|
fn mount_uri_prefix(mount_alias : String) -> String {
  if mount_alias == "~" {
    "mem://~/"
  } else {
    "mem://resources/\{mount_alias}/"
  }
}

///|
fn uri_to_local_path(mount_entry : @mem_vfs.MountEntry, uri : String) -> String {
  let prefix = mount_uri_prefix(mount_entry.mount_alias)
  let rel = match uri.strip_prefix(prefix) {
    Some(rest) => rest.to_owned()
    None => uri
  }
  let root = @mem_vfs.normalize_local_path(mount_entry.local_path)
  if rel.is_empty() {
    root
  } else if root.has_suffix("/") {
    root + rel
  } else {
    root + "/" + rel
  }
}

///|
fn infer_doc_kind(
  mount_alias : String,
  rel_path : String,
  fm_doc_kind : @mem_core.DocKind?,
  category : String?,
) -> String {
  match fm_doc_kind {
    Some(dk) => return dk.to_string()
    None => ()
  }
  let lower_rel = rel_path.replace_all(old="\\", new="/").to_lower()
  if mount_alias == "~" {
    if lower_rel == "profile.md" ||
      lower_rel == "active_context.md" ||
      lower_rel.has_prefix("core/") {
      return @mem_core.DocKind::CoreMemory.to_string()
    }
    if lower_rel.has_prefix("skills/") {
      return @mem_core.DocKind::Skill.to_string()
    }
    if lower_rel.has_prefix("memories/episodic/") ||
      lower_rel.has_prefix("episodic/") ||
      lower_rel.has_prefix("sessions/") {
      return @mem_core.DocKind::Episodic.to_string()
    }
    match category {
      Some(cat) =>
        match cat.trim().to_owned().to_lower() {
          "core" | "core_memory" =>
            return @mem_core.DocKind::CoreMemory.to_string()
          "episodic" | "session" | "event" =>
            return @mem_core.DocKind::Episodic.to_string()
          "skill" => return @mem_core.DocKind::Skill.to_string()
          "web_import" | "resource" =>
            return @mem_core.DocKind::Resource.to_string()
          _ => ()
        }
      None => ()
    }
    return @mem_core.DocKind::Semantic.to_string()
  }
  if lower_rel.has_prefix("skills/") {
    @mem_core.DocKind::Skill.to_string()
  } else {
    @mem_core.DocKind::Resource.to_string()
  }
}

///|
fn resolve_link_target(
  raw_target : String,
  mount_alias : String,
  rel_path : String,
  stem_to_uri : Map[String, String],
) -> String {
  let trimmed = raw_target.trim().to_owned()
  if trimmed.is_empty() {
    return ""
  }
  if trimmed.has_prefix("mem://") {
    let parsed = @mem_core.parse_mem_uri(trimmed) catch { _ => return trimmed }
    return parsed.canonical
  }
  // Check exact stem match inside the same mount first.
  let clean_target = trimmed.replace_all(old="\\", new="/")
  let stem_key = file_stem_lower(clean_target)
  match stem_to_uri.get(stem_key) {
    Some(found_uri) => if !clean_target.contains("/") { return found_uri }
    None => ()
  }
  let with_ext = if clean_target.contains(".") {
    clean_target
  } else {
    clean_target + ".md"
  }
  let candidate_uri = if with_ext.contains("/") {
    mount_uri_prefix(mount_alias) + with_ext.trim_start(chars="/").to_owned()
  } else {
    let parent = parent_dir_of_rel(rel_path)
    if parent.is_empty() {
      mount_uri_prefix(mount_alias) + with_ext
    } else {
      mount_uri_prefix(mount_alias) + parent + "/" + with_ext
    }
  }
  let parsed = @mem_core.parse_mem_uri(candidate_uri) catch {
    _ => return trimmed
  }
  parsed.canonical
}

///|
fn build_file_bundle(
  uri : String,
  mount_alias : String,
  rel_path : String,
  content : String,
  mtime_ns : Int64,
  byte_size : Int64,
  now_sec : Int64,
  default_origin : String,
  default_trust_class : String,
  stem_to_uri : Map[String, String],
  preserve_superseded_at : Int64?,
  preserve_superseded_by : String?,
) -> (
  @mem_store.FileRecord,
  Array[@mem_parse.ParsedChunk],
  Array[@mem_store.EdgeRecord],
  Array[@mem_store.EntityMentionRecord],
) {
  let file_sha256 = @mem_core.sha256_hex(content)
  let doc_id = @mem_core.short_doc_id(file_sha256)
  let is_md = is_markdown_rel_path(rel_path)

  let (fm_opt, body_text) : (@mem_core.Frontmatter?, String) = if is_md {
    @mem_core.parse_frontmatter(content) catch {
      _ => (None, content)
    }
  } else {
    (None, content)
  }

  let extracted = if is_md {
    let fallback_title = file_stem_lower(rel_path)
    match fm_opt {
      Some(fm) =>
        if !fm.summary.trim().is_empty() {
          @mem_parse.extract_markdown_doc(
            body_text,
            frontmatter_summary=fm.summary,
            fallback_title~,
          )
        } else {
          @mem_parse.extract_markdown_doc(body_text, fallback_title~)
        }
      None => @mem_parse.extract_markdown_doc(body_text, fallback_title~)
    }
  } else {
    @mem_parse.extract_code_doc(content, rel_path)
  }

  let chunks = @mem_parse.chunk_markdown(content)

  let fm_doc_kind = match fm_opt {
    Some(fm) => fm.doc_kind
    None => None
  }
  let category = match fm_opt {
    Some(fm) => fm.category
    None => None
  }
  let doc_kind = infer_doc_kind(mount_alias, rel_path, fm_doc_kind, category)

  let origin = match fm_opt {
    Some(fm) =>
      match fm.extra.get("origin") {
        Some(raw_o) =>
          match @mem_core.Origin::from_string(raw_o) {
            Some(o) => o.to_string()
            None => default_origin
          }
        None => default_origin
      }
    None => default_origin
  }

  let trust_class = match fm_opt {
    Some(fm) =>
      match fm.extra.get("trust_class") {
        Some(raw_t) =>
          match @mem_core.TrustClass::from_string(raw_t) {
            Some(tc) => tc.to_string()
            None => default_trust_class
          }
        None => default_trust_class
      }
    None => default_trust_class
  }

  let pinned = match fm_opt {
    Some(fm) => fm.pinned
    None => false
  }
  let valid_from = match fm_opt {
    Some(fm) => fm.valid_from
    None => None
  }
  let superseded_at = match fm_opt {
    Some(fm) =>
      match fm.superseded_at {
        Some(ts) => Some(ts)
        None => preserve_superseded_at
      }
    None => preserve_superseded_at
  }
  let superseded_by = match fm_opt {
    Some(fm) =>
      match fm.superseded_by {
        Some(by) => Some(by)
        None => preserve_superseded_by
      }
    None => preserve_superseded_by
  }

  // Build explicit edges (wikilinks + frontmatter links), deduplicated.
  let edges : Array[@mem_store.EdgeRecord] = []
  let edge_seen : Map[String, Bool] = Map([])
  for wl in extracted.wikilinks {
    let dst = resolve_link_target(wl, mount_alias, rel_path, stem_to_uri)
    if !dst.is_empty() && dst != uri {
      let key = "wikilink|" + dst
      if !edge_seen.contains(key) {
        edge_seen[key] = true
        edges.push({
          src_uri: uri,
          rel_type: @mem_core.RelationType::Wikilink.to_string(),
          dst_target: dst,
          weight: 1.0,
          detail: "",
        })
      }
    }
  }
  match fm_opt {
    Some(fm) =>
      for lnk in fm.links {
        let rel_norm = match @mem_core.RelationType::from_string(lnk.rel) {
          Some(r) => r.to_string()
          None => lnk.rel.trim().to_owned().to_lower()
        }
        let dst = resolve_link_target(
          lnk.target,
          mount_alias,
          rel_path,
          stem_to_uri,
        )
        if !rel_norm.is_empty() && !dst.is_empty() && dst != uri {
          let key = rel_norm + "|" + dst
          if !edge_seen.contains(key) {
            edge_seen[key] = true
            edges.push({
              src_uri: uri,
              rel_type: rel_norm,
              dst_target: dst,
              weight: 1.0,
              detail: lnk.detail,
            })
          }
        }
      }
    None => ()
  }

  // Build normalized entity mentions (frontmatter entities + code symbols).
  let entities : Array[@mem_store.EntityMentionRecord] = []
  let ent_seen : Map[String, Bool] = Map([])
  match fm_opt {
    Some(fm) =>
      for raw_e in fm.entities {
        let norm = @mem_core.normalize_entity(raw_e)
        if !norm.is_empty() && !ent_seen.contains(norm) {
          ent_seen[norm] = true
          entities.push({ entity_norm: norm, uri, source: "agent_tag", })
        }
      }
    None => ()
  }
  for sym in extracted.code_symbols {
    let norm = @mem_core.normalize_entity(sym)
    if !norm.is_empty() && !ent_seen.contains(norm) {
      ent_seen[norm] = true
      entities.push({ entity_norm: norm, uri, source: "code_symbol", })
    }
  }

  let l0 = if !extracted.l0_abstract.trim().is_empty() {
    extracted.l0_abstract
  } else {
    rel_path
  }
  let file_rec : @mem_store.FileRecord = {
    uri,
    doc_id,
    mount_alias,
    rel_path,
    file_sha256,
    mtime_ns,
    byte_size,
    doc_kind,
    category,
    origin,
    trust_class,
    pinned,
    l0_abstract: l0,
    l1_overview: extracted.l1_overview,
    valid_from,
    superseded_at,
    superseded_by,
    active_count: 0,
    last_recalled_at: None,
    needs_rebuild: false,
    missing_strikes: 0,
    updated_at: now_sec,
  }
  (file_rec, chunks, edges, entities)
}

///|
/// Synchronizes a mounted real directory against `store`:
/// - Scans via `@mem_vfs.scan_mount` and aborts safely on `root_missing` (Fail-Closed).
/// - Loads existing fingerprints via strict `load_mount_fingerprints`.
/// - Skips unchanged files outside the 5-second racily-clean window; deduplicates by SHA-256.
/// - Parses YAML frontmatter, L0/L1, wikilinks, entities, and chunks; upserts per file and
///   yields via `budget.tick()` BETWEEN files (never inside an open SQLite transaction).
/// - Marks missing files via two-strike `mark_missing_strikes` and enforces the deletion
///   circuit breaker (`> max(3, old_count / 2)` or `old_count > 0 && scanned == 0`) before
///   calling `delete_files_cascade`.
pub async fn sync_mount_files(
  store : @mem_store.MemStore,
  mount_entry : @mem_vfs.MountEntry,
  ignore : @mem_vfs.IgnoreMatcher,
  now_sec : Int64,
  budget : @mem_core.YieldBudget,
  memories_dir~ : String = "",
) -> SyncSummary raise @mem_store.StoreError {
  store.upsert_mount({
    mount_alias: mount_entry.mount_alias,
    local_path: @mem_vfs.normalize_local_path(mount_entry.local_path),
    writable: mount_entry.writable,
    context_desc: mount_entry.context_desc,
    created_at: now_sec,
  })

  let norm_mem_dir = if memories_dir.trim().is_empty() {
    ""
  } else {
    @mem_vfs.normalize_local_path(memories_dir)
  }
  let has_custom_memories = mount_entry.mount_alias == "~" &&
    !norm_mem_dir.is_empty()

  let effective_ignore = if mount_entry.mount_alias == "~" {
    let cloned = ignore.clone()
    cloned.add_pattern("/data/")
    cloned.add_pattern("/daemon.json")
    cloned.add_pattern("/daemon.lock.sqlite")
    cloned.add_pattern("/config.toml")
    if has_custom_memories {
      cloned.add_pattern("/memories/")
    }
    cloned
  } else {
    ignore
  }
  let base_scan = @mem_vfs.scan_mount(
    mount_entry, effective_ignore, now_sec, budget,
  )
  let scanned_files : Array[@mem_vfs.ScannedFile] = []
  let mut any_root_missing = base_scan.root_missing
  if !base_scan.root_missing {
    for sf in base_scan.files {
      scanned_files.push(sf)
    }
  }
  if has_custom_memories {
    let mem_entry : @mem_vfs.MountEntry = {
      mount_alias: "~",
      local_path: norm_mem_dir,
      writable: true,
      context_desc: "Custom memories_dir",
    }
    let mem_scan = @mem_vfs.scan_mount(mem_entry, ignore, now_sec, budget)
    if mem_scan.root_missing {
      any_root_missing = true
    } else {
      for sf in mem_scan.files {
        let prefixed_rel = if sf.rel_path.has_prefix("memories/") {
          sf.rel_path
        } else {
          "memories/" + sf.rel_path
        }
        scanned_files.push({
          uri: "mem://~/" + prefixed_rel,
          mount_alias: "~",
          rel_path: prefixed_rel,
          local_path: sf.local_path,
          mtime_ns: sf.mtime_ns,
          byte_size: sf.byte_size,
          is_racy: sf.is_racy,
        })
      }
    }
  }
  if any_root_missing {
    return {
      mount_alias: mount_entry.mount_alias,
      scanned: 0,
      indexed: 0,
      unchanged: 0,
      deleted: 0,
      root_missing: true,
      circuit_breaker_tripped: false,
    }
  }

  let existing = store.load_mount_fingerprints(mount_entry.mount_alias)

  // Build stem -> canonical URI map so bare [[wikilink]] targets resolve cleanly within mount.
  let stem_to_uri : Map[String, String] = Map([])
  for sf in scanned_files {
    let stem = file_stem_lower(sf.rel_path)
    if !stem.is_empty() && !stem_to_uri.contains(stem) {
      stem_to_uri[stem] = sf.uri
    }
  }

  let default_origin = if mount_entry.mount_alias == "~" {
    @mem_core.Origin::AgentRemember.to_string()
  } else {
    @mem_core.Origin::ResourceMount.to_string()
  }
  let default_trust = if mount_entry.mount_alias == "~" {
    @mem_core.TrustClass::OperatorAuthored.to_string()
  } else {
    @mem_core.TrustClass::ModelGenerated.to_string()
  }

  let seen_uris : Map[String, Bool] = Map([])
  let mut indexed : Int32 = 0
  let mut unchanged : Int32 = 0

  for sf in scanned_files {
    seen_uris[sf.uri] = true
    match existing.get(sf.uri) {
      Some(old) =>
        if old.mtime_ns >= 0L &&
          !sf.is_racy &&
          sf.mtime_ns == old.mtime_ns &&
          sf.byte_size == old.byte_size &&
          old.missing_strikes == 0 {
          unchanged += 1
          budget.tick()
          continue
        }
      None => ()
    }

    let content = @mem_vfs.read_text_file(sf.local_path) catch {
      _ => {
        budget.tick()
        continue
      }
    }
    let sha = @mem_core.sha256_hex(content)
    let stored_mtime = if sf.is_racy { -1L } else { sf.mtime_ns }

    match existing.get(sf.uri) {
      Some(old) =>
        if old.file_sha256 == sha {
          if (!sf.is_racy && old.mtime_ns != stored_mtime) ||
            old.missing_strikes > 0 {
            let prev_file = store.get_file(sf.uri)
            let (pres_at, pres_by) = match prev_file {
              Some(pf) => (pf.superseded_at, pf.superseded_by)
              None => (None, None)
            }
            let (file_rec, chunks, edges, entities) = build_file_bundle(
              sf.uri,
              sf.mount_alias,
              sf.rel_path,
              content,
              stored_mtime,
              sf.byte_size,
              now_sec,
              default_origin,
              default_trust,
              stem_to_uri,
              pres_at,
              pres_by,
            )
            store.upsert_file_bundle(file_rec, chunks, edges, entities)
          }
          unchanged += 1
          budget.tick()
          continue
        }
      None => ()
    }

    let (pres_at, pres_by) = if existing.contains(sf.uri) {
      match store.get_file(sf.uri) {
        Some(pf) => (pf.superseded_at, pf.superseded_by)
        None => (None, None)
      }
    } else {
      (None, None)
    }

    let (file_rec, chunks, edges, entities) = build_file_bundle(
      sf.uri,
      sf.mount_alias,
      sf.rel_path,
      content,
      stored_mtime,
      sf.byte_size,
      now_sec,
      default_origin,
      default_trust,
      stem_to_uri,
      pres_at,
      pres_by,
    )
    store.upsert_file_bundle(file_rec, chunks, edges, entities)
    indexed += 1
    budget.tick()
  }

  // Two-strike missing file reconciliation with deletion circuit breaker.
  let missing_uris : Array[String] = []
  existing.each((uri, _fp) => {
    if !seen_uris.contains(uri) {
      missing_uris.push(uri)
    }
  })

  let mut deleted : Int32 = 0
  let mut circuit_breaker_tripped = false

  if !missing_uris.is_empty() {
    let ready = store.mark_missing_strikes(missing_uris)
    let confirmed : Array[String] = []
    for uri in ready {
      let local_path = if has_custom_memories &&
        uri.has_prefix("mem://~/memories/") {
        let sub = uri[17:].to_owned()
        if norm_mem_dir.has_suffix("/") {
          norm_mem_dir + sub
        } else {
          norm_mem_dir + "/" + sub
        }
      } else {
        uri_to_local_path(mount_entry, uri)
      }
      let still_exists = @fs.exists(local_path) catch { _ => false }
      if !still_exists {
        confirmed.push(uri)
      }
    }
    let old_count = existing.length()
    let scanned_count = scanned_files.length()
    let half_old = old_count / 2
    let max_allowed = if half_old > 3 { half_old } else { 3 }
    if (old_count > 0 && scanned_count == 0) || confirmed.length() > max_allowed {
      circuit_breaker_tripped = true
    } else if !confirmed.is_empty() {
      deleted = store.delete_files_cascade(confirmed, now_sec~)
    }
  }

  {
    mount_alias: mount_entry.mount_alias,
    scanned: scanned_files.length(),
    indexed,
    unchanged,
    deleted,
    root_missing: false,
    circuit_breaker_tripped,
  }
}

///|
/// Incrementally embeds chunks missing from `embedding_cache` for `embed_client`'s
/// model fingerprint:
/// - Enforces Fail-Closed `set_active_embed_fingerprint_checked`.
/// - Fetches missing chunks in batches of `batch_size`, calls `embed_batch_fail_open`,
///   quantizes via `@mem_ai.quantize_vec`, stores via `upsert_embedding_cache`, and yields
///   cooperatively via `@async.pause()` between batches.
pub async fn sync_missing_embeddings(
  store : @mem_store.MemStore,
  embed_client : @mem_ai.EmbeddingClient,
  now_sec : Int64,
  batch_size~ : Int32 = 4,
  max_batches~ : Int32 = 64,
) -> EmbedSummary raise @mem_store.StoreError {
  let safe_batch = if batch_size <= 0 { 4 } else { batch_size }
  let safe_max = if max_batches <= 0 { 1 } else { max_batches }
  let fp = embed_client.fingerprint()
  store.set_active_embed_fingerprint_checked(fp)

  let before_stats = store.get_stats()
  let cached_skipped = before_stats.embed_cache_count.to_int()
  let mut processed : Int32 = 0
  let mut failed = false
  let cfg_timeout = embed_client.config().timeout_ms
  let batch_timeout = if cfg_timeout > 30_000 { cfg_timeout } else { 30_000 }

  for _ in 0..<safe_max {
    let missing = store.get_missing_embedding_chunks(fp, limit=safe_batch)
    if missing.is_empty() {
      break
    }
    let texts : Array[String] = Array(capacity=missing.length())
    for pair in missing {
      texts.push(pair.1)
    }
    let batch_res : Array[Array[Double]]? = Some(
      embed_client.embed_batch(texts, timeout_ms=batch_timeout),
    ) catch {
      _ => None
    }
    match batch_res {
      None => {
        failed = true
        break
      }
      Some(vecs) => {
        if vecs.length() != missing.length() {
          failed = true
          break
        }
        let quant_mode = embed_client.config().quantization
        for i in 0..<missing.length() {
          let qv = @mem_ai.quantize_vec(vecs[i], quant_mode)
          store.upsert_embedding_cache(fp, missing[i].0, qv, now_sec)
          processed += 1
        }
      }
    }
    @async.pause()
  }

  { processed, cached_skipped, failed, }
}
