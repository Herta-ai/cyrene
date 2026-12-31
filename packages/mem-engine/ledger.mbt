///|
/// Per-session recall ledger tracking `uri -> file_sha256` pairs already injected
/// into an active conversation context so unchanged memories can be collapsed into
/// compact single-line references on subsequent turns.
pub struct SessionRecallLedger {
  max_sessions : Int32
  max_uris_per_session : Int32
  priv sessions : Map[String, Map[String, String]]
  priv session_order : Array[String]
  priv uri_orders : Map[String, Array[String]]
}

///|
/// Construct a bounded `SessionRecallLedger` (defaults: 128 sessions, 500 URIs/session).
pub fn SessionRecallLedger::new(
  max_sessions~ : Int32 = 128,
  max_uris_per_session~ : Int32 = 500,
) -> SessionRecallLedger {
  let safe_sessions = if max_sessions <= 0 { 1 } else { max_sessions }
  let safe_uris = if max_uris_per_session <= 0 {
    1
  } else {
    max_uris_per_session
  }
  {
    max_sessions: safe_sessions,
    max_uris_per_session: safe_uris,
    sessions: Map([]),
    session_order: [],
    uri_orders: Map([]),
  }
}

///|
fn remove_string_from_array(arr : Array[String], target : String) -> Unit {
  let mut idx : Int32 = -1
  for i in 0..<arr.length() {
    if arr[i] == target {
      idx = i
      break
    }
  }
  if idx >= 0 {
    ignore(arr.remove(idx))
  }
}

///|
/// Returns `true` if `uri` was previously injected in `session_id` with the exact
/// same `file_sha256`.
pub fn SessionRecallLedger::was_seen_unchanged(
  self : SessionRecallLedger,
  session_id : String,
  uri : String,
  file_sha256 : String,
) -> Bool {
  if session_id.is_empty() || uri.is_empty() || file_sha256.is_empty() {
    return false
  }
  match self.sessions.get(session_id) {
    Some(uri_map) =>
      match uri_map.get(uri) {
        Some(prev_sha) => prev_sha == file_sha256
        None => false
      }
    None => false
  }
}

///|
/// Records that `uri` with content digest `file_sha256` has been injected into
/// `session_id`, enforcing both session-count and per-session URI caps via LRU eviction.
pub fn SessionRecallLedger::mark_seen(
  self : SessionRecallLedger,
  session_id : String,
  uri : String,
  file_sha256 : String,
) -> Unit {
  if session_id.is_empty() || uri.is_empty() || file_sha256.is_empty() {
    return
  }
  let uri_map = match self.sessions.get(session_id) {
    Some(existing) => {
      remove_string_from_array(self.session_order, session_id)
      self.session_order.push(session_id)
      existing
    }
    None => {
      while self.session_order.length() >= self.max_sessions {
        let evicted = self.session_order.remove(0)
        self.sessions.remove(evicted)
        self.uri_orders.remove(evicted)
      }
      let fresh : Map[String, String] = Map([])
      self.sessions[session_id] = fresh
      self.uri_orders[session_id] = []
      self.session_order.push(session_id)
      fresh
    }
  }
  let order = match self.uri_orders.get(session_id) {
    Some(o) => o
    None => {
      let o : Array[String] = []
      self.uri_orders[session_id] = o
      o
    }
  }
  if uri_map.contains(uri) {
    remove_string_from_array(order, uri)
  } else {
    while order.length() >= self.max_uris_per_session {
      let old_uri = order.remove(0)
      uri_map.remove(old_uri)
    }
  }
  uri_map[uri] = file_sha256
  order.push(uri)
}

///|
/// Clears all tracked URIs for `session_id`.
pub fn SessionRecallLedger::clear_session(
  self : SessionRecallLedger,
  session_id : String,
) -> Unit {
  if session_id.is_empty() {
    return
  }
  self.sessions.remove(session_id)
  self.uri_orders.remove(session_id)
  remove_string_from_array(self.session_order, session_id)
}

///|
/// Returns the number of active sessions currently tracked in the ledger.
pub fn SessionRecallLedger::session_count(self : SessionRecallLedger) -> Int32 {
  self.session_order.length()
}
