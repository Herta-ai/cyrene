///|
/// Maximum parameter count per SQLite `IN (...)` batch to stay safely below
/// `SQLITE_MAX_VARIABLE_NUMBER`.
const MAX_IN_BATCH : Int32 = 500

///|
const SCHEMA_VERSION_CURRENT : String = "1"

///|
/// SQLite WAL + FTS5 persistence store for Cyrene Personal Edition.
struct MemStore {
  driver : @sqlite.SqliteDriver
  is_memory : Bool
}

///|
fn map_db_err(ctx : String, err : @codec.DataError) -> StoreError {
  StoreError::DbError("\{ctx}: \{err.summary()}")
}

///|
fn opt_text(v : String?) -> @orm_schema.SqlValue {
  match v {
    Some(s) => @orm_schema.SqlValue::Text(s)
    None => @orm_schema.SqlValue::Null
  }
}

///|
fn opt_i64(v : Int64?) -> @orm_schema.SqlValue {
  match v {
    Some(n) => @orm_schema.SqlValue::Int64(n)
    None => @orm_schema.SqlValue::Null
  }
}

///|
fn bool_sql(b : Bool) -> @orm_schema.SqlValue {
  @orm_schema.SqlValue::Int32(if b { 1 } else { 0 })
}

///|
fn parse_i64_or_zero(s : String) -> Int64 {
  let trimmed = s.trim().to_owned()
  if trimmed.is_empty() {
    return 0L
  }
  let mut neg = false
  let mut started = false
  let mut has_digit = false
  let mut acc : Int64 = 0L
  for ch in trimmed {
    if !started {
      started = true
      if ch == '-' {
        neg = true
        continue
      } else if ch == '+' {
        continue
      }
    }
    if ch >= '0' && ch <= '9' {
      has_digit = true
      acc = acc * 10L + (ch.to_int() - 48).to_int64()
    } else {
      return 0L
    }
  }
  if !has_digit {
    return 0L
  }
  if neg {
    -acc
  } else {
    acc
  }
}

///|
fn escape_like_prefix(prefix : String) -> String {
  let sb = StringBuilder()
  for ch in prefix {
    if ch == '\\' || ch == '%' || ch == '_' {
      sb.write_char('\\')
    }
    sb.write_char(ch)
  }
  sb.write_char('%')
  sb.to_string()
}

///|
fn in_placeholders(count : Int32) -> String {
  let sb = StringBuilder()
  for i in 0..<count {
    if i > 0 {
      sb.write_string(", ")
    }
    sb.write_char('?')
  }
  sb.to_string()
}

///|
fn dedup_non_empty(items : Array[String]) -> Array[String] {
  let seen : Map[String, Bool] = Map([])
  let out : Array[String] = []
  for item in items {
    if !item.is_empty() && !seen.contains(item) {
      seen[item] = true
      out.push(item)
    }
  }
  out
}

///|
async fn MemStore::exec(
  self : MemStore,
  sql : String,
  params : Array[@orm_schema.SqlValue],
  ctx : String,
) -> @driver.ExecResult raise StoreError {
  @driver.SqlDriver::execute(self.driver, sql, params) catch {
    err => raise map_db_err(ctx, err)
  }
}

///|
async fn MemStore::query(
  self : MemStore,
  sql : String,
  params : Array[@orm_schema.SqlValue],
  ctx : String,
) -> Array[@orm_schema.SqlRow] raise StoreError {
  @driver.SqlDriver::query_rows(self.driver, sql, params) catch {
    err => raise map_db_err(ctx, err)
  }
}

///|
async fn MemStore::begin_store_tx(
  self : MemStore,
  ctx : String,
) -> &@driver.SqlTx raise StoreError {
  @driver.SqlDriver::begin_tx(self.driver) catch {
    err => raise map_db_err(ctx, err)
  }
}

///|
async fn tx_exec(
  tx : &@driver.SqlTx,
  sql : String,
  params : Array[@orm_schema.SqlValue],
  ctx : String,
) -> @driver.ExecResult raise StoreError {
  tx.execute(sql, params) catch {
    err => raise map_db_err(ctx, err)
  }
}

///|
async fn tx_query(
  tx : &@driver.SqlTx,
  sql : String,
  params : Array[@orm_schema.SqlValue],
  ctx : String,
) -> Array[@orm_schema.SqlRow] raise StoreError {
  tx.query_rows(sql, params) catch {
    err => raise map_db_err(ctx, err)
  }
}

