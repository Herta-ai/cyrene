///|
const FILE_SELECT_COLS : String = "uri, doc_id, mount_alias, rel_path, file_sha256, mtime_ns, byte_size, doc_kind, category, origin, trust_class, pinned, l0_abstract, l1_overview, valid_from, superseded_at, superseded_by, active_count, last_recalled_at, needs_rebuild, missing_strikes, updated_at"

///|
fn decode_file_row(
  row : @orm_schema.SqlRow,
  ctx : String,
) -> FileRecord raise StoreError {
  try {
    let uri : String = row.decode_at(0)
    let doc_id : String = row.decode_at(1)
    let mount_alias : String = row.decode_at(2)
    let rel_path : String = row.decode_at(3)
    let file_sha256 : String = row.decode_at(4)
    let mtime_ns : Int64 = row.decode_at(5)
    let byte_size : Int64 = row.decode_at(6)
    let doc_kind : String = row.decode_at(7)
    let category : String? = row.decode_at(8)
    let origin : String = row.decode_at(9)
    let trust_class : String = row.decode_at(10)
    let pinned : Bool = row.decode_at(11)
    let l0_abstract : String = row.decode_at(12)
    let l1_overview : String = row.decode_at(13)
    let valid_from : Int64? = row.decode_at(14)
    let superseded_at : Int64? = row.decode_at(15)
    let superseded_by : String? = row.decode_at(16)
    let active_count : Int32 = row.decode_at(17)
    let last_recalled_at : Int64? = row.decode_at(18)
    let needs_rebuild : Bool = row.decode_at(19)
    let missing_strikes : Int32 = row.decode_at(20)
    let updated_at : Int64 = row.decode_at(21)
    {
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
      l0_abstract,
      l1_overview,
      valid_from,
      superseded_at,
      superseded_by,
      active_count,
      last_recalled_at,
      needs_rebuild,
      missing_strikes,
      updated_at,
    }
  } catch {
    err => raise map_db_err(ctx, err)
  }
}

///|
fn decode_chunk_row(
  row : @orm_schema.SqlRow,
  ctx : String,
) -> ChunkRecord raise StoreError {
  try {
    let chunk_id : Int64 = row.decode_at(0)
    let uri : String = row.decode_at(1)
    let seq : Int32 = row.decode_at(2)
    let heading_path : String = row.decode_at(3)
    let start_line : Int32 = row.decode_at(4)
    let end_line : Int32 = row.decode_at(5)
    let token_est : Int32 = row.decode_at(6)
    let chunk_sha256 : String = row.decode_at(7)
    let content : String = row.decode_at(8)
    {
      chunk_id,
      uri,
      seq,
      heading_path,
      start_line,
      end_line,
      token_est,
      chunk_sha256,
      content,
    }
  } catch {
    err => raise map_db_err(ctx, err)
  }
}

///|
fn decode_mount_row(
  row : @orm_schema.SqlRow,
  ctx : String,
) -> MountRecord raise StoreError {
  try {
    let mount_alias : String = row.decode_at(0)
    let local_path : String = row.decode_at(1)
    let writable : Bool = row.decode_at(2)
    let context_desc : String = row.decode_at(3)
    let created_at : Int64 = row.decode_at(4)
    { mount_alias, local_path, writable, context_desc, created_at, }
  } catch {
    err => raise map_db_err(ctx, err)
  }
}

///|
/// Inserts or updates a mount point registration in `mounts`.
pub async fn MemStore::upsert_mount(
  self : MemStore,
  mount : MountRecord,
) -> Unit raise StoreError {
  ignore(
    self.exec(
      "INSERT INTO mounts (mount_alias, local_path, writable, context_desc, created_at) VALUES (?, ?, ?, ?, ?) ON CONFLICT(mount_alias) DO UPDATE SET local_path = excluded.local_path, writable = excluded.writable, context_desc = excluded.context_desc",
      [
        @orm_schema.SqlValue::Text(mount.mount_alias),
        @orm_schema.SqlValue::Text(mount.local_path),
        bool_sql(mount.writable),
        @orm_schema.SqlValue::Text(mount.context_desc),
        @orm_schema.SqlValue::Int64(mount.created_at),
      ],
      "upsert_mount",
    ),
  )
}

