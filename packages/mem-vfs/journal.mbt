///|
/// Disk mutation kind recorded in the 50-step `UndoJournal`.
#derive(Eq, Debug)
pub(all) enum JournalOp {
  Create
  Update
  Delete
}

///|
pub fn JournalOp::to_string(self : JournalOp) -> String {
  match self {
    Create => "create"
    Update => "update"
    Delete => "delete"
  }
}

///|
pub fn JournalOp::from_string(s : String) -> JournalOp? {
  match s.trim().to_owned().to_lower() {
    "create" => Some(Create)
    "update" => Some(Update)
    "delete" => Some(Delete)
    _ => None
  }
}

///|
pub impl Show for JournalOp with fn output(self, logger) -> Unit {
  logger.write_string(self.to_string())
}

///|
/// A single pre-write snapshot stored in `<journal_dir>/<id>.json`.
#derive(Eq, Debug)
pub(all) struct JournalEntry {
  id : String
  timestamp_sec : Int64
  op : JournalOp
  uri : String
  local_path : String
  had_previous : Bool
  previous_content : String
}

///|
/// 50-step persistent ring undo journal stored under `<journal_dir>/index.json`
/// and `<journal_dir>/<id>.json`.
struct UndoJournal {
  journal_dir : String
  max_steps : Int32
  mut seq : Int32
}

///|
/// Construct an `UndoJournal` backed by `journal_dir`, retaining at most
/// `max_steps` newest entries (defaults to `50`).
pub fn UndoJournal::new(
  journal_dir : String,
  max_steps~ : Int32 = 50,
) -> UndoJournal {
  let safe_max = if max_steps <= 0 { 1 } else { max_steps }
  {
    journal_dir: normalize_local_path(journal_dir),
    max_steps: safe_max,
    seq: 0,
  }
}

///|
pub fn UndoJournal::journal_dir(self : UndoJournal) -> String {
  self.journal_dir
}

///|
pub fn UndoJournal::max_steps(self : UndoJournal) -> Int32 {
  self.max_steps
}

///|
fn pad4(n : Int32) -> String {
  let s = n.to_string()
  if s.length() >= 4 {
    s
  } else {
    s.pad_start(4, '0')
  }
}

///|
fn parse_int64_decimal(s : String) -> Int64? {
  let trimmed = s.trim().to_owned()
  if trimmed.is_empty() {
    return None
  }
  let chars = trimmed.to_array()
  let mut idx : Int32 = 0
  let mut neg = false
  if chars[0] == '-' {
    neg = true
    idx = 1
  } else if chars[0] == '+' {
    idx = 1
  }
  if idx >= chars.length() {
    return None
  }
  let mut acc : Int64 = 0L
  while idx < chars.length() {
    let c = chars[idx]
    if c < '0' || c > '9' {
      return None
    }
    let digit = (c.to_int() - '0'.to_int()).to_int64()
    acc = acc * 10L + digit
    idx += 1
  }
  Some(if neg { -acc } else { acc })
}

///|
fn journal_entry_to_json(entry : JournalEntry) -> Json {
  let obj : Map[String, Json] = Map([])
  obj["id"] = Json::string(entry.id)
  obj["timestamp_sec"] = Json::string(entry.timestamp_sec.to_string())
  obj["op"] = Json::string(entry.op.to_string())
  obj["uri"] = Json::string(entry.uri)
  obj["local_path"] = Json::string(entry.local_path)
  obj["had_previous"] = Json::boolean(entry.had_previous)
  obj["previous_content"] = Json::string(entry.previous_content)
  Json::object(obj)
}

