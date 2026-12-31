///|
/// Errors returned when parsing or validating a `mem://` URI or relative path.
#derive(Eq, Debug)
pub(all) suberror UriError {
  InvalidScheme(String)
  InvalidScope(String)
  EmptyPath
  PathTraversal(String)
  ControlChar(String)
  ReservedWin32Name(String)
  InvalidMountAlias(String)
}

///|
/// Parsed and canonicalized `mem://` virtual URI.
#derive(Eq, Debug)
pub(all) struct MemUri {
  raw : String
  scope : String
  mount_alias : String
  rel_path : String
  canonical : String
}

///|
fn has_control_or_nul(s : String) -> Bool {
  for ch in s {
    let code = ch.to_int()
    if code == 0 || code < 0x20 || code == 0x7F {
      return true
    }
  }
  false
}

///|
/// Returns `true` if `segment` matches a Win32 reserved device name
/// (`CON`, `PRN`, `AUX`, `NUL`, `COM1`..`COM9`, `LPT1`..`LPT9`),
/// case-insensitively and with or without any file extension.
pub fn is_win32_reserved_name(segment : String) -> Bool {
  let trimmed = segment.trim().to_owned()
  if trimmed.is_empty() {
    return false
  }
  // Win32 checks the stem before the first dot, ignoring trailing spaces/dots.
  let stem = match trimmed.find(".") {
    Some(idx) => trimmed[:idx].to_owned()
    None => trimmed
  }
  let upper = stem.trim_end(chars=" .").to_owned().to_upper()
  match upper {
    "CON" | "PRN" | "AUX" | "NUL" => true
    "COM1"
    | "COM2"
    | "COM3"
    | "COM4"
    | "COM5"
    | "COM6"
    | "COM7"
    | "COM8"
    | "COM9" => true
    "LPT1"
    | "LPT2"
    | "LPT3"
    | "LPT4"
    | "LPT5"
    | "LPT6"
    | "LPT7"
    | "LPT8"
    | "LPT9" => true
    _ => false
  }
}

///|
fn validate_segment(seg : String, full_raw : String) -> Unit raise UriError {
  if seg == ".." {
    raise UriError::PathTraversal(full_raw)
  }
  if seg.contains(":") {
    raise UriError::PathTraversal(full_raw)
  }
  if is_win32_reserved_name(seg) {
    raise UriError::ReservedWin32Name(seg)
  }
}

///|
fn validate_mount_alias(alias_name : String) -> Unit raise UriError {
  if alias_name.is_empty() ||
    alias_name == "." ||
    alias_name == ".." ||
    alias_name.has_prefix(".") {
    raise UriError::InvalidMountAlias(alias_name)
  }
  if is_win32_reserved_name(alias_name) {
    raise UriError::ReservedWin32Name(alias_name)
  }
  for ch in alias_name {
    let ok = ch.is_ascii_alphabetic() ||
      ch.is_ascii_digit() ||
      ch == '-' ||
      ch == '_' ||
      ch == '.'
    if !ok {
      raise UriError::InvalidMountAlias(alias_name)
    }
  }
}

///|
fn join_segments(segs : Array[String], start : Int32) -> String {
  let sb = StringBuilder()
  let mut first = true
  for i in start..<segs.length() {
    if !first {
      sb.write_char('/')
    }
    sb.write_string(segs[i])
    first = false
  }
  sb.to_string()
}

///|
/// Normalizes and validates a relative path (slash normalization, traversal,
/// NUL/control characters, and Win32 reserved device names).
pub fn validate_rel_path(path : String) -> String raise UriError {
  if has_control_or_nul(path) {
    raise UriError::ControlChar(path)
  }
  let normalized = path.replace_all(old="\\", new="/")
  let clean_segs : Array[String] = []
  for part_view in normalized.split("/") {
    let seg = part_view.to_owned()
    if seg.is_empty() || seg == "." {
      continue
    }
    validate_segment(seg, path)
    clean_segs.push(seg)
  }
  join_segments(clean_segs, 0)
}

