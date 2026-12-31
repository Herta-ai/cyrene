///|
fn normalize_bm25(raw_score : Double) -> Double {
  let pos = if raw_score < 0.0 { -raw_score } else { 0.0 }
  pos / (1.0 + pos)
}

///|
/// Full-text search over `chunks_fts` using BM25 column weights `(uri=1.5, heading_tokens=4.0, body_tokens=1.0)`.
///
/// Planner guard:
/// - Unscoped (`scope_prefix == ""`): uses `WITH fts_matches AS (... ORDER BY raw_score ASC LIMIT ?)`
///   (oversampling when filtering out superseded docs).
/// - Scoped (`scope_prefix != ""`): uses `WITH fts_matches AS MATERIALIZED (...)` with NO inner `LIMIT`
///   so higher-scoring out-of-scope documents never starve in-scope matches.
pub async fn MemStore::search_fts(
  self : MemStore,
  fts_query : String,
  scope_prefix~ : String = "",
  include_superseded~ : Bool = false,
  limit~ : Int32 = 30,
) -> Array[FtsHit] raise StoreError {
  let trimmed = fts_query.trim().to_owned()
  if trimmed.is_empty() || limit <= 0 {
    return []
  }
  let rows = if scope_prefix.is_empty() {
    let inner_limit = if include_superseded {
      limit
    } else if limit < 250 {
      limit * 4
    } else {
      limit + 256
    }
    let sup_clause = if include_superseded {
      ""
    } else {
      " WHERE f.superseded_at IS NULL"
    }
    let sql = "WITH fts_matches AS (SELECT rowid AS cid, bm25(chunks_fts, 1.5, 4.0, 1.0) AS raw_score FROM chunks_fts WHERE chunks_fts MATCH ? ORDER BY raw_score ASC LIMIT ?) SELECT c.chunk_id, c.uri, c.seq, c.heading_path, c.start_line, c.end_line, c.content, m.raw_score FROM fts_matches m INNER JOIN chunks c ON c.chunk_id = m.cid INNER JOIN files f ON f.uri = c.uri\{sup_clause} ORDER BY m.raw_score ASC, c.chunk_id ASC LIMIT ?"
    self.query(
      sql,
      [
        @orm_schema.SqlValue::Text(trimmed),
        @orm_schema.SqlValue::Int32(inner_limit),
        @orm_schema.SqlValue::Int32(limit),
      ],
      "search_fts.unscoped",
    )
  } else {
    let sup_clause = if include_superseded {
      ""
    } else {
      " AND f.superseded_at IS NULL"
    }
    let sql = "WITH fts_matches AS MATERIALIZED (SELECT rowid AS cid, bm25(chunks_fts, 1.5, 4.0, 1.0) AS raw_score FROM chunks_fts WHERE chunks_fts MATCH ?) SELECT c.chunk_id, c.uri, c.seq, c.heading_path, c.start_line, c.end_line, c.content, m.raw_score FROM fts_matches m INNER JOIN chunks c ON c.chunk_id = m.cid INNER JOIN files f ON f.uri = c.uri WHERE f.uri LIKE ? ESCAPE '\\'\{sup_clause} ORDER BY m.raw_score ASC, c.chunk_id ASC LIMIT ?"
    self.query(
      sql,
      [
        @orm_schema.SqlValue::Text(trimmed),
        @orm_schema.SqlValue::Text(escape_like_prefix(scope_prefix)),
        @orm_schema.SqlValue::Int32(limit),
      ],
      "search_fts.scoped",
    )
  }
  let hits : Array[FtsHit] = Array(capacity=rows.length())
  for row in rows {
    let hit : FtsHit = try {
      let chunk_id : Int64 = row.decode_at(0)
      let uri : String = row.decode_at(1)
      let seq : Int32 = row.decode_at(2)
      let heading_path : String = row.decode_at(3)
      let start_line : Int32 = row.decode_at(4)
      let end_line : Int32 = row.decode_at(5)
      let content : String = row.decode_at(6)
      let bm25_raw : Double = row.decode_at(7)
      {
        chunk_id,
        uri,
        seq,
        heading_path,
        start_line,
        end_line,
        content,
        bm25_raw,
        bm25_norm: normalize_bm25(bm25_raw),
      }
    } catch {
      err => raise map_db_err("search_fts.decode", err)
    }
    hits.push(hit)
  }
  hits
}