///|
/// Lists all registered mounts ordered by `mount_alias`.
pub async fn MemStore::list_mounts(
  self : MemStore,
) -> Array[MountRecord] raise StoreError {
  let rows = self.query(
    "SELECT mount_alias, local_path, writable, context_desc, created_at FROM mounts ORDER BY mount_alias ASC",
    [],
    "list_mounts",
  )
  let out : Array[MountRecord] = Array(capacity=rows.length())
  for row in rows {
    out.push(decode_mount_row(row, "list_mounts.decode"))
  }
  out
}

///|
/// Deletes a mount registration (cascading to files, chunks, FTS triggers, edges, entities, lineage)
/// and bumps `corpus_version` if a mount was removed. Returns number of deleted mount rows.
pub async fn MemStore::delete_mount(
  self : MemStore,
  mount_alias : String,
) -> Int32 raise StoreError {
  let tx = self.begin_store_tx("delete_mount")
  let committed = Ref(false)
  defer (if !committed.val {
    @async.protect_from_cancel(() => rollback_quiet(tx)) catch {
      _ => ()
    }
  })
  let res = tx_exec(
    tx,
    "DELETE FROM mounts WHERE mount_alias = ?",
    [@orm_schema.SqlValue::Text(mount_alias)],
    "delete_mount.exec",
  )
  if res.rows_affected > 0L {
    ignore(bump_corpus_version_tx(tx))
  }
  commit_store_tx(tx, "delete_mount.commit")
  committed.val = true
  res.rows_affected.to_int()
}

///|
/// Strict read of all file fingerprints belonging to `mount_alias`.
/// Raises `StoreError::StrictReadError` on any database or decode failure and NEVER silently
/// returns an empty map on error.
pub async fn MemStore::load_mount_fingerprints(
  self : MemStore,
  mount_alias : String,
) -> Map[String, FileFingerprint] raise StoreError {
  let rows = @driver.SqlDriver::query_rows(
    self.driver,
    "SELECT uri, mtime_ns, byte_size, file_sha256, missing_strikes FROM files WHERE mount_alias = ?",
    [@orm_schema.SqlValue::Text(mount_alias)],
  ) catch {
    err =>
      raise StoreError::StrictReadError(
        "load_mount_fingerprints(\{mount_alias}): \{err.summary()}",
      )
  }
  let out : Map[String, FileFingerprint] = Map([])
  for row in rows {
    let fp : FileFingerprint = try {
      let uri : String = row.decode_at(0)
      let mtime_ns : Int64 = row.decode_at(1)
      let byte_size : Int64 = row.decode_at(2)
      let file_sha256 : String = row.decode_at(3)
      let missing_strikes : Int32 = row.decode_at(4)
      { uri, mtime_ns, byte_size, file_sha256, missing_strikes, }
    } catch {
      err =>
        raise StoreError::StrictReadError(
          "load_mount_fingerprints(\{mount_alias}).decode: \{err.summary()}",
        )
    }
    out[fp.uri] = fp
  }
  out
}