///|
fn journal_entry_from_json(raw : Json) -> JournalEntry raise VfsError {
  let obj = match raw {
    Json::Object(m) => m
    _ => raise VfsError::IoError("journal entry JSON is not an object")
  }
  let id = match obj.get("id") {
    Some(Json::String(s)) => s
    _ => raise VfsError::IoError("journal entry missing string 'id'")
  }
  let timestamp_sec = match obj.get("timestamp_sec") {
    Some(Json::String(s)) =>
      match parse_int64_decimal(s) {
        Some(v) => v
        None =>
          raise VfsError::IoError("journal entry invalid 'timestamp_sec': \{s}")
      }
    Some(Json::Number(n, ..)) => n.to_int64()
    _ => raise VfsError::IoError("journal entry missing 'timestamp_sec'")
  }
  let op = match obj.get("op") {
    Some(Json::String(s)) =>
      match JournalOp::from_string(s) {
        Some(o) => o
        None => raise VfsError::IoError("journal entry unknown 'op': \{s}")
      }
    _ => raise VfsError::IoError("journal entry missing string 'op'")
  }
  let uri = match obj.get("uri") {
    Some(Json::String(s)) => s
    _ => raise VfsError::IoError("journal entry missing string 'uri'")
  }
  let local_path = match obj.get("local_path") {
    Some(Json::String(s)) => s
    _ => raise VfsError::IoError("journal entry missing string 'local_path'")
  }
  let had_previous = match obj.get("had_previous") {
    Some(Json::True) => true
    Some(Json::False) => false
    _ => raise VfsError::IoError("journal entry missing bool 'had_previous'")
  }
  let previous_content = match obj.get("previous_content") {
    Some(Json::String(s)) => s
    _ =>
      raise VfsError::IoError("journal entry missing string 'previous_content'")
  }
  { id, timestamp_sec, op, uri, local_path, had_previous, previous_content, }
}

///|
fn UndoJournal::index_path(self : UndoJournal) -> String {
  join_local_path(self.journal_dir, "index.json")
}

///|
fn UndoJournal::entry_path(self : UndoJournal, id : String) -> String {
  join_local_path(self.journal_dir, id + ".json")
}

///|
async fn UndoJournal::read_index(
  self : UndoJournal,
) -> Array[String] raise VfsError {
  let idx_path = self.index_path()
  let exists = @fs.exists(idx_path) catch {
    err =>
      raise VfsError::IoError(
        "failed to stat journal index '\{idx_path}': \{err}",
      )
  }
  if !exists {
    return []
  }
  let text = read_text_file(idx_path)
  if text.trim().is_empty() {
    return []
  }
  let parsed = @json.parse(text[:]) catch {
    err => raise VfsError::IoError("failed to parse journal index JSON: \{err}")
  }
  match parsed {
    Json::Array(items) => {
      let ids : Array[String] = []
      for item in items {
        match item {
          Json::String(s) => ids.push(s)
          _ => ()
        }
      }
      ids
    }
    _ => raise VfsError::IoError("journal index JSON is not an array")
  }
}

///|
async fn UndoJournal::write_index(
  self : UndoJournal,
  ids : Array[String],
  nonce : String,
) -> Unit raise VfsError {
  let arr : Array[Json] = []
  for id in ids {
    arr.push(Json::string(id))
  }
  let body = Json::array(arr).stringify(indent=2)
  atomic_write_text(self.index_path(), body, nonce)
}

///|
async fn UndoJournal::read_entry(
  self : UndoJournal,
  id : String,
) -> JournalEntry raise VfsError {
  let path = self.entry_path(id)
  let text = read_text_file(path)
  let parsed = @json.parse(text[:]) catch {
    err =>
      raise VfsError::IoError("failed to parse journal entry '\{id}': \{err}")
  }
  journal_entry_from_json(parsed)
}