///|
/// Queries 1-hop graph neighbors for `seed_uris`:
/// - Outgoing directed & symmetric edges (`src_uri = seed`)
/// - Reverse symmetric edges (`dst_target = seed` for `contradicts` and `relates_to`,
///   matching `@mem_core.RelationType::is_symmetric`)
///
/// Every neighbor is `INNER JOIN`ed against `files` with `scope_prefix` and `superseded_at`
/// filters so deleted, unresolved, or out-of-scope nodes never appear as ghosts.
/// Returned edges are oriented from `seed_uri` (`edge.src_uri == seed_uri`, `edge.dst_target == neighbor`).
pub async fn MemStore::get_1hop_edges(
  self : MemStore,
  seed_uris : Array[String],
  scope_prefix~ : String = "",
  include_superseded~ : Bool = false,
  per_seed_limit~ : Int32 = 32,
) -> Array[(String, EdgeRecord)] raise StoreError {
  let seeds = dedup_non_empty(seed_uris)
  if seeds.is_empty() || per_seed_limit <= 0 {
    return []
  }
  let sym_contradicts = @mem_core.RelationType::Contradicts.to_string()
  let sym_relates = @mem_core.RelationType::RelatesTo.to_string()
  let has_scope = !scope_prefix.is_empty()
  let scope_pat = if has_scope { escape_like_prefix(scope_prefix) } else { "" }
  let scope_clause = if has_scope {
    " AND f.uri LIKE ? ESCAPE '\\'"
  } else {
    ""
  }
  let sup_clause = if include_superseded {
    ""
  } else {
    " AND f.superseded_at IS NULL"
  }
  let sql = "SELECT src_uri, rel_type, dst_target, weight, detail FROM (SELECT e.src_uri AS src_uri, e.rel_type AS rel_type, e.dst_target AS dst_target, e.weight AS weight, e.detail AS detail FROM edges e INNER JOIN files f ON f.uri = e.dst_target WHERE e.src_uri = ? AND e.dst_target != e.src_uri\{scope_clause}\{sup_clause} UNION SELECT e.dst_target AS src_uri, e.rel_type AS rel_type, e.src_uri AS dst_target, e.weight AS weight, e.detail AS detail FROM edges e INNER JOIN files f ON f.uri = e.src_uri WHERE e.dst_target = ? AND e.src_uri != e.dst_target AND e.rel_type IN (?, ?)\{scope_clause}\{sup_clause}) ORDER BY weight DESC, rel_type ASC, dst_target ASC LIMIT ?"
  let out : Array[(String, EdgeRecord)] = []
  for seed in seeds {
    let params : Array[@orm_schema.SqlValue] = []
    params.push(@orm_schema.SqlValue::Text(seed))
    if has_scope {
      params.push(@orm_schema.SqlValue::Text(scope_pat))
    }
    params.push(@orm_schema.SqlValue::Text(seed))
    params.push(@orm_schema.SqlValue::Text(sym_contradicts))
    params.push(@orm_schema.SqlValue::Text(sym_relates))
    if has_scope {
      params.push(@orm_schema.SqlValue::Text(scope_pat))
    }
    params.push(@orm_schema.SqlValue::Int32(per_seed_limit))
    let rows = self.query(sql, params, "get_1hop_edges")
    for row in rows {
      let edge : EdgeRecord = try {
        let src_uri : String = row.decode_at(0)
        let rel_type : String = row.decode_at(1)
        let dst_target : String = row.decode_at(2)
        let weight : Double = row.decode_at(3)
        let detail : String = row.decode_at(4)
        { src_uri, rel_type, dst_target, weight, detail, }
      } catch {
        err => raise map_db_err("get_1hop_edges.decode", err)
      }
      out.push((seed, edge))
    }
  }
  out
}