///|
/// Atomically upserts a file along with its chunks (trigger-syncing `chunks_fts`),
/// outgoing edges, normalized entity mentions, derived-card `needs_rebuild` dirty marks,
/// and `corpus_version` bump in a single SQLite transaction.
pub async fn MemStore::upsert_file_bundle(
  self : MemStore,
  file : FileRecord,
  chunks : Array[@mem_parse.ParsedChunk],
  edges : Array[EdgeRecord],
  entities : Array[EntityMentionRecord],
) -> Unit raise StoreError {
  let tx = self.begin_store_tx("upsert_file_bundle")
  let committed = Ref(false)
  defer (if !committed.val {
    @async.protect_from_cancel(() => rollback_quiet(tx)) catch {
      _ => ()
    }
  })
  // 1. Upsert files row (reset missing_strikes = 0; preserve active_count/last_recalled_at on update)
  ignore(
    tx_exec(
      tx,
      "INSERT INTO files (uri, doc_id, mount_alias, rel_path, file_sha256, mtime_ns, byte_size, doc_kind, category, origin, trust_class, pinned, l0_abstract, l1_overview, valid_from, superseded_at, superseded_by, active_count, last_recalled_at, needs_rebuild, missing_strikes, updated_at) VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, 0, ?) ON CONFLICT(uri) DO UPDATE SET doc_id = excluded.doc_id, mount_alias = excluded.mount_alias, rel_path = excluded.rel_path, file_sha256 = excluded.file_sha256, mtime_ns = excluded.mtime_ns, byte_size = excluded.byte_size, doc_kind = excluded.doc_kind, category = excluded.category, origin = excluded.origin, trust_class = excluded.trust_class, pinned = excluded.pinned, l0_abstract = excluded.l0_abstract, l1_overview = excluded.l1_overview, valid_from = excluded.valid_from, superseded_at = excluded.superseded_at, superseded_by = excluded.superseded_by, needs_rebuild = excluded.needs_rebuild, missing_strikes = 0, updated_at = excluded.updated_at",
      [
        @orm_schema.SqlValue::Text(file.uri),
        @orm_schema.SqlValue::Text(file.doc_id),
        @orm_schema.SqlValue::Text(file.mount_alias),
        @orm_schema.SqlValue::Text(file.rel_path),
        @orm_schema.SqlValue::Text(file.file_sha256),
        @orm_schema.SqlValue::Int64(file.mtime_ns),
        @orm_schema.SqlValue::Int64(file.byte_size),
        @orm_schema.SqlValue::Text(file.doc_kind),
        opt_text(file.category),
        @orm_schema.SqlValue::Text(file.origin),
        @orm_schema.SqlValue::Text(file.trust_class),
        bool_sql(file.pinned),
        @orm_schema.SqlValue::Text(file.l0_abstract),
        @orm_schema.SqlValue::Text(file.l1_overview),
        opt_i64(file.valid_from),
        opt_i64(file.superseded_at),
        opt_text(file.superseded_by),
        @orm_schema.SqlValue::Int32(file.active_count),
        opt_i64(file.last_recalled_at),
        bool_sql(file.needs_rebuild),
        @orm_schema.SqlValue::Int64(file.updated_at),
      ],
      "upsert_file_bundle.file",
    ),
  )
  // 2. Replace chunks (triggers trg_chunks_ad / trg_chunks_ai auto-sync chunks_fts)
  ignore(
    tx_exec(
      tx,
      "DELETE FROM chunks WHERE uri = ?",
      [@orm_schema.SqlValue::Text(file.uri)],
      "upsert_file_bundle.del_chunks",
    ),
  )
  for chunk in chunks {
    ignore(
      tx_exec(
        tx,
        "INSERT INTO chunks (uri, seq, heading_path, start_line, end_line, token_est, chunk_sha256, content, heading_tokens, body_tokens) VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?)",
        [
          @orm_schema.SqlValue::Text(file.uri),
          @orm_schema.SqlValue::Int32(chunk.seq),
          @orm_schema.SqlValue::Text(chunk.heading_path),
          @orm_schema.SqlValue::Int32(chunk.start_line),
          @orm_schema.SqlValue::Int32(chunk.end_line),
          @orm_schema.SqlValue::Int32(chunk.token_est),
          @orm_schema.SqlValue::Text(chunk.chunk_sha256),
          @orm_schema.SqlValue::Text(chunk.content),
          @orm_schema.SqlValue::Text(chunk.heading_tokens),
          @orm_schema.SqlValue::Text(chunk.body_tokens),
        ],
        "upsert_file_bundle.ins_chunk",
      ),
    )
  }
  // 3. Replace outgoing edges
  ignore(
    tx_exec(
      tx,
      "DELETE FROM edges WHERE src_uri = ?",
      [@orm_schema.SqlValue::Text(file.uri)],
      "upsert_file_bundle.del_edges",
    ),
  )
  for edge in edges {
    if edge.rel_type.is_empty() || edge.dst_target.is_empty() {
      continue
    }
    let src = if edge.src_uri.is_empty() { file.uri } else { edge.src_uri }
    ignore(
      tx_exec(
        tx,
        "INSERT OR REPLACE INTO edges (src_uri, rel_type, dst_target, weight, detail) VALUES (?, ?, ?, ?, ?)",
        [
          @orm_schema.SqlValue::Text(src),
          @orm_schema.SqlValue::Text(edge.rel_type),
          @orm_schema.SqlValue::Text(edge.dst_target),
          @orm_schema.SqlValue::Double(edge.weight),
          @orm_schema.SqlValue::Text(edge.detail),
        ],
        "upsert_file_bundle.ins_edge",
      ),
    )
  }
  // 4. Replace entity_mentions
  ignore(
    tx_exec(
      tx,
      "DELETE FROM entity_mentions WHERE uri = ?",
      [@orm_schema.SqlValue::Text(file.uri)],
      "upsert_file_bundle.del_entities",
    ),
  )
  for ent in entities {
    let norm = @mem_core.normalize_entity(ent.entity_norm)
    if norm.is_empty() {
      continue
    }
    let ent_uri = if ent.uri.is_empty() { file.uri } else { ent.uri }
    ignore(
      tx_exec(
        tx,
        "INSERT OR REPLACE INTO entity_mentions (entity_norm, uri, source) VALUES (?, ?, ?)",
        [
          @orm_schema.SqlValue::Text(norm),
          @orm_schema.SqlValue::Text(ent_uri),
          @orm_schema.SqlValue::Text(ent.source),
        ],
        "upsert_file_bundle.ins_entity",
      ),
    )
  }
  // 5. Mark any derived cards citing this source as needs_rebuild = 1
  ignore(
    tx_exec(
      tx,
      "UPDATE files SET needs_rebuild = 1 WHERE uri IN (SELECT derived_uri FROM memory_lineage WHERE source_uri = ?)",
      [@orm_schema.SqlValue::Text(file.uri)],
      "upsert_file_bundle.mark_lineage",
    ),
  )
  // 6. Bump corpus_version
  ignore(bump_corpus_version_tx(tx))
  // 7. Commit
  commit_store_tx(tx, "upsert_file_bundle.commit")
  committed.val = true
}