///|
async fn commit_store_tx(
  tx : &@driver.SqlTx,
  ctx : String,
) -> Unit raise StoreError {
  tx.commit() catch {
    err => raise map_db_err(ctx, err)
  }
}

///|
async fn rollback_quiet(tx : &@driver.SqlTx) -> Unit noraise {
  tx.rollback() catch {
    _ => ()
  }
}

///|
fn schema_ddl_statements() -> Array[String] {
  [
    // 1. sys_meta
    "CREATE TABLE IF NOT EXISTS sys_meta (key TEXT PRIMARY KEY, value TEXT NOT NULL)",
    // 2. mounts
     "CREATE TABLE IF NOT EXISTS mounts (mount_alias TEXT PRIMARY KEY, local_path TEXT NOT NULL UNIQUE, writable INTEGER NOT NULL DEFAULT 1, context_desc TEXT NOT NULL DEFAULT '', created_at INTEGER NOT NULL)",
    // 3. files
     "CREATE TABLE IF NOT EXISTS files (uri TEXT PRIMARY KEY, doc_id TEXT NOT NULL, mount_alias TEXT NOT NULL REFERENCES mounts(mount_alias) ON DELETE CASCADE, rel_path TEXT NOT NULL, file_sha256 TEXT NOT NULL, mtime_ns INTEGER NOT NULL, byte_size INTEGER NOT NULL, doc_kind TEXT NOT NULL, category TEXT, origin TEXT NOT NULL DEFAULT 'resource_mount', trust_class TEXT NOT NULL DEFAULT 'model_generated', pinned INTEGER NOT NULL DEFAULT 0, l0_abstract TEXT NOT NULL, l1_overview TEXT NOT NULL, valid_from INTEGER, superseded_at INTEGER, superseded_by TEXT, active_count INTEGER NOT NULL DEFAULT 0, last_recalled_at INTEGER, needs_rebuild INTEGER NOT NULL DEFAULT 0, missing_strikes INTEGER NOT NULL DEFAULT 0, updated_at INTEGER NOT NULL)",
    "CREATE INDEX IF NOT EXISTS idx_files_mount_kind ON files(mount_alias, doc_kind, superseded_at)",
    "CREATE INDEX IF NOT EXISTS idx_files_doc_id ON files(doc_id)",
    // 4. chunks
     "CREATE TABLE IF NOT EXISTS chunks (chunk_id INTEGER PRIMARY KEY AUTOINCREMENT, uri TEXT NOT NULL REFERENCES files(uri) ON DELETE CASCADE, seq INTEGER NOT NULL, heading_path TEXT NOT NULL, start_line INTEGER NOT NULL, end_line INTEGER NOT NULL, token_est INTEGER NOT NULL, chunk_sha256 TEXT NOT NULL, content TEXT NOT NULL, heading_tokens TEXT NOT NULL, body_tokens TEXT NOT NULL, UNIQUE(uri, seq))",
    "CREATE INDEX IF NOT EXISTS idx_chunks_sha ON chunks(chunk_sha256)", "CREATE INDEX IF NOT EXISTS idx_chunks_uri ON chunks(uri)",
    // 5. chunks_fts (external content table synced via triggers; column order matches bm25 weights 1.5, 4.0, 1.0)
     "CREATE VIRTUAL TABLE IF NOT EXISTS chunks_fts USING fts5(uri, heading_tokens, body_tokens, content='chunks', content_rowid='chunk_id', tokenize='unicode61 remove_diacritics 2')",
    "CREATE TRIGGER IF NOT EXISTS trg_chunks_ai AFTER INSERT ON chunks BEGIN INSERT INTO chunks_fts(rowid, uri, heading_tokens, body_tokens) VALUES (new.chunk_id, new.uri, new.heading_tokens, new.body_tokens); END",
    "CREATE TRIGGER IF NOT EXISTS trg_chunks_ad AFTER DELETE ON chunks BEGIN INSERT INTO chunks_fts(chunks_fts, rowid, uri, heading_tokens, body_tokens) VALUES ('delete', old.chunk_id, old.uri, old.heading_tokens, old.body_tokens); END",
    "CREATE TRIGGER IF NOT EXISTS trg_chunks_au AFTER UPDATE ON chunks BEGIN INSERT INTO chunks_fts(chunks_fts, rowid, uri, heading_tokens, body_tokens) VALUES ('delete', old.chunk_id, old.uri, old.heading_tokens, old.body_tokens); INSERT INTO chunks_fts(rowid, uri, heading_tokens, body_tokens) VALUES (new.chunk_id, new.uri, new.heading_tokens, new.body_tokens); END",
    // 6. embedding_cache
     "CREATE TABLE IF NOT EXISTS embedding_cache (model_fingerprint TEXT NOT NULL, chunk_sha256 TEXT NOT NULL, quant_type TEXT NOT NULL, scale_factor REAL NOT NULL DEFAULT 1.0, vec_blob BLOB NOT NULL, created_at INTEGER NOT NULL, PRIMARY KEY (model_fingerprint, chunk_sha256))",
    // 7. edges
     "CREATE TABLE IF NOT EXISTS edges (src_uri TEXT NOT NULL REFERENCES files(uri) ON DELETE CASCADE, rel_type TEXT NOT NULL, dst_target TEXT NOT NULL, weight REAL NOT NULL DEFAULT 1.0, detail TEXT NOT NULL DEFAULT '', PRIMARY KEY (src_uri, rel_type, dst_target))",
    "CREATE INDEX IF NOT EXISTS idx_edges_dst ON edges(dst_target, rel_type)",
    // 8. entity_mentions
     "CREATE TABLE IF NOT EXISTS entity_mentions (entity_norm TEXT NOT NULL, uri TEXT NOT NULL REFERENCES files(uri) ON DELETE CASCADE, source TEXT NOT NULL, PRIMARY KEY (entity_norm, uri))",
    "CREATE INDEX IF NOT EXISTS idx_entity_uri ON entity_mentions(uri)",
    // 9. memory_lineage
     "CREATE TABLE IF NOT EXISTS memory_lineage (source_uri TEXT NOT NULL REFERENCES files(uri) ON DELETE CASCADE, derived_uri TEXT NOT NULL REFERENCES files(uri) ON DELETE CASCADE, PRIMARY KEY (source_uri, derived_uri))",
    "CREATE INDEX IF NOT EXISTS idx_lineage_derived ON memory_lineage(derived_uri)",
    // 10. llm_cache
     "CREATE TABLE IF NOT EXISTS llm_cache (cache_key TEXT PRIMARY KEY, source_uri TEXT REFERENCES files(uri) ON DELETE CASCADE, result_json TEXT NOT NULL, created_at INTEGER NOT NULL)",
    "CREATE INDEX IF NOT EXISTS idx_llm_cache_source ON llm_cache(source_uri)",
  ]
}

