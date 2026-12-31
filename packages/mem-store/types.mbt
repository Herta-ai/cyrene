///|
/// Errors raised by `MemStore` persistence, schema, fingerprint, and strict-read operations.
#derive(Eq, Debug)
pub(all) suberror StoreError {
  DbError(String)
  NotFound(String)
  FingerprintMismatch(expected~ : String, actual~ : String)
  StrictReadError(String)
}

///|
pub fn StoreError::message(self : StoreError) -> String {
  match self {
    DbError(msg) => msg
    NotFound(uri) => "not found: \{uri}"
    FingerprintMismatch(expected~, actual~) =>
      "embedding fingerprint mismatch: expected '\{expected}', actual '\{actual}'"
    StrictReadError(msg) => "strict read failed: \{msg}"
  }
}

///|
/// Mount point registration stored in the `mounts` table.
#derive(Eq, Debug)
pub(all) struct MountRecord {
  mount_alias : String
  local_path : String
  writable : Bool
  context_desc : String
  created_at : Int64
}

///|
/// Full document metadata row stored in the `files` table.
#derive(Eq, Debug)
pub(all) struct FileRecord {
  uri : String
  doc_id : String
  mount_alias : String
  rel_path : String
  file_sha256 : String
  mtime_ns : Int64
  byte_size : Int64
  doc_kind : String
  category : String?
  origin : String
  trust_class : String
  pinned : Bool
  l0_abstract : String
  l1_overview : String
  valid_from : Int64?
  superseded_at : Int64?
  superseded_by : String?
  active_count : Int32
  last_recalled_at : Int64?
  needs_rebuild : Bool
  missing_strikes : Int32
  updated_at : Int64
}

///|
/// Lightweight file fingerprint used for fast mtime/size/hash reconciliation.
#derive(Eq, Debug)
pub(all) struct FileFingerprint {
  uri : String
  mtime_ns : Int64
  byte_size : Int64
  file_sha256 : String
  missing_strikes : Int32
}

///|
/// Indexed document chunk row stored in the `chunks` table.
#derive(Eq, Debug)
pub(all) struct ChunkRecord {
  chunk_id : Int64
  uri : String
  seq : Int32
  heading_path : String
  start_line : Int32
  end_line : Int32
  token_est : Int32
  chunk_sha256 : String
  content : String
}

///|
/// Single FTS5 BM25 search hit with raw SQLite BM25 and normalized `[0, 1)` score.
#derive(Eq, Debug)
pub(all) struct FtsHit {
  chunk_id : Int64
  uri : String
  seq : Int32
  heading_path : String
  start_line : Int32
  end_line : Int32
  content : String
  bm25_raw : Double
  bm25_norm : Double
}

///|
/// Explicit relation edge stored in the `edges` table.
#derive(Eq, Debug)
pub(all) struct EdgeRecord {
  src_uri : String
  rel_type : String
  dst_target : String
  weight : Double
  detail : String
}

///|
/// Normalized entity mention stored in the `entity_mentions` table.
#derive(Eq, Debug)
pub(all) struct EntityMentionRecord {
  entity_norm : String
  uri : String
  source : String
}

///|
/// Content-addressed quantized vector row from `embedding_cache`.
#derive(Eq, Debug)
pub(all) struct CachedVecRow {
  chunk_sha256 : String
  quant_type : String
  scale_factor : Double
  vec_blob : Bytes
}

///|
/// Scoped chunk vector entry joined across `chunks`, `files`, and `embedding_cache`.
#derive(Eq, Debug)
pub(all) struct VectorChunkEntry {
  chunk_id : Int64
  uri : String
  chunk_sha256 : String
  quant_type : String
  scale_factor : Double
  vec_blob : Bytes
}

///|
/// High-level corpus and index statistics for status/health reporting.
#derive(Eq, Debug)
pub(all) struct StoreStats {
  file_count : Int64
  chunk_count : Int64
  edge_count : Int64
  entity_count : Int64
  embed_cache_count : Int64
  corpus_version : Int64
  active_embed_fingerprint : String
}