///|
/// Increments `missing_strikes` for `uris` (batched at `<= 500` SQL parameters) and returns
/// the subset of URIs whose `missing_strikes` has reached `>= 2`.
pub async fn MemStore::mark_missing_strikes(
  self : MemStore,
  uris : Array[String],
) -> Array[String] raise StoreError {
  let unique = dedup_non_empty(uris)
  if unique.is_empty() {
    return []
  }
  let tx = self.begin_store_tx("mark_missing_strikes")
  let committed = Ref(false)
  defer (if !committed.val {
    @async.protect_from_cancel(() => rollback_quiet(tx)) catch {
      _ => ()
    }
  })
  let ready : Array[String] = []
  let mut offset = 0
  let total = unique.length()
  while offset < total {
    let end = if offset + MAX_IN_BATCH < total {
      offset + MAX_IN_BATCH
    } else {
      total
    }
    let count = end - offset
    let ph = in_placeholders(count)
    let params : Array[@orm_schema.SqlValue] = Array(capacity=count)
    for i in offset..<end {
      params.push(@orm_schema.SqlValue::Text(unique[i]))
    }
    ignore(
      tx_exec(
        tx,
        "UPDATE files SET missing_strikes = missing_strikes + 1 WHERE uri IN (\{ph})",
        params,
        "mark_missing_strikes.update",
      ),
    )
    let rows = tx_query(
      tx,
      "SELECT uri FROM files WHERE missing_strikes >= 2 AND uri IN (\{ph}) ORDER BY uri ASC",
      params,
      "mark_missing_strikes.select",
    )
    for row in rows {
      let u : String = row.decode_at(0) catch {
        err => raise map_db_err("mark_missing_strikes.decode", err)
      }
      ready.push(u)
    }
    offset = end
  }
  commit_store_tx(tx, "mark_missing_strikes.commit")
  committed.val = true
  ready
}