///|
/// Finds 1-hop document neighbors sharing `entity_mentions` with `seed_uris`.
/// Returns `(seed_uri, neighbor_uri, entity_norm, df)` where `neighbor_uri != seed_uri`,
/// skipping ultra-high-frequency hub entities (`df > max(5, total_files * max_df_ratio)`)
/// and enforcing `scope_prefix` + `superseded_at` visibility parity on neighbors.
pub async fn MemStore::get_1hop_entity_neighbors(
  self : MemStore,
  seed_uris : Array[String],
  scope_prefix~ : String = "",
  include_superseded~ : Bool = false,
  max_df_ratio~ : Double = 0.25,
) -> Array[(String, String, String, Int64)] raise StoreError {
  let seeds = dedup_non_empty(seed_uris)
  if seeds.is_empty() {
    return []
  }
  let total_sql = if include_superseded {
    "SELECT COUNT(*) FROM files"
  } else {
    "SELECT COUNT(*) FROM files WHERE superseded_at IS NULL"
  }
  let cnt_rows = self.query(total_sql, [], "get_1hop_entity_neighbors.count")
  let total_files : Int64 = if cnt_rows.is_empty() {
    0L
  } else {
    cnt_rows[0].decode_at(0) catch {
      err => raise map_db_err("get_1hop_entity_neighbors.decode_count", err)
    }
  }
  if total_files <= 0L {
    return []
  }
  let ratio_cap = (total_files.to_double() * max_df_ratio).to_int64()
  let max_df : Int64 = if ratio_cap > 5L { ratio_cap } else { 5L }
  let df_where = if include_superseded {
    ""
  } else {
    " WHERE df_f.superseded_at IS NULL"
  }
  let has_scope = !scope_prefix.is_empty()
  let scope_pat = if has_scope { escape_like_prefix(scope_prefix) } else { "" }
  let scope_clause = if has_scope {
    " AND nf.uri LIKE ? ESCAPE '\\'"
  } else {
    ""
  }
  let sup_clause = if include_superseded {
    ""
  } else {
    " AND nf.superseded_at IS NULL"
  }
  let out : Array[(String, String, String, Int64)] = []
  let total = seeds.length()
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
    for i in offset..<end {
      params.push(@orm_schema.SqlValue::Text(seeds[i]))
    }
    params.push(@orm_schema.SqlValue::Int64(max_df))
    if has_scope {
      params.push(@orm_schema.SqlValue::Text(scope_pat))
    }
    let sql = "WITH entity_df AS (SELECT em.entity_norm, COUNT(DISTINCT em.uri) AS df FROM entity_mentions em INNER JOIN files df_f ON df_f.uri = em.uri\{df_where} GROUP BY em.entity_norm) SELECT s.uri, n.uri, s.entity_norm, d.df FROM entity_mentions s INNER JOIN entity_mentions n ON n.entity_norm = s.entity_norm AND n.uri != s.uri INNER JOIN entity_df d ON d.entity_norm = s.entity_norm INNER JOIN files nf ON nf.uri = n.uri WHERE s.uri IN (\{ph}) AND d.df <= ?\{scope_clause}\{sup_clause} ORDER BY d.df ASC, s.uri ASC, n.uri ASC, s.entity_norm ASC"
    let rows = self.query(sql, params, "get_1hop_entity_neighbors.query")
    for row in rows {
      let item : (String, String, String, Int64) = try {
        let seed_uri : String = row.decode_at(0)
        let neighbor_uri : String = row.decode_at(1)
        let entity_norm : String = row.decode_at(2)
        let df : Int64 = row.decode_at(3)
        (seed_uri, neighbor_uri, entity_norm, df)
      } catch {
        err => raise map_db_err("get_1hop_entity_neighbors.decode", err)
      }
      out.push(item)
    }
    offset = end
  }
  out
}

///|
/// Stores or updates a quantized embedding vector in `embedding_cache`.
pub async fn MemStore::upsert_embedding_cache(
  self : MemStore,
  model_fingerprint : String,
  chunk_sha256 : String,
  qv : @mem_ai.QuantizedVec,
  created_at : Int64,
) -> Unit raise StoreError {
  ignore(
    self.exec(
      "INSERT INTO embedding_cache (model_fingerprint, chunk_sha256, quant_type, scale_factor, vec_blob, created_at) VALUES (?, ?, ?, ?, ?, ?) ON CONFLICT(model_fingerprint, chunk_sha256) DO UPDATE SET quant_type = excluded.quant_type, scale_factor = excluded.scale_factor, vec_blob = excluded.vec_blob, created_at = excluded.created_at",
      [
        @orm_schema.SqlValue::Text(model_fingerprint),
        @orm_schema.SqlValue::Text(chunk_sha256),
        @orm_schema.SqlValue::Text(qv.quant_type),
        @orm_schema.SqlValue::Double(qv.scale_factor),
        @orm_schema.SqlValue::Bytes(qv.vec_blob),
        @orm_schema.SqlValue::Int64(created_at),
      ],
      "upsert_embedding_cache",
    ),
  )
}

///|
/// Reads a single cached quantized vector by `(model_fingerprint, chunk_sha256)`.
pub async fn MemStore::get_cached_embedding(
  self : MemStore,
  model_fingerprint : String,
  chunk_sha256 : String,
) -> CachedVecRow? raise StoreError {
  let rows = self.query(
    "SELECT chunk_sha256, quant_type, scale_factor, vec_blob FROM embedding_cache WHERE model_fingerprint = ? AND chunk_sha256 = ?",
    [
      @orm_schema.SqlValue::Text(model_fingerprint),
      @orm_schema.SqlValue::Text(chunk_sha256),
    ],
    "get_cached_embedding",
  )
  if rows.is_empty() {
    return None
  }
  let entry : CachedVecRow = try {
    let sha : String = rows[0].decode_at(0)
    let quant_type : String = rows[0].decode_at(1)
    let scale_factor : Double = rows[0].decode_at(2)
    let vec_blob : Bytes = rows[0].decode_at(3)
    { chunk_sha256: sha, quant_type, scale_factor, vec_blob, }
  } catch {
    err => raise map_db_err("get_cached_embedding.decode", err)
  }
  Some(entry)
}

