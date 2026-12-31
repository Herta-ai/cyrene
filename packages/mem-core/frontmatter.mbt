///|
/// Maximum permitted frontmatter payload size in UTF-8 bytes (64 KiB).
pub let max_frontmatter_bytes : Int32 = 65536

///|
/// Maximum permitted top-level keys in YAML frontmatter.
pub let max_frontmatter_keys : Int32 = 64

///|
/// Errors raised during YAML frontmatter extraction and validation.
#derive(Eq, Debug)
pub(all) suberror FrontmatterError {
  TooLarge(bytes~ : Int32, max_bytes~ : Int32)
  TooManyKeys(count~ : Int32, max_keys~ : Int32)
  InvalidYaml(String)
  NotAMapping
}

///|
fn is_fence_line(line : StringView) -> Bool {
  let trimmed = line.trim_end(chars=" \t")
  trimmed.equal_to_string("---")
}

///|
/// Strips optional leading UTF-8 BOM and splits a leading `---` YAML frontmatter
/// block (CRLF or LF) from the remaining Markdown body losslessly.
fn split_frontmatter_raw(content : String) -> (String?, String) {
  let text = match content.strip_prefix("\u{feff}") {
    Some(rest) => rest.to_owned()
    None => content
  }
  let len = text.length()
  if len < 3 {
    return (None, text)
  }
  // Find end of the first line (UTF-16 offsets).
  let mut line1_end : Int32 = len
  let mut next_pos : Int32 = len
  let mut pos : Int32 = 0
  for ch in text {
    if ch == '\n' {
      line1_end = pos
      next_pos = pos + 1
      break
    } else if ch == '\r' {
      line1_end = pos
      if pos + 1 < len && text.get_char(pos + 1) == Some('\n') {
        next_pos = pos + 2
      } else {
        next_pos = pos + 1
      }
      break
    }
    pos += ch.utf16_len()
  }
  if !is_fence_line(text[:line1_end]) || next_pos == len {
    return (None, text)
  }
  // Scan subsequent lines for closing `---` fence.
  let yaml_start = next_pos
  let mut cursor = next_pos
  while cursor <= len {
    if cursor == len {
      return (None, text)
    }
    let line_start = cursor
    let mut line_end = len
    let mut after_nl = len
    let slice = text[cursor:]
    let mut rel : Int32 = 0
    for ch in slice {
      if ch == '\n' {
        line_end = cursor + rel
        after_nl = line_end + 1
        break
      } else if ch == '\r' {
        line_end = cursor + rel
        if line_end + 1 < len && text.get_char(line_end + 1) == Some('\n') {
          after_nl = line_end + 2
        } else {
          after_nl = line_end + 1
        }
        break
      }
      rel += ch.utf16_len()
    }
    if is_fence_line(text[line_start:line_end]) {
      let yaml_raw = text[yaml_start:line_start].to_owned()
      let body = text[after_nl:].to_owned()
      return (Some(yaml_raw), body)
    }
    if after_nl == len && line_end == len {
      return (None, text)
    }
    cursor = after_nl
  }
  (None, text)
}

///|
fn parse_int64_opt(s : String) -> Int64? {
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
    let ch = chars[idx]
    if ch == '_' {
      idx += 1
      continue
    }
    if !ch.is_ascii_digit() {
      return None
    }
    let digit = (ch.to_int() - '0'.to_int()).to_int64()
    acc = acc * 10L + digit
    idx += 1
  }
  Some(if neg { -acc } else { acc })
}

///|
fn yaml_scalar_to_string(v : @yaml.Yaml) -> String? {
  match v {
    @yaml.Yaml::Null => None
    @yaml.Yaml::String(s) => Some(s)
    @yaml.Yaml::Bool(b) => Some(if b { "true" } else { "false" })
    @yaml.Yaml::Int(n) => Some(n.to_string())
    @yaml.Yaml::Float(f) => Some(f.to_string())
    @yaml.Yaml::Anchor(value~, ..) => yaml_scalar_to_string(value)
    @yaml.Yaml::Tagged(value~, ..) => yaml_scalar_to_string(value)
    _ => None
  }
}