///|
/// Cascade-deletes `uris` (batched at `<= 500` SQL parameters) inside a single transaction:
/// 1. Collects affected `derived_uri` entries from `memory_lineage`.
/// 2. Deletes rows from `files` (`ON DELETE CASCADE` removes `chunks` -> triggers clean `chunks_fts`,
///    plus `edges`, `entity_mentions`, `memory_lineage`, `llm_cache`).
/// 3. For each surviving affected `derived_uri`: if 0 sources remain in `memory_lineage`, sets
///    `superseded_at` and `needs_rebuild = 1`; otherwise sets `needs_rebuild = 1`.
/// 4. Bumps `corpus_version`.
pub async fn MemStore::delete_files_cascade(
  self : MemStore,
  uris : Array[String],
  now_sec~ : Int64 = 0L,
) -> Int32 raise StoreError {
  let unique = dedup_non_empty(uris)
  if unique.is_empty() {
    return 0
  }
  let deleting : Map[String, Bool] = Map([])
  for u in unique {
    deleting[u] = true
  }
  let tx = self.begin_store_tx("delete_files_cascade")
  let committed = Ref(false)
  defer (if !committed.val {
    @async.protect_from_cancel(() => rollback_quiet(tx)) catch {
      _ => ()
    }
  })
  // 1. Collect affected derived URIs before cascade delete clears memory_lineage
  let affected_map : Map[String, Bool] = Map([])
  let affected_list : Array[String] = []
  let total = unique.length()
  let mut offset = 0
  while offset < total {
    let end = if offset + MAX_IN_BATCH < total {
      offset + MAX_IN_BATCH
    } else {
      total
    }
    let count = end - offset
    let ph = in_placeholders(count)
    let params : Array[@orm_schema.SqlValue] = Array(capacity=count)
    for i in offset..<end {
      params.push(@orm_schema.SqlValue::Text(unique[i]))
    }
    let rows = tx_query(
      tx,
      "SELECT DISTINCT derived_uri FROM memory_lineage WHERE source_uri IN (\{ph})",
      params,
      "delete_files_cascade.lineage_lookup",
    )
    for row in rows {
      let d_uri : String = row.decode_at(0) catch {
        err => raise map_db_err("delete_files_cascade.lineage_decode", err)
      }
      if !deleting.contains(d_uri) && !affected_map.contains(d_uri) {
        affected_map[d_uri] = true
        affected_list.push(d_uri)
      }
    }
    offset = end
  }
  // 2. Cascade delete from files
  let mut deleted_total : Int64 = 0L
  offset = 0
  while offset < total {
    let end = if offset + MAX_IN_BATCH < total {
      offset + MAX_IN_BATCH
    } else {
      total
    }
    let count = end - offset
    let ph = in_placeholders(count)
    let params : Array[@orm_schema.SqlValue] = Array(capacity=count)
    for i in offset..<end {
      params.push(@orm_schema.SqlValue::Text(unique[i]))
    }
    let res = tx_exec(
      tx,
      "DELETE FROM files WHERE uri IN (\{ph})",
      params,
      "delete_files_cascade.delete",
    )
    deleted_total = deleted_total + res.rows_affected
    offset = end
  }
  // 3. Reconcile surviving derived cards
  for d_uri in affected_list {
    let cnt_rows = tx_query(
      tx,
      "SELECT COUNT(*) FROM memory_lineage WHERE derived_uri = ?",
      [@orm_schema.SqlValue::Text(d_uri)],
      "delete_files_cascade.lineage_remaining",
    )
    let remaining : Int64 = if cnt_rows.is_empty() {
      0L
    } else {
      cnt_rows[0].decode_at(0) catch {
        err => raise map_db_err("delete_files_cascade.remaining_decode", err)
      }
    }
    if remaining == 0L {
      ignore(
        tx_exec(
          tx,
          "UPDATE files SET superseded_at = COALESCE(superseded_at, CASE WHEN ? > 0 THEN ? ELSE CAST(strftime('%s', 'now') AS INTEGER) END), needs_rebuild = 1 WHERE uri = ?",
          [
            @orm_schema.SqlValue::Int64(now_sec),
            @orm_schema.SqlValue::Int64(now_sec),
            @orm_schema.SqlValue::Text(d_uri),
          ],
          "delete_files_cascade.supersede_derived",
        ),
      )
    } else {
      ignore(
        tx_exec(
          tx,
          "UPDATE files SET needs_rebuild = 1 WHERE uri = ?",
          [@orm_schema.SqlValue::Text(d_uri)],
          "delete_files_cascade.dirty_derived",
        ),
      )
    }
  }
  // 4. Bump corpus_version when any file was removed
  if deleted_total > 0L {
    ignore(bump_corpus_version_tx(tx))
  }
  commit_store_tx(tx, "delete_files_cascade.commit")
  committed.val = true
  deleted_total.to_int()
}