///|
async fn MemStore::init_schema(self : MemStore) -> Unit raise StoreError {
  let max_attempts = 3
  for attempt in 0..<max_attempts {
    let ok = try {
      let tx = self.begin_store_tx("init_schema")
      let committed = Ref(false)
      defer (if !committed.val {
        @async.protect_from_cancel(() => rollback_quiet(tx)) catch {
          _ => ()
        }
      })
      for stmt in schema_ddl_statements() {
        ignore(tx_exec(tx, stmt, [], "init_schema"))
      }
      ignore(
        tx_exec(
          tx,
          "INSERT OR IGNORE INTO sys_meta (key, value) VALUES ('schema_version', ?)",
          [@orm_schema.SqlValue::Text(SCHEMA_VERSION_CURRENT)],
          "init_schema.meta_version",
        ),
      )
      ignore(
        tx_exec(
          tx,
          "INSERT OR IGNORE INTO sys_meta (key, value) VALUES ('corpus_version', '0')",
          [],
          "init_schema.meta_corpus",
        ),
      )
      ignore(
        tx_exec(
          tx,
          "INSERT OR IGNORE INTO sys_meta (key, value) VALUES ('active_embed_fingerprint', '')",
          [],
          "init_schema.meta_fp",
        ),
      )
      ignore(tx_exec(tx, "PRAGMA user_version = 1", [], "init_schema.user_ver"))
      commit_store_tx(tx, "init_schema.commit")
      committed.val = true
      true
    } catch {
      err =>
        if attempt + 1 < max_attempts {
          @async.sleep(25 * (attempt + 1))
          false
        } else {
          raise err
        }
    }
    if ok {
      return
    }
  }
}