///|
fn yaml_to_int64(v : @yaml.Yaml) -> Int64? {
  match v {
    @yaml.Yaml::Int(n) => Some(n.to_int64())
    @yaml.Yaml::Float(f) => Some(f.to_int64())
    @yaml.Yaml::String(s) => parse_int64_opt(s)
    @yaml.Yaml::Anchor(value~, ..) => yaml_to_int64(value)
    @yaml.Yaml::Tagged(value~, ..) => yaml_to_int64(value)
    _ => None
  }
}

///|
fn yaml_to_bool(v : @yaml.Yaml) -> Bool {
  match v {
    @yaml.Yaml::Bool(b) => b
    @yaml.Yaml::String(s) => s.trim().to_owned().to_lower() == "true"
    @yaml.Yaml::Int(n) => n != 0
    @yaml.Yaml::Anchor(value~, ..) => yaml_to_bool(value)
    @yaml.Yaml::Tagged(value~, ..) => yaml_to_bool(value)
    _ => false
  }
}

///|
fn yaml_to_string_array(v : @yaml.Yaml) -> Array[String] {
  let out : Array[String] = []
  match v {
    @yaml.Yaml::Seq(items) =>
      for item in items {
        match yaml_scalar_to_string(item) {
          Some(s) => if !s.is_empty() { out.push(s) }
          None => ()
        }
      }
    @yaml.Yaml::Anchor(value~, ..) => return yaml_to_string_array(value)
    @yaml.Yaml::Tagged(value~, ..) => return yaml_to_string_array(value)
    _ => ()
  }
  out
}

///|
fn yaml_to_links(v : @yaml.Yaml) -> Array[FrontmatterLink] {
  let out : Array[FrontmatterLink] = []
  match v {
    @yaml.Yaml::Seq(items) =>
      for item in items {
        match item {
          @yaml.Yaml::Map(pairs) => {
            let mut rel = ""
            let mut target = ""
            let mut detail = ""
            for pair in pairs {
              let (k_node, v_node) = pair
              match yaml_scalar_to_string(k_node) {
                Some("rel") =>
                  match yaml_scalar_to_string(v_node) {
                    Some(s) => rel = s
                    None => ()
                  }
                Some("target") =>
                  match yaml_scalar_to_string(v_node) {
                    Some(s) => target = s
                    None => ()
                  }
                Some("detail") =>
                  match yaml_scalar_to_string(v_node) {
                    Some(s) => detail = s
                    None => ()
                  }
                _ => ()
              }
            }
            if !rel.is_empty() && !target.is_empty() {
              out.push({ rel, target, detail, })
            }
          }
          _ => ()
        }
      }
    @yaml.Yaml::Anchor(value~, ..) => return yaml_to_links(value)
    @yaml.Yaml::Tagged(value~, ..) => return yaml_to_links(value)
    _ => ()
  }
  out
}