///|
/// Soft-supersedes `old_uri` pointing to `new_uri` and bumps `corpus_version`.
pub async fn MemStore::mark_superseded(
  self : MemStore,
  old_uri : String,
  new_uri : String,
  superseded_at : Int64,
) -> Unit raise StoreError {
  let tx = self.begin_store_tx("mark_superseded")
  let committed = Ref(false)
  defer (if !committed.val {
    @async.protect_from_cancel(() => rollback_quiet(tx)) catch {
      _ => ()
    }
  })
  let res = tx_exec(
    tx,
    "UPDATE files SET superseded_at = ?, superseded_by = ?, updated_at = ? WHERE uri = ?",
    [
      @orm_schema.SqlValue::Int64(superseded_at),
      @orm_schema.SqlValue::Text(new_uri),
      @orm_schema.SqlValue::Int64(superseded_at),
      @orm_schema.SqlValue::Text(old_uri),
    ],
    "mark_superseded.update",
  )
  if res.rows_affected == 0L {
    raise StoreError::NotFound(old_uri)
  }
  ignore(bump_corpus_version_tx(tx))
  commit_store_tx(tx, "mark_superseded.commit")
  committed.val = true
}

///|
/// Increments `active_count` and updates `last_recalled_at = now_sec` for `uris`
/// WITHOUT touching `updated_at` or `mtime_ns`, throttled to at most once per 60 seconds per URI.
pub async fn MemStore::record_recall_hit(
  self : MemStore,
  uris : Array[String],
  now_sec : Int64,
) -> Unit raise StoreError {
  let unique = dedup_non_empty(uris)
  if unique.is_empty() {
    return
  }
  let tx = self.begin_store_tx("record_recall_hit")
  let committed = Ref(false)
  defer (if !committed.val {
    @async.protect_from_cancel(() => rollback_quiet(tx)) catch {
      _ => ()
    }
  })
  let total = unique.length()
  let mut offset = 0
  while offset < total {
    let end = if offset + MAX_IN_BATCH < total {
      offset + MAX_IN_BATCH
    } else {
      total
    }
    let count = end - offset
    let ph = in_placeholders(count)
    let params : Array[@orm_schema.SqlValue] = Array(capacity=count + 2)
    params.push(@orm_schema.SqlValue::Int64(now_sec))
    for i in offset..<end {
      params.push(@orm_schema.SqlValue::Text(unique[i]))
    }
    params.push(@orm_schema.SqlValue::Int64(now_sec))
    ignore(
      tx_exec(
        tx,
        "UPDATE files SET active_count = active_count + 1, last_recalled_at = ? WHERE uri IN (\{ph}) AND (last_recalled_at IS NULL OR (? - last_recalled_at) >= 60)",
        params,
        "record_recall_hit.update",
      ),
    )
    offset = end
  }
  commit_store_tx(tx, "record_recall_hit.commit")
  committed.val = true
}

///|
/// Fetches a single `FileRecord` by canonical `uri`.
pub async fn MemStore::get_file(
  self : MemStore,
  uri : String,
) -> FileRecord? raise StoreError {
  let rows = self.query(
    "SELECT \{FILE_SELECT_COLS} FROM files WHERE uri = ?",
    [@orm_schema.SqlValue::Text(uri)],
    "get_file",
  )
  if rows.is_empty() {
    return None
  }
  Some(decode_file_row(rows[0], "get_file.decode"))
}