///|
/// Opens a file-backed SQLite WAL `MemStore` at `db_path` and initializes all 10 tables idempotently.
pub async fn MemStore::open(db_path : String) -> MemStore raise StoreError {
  let cfg = @sqlite.SqliteConfig::SqliteConfig(
    path=db_path,
    wal_mode=true,
    synchronous="NORMAL",
    foreign_keys=true,
    busy_timeout_ms=5000,
    reader_pool_size=4,
    acquire_timeout_ms=5000,
    create_parent_dirs=true,
  )
  let driver = @sqlite.SqliteDriver::open(cfg) catch {
    err => raise map_db_err("MemStore::open(\{db_path})", err)
  }
  let store : MemStore = { driver, is_memory: cfg.is_memory(), }
  errdefer (@async.protect_from_cancel(() => driver.close()) catch { _ => () })
  store.init_schema()
  store
}

///|
/// Opens an in-memory SQLite `MemStore` with `foreign_keys = ON` and initializes all 10 tables.
pub async fn MemStore::open_memory() -> MemStore raise StoreError {
  let driver = @sqlite.SqliteDriver::open_memory() catch {
    err => raise map_db_err("MemStore::open_memory", err)
  }
  let store : MemStore = { driver, is_memory: true, }
  errdefer (@async.protect_from_cancel(() => driver.close()) catch { _ => () })
  store.init_schema()
  store
}

///|
/// Closes the underlying SQLite connection pools cleanly.
pub async fn MemStore::close(self : MemStore) -> Unit {
  self.driver.close()
}

///|
fn is_integrity_ok(rows : Array[@orm_schema.SqlRow]) -> Bool {
  if rows.length() != 1 {
    return false
  }
  let val : String = rows[0].decode_at(0) catch { _ => return false }
  val.trim().to_owned().to_lower() == "ok"
}

///|
/// Runs `PRAGMA integrity_check`. If the first check is not `ok` on a file-backed database,
/// attempts `PRAGMA wal_checkpoint(TRUNCATE)` and re-checks.
pub async fn MemStore::integrity_check(
  self : MemStore,
) -> Bool raise StoreError {
  let rows = self.query("PRAGMA integrity_check", [], "integrity_check")
  if is_integrity_ok(rows) {
    return true
  }
  if !self.is_memory {
    ignore(
      self.exec(
        "PRAGMA wal_checkpoint(TRUNCATE)",
        [],
        "integrity_check.checkpoint",
      ) catch {
        _ => @driver.ExecResult::ExecResult()
      },
    )
    let retry_rows = self.query(
      "PRAGMA integrity_check",
      [],
      "integrity_check.retry",
    )
    return is_integrity_ok(retry_rows)
  }
  false
}

///|
/// Garbage-collects orphaned `embedding_cache` rows not referenced by any `chunks.chunk_sha256`,
/// optimizes the `chunks_fts` inverted index, and runs `VACUUM`.
/// Returns the number of garbage-collected `embedding_cache` rows.
pub async fn MemStore::cleanup_and_optimize(
  self : MemStore,
) -> Int64 raise StoreError {
  let gc_res = self.exec(
    "DELETE FROM embedding_cache WHERE chunk_sha256 NOT IN (SELECT DISTINCT chunk_sha256 FROM chunks)",
    [],
    "cleanup_and_optimize.gc_embeddings",
  )
  ignore(
    self.exec(
      "INSERT INTO chunks_fts(chunks_fts) VALUES('optimize')",
      [],
      "cleanup_and_optimize.fts_optimize",
    ),
  )
  ignore(self.exec("VACUUM", [], "cleanup_and_optimize.vacuum"))
  gc_res.rows_affected
}

///|
/// Reads a key from `sys_meta`.
pub async fn MemStore::get_meta(
  self : MemStore,
  key : String,
) -> String? raise StoreError {
  let rows = self.query(
    "SELECT value FROM sys_meta WHERE key = ?",
    [@orm_schema.SqlValue::Text(key)],
    "get_meta",
  )
  if rows.is_empty() {
    return None
  }
  let v : String = rows[0].decode_at(0) catch {
    err => raise map_db_err("get_meta.decode", err)
  }
  Some(v)
}

///|
/// Upserts a key/value entry in `sys_meta`.
pub async fn MemStore::set_meta(
  self : MemStore,
  key : String,
  value : String,
) -> Unit raise StoreError {
  ignore(
    self.exec(
      "INSERT INTO sys_meta (key, value) VALUES (?, ?) ON CONFLICT(key) DO UPDATE SET value = excluded.value",
      [@orm_schema.SqlValue::Text(key), @orm_schema.SqlValue::Text(value)],
      "set_meta",
    ),
  )
}

