///|
/// Error type returned by virtual filesystem, mount resolution, atomic I/O,
/// patch application, undo journal, and `.mempack` operations.
#derive(Eq, Debug)
pub(all) suberror VfsError {
  MountNotFound
  ReadOnlyMount
  RootMissing(String)
  PathEscape(String)
  FileTooLarge(Int64)
  IoError(String)
  PatchError(String)
  JournalEmpty
  InvalidUri(String)
}

///|
pub impl Show for VfsError with fn output(self, logger) -> Unit {
  match self {
    MountNotFound => logger.write_string("MountNotFound")
    ReadOnlyMount => logger.write_string("ReadOnlyMount")
    RootMissing(p) => logger.write_string("RootMissing(\{p})")
    PathEscape(msg) => logger.write_string("PathEscape(\{msg})")
    FileTooLarge(sz) => logger.write_string("FileTooLarge(\{sz})")
    IoError(msg) => logger.write_string("IoError(\{msg})")
    PatchError(msg) => logger.write_string("PatchError(\{msg})")
    JournalEmpty => logger.write_string("JournalEmpty")
    InvalidUri(msg) => logger.write_string("InvalidUri(\{msg})")
  }
}

///|
fn format_uri_error(err : @mem_core.UriError) -> String {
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
/// A registered local directory mount mapped to a virtual `mem://` alias.
#derive(Eq, Debug)
pub(all) struct MountEntry {
  mount_alias : String
  local_path : String
  writable : Bool
  context_desc : String
}

///|
fn is_windows_drive_prefix(s : String) -> Bool {
  let chars = s.to_array()
  chars.length() >= 2 && chars[0].is_ascii_alphabetic() && chars[1] == ':'
}

///|
/// Normalize a local filesystem path to canonical forward-slash form without a
/// trailing slash (preserving filesystem roots like `/` and `D:/`).
pub fn normalize_local_path(path : String) -> String {
  let trimmed = path.trim().to_owned()
  if trimmed.is_empty() {
    return ""
  }
  let replaced = trimmed.replace_all(old="\\", new="/")
  let is_unc = replaced.has_prefix("//")
  let is_abs_posix = !is_unc && replaced.has_prefix("/")
  let segs : Array[String] = []
  for part_view in replaced.split("/") {
    let seg = part_view.to_owned()
    if seg.is_empty() || seg == "." {
      continue
    }
    segs.push(seg)
  }
  if segs.is_empty() {
    if is_unc {
      return "//"
    }
    if is_abs_posix {
      return "/"
    }
    return ""
  }
  let sb = StringBuilder()
  if is_unc {
    sb.write_string("//")
  } else if is_abs_posix {
    sb.write_char('/')
  }
  for i in 0..<segs.length() {
    if i > 0 {
      sb.write_char('/')
    }
    sb.write_string(segs[i])
  }
  let out = sb.to_string()
  if segs.length() == 1 && is_windows_drive_prefix(out) && out.length() == 2 {
    out + "/"
  } else {
    out
  }
}

///|
fn join_local_path(base : String, child : String) -> String {
  let norm_base = normalize_local_path(base)
  let clean_child = child
    .replace_all(old="\\", new="/")
    .trim_start(chars="/")
    .to_owned()
  if norm_base.is_empty() {
    clean_child
  } else if clean_child.is_empty() {
    norm_base
  } else if norm_base.has_suffix("/") {
    norm_base + clean_child
  } else {
    norm_base + "/" + clean_child
  }
}

///|
fn split_parent_and_name(path : String) -> (String, String) {
  let norm = normalize_local_path(path)
  match norm.rev_find("/") {
    Some(idx) => {
      let parent_raw = norm[:idx].to_owned()
      let name = norm[idx + 1:].to_owned()
      let parent = if parent_raw.is_empty() && norm.has_prefix("/") {
        "/"
      } else if parent_raw.length() == 2 && is_windows_drive_prefix(parent_raw) {
        parent_raw + "/"
      } else {
        parent_raw
      }
      (parent, name)
    }
    None => ("", norm)
  }
}

///|
fn verify_within_root(root : String, resolved : String) -> Unit raise VfsError {
  let norm_root = normalize_local_path(root)
  let norm_res = normalize_local_path(resolved)
  if norm_root.is_empty() {
    raise VfsError::PathEscape(resolved)
  }
  if norm_res == norm_root {
    return
  }
  let prefix = if norm_root.has_suffix("/") {
    norm_root
  } else {
    norm_root + "/"
  }
  if !norm_res.has_prefix(prefix) {
    raise VfsError::PathEscape(
      "resolved path '\{norm_res}' escapes mount root '\{norm_root}'",
    )
  }
}

///|
/// Registry mapping virtual `mem://` mount aliases (`~` and `resources/<alias>`)
/// to local filesystem roots with strict path-escape enforcement.
struct MountTable {
  mounts : Map[String, MountEntry]
  memories_override : String
}

///|
/// Construct a `MountTable` with the personal home memory vault `~` registered
/// as writable at `home_mem_dir`. When `memories_dir` is non-empty, `mem://~/memories/...`
/// resolves inside that custom directory instead of `<home_mem_dir>/memories`.
pub fn MountTable::new(
  home_mem_dir : String,
  memories_dir~ : String = "",
) -> MountTable {
  let mounts : Map[String, MountEntry] = Map([])
  mounts["~"] = {
    mount_alias: "~",
    local_path: normalize_local_path(home_mem_dir),
    writable: true,
    context_desc: "Personal Cyrene home memory vault",
  }
  let trimmed_mem = memories_dir.trim().to_owned()
  let norm_mem = if trimmed_mem.is_empty() {
    ""
  } else {
    normalize_local_path(trimmed_mem)
  }
  { mounts, memories_override: norm_mem, }
}

///|
/// Returns the custom `memories_dir` override if configured, or `""` for default.
pub fn MountTable::memories_override(self : MountTable) -> String {
  self.memories_override
}

///|
/// Construct a `MountTable` from `home_mem_dir` and `CyreneConfig.mounts`.
pub fn MountTable::from_config(
  home_mem_dir : String,
  mount_configs : Array[@mem_core.MountConfig],
  memories_dir~ : String = "",
) -> MountTable {
  let table = MountTable::new(home_mem_dir, memories_dir~)
  for cfg in mount_configs {
    table.add_mount({
      mount_alias: cfg.mount_alias,
      local_path: cfg.path,
      writable: cfg.writable,
      context_desc: cfg.context,
    })
  }
  table
}

///|
/// Register or replace a mount entry (normalizing its local path).
pub fn MountTable::add_mount(self : MountTable, entry : MountEntry) -> Unit {
  let normalized_entry : MountEntry = {
    mount_alias: entry.mount_alias,
    local_path: normalize_local_path(entry.local_path),
    writable: entry.writable,
    context_desc: entry.context_desc,
  }
  self.mounts[normalized_entry.mount_alias] = normalized_entry
}

///|
/// Remove a mount by alias. Returns `true` if the alias existed.
pub fn MountTable::remove_mount(
  self : MountTable,
  mount_alias : String,
) -> Bool {
  match self.mounts.get(mount_alias) {
    Some(_) => {
      self.mounts.remove(mount_alias)
      true
    }
    None => false
  }
}

///|
/// Look up a mount entry by its alias (`~` or resource alias).
pub fn MountTable::get_mount(
  self : MountTable,
  mount_alias : String,
) -> MountEntry? {
  self.mounts.get(mount_alias)
}

///|
/// Return all registered mounts sorted deterministically by `mount_alias`.
pub fn MountTable::list_mounts(self : MountTable) -> Array[MountEntry] {
  let out : Array[MountEntry] = []
  self.mounts.each((_k, v) => out.push(v))
  out.sort_by((a, b) => a.mount_alias.lexical_compare(b.mount_alias))
  out
}

///|
/// Parse and resolve a `mem://` URI into `(MountEntry, MemUri, local_abs_path)`,
/// enforcing `@mem_core.parse_mem_uri` validation and preventing root escapes.
pub fn MountTable::resolve_uri(
  self : MountTable,
  uri : String,
) -> (MountEntry, @mem_core.MemUri, String) raise VfsError {
  let parsed = @mem_core.parse_mem_uri(uri) catch {
    @mem_core.UriError::PathTraversal(raw) => raise VfsError::PathEscape(raw)
    @mem_core.UriError::ReservedWin32Name(seg) =>
      raise VfsError::PathEscape("Win32 reserved name: \{seg}")
    @mem_core.UriError::ControlChar(raw) =>
      raise VfsError::PathEscape("control character in URI: \{raw}")
    err => raise VfsError::InvalidUri(format_uri_error(err))
  }
  let entry = match self.mounts.get(parsed.mount_alias) {
    Some(e) => e
    None => raise VfsError::MountNotFound
  }
  let clean_rel = if parsed.rel_path.is_empty() {
    ""
  } else {
    @mem_core.validate_rel_path(parsed.rel_path) catch {
      err => raise VfsError::PathEscape(format_uri_error(err))
    }
  }
  if parsed.mount_alias == "~" &&
    !self.memories_override.is_empty() &&
    (clean_rel == "memories" || clean_rel.has_prefix("memories/")) {
    let sub_rel = if clean_rel == "memories" {
      ""
    } else {
      clean_rel[9:].to_owned()
    }
    let resolved = if sub_rel.is_empty() {
      self.memories_override
    } else {
      join_local_path(self.memories_override, sub_rel)
    }
    verify_within_root(self.memories_override, resolved)
    return (entry, parsed, resolved)
  }
  let resolved = if clean_rel.is_empty() {
    entry.local_path
  } else {
    join_local_path(entry.local_path, clean_rel)
  }
  verify_within_root(entry.local_path, resolved)
  (entry, parsed, resolved)
}

///|
/// Resolve a `mem://` URI and additionally verify that the target mount is
/// writable; raises `VfsError::ReadOnlyMount` if `writable == false`.
pub fn MountTable::resolve_writable_uri(
  self : MountTable,
  uri : String,
) -> (MountEntry, @mem_core.MemUri, String) raise VfsError {
  let (entry, parsed, resolved) = self.resolve_uri(uri)
  if !entry.writable {
    raise VfsError::ReadOnlyMount
  }
  (entry, parsed, resolved)
}

///|
/// Returns `true` if `rel_path` has a supported text/code file extension
/// eligible for indexing.
pub fn is_supported_text_ext(rel_path : String) -> Bool {
  let norm = rel_path.replace_all(old="\\", new="/")
  let base = match norm.rev_find("/") {
    Some(idx) => norm[idx + 1:].to_owned()
    None => norm
  }
  let dot_idx = match base.rev_find(".") {
    Some(i) => i
    None => return false
  }
  // Reject extensionless dotfiles like `.gitignore` or trailing dot `foo.`.
  if dot_idx <= 0 || dot_idx + 1 >= base.length() {
    return false
  }
  let ext = base[dot_idx:].to_owned().to_lower()
  match ext {
    ".md"
    | ".markdown"
    | ".txt"
    | ".mbt"
    | ".mbti"
    | ".rs"
    | ".ts"
    | ".tsx"
    | ".js"
    | ".jsx"
    | ".py"
    | ".go"
    | ".c"
    | ".h"
    | ".cpp"
    | ".toml"
    | ".yaml"
    | ".yml"
    | ".json"
    | ".sql"
    | ".sh"
    | ".ps1"
    | ".html"
    | ".htm" => true
    _ => false
  }
}