///|
/// Parses, validates, and canonicalizes a `mem://` URI.
///
/// Supported forms:
/// - `mem://~`
/// - `mem://~/memories/...`
/// - `mem://~/skills/...`
/// - `mem://resources/<alias>/...`
pub fn parse_mem_uri(raw : String) -> MemUri raise UriError {
  if has_control_or_nul(raw) {
    raise UriError::ControlChar(raw)
  }
  let trimmed = raw.trim().to_owned()
  let rest = match trimmed.strip_prefix("mem://") {
    Some(r) => r.to_owned()
    None => raise UriError::InvalidScheme(raw)
  }
  let normalized = rest.replace_all(old="\\", new="/")
  let segs : Array[String] = []
  for part_view in normalized.split("/") {
    let seg = part_view.to_owned()
    if seg.is_empty() {
      continue
    }
    if seg == ".." {
      raise UriError::PathTraversal(raw)
    }
    if seg == "." {
      continue
    }
    segs.push(seg)
  }
  if segs.is_empty() {
    raise UriError::EmptyPath
  }
  let root = segs[0]
  if root == "~" {
    if segs.length() == 1 {
      return {
        raw,
        scope: "~",
        mount_alias: "~",
        rel_path: "",
        canonical: "mem://~",
      }
    }
    let sub_scope = segs[1]
    if sub_scope != "memories" && sub_scope != "skills" {
      raise UriError::InvalidScope(sub_scope)
    }
    for i in 1..<segs.length() {
      validate_segment(segs[i], raw)
    }
    let rel_path = join_segments(segs, 1)
    let canonical = "mem://~/" + rel_path
    { raw, scope: sub_scope, mount_alias: "~", rel_path, canonical, }
  } else if root == "resources" {
    if segs.length() < 2 {
      raise UriError::InvalidMountAlias("")
    }
    let mount_alias = segs[1]
    validate_mount_alias(mount_alias)
    for i in 2..<segs.length() {
      validate_segment(segs[i], raw)
    }
    let rel_path = join_segments(segs, 2)
    let canonical = if rel_path.is_empty() {
      "mem://resources/" + mount_alias
    } else {
      "mem://resources/" + mount_alias + "/" + rel_path
    }
    { raw, scope: "resources", mount_alias, rel_path, canonical, }
  } else {
    raise UriError::InvalidScope(root)
  }
}

///|
/// Returns `true` if `s` is a short `#docid` (`#` followed by exactly 6 ASCII hex digits).
pub fn is_short_doc_id(s : String) -> Bool {
  let chars = s.to_array()
  if chars.length() != 7 || chars[0] != '#' {
    return false
  }
  for i in 1..<7 {
    if !chars[i].is_ascii_hexdigit() {
      return false
    }
  }
  true
}

///|
/// Computes the lowercase 64-char SHA-256 hex digest of UTF-8 encoded `input`.
pub fn sha256_hex(input : String) -> String {
  let digest = @crypto.sha256(@utf8.encode(input)[:])
  @crypto.bytes_to_hex(digest[:])
}

///|
/// Extracts the 6-character lowercase short doc ID prefix from a SHA-256 hex string.
pub fn short_doc_id(sha256_hex_str : String) -> String {
  let trimmed = sha256_hex_str.trim().to_owned().to_lower()
  let clean = match trimmed.strip_prefix("#") {
    Some(r) => r.to_owned()
    None => trimmed
  }
  if clean.length() <= 6 {
    clean
  } else {
    clean[:6].to_owned()
  }
}

///|
fn utf8_char_len(ch : Char) -> Int32 {
  let code = ch.to_int()
  if code <= 0x7F {
    1
  } else if code <= 0x7FF {
    2
  } else if code <= 0xFFFF {
    3
  } else {
    4
  }
}

///|
fn is_ignorable_entity_char(ch : Char) -> Bool {
  if ch.is_control() {
    return true
  }
  let code = ch.to_int()
  code == 0xFEFF ||
  code == 0x200B ||
  code == 0x200C ||
  code == 0x200D ||
  code == 0x00AD
}

///|
/// Normalizes an entity mention for `entity_mentions.entity_norm`:
/// lowercases text, collapses whitespace to single spaces, strips control and
/// zero-width characters, preserves CJK & code symbols (e.g. `core/async`,
/// `ciallo-mcp`), and caps the output at 128 UTF-8 bytes on a scalar boundary.
pub fn normalize_entity(raw : String) -> String {
  let max_bytes : Int32 = 128
  let lowered = raw.to_lower()
  let sb = StringBuilder()
  let mut byte_len : Int32 = 0
  let mut pending_space = false
  let mut has_output = false
  for ch in lowered {
    if is_ignorable_entity_char(ch) {
      continue
    }
    if ch.is_whitespace() {
      if has_output {
        pending_space = true
      }
      continue
    }
    let ch_bytes = utf8_char_len(ch)
    let space_bytes : Int32 = if pending_space { 1 } else { 0 }
    if byte_len + space_bytes + ch_bytes > max_bytes {
      break
    }
    if pending_space {
      sb.write_char(' ')
      byte_len += 1
      pending_space = false
    }
    sb.write_char(ch)
    byte_len += ch_bytes
    has_output = true
  }
  sb.to_string()
}