///|
/// Returns up to `limit` distinct `(chunk_sha256, content)` pairs from `chunks` that do not
/// yet have a cached vector for `model_fingerprint`.
pub async fn MemStore::get_missing_embedding_chunks(
  self : MemStore,
  model_fingerprint : String,
  limit~ : Int32 = 64,
) -> Array[(String, String)] raise StoreError {
  if limit <= 0 {
    return []
  }
  let rows = self.query(
    "SELECT c.chunk_sha256, MIN(c.content) FROM chunks c LEFT JOIN embedding_cache ec ON ec.chunk_sha256 = c.chunk_sha256 AND ec.model_fingerprint = ? WHERE ec.chunk_sha256 IS NULL GROUP BY c.chunk_sha256 ORDER BY MIN(c.chunk_id) ASC LIMIT ?",
    [
      @orm_schema.SqlValue::Text(model_fingerprint),
      @orm_schema.SqlValue::Int32(limit),
    ],
    "get_missing_embedding_chunks",
  )
  let out : Array[(String, String)] = Array(capacity=rows.length())
  for row in rows {
    let pair : (String, String) = try {
      let sha : String = row.decode_at(0)
      let content : String = row.decode_at(1)
      (sha, content)
    } catch {
      err => raise map_db_err("get_missing_embedding_chunks.decode", err)
    }
    out.push(pair)
  }
  out
}

///|
/// Builds a Roaring Bitmap of eligible `chunk_id`s matching `scope_prefix` and `include_superseded`.
pub async fn MemStore::build_scope_bitmap(
  self : MemStore,
  scope_prefix~ : String = "",
  include_superseded~ : Bool = false,
) -> @roaring.Roaring raise StoreError {
  let sb = StringBuilder()
  sb.write_string(
    "SELECT c.chunk_id FROM chunks c INNER JOIN files f ON f.uri = c.uri WHERE 1 = 1",
  )
  let params : Array[@orm_schema.SqlValue] = []
  if !scope_prefix.is_empty() {
    sb.write_string(" AND f.uri LIKE ? ESCAPE '\\'")
    params.push(@orm_schema.SqlValue::Text(escape_like_prefix(scope_prefix)))
  }
  if !include_superseded {
    sb.write_string(" AND f.superseded_at IS NULL")
  }
  let rows = self.query(sb.to_string(), params, "build_scope_bitmap")
  let bm = @roaring.Roaring::new()
  for row in rows {
    let cid : Int64 = row.decode_at(0) catch {
      err => raise map_db_err("build_scope_bitmap.decode", err)
    }
    if cid >= 0L && cid <= 0xFFFFFFFFL {
      bm.add(cid.to_int().reinterpret_as_uint())
    }
  }
  bm
}

///|
/// Loads all cached chunk vectors for `model_fingerprint` matching `scope_prefix` and `include_superseded`.
pub async fn MemStore::load_scope_vectors(
  self : MemStore,
  model_fingerprint : String,
  scope_prefix~ : String = "",
  include_superseded~ : Bool = false,
) -> Array[VectorChunkEntry] raise StoreError {
  let sb = StringBuilder()
  sb.write_string(
    "SELECT c.chunk_id, c.uri, c.chunk_sha256, ec.quant_type, ec.scale_factor, ec.vec_blob FROM chunks c INNER JOIN files f ON f.uri = c.uri INNER JOIN embedding_cache ec ON ec.chunk_sha256 = c.chunk_sha256 AND ec.model_fingerprint = ? WHERE 1 = 1",
  )
  let params : Array[@orm_schema.SqlValue] = [
    @orm_schema.SqlValue::Text(model_fingerprint),
  ]
  if !scope_prefix.is_empty() {
    sb.write_string(" AND f.uri LIKE ? ESCAPE '\\'")
    params.push(@orm_schema.SqlValue::Text(escape_like_prefix(scope_prefix)))
  }
  if !include_superseded {
    sb.write_string(" AND f.superseded_at IS NULL")
  }
  sb.write_string(" ORDER BY c.chunk_id ASC")
  let rows = self.query(sb.to_string(), params, "load_scope_vectors")
  let out : Array[VectorChunkEntry] = Array(capacity=rows.length())
  for row in rows {
    let entry : VectorChunkEntry = try {
      let chunk_id : Int64 = row.decode_at(0)
      let uri : String = row.decode_at(1)
      let chunk_sha256 : String = row.decode_at(2)
      let quant_type : String = row.decode_at(3)
      let scale_factor : Double = row.decode_at(4)
      let vec_blob : Bytes = row.decode_at(5)
      { chunk_id, uri, chunk_sha256, quant_type, scale_factor, vec_blob, }
    } catch {
      err => raise map_db_err("load_scope_vectors.decode", err)
    }
    out.push(entry)
  }
  out
}