///|
async fn bump_corpus_version_tx(tx : &@driver.SqlTx) -> Int64 raise StoreError {
  ignore(
    tx_exec(
      tx,
      "INSERT INTO sys_meta (key, value) VALUES ('corpus_version', '1') ON CONFLICT(key) DO UPDATE SET value = CAST(CAST(value AS INTEGER) + 1 AS TEXT)",
      [],
      "bump_corpus_version",
    ),
  )
  let rows = tx_query(
    tx,
    "SELECT value FROM sys_meta WHERE key = 'corpus_version'",
    [],
    "bump_corpus_version.read",
  )
  if rows.is_empty() {
    return 0L
  }
  let s : String = rows[0].decode_at(0) catch {
    err => raise map_db_err("bump_corpus_version.decode", err)
  }
  parse_i64_or_zero(s)
}

///|
/// Atomically increments `sys_meta['corpus_version']` and returns the new version.
pub async fn MemStore::bump_corpus_version(
  self : MemStore,
) -> Int64 raise StoreError {
  let tx = self.begin_store_tx("bump_corpus_version")
  let committed = Ref(false)
  defer (if !committed.val {
    @async.protect_from_cancel(() => rollback_quiet(tx)) catch {
      _ => ()
    }
  })
  let next = bump_corpus_version_tx(tx)
  commit_store_tx(tx, "bump_corpus_version.commit")
  committed.val = true
  next
}

///|
/// Fail-closed update of `sys_meta['active_embed_fingerprint']`.
/// Refuses silent mismatch when existing non-empty `embedding_cache` rows or active
/// fingerprint conflict with `fingerprint`, unless `force=true`.
pub async fn MemStore::set_active_embed_fingerprint_checked(
  self : MemStore,
  fingerprint : String,
  force~ : Bool = false,
) -> Unit raise StoreError {
  let tx = self.begin_store_tx("set_active_embed_fingerprint_checked")
  let committed = Ref(false)
  defer (if !committed.val {
    @async.protect_from_cancel(() => rollback_quiet(tx)) catch {
      _ => ()
    }
  })
  let meta_rows = tx_query(
    tx,
    "SELECT value FROM sys_meta WHERE key = 'active_embed_fingerprint'",
    [],
    "set_embed_fp.read_meta",
  )
  let current = if meta_rows.is_empty() {
    ""
  } else {
    meta_rows[0].decode_at(0) catch {
      err => raise map_db_err("set_embed_fp.decode_meta", err)
    }
  }
  if !force {
    let other_rows = tx_query(
      tx,
      "SELECT model_fingerprint FROM embedding_cache WHERE model_fingerprint != ? LIMIT 1",
      [@orm_schema.SqlValue::Text(fingerprint)],
      "set_embed_fp.check_cache",
    )
    if !other_rows.is_empty() {
      let cached_fp : String = other_rows[0].decode_at(0) catch {
        err => raise map_db_err("set_embed_fp.decode_cache", err)
      }
      let expected = if !current.is_empty() { current } else { cached_fp }
      raise StoreError::FingerprintMismatch(expected~, actual=fingerprint)
    }
    if !current.is_empty() && current != fingerprint {
      let cnt_rows = tx_query(
        tx,
        "SELECT COUNT(*) FROM embedding_cache",
        [],
        "set_embed_fp.count_cache",
      )
      let cnt : Int64 = if cnt_rows.is_empty() {
        0L
      } else {
        cnt_rows[0].decode_at(0) catch {
          err => raise map_db_err("set_embed_fp.decode_count", err)
        }
      }
      if cnt > 0L {
        raise StoreError::FingerprintMismatch(
          expected=current,
          actual=fingerprint,
        )
      }
    }
  } else if !fingerprint.is_empty() {
    ignore(
      tx_exec(
        tx,
        "DELETE FROM embedding_cache WHERE model_fingerprint != ?",
        [@orm_schema.SqlValue::Text(fingerprint)],
        "set_embed_fp.force_clear",
      ),
    )
  }
  ignore(
    tx_exec(
      tx,
      "INSERT INTO sys_meta (key, value) VALUES ('active_embed_fingerprint', ?) ON CONFLICT(key) DO UPDATE SET value = excluded.value",
      [@orm_schema.SqlValue::Text(fingerprint)],
      "set_embed_fp.update",
    ),
  )
  commit_store_tx(tx, "set_embed_fp.commit")
  committed.val = true
}