///|
/// Resolves a 6-hex short document identifier (with or without leading `#`) to matching files.
pub async fn MemStore::resolve_doc_id(
  self : MemStore,
  doc_id : String,
) -> Array[FileRecord] raise StoreError {
  let trimmed = doc_id.trim().to_owned()
  let clean = if trimmed.has_prefix("#") {
    trimmed[1:].to_owned().to_lower()
  } else {
    trimmed.to_lower()
  }
  if clean.is_empty() {
    return []
  }
  let rows = self.query(
    "SELECT \{FILE_SELECT_COLS} FROM files WHERE doc_id = ? ORDER BY uri ASC",
    [@orm_schema.SqlValue::Text(clean)],
    "resolve_doc_id",
  )
  let out : Array[FileRecord] = Array(capacity=rows.length())
  for row in rows {
    out.push(decode_file_row(row, "resolve_doc_id.decode"))
  }
  out
}

///|
/// Lists files filtered by optional URI `prefix`, `include_superseded`, and `limit`.
pub async fn MemStore::list_files(
  self : MemStore,
  prefix~ : String = "",
  include_superseded~ : Bool = false,
  limit~ : Int32 = 200,
) -> Array[FileRecord] raise StoreError {
  if limit <= 0 {
    return []
  }
  let sb = StringBuilder()
  sb.write_string("SELECT ")
  sb.write_string(FILE_SELECT_COLS)
  sb.write_string(" FROM files WHERE 1 = 1")
  let params : Array[@orm_schema.SqlValue] = []
  if !prefix.is_empty() {
    sb.write_string(" AND uri LIKE ? ESCAPE '\\'")
    params.push(@orm_schema.SqlValue::Text(escape_like_prefix(prefix)))
  }
  if !include_superseded {
    sb.write_string(" AND superseded_at IS NULL")
  }
  sb.write_string(" ORDER BY uri ASC LIMIT ?")
  params.push(@orm_schema.SqlValue::Int32(limit))
  let rows = self.query(sb.to_string(), params, "list_files")
  let out : Array[FileRecord] = Array(capacity=rows.length())
  for row in rows {
    out.push(decode_file_row(row, "list_files.decode"))
  }
  out
}

///|
/// Returns all chunks belonging to `uri` ordered by `seq ASC`.
pub async fn MemStore::get_chunks_for_uri(
  self : MemStore,
  uri : String,
) -> Array[ChunkRecord] raise StoreError {
  let rows = self.query(
    "SELECT chunk_id, uri, seq, heading_path, start_line, end_line, token_est, chunk_sha256, content FROM chunks WHERE uri = ? ORDER BY seq ASC",
    [@orm_schema.SqlValue::Text(uri)],
    "get_chunks_for_uri",
  )
  let out : Array[ChunkRecord] = Array(capacity=rows.length())
  for row in rows {
    out.push(decode_chunk_row(row, "get_chunks_for_uri.decode"))
  }
  out
}

///|
/// Collects corpus row counts, `corpus_version`, and `active_embed_fingerprint`.
pub async fn MemStore::get_stats(
  self : MemStore,
) -> StoreStats raise StoreError {
  let rows = self.query(
    "SELECT (SELECT COUNT(*) FROM files), (SELECT COUNT(*) FROM chunks), (SELECT COUNT(*) FROM edges), (SELECT COUNT(*) FROM entity_mentions), (SELECT COUNT(*) FROM embedding_cache)",
    [],
    "get_stats.counts",
  )
  let (file_count, chunk_count, edge_count, entity_count, embed_cache_count) : (
    Int64,
    Int64,
    Int64,
    Int64,
    Int64,
  ) = if rows.is_empty() {
    (0L, 0L, 0L, 0L, 0L)
  } else {
    try {
      let fc : Int64 = rows[0].decode_at(0)
      let cc : Int64 = rows[0].decode_at(1)
      let ec : Int64 = rows[0].decode_at(2)
      let enc : Int64 = rows[0].decode_at(3)
      let embc : Int64 = rows[0].decode_at(4)
      (fc, cc, ec, enc, embc)
    } catch {
      err => raise map_db_err("get_stats.decode", err)
    }
  }
  let cv_str = match self.get_meta("corpus_version") {
    Some(v) => v
    None => "0"
  }
  let fp_str = match self.get_meta("active_embed_fingerprint") {
    Some(v) => v
    None => ""
  }
  {
    file_count,
    chunk_count,
    edge_count,
    entity_count,
    embed_cache_count,
    corpus_version: parse_i64_or_zero(cv_str),
    active_embed_fingerprint: fp_str,
  }
}