///|
async fn UndoJournal::record_entry(
  self : UndoJournal,
  op : JournalOp,
  uri : String,
  norm_path : String,
  had_previous : Bool,
  previous_content : String,
  now_sec : Int64,
) -> JournalEntry raise VfsError {
  @fs.mkdir(
    self.journal_dir,
    permission=0o755,
    recursive=true,
    allow_existing=true,
  ) catch {
    err =>
      raise VfsError::IoError(
        "failed to create journal dir '\{self.journal_dir}': \{err}",
      )
  }
  let ids = self.read_index()
  let mut id = ""
  for ;; {
    self.seq += 1
    let candidate = "\{now_sec}_\{pad4(self.seq)}"
    if !ids.contains(candidate) {
      id = candidate
      break
    }
  }
  let entry : JournalEntry = {
    id,
    timestamp_sec: now_sec,
    op,
    uri,
    local_path: norm_path,
    had_previous,
    previous_content,
  }
  let entry_json = journal_entry_to_json(entry).stringify(indent=2)
  atomic_write_text(self.entry_path(id), entry_json, "je_\{id}")
  ids.push(id)

  // Enforce ring cap by pruning oldest entries first.
  while ids.length() > self.max_steps {
    let old_id = ids.remove(0)
    @fs.remove(self.entry_path(old_id), allow_missing=true) catch {
      _ => ()
    }
  }
  self.write_index(ids, "ji_\{id}")
  entry
}

///|
/// Snapshot the current state of `local_path` before creating or updating it.
/// Captures previous file contents if the file already exists (`Update`), or
/// records `Create` if it does not yet exist, and enforces the ring cap.
pub async fn UndoJournal::record_before_write(
  self : UndoJournal,
  uri : String,
  local_path : String,
  now_sec : Int64,
) -> JournalEntry raise VfsError {
  let norm_path = normalize_local_path(local_path)
  let existed = @fs.exists(norm_path) catch {
    err =>
      raise VfsError::IoError(
        "failed to stat '\{norm_path}' before write: \{err}",
      )
  }
  if existed {
    let prev = read_text_file(norm_path)
    self.record_entry(JournalOp::Update, uri, norm_path, true, prev, now_sec)
  } else {
    self.record_entry(JournalOp::Create, uri, norm_path, false, "", now_sec)
  }
}

///|
/// Snapshot an existing file before deleting it so `undo_last` can restore it.
pub async fn UndoJournal::record_before_delete(
  self : UndoJournal,
  uri : String,
  local_path : String,
  now_sec : Int64,
) -> JournalEntry raise VfsError {
  let norm_path = normalize_local_path(local_path)
  let existed = @fs.exists(norm_path) catch {
    err =>
      raise VfsError::IoError(
        "failed to stat '\{norm_path}' before delete: \{err}",
      )
  }
  let prev = if existed { read_text_file(norm_path) } else { "" }
  self.record_entry(JournalOp::Delete, uri, norm_path, existed, prev, now_sec)
}

///|
/// Roll back up to `steps` most recent journal entries (defaults to `1`):
/// restores previous contents via `atomic_write_text` or removes created files
/// via `@fs.remove`, removes popped journal snapshots, and returns the undone
/// entries (most recently undone first) so callers can re-index affected URIs.
pub async fn UndoJournal::undo_last(
  self : UndoJournal,
  steps~ : Int32 = 1,
) -> Array[JournalEntry] raise VfsError {
  if steps <= 0 {
    return []
  }
  let ids = self.read_index()
  if ids.is_empty() {
    raise VfsError::JournalEmpty
  }
  let count = if steps > ids.length() { ids.length() } else { steps }
  let undone : Array[JournalEntry] = []
  for _ in 0..<count {
    let last_id = match ids.pop() {
      Some(id) => id
      None => break
    }
    let entry = self.read_entry(last_id)
    if entry.had_previous {
      atomic_write_text(
        entry.local_path,
        entry.previous_content,
        "undo_\{entry.id}",
      )
    } else {
      @fs.remove(entry.local_path, allow_missing=true) catch {
        err =>
          raise VfsError::IoError(
            "failed to remove created file '\{entry.local_path}' during undo: \{err}",
          )
      }
    }
    self.write_index(ids, "undo_idx_\{entry.id}")
    @fs.remove(self.entry_path(last_id), allow_missing=true) catch {
      _ => ()
    }
    undone.push(entry)
  }
  undone
}

///|
/// List all retained journal entries in chronological order (oldest -> newest).
pub async fn UndoJournal::list_entries(
  self : UndoJournal,
) -> Array[JournalEntry] raise VfsError {
  let ids = self.read_index()
  let entries : Array[JournalEntry] = []
  for id in ids {
    entries.push(self.read_entry(id))
  }
  entries
}