///|
/// Parses leading YAML 1.2 frontmatter (CRLF & UTF-8 BOM safe) and returns
/// `(Some(frontmatter), body)` or `(None, body)` when no frontmatter fence exists.
pub fn parse_frontmatter(
  content : String,
) -> (Frontmatter?, String) raise FrontmatterError {
  let (raw_opt, body) = split_frontmatter_raw(content)
  let yaml_raw = match raw_opt {
    Some(r) => r
    None => return (None, body)
  }
  let fm_bytes = @utf8.encode(yaml_raw).length()
  if fm_bytes > max_frontmatter_bytes {
    raise FrontmatterError::TooLarge(
      bytes=fm_bytes,
      max_bytes=max_frontmatter_bytes,
    )
  }
  if yaml_raw.trim().is_empty() {
    return (Some(Frontmatter::empty()), body)
  }
  let parsed = @yaml.parse_yaml(yaml_raw) catch {
    err => raise FrontmatterError::InvalidYaml(err.to_string())
  }
  let entries = match parsed {
    @yaml.Yaml::Null => return (Some(Frontmatter::empty()), body)
    @yaml.Yaml::Map(pairs) => pairs
    _ => raise FrontmatterError::NotAMapping
  }
  if entries.length() > max_frontmatter_keys {
    raise FrontmatterError::TooManyKeys(
      count=entries.length(),
      max_keys=max_frontmatter_keys,
    )
  }
  let mut summary = ""
  let mut category : String? = None
  let mut doc_kind : DocKind? = None
  let mut entities : Array[String] = []
  let mut links : Array[FrontmatterLink] = []
  let mut pinned = false
  let mut created_at : String? = None
  let mut valid_from : Int64? = None
  let mut superseded_at : Int64? = None
  let mut superseded_by : String? = None
  let extra : Map[String, String] = Map([])
  for entry in entries {
    let (k_node, v_node) = entry
    let key = match yaml_scalar_to_string(k_node) {
      Some(k) => k
      None => continue
    }
    match key {
      "summary" =>
        match yaml_scalar_to_string(v_node) {
          Some(s) => summary = s
          None => ()
        }
      "category" =>
        match yaml_scalar_to_string(v_node) {
          Some(s) => if !s.is_empty() { category = Some(s) }
          None => ()
        }
      "doc_kind" =>
        match yaml_scalar_to_string(v_node) {
          Some(s) => doc_kind = DocKind::from_string(s)
          None => ()
        }
      "entities" => entities = yaml_to_string_array(v_node)
      "links" => links = yaml_to_links(v_node)
      "pinned" => pinned = yaml_to_bool(v_node)
      "created_at" =>
        match yaml_scalar_to_string(v_node) {
          Some(s) => if !s.is_empty() { created_at = Some(s) }
          None => ()
        }
      "valid_from" => valid_from = yaml_to_int64(v_node)
      "superseded_at" => superseded_at = yaml_to_int64(v_node)
      "superseded_by" =>
        match yaml_scalar_to_string(v_node) {
          Some(s) => if !s.is_empty() { superseded_by = Some(s) }
          None => ()
        }
      other =>
        match yaml_scalar_to_string(v_node) {
          Some(s) => extra[other] = s
          None => ()
        }
    }
  }
  let fm : Frontmatter = {
    summary,
    category,
    doc_kind,
    entities,
    links,
    pinned,
    created_at,
    valid_from,
    superseded_at,
    superseded_by,
    extra,
  }
  (Some(fm), body)
}

///|
fn write_hex4(sb : StringBuilder, code : Int32) -> Unit {
  let digits = "0123456789abcdef"
  let d0 = (code >> 12) & 0xF
  let d1 = (code >> 8) & 0xF
  let d2 = (code >> 4) & 0xF
  let d3 = code & 0xF
  sb.write_char(digits[d0].to_int().unsafe_to_char())
  sb.write_char(digits[d1].to_int().unsafe_to_char())
  sb.write_char(digits[d2].to_int().unsafe_to_char())
  sb.write_char(digits[d3].to_int().unsafe_to_char())
}

///|
/// Quotes a YAML 1.2 scalar onto a single line with deterministic escaping (no line folding).
fn yaml_quote(s : String) -> String {
  let sb = StringBuilder()
  sb.write_char('"')
  for ch in s {
    match ch {
      '\\' => sb.write_string("\\\\")
      '"' => sb.write_string("\\\"")
      '\n' => sb.write_string("\\n")
      '\r' => sb.write_string("\\r")
      '\t' => sb.write_string("\\t")
      other => {
        let code = other.to_int()
        if code < 0x20 || code == 0x7F {
          sb.write_string("\\u")
          write_hex4(sb, code)
        } else {
          sb.write_char(other)
        }
      }
    }
  }
  sb.write_char('"')
  sb.to_string()
}