///|
/// Fetches `ChunkRecord`s by `chunk_ids` (batched at `<= 500` SQL parameters) into a map keyed by `chunk_id`.
pub async fn MemStore::get_chunks_by_ids(
  self : MemStore,
  chunk_ids : Array[Int64],
) -> Map[Int64, ChunkRecord] raise StoreError {
  let out : Map[Int64, ChunkRecord] = Map([])
  if chunk_ids.is_empty() {
    return out
  }
  let seen : Map[Int64, Bool] = Map([])
  let unique : Array[Int64] = []
  for id in chunk_ids {
    if !seen.contains(id) {
      seen[id] = true
      unique.push(id)
    }
  }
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
      params.push(@orm_schema.SqlValue::Int64(unique[i]))
    }
    let rows = self.query(
      "SELECT chunk_id, uri, seq, heading_path, start_line, end_line, token_est, chunk_sha256, content FROM chunks WHERE chunk_id IN (\{ph})",
      params,
      "get_chunks_by_ids",
    )
    for row in rows {
      let chunk = decode_chunk_row(row, "get_chunks_by_ids.decode")
      out[chunk.chunk_id] = chunk
    }
    offset = end
  }
  out
}

///|
/// Records a reverse lineage dependency `source_uri -> derived_uri` in `memory_lineage`.
pub async fn MemStore::add_lineage(
  self : MemStore,
  source_uri : String,
  derived_uri : String,
) -> Unit raise StoreError {
  ignore(
    self.exec(
      "INSERT OR IGNORE INTO memory_lineage (source_uri, derived_uri) VALUES (?, ?)",
      [
        @orm_schema.SqlValue::Text(source_uri),
        @orm_schema.SqlValue::Text(derived_uri),
      ],
      "add_lineage",
    ),
  )
}

///|
/// Returns all derived files flagged with `needs_rebuild = 1`.
pub async fn MemStore::list_dirty_derived(
  self : MemStore,
) -> Array[FileRecord] raise StoreError {
  let rows = self.query(
    "SELECT \{FILE_SELECT_COLS} FROM files WHERE needs_rebuild != 0 ORDER BY updated_at ASC, uri ASC",
    [],
    "list_dirty_derived",
  )
  let out : Array[FileRecord] = Array(capacity=rows.length())
  for row in rows {
    out.push(decode_file_row(row, "list_dirty_derived.decode"))
  }
  out
}

///|
/// Fetches a cached JSON response from `llm_cache`.
pub async fn MemStore::get_llm_cache(
  self : MemStore,
  cache_key : String,
) -> @json.Json? raise StoreError {
  let rows = self.query(
    "SELECT result_json FROM llm_cache WHERE cache_key = ?",
    [@orm_schema.SqlValue::Text(cache_key)],
    "get_llm_cache",
  )
  if rows.is_empty() {
    return None
  }
  let parsed : @json.Json = rows[0].decode_at(0) catch {
    err => raise map_db_err("get_llm_cache.decode", err)
  }
  Some(parsed)
}

///|
/// Stores a cached JSON response in `llm_cache` with optional `source_uri` cascade FK.
pub async fn MemStore::put_llm_cache(
  self : MemStore,
  cache_key : String,
  source_uri : String?,
  result : @json.Json,
  created_at : Int64,
) -> Unit raise StoreError {
  ignore(
    self.exec(
      "INSERT INTO llm_cache (cache_key, source_uri, result_json, created_at) VALUES (?, ?, ?, ?) ON CONFLICT(cache_key) DO UPDATE SET source_uri = excluded.source_uri, result_json = excluded.result_json, created_at = excluded.created_at",
      [
        @orm_schema.SqlValue::Text(cache_key),
        opt_text(source_uri),
        @orm_schema.SqlValue::Json(result),
        @orm_schema.SqlValue::Int64(created_at),
      ],
      "put_llm_cache",
    ),
  )
}