///|
fn yaml_key(k : String) -> String {
  let mut simple = !k.is_empty()
  for ch in k {
    let ok = ch.is_ascii_alphabetic() ||
      ch.is_ascii_digit() ||
      ch == '_' ||
      ch == '-'
    if !ok {
      simple = false
      break
    }
  }
  if simple {
    k
  } else {
    yaml_quote(k)
  }
}

///|
/// Deterministically renders `Frontmatter` into single-line YAML 1.2 fenced by `---`
/// (no line folding, keys sorted, stable SHA-256).
pub fn render_frontmatter(fm : Frontmatter) -> String {
  let sb = StringBuilder()
  sb.write_string("---\n")
  if !fm.summary.is_empty() {
    sb.write_string("summary: ")
    sb.write_string(yaml_quote(fm.summary))
    sb.write_char('\n')
  }
  match fm.category {
    Some(c) =>
      if !c.is_empty() {
        sb.write_string("category: ")
        sb.write_string(yaml_quote(c))
        sb.write_char('\n')
      }
    None => ()
  }
  match fm.doc_kind {
    Some(kind) => {
      sb.write_string("doc_kind: ")
      sb.write_string(kind.to_string())
      sb.write_char('\n')
    }
    None => ()
  }
  if fm.pinned {
    sb.write_string("pinned: true\n")
  }
  match fm.created_at {
    Some(ts) =>
      if !ts.is_empty() {
        sb.write_string("created_at: ")
        sb.write_string(yaml_quote(ts))
        sb.write_char('\n')
      }
    None => ()
  }
  match fm.valid_from {
    Some(v) => {
      sb.write_string("valid_from: ")
      sb.write_string(v.to_string())
      sb.write_char('\n')
    }
    None => ()
  }
  match fm.superseded_at {
    Some(v) => {
      sb.write_string("superseded_at: ")
      sb.write_string(v.to_string())
      sb.write_char('\n')
    }
    None => ()
  }
  match fm.superseded_by {
    Some(u) =>
      if !u.is_empty() {
        sb.write_string("superseded_by: ")
        sb.write_string(yaml_quote(u))
        sb.write_char('\n')
      }
    None => ()
  }
  if !fm.entities.is_empty() {
    sb.write_string("entities:\n")
    for entity in fm.entities {
      sb.write_string("  - ")
      sb.write_string(yaml_quote(entity))
      sb.write_char('\n')
    }
  }
  if !fm.links.is_empty() {
    sb.write_string("links:\n")
    for link in fm.links {
      sb.write_string("  - rel: ")
      sb.write_string(yaml_quote(link.rel))
      sb.write_char('\n')
      sb.write_string("    target: ")
      sb.write_string(yaml_quote(link.target))
      sb.write_char('\n')
      if !link.detail.is_empty() {
        sb.write_string("    detail: ")
        sb.write_string(yaml_quote(link.detail))
        sb.write_char('\n')
      }
    }
  }
  if !fm.extra.is_empty() {
    let extra_keys : Array[String] = []
    for k in fm.extra.keys() {
      extra_keys.push(k)
    }
    extra_keys.sort()
    for k in extra_keys {
      match fm.extra.get(k) {
        Some(v) => {
          sb.write_string(yaml_key(k))
          sb.write_string(": ")
          sb.write_string(yaml_quote(v))
          sb.write_char('\n')
        }
        None => ()
      }
    }
  }
  sb.write_string("---\n")
  sb.to_string()
}

///|
/// Inserts or replaces leading YAML frontmatter while preserving the Markdown body intact.
pub fn upsert_frontmatter(content : String, fm : Frontmatter) -> String {
  let (_, body) = split_frontmatter_raw(content)
  render_frontmatter(fm) + body
}
