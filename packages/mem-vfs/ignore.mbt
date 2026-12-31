///|
/// Built-in default exclude rules applied to mounted directories so binary
/// artifacts, VCS metadata, build caches, databases, and atomic temp files are
/// never indexed or packed.
pub fn default_ignore_patterns() -> Array[String] {
  [
    ".git", "target", "_build", "_build-dev", "node_modules", ".mooncakes", ".mem",
    ".cyrene", "*.exe", "*.dll", "*.so", "*.dylib", "*.png", "*.jpg", "*.jpeg", "*.gif",
    "*.webp", "*.zip", "*.pdf", "*.sqlite", "*.db", "*.memtmp.*",
  ]
}

///|
priv struct IgnoreRule {
  raw : String
  pattern : String
  negated : Bool
  dir_only : Bool
  anchored : Bool
  base_prefix : String
}

///|
/// Pure zero-dependency `.gitignore` / `.memignore` glob matcher that returns
/// the exact matching rule string when a path is excluded.
struct IgnoreMatcher {
  rules : Array[IgnoreRule]
}

///|
fn normalize_rel_for_ignore(path : String) -> String {
  let replaced = path.replace_all(old="\\", new="/")
  let segs : Array[String] = []
  for part_view in replaced.split("/") {
    let seg = part_view.to_owned()
    if seg.is_empty() || seg == "." {
      continue
    }
    segs.push(seg)
  }
  let sb = StringBuilder()
  for i in 0..<segs.length() {
    if i > 0 {
      sb.write_char('/')
    }
    sb.write_string(segs[i])
  }
  sb.to_string()
}

///|
fn trim_trailing_unescaped_spaces(line : String) -> String {
  let chars = line.to_array()
  let mut end = chars.length()
  while end > 0 && chars[end - 1] == '\r' {
    end -= 1
  }
  while end > 0 && (chars[end - 1] == ' ' || chars[end - 1] == '\t') {
    if end >= 2 && chars[end - 2] == '\\' {
      break
    }
    end -= 1
  }
  let sb = StringBuilder()
  for i in 0..<end {
    sb.write_char(chars[i])
  }
  sb.to_string()
}

///|
fn parse_ignore_line(raw_line : String, base_prefix : String) -> IgnoreRule? {
  let trimmed = trim_trailing_unescaped_spaces(raw_line)
  if trimmed.is_empty() {
    return None
  }
  let trimmed_start = trimmed.trim_start(chars=" \t").to_owned()
  if trimmed_start.is_empty() || trimmed_start.has_prefix("#") {
    return None
  }
  let raw = trimmed_start
  let mut body = trimmed_start
  let mut negated = false
  if body.has_prefix("\\#") || body.has_prefix("\\!") {
    body = body[1:].to_owned()
  } else if body.has_prefix("!") {
    negated = true
    body = body[1:].to_owned()
  }
  if body.is_empty() {
    return None
  }
  let mut dir_only = false
  if body.has_suffix("/") {
    dir_only = true
    body = body.trim_end(chars="/").to_owned()
  }
  if body.is_empty() {
    return None
  }
  let mut anchored = false
  if body.has_prefix("/") {
    anchored = true
    body = body.trim_start(chars="/").to_owned()
  } else if body.contains("/") {
    anchored = true
  }
  if body.is_empty() {
    return None
  }
  let norm_base = normalize_rel_for_ignore(base_prefix)
  Some({
    raw,
    pattern: body,
    negated,
    dir_only,
    anchored,
    base_prefix: norm_base,
  })
}

///|
/// Construct an `IgnoreMatcher` populated with Cyrene's default ignore rules.
pub fn IgnoreMatcher::default() -> IgnoreMatcher {
  IgnoreMatcher::from_patterns(default_ignore_patterns())
}

///|
/// Construct an empty `IgnoreMatcher` with no rules.
pub fn IgnoreMatcher::empty() -> IgnoreMatcher {
  { rules: [], }
}

///|
/// Construct an `IgnoreMatcher` from an explicit array of `.gitignore` pattern
/// lines (without implicitly prepending default rules).
pub fn IgnoreMatcher::from_patterns(patterns : Array[String]) -> IgnoreMatcher {
  let matcher = IgnoreMatcher::empty()
  for pat in patterns {
    matcher.add_pattern(pat)
  }
  matcher
}

///|
/// Construct an `IgnoreMatcher` with default rules followed by extra patterns.
pub fn IgnoreMatcher::with_defaults(
  extra_patterns : Array[String],
) -> IgnoreMatcher {
  let matcher = IgnoreMatcher::default()
  for pat in extra_patterns {
    matcher.add_pattern(pat)
  }
  matcher
}

///|
/// Create an independent copy of this matcher (used when descending into
/// subdirectories that contain local `.gitignore` or `.memignore` files).
pub fn IgnoreMatcher::clone(self : IgnoreMatcher) -> IgnoreMatcher {
  { rules: self.rules.copy(), }
}

///|
/// Return the number of active parsed rules in this matcher.
pub fn IgnoreMatcher::rule_count(self : IgnoreMatcher) -> Int32 {
  self.rules.length()
}

///|
/// Append a single `.gitignore` / `.memignore` rule line, optionally scoped to
/// `base_prefix` (for rules loaded from a nested directory).
pub fn IgnoreMatcher::add_pattern(
  self : IgnoreMatcher,
  pattern : String,
  base_prefix~ : String = "",
) -> Unit {
  match parse_ignore_line(pattern, base_prefix) {
    Some(rule) => self.rules.push(rule)
    None => ()
  }
}

///|
/// Parse and append all rules from a `.gitignore` / `.memignore` text blob.
pub fn IgnoreMatcher::add_gitignore_text(
  self : IgnoreMatcher,
  text : String,
  base_prefix~ : String = "",
) -> Unit {
  for line_view in text.split("\n") {
    self.add_pattern(line_view.to_owned(), base_prefix~)
  }
}

///|
priv enum GlobToken {
  WildcardStar
  WildcardAny
  Literal(Char)
  CharClass(Bool, Array[(Char, Char)])
}

///|
fn parse_segment_tokens(pattern : String) -> Array[GlobToken] {
  let chars = pattern.to_array()
  let n = chars.length()
  let tokens : Array[GlobToken] = []
  let mut i : Int32 = 0
  while i < n {
    let c = chars[i]
    if c == '\\' && i + 1 < n {
      tokens.push(Literal(chars[i + 1]))
      i += 2
    } else if c == '*' {
      // Collapse adjacent '*' tokens inside a single path segment.
      let mut push_star = true
      if !tokens.is_empty() {
        match tokens[tokens.length() - 1] {
          WildcardStar => push_star = false
          _ => ()
        }
      }
      if push_star {
        tokens.push(WildcardStar)
      }
      i += 1
    } else if c == '?' {
      tokens.push(WildcardAny)
      i += 1
    } else if c == '[' {
      let mut j = i + 1
      let mut negated = false
      if j < n && (chars[j] == '!' || chars[j] == '^') {
        negated = true
        j += 1
      }
      let ranges : Array[(Char, Char)] = []
      let mut closed = false
      let mut first_in_class = true
      while j < n {
        if chars[j] == ']' && !first_in_class {
          closed = true
          j += 1
          break
        }
        first_in_class = false
        let start_ch = if chars[j] == '\\' && j + 1 < n {
          j += 1
          chars[j]
        } else {
          chars[j]
        }
        if j + 2 < n && chars[j + 1] == '-' && chars[j + 2] != ']' {
          j += 2
          let end_ch = if chars[j] == '\\' && j + 1 < n {
            j += 1
            chars[j]
          } else {
            chars[j]
          }
          ranges.push((start_ch, end_ch))
          j += 1
        } else {
          ranges.push((start_ch, start_ch))
          j += 1
        }
      }
      if closed {
        tokens.push(CharClass(negated, ranges))
        i = j
      } else {
        tokens.push(Literal('['))
        i += 1
      }
    } else {
      tokens.push(Literal(c))
      i += 1
    }
  }
  tokens
}

///|
fn char_in_class(
  ch : Char,
  negated : Bool,
  ranges : Array[(Char, Char)],
) -> Bool {
  let code = ch.to_int()
  let mut found = false
  for r in ranges {
    let lo = r.0.to_int()
    let hi = r.1.to_int()
    if code >= lo && code <= hi {
      found = true
      break
    }
  }
  if negated {
    !found
  } else {
    found
  }
}

///|
/// Polynomial-time single-segment glob matcher (`*`, `?`, `[...]`, `\`).
fn glob_match_segment(pattern : String, text : String) -> Bool {
  let tokens = parse_segment_tokens(pattern)
  let t = text.to_array()
  let n = t.length()
  let mut prev = Array::make(n + 1, false)
  prev[0] = true
  for tok in tokens {
    let curr = Array::make(n + 1, false)
    match tok {
      WildcardStar => {
        let mut seen = false
        for j in 0..<=n {
          if prev[j] {
            seen = true
          }
          curr[j] = seen
        }
      }
      WildcardAny =>
        for j in 1..<=n {
          curr[j] = prev[j - 1]
        }
      Literal(ch) =>
        for j in 1..<=n {
          if prev[j - 1] && t[j - 1] == ch {
            curr[j] = true
          }
        }
      CharClass(negated, ranges) =>
        for j in 1..<=n {
          if prev[j - 1] && char_in_class(t[j - 1], negated, ranges) {
            curr[j] = true
          }
        }
    }
    prev = curr
  }
  prev[n]
}

///|
fn split_path_segments(path : String) -> Array[String] {
  let out : Array[String] = []
  for part_view in path.split("/") {
    let seg = part_view.to_owned()
    if !seg.is_empty() {
      out.push(seg)
    }
  }
  out
}

///|
/// Polynomial-time multi-segment path glob matcher supporting `**` across
/// zero or more path segments.
fn glob_match_path(pattern : String, path : String) -> Bool {
  let p_segs = split_path_segments(pattern)
  let s_segs = split_path_segments(path)
  let s_len = s_segs.length()
  let mut prev = Array::make(s_len + 1, false)
  prev[0] = true
  for p_seg in p_segs {
    let curr = Array::make(s_len + 1, false)
    if p_seg == "**" {
      let mut seen = false
      for j in 0..<=s_len {
        if prev[j] {
          seen = true
        }
        curr[j] = seen
      }
    } else {
      for j in 1..<=s_len {
        if prev[j - 1] && glob_match_segment(p_seg, s_segs[j - 1]) {
          curr[j] = true
        }
      }
    }
    prev = curr
  }
  prev[s_len]
}

///|
fn path_basename(norm_path : String) -> String {
  match norm_path.rev_find("/") {
    Some(idx) => norm_path[idx + 1:].to_owned()
    None => norm_path
  }
}

///|
fn rule_matches(rule : IgnoreRule, norm_path : String, is_dir : Bool) -> Bool {
  if rule.dir_only && !is_dir {
    return false
  }
  let sub_path = if rule.base_prefix.is_empty() {
    norm_path
  } else {
    let prefix_slash = rule.base_prefix + "/"
    match norm_path.strip_prefix(prefix_slash) {
      Some(rest) => rest.to_owned()
      None => return false
    }
  }
  if sub_path.is_empty() {
    return false
  }
  if rule.anchored {
    glob_match_path(rule.pattern, sub_path)
  } else if rule.pattern == "**" {
    true
  } else {
    let base = path_basename(sub_path)
    glob_match_segment(rule.pattern, base)
  }
}

///|
fn IgnoreMatcher::match_exact(
  self : IgnoreMatcher,
  norm_path : String,
  is_dir : Bool,
) -> String? {
  let mut matched : String? = None
  for rule in self.rules {
    if rule_matches(rule, norm_path, is_dir) {
      if rule.negated {
        matched = None
      } else {
        matched = Some(rule.raw)
      }
    }
  }
  matched
}

///|
/// Evaluate whether `rel_path` (a mount-relative path) is ignored.
/// Returns `Some(matched_rule)` if excluded (checking ancestor directories as
/// well as the target path itself) or `None` if allowed.
pub fn IgnoreMatcher::is_ignored(
  self : IgnoreMatcher,
  rel_path : String,
  is_dir : Bool,
) -> String? {
  let norm_path = normalize_rel_for_ignore(rel_path)
  if norm_path.is_empty() {
    return None
  }
  let segs = split_path_segments(norm_path)
  if segs.length() > 1 {
    let sb = StringBuilder()
    for i in 0..<(segs.length() - 1) {
      if i > 0 {
        sb.write_char('/')
      }
      sb.write_string(segs[i])
      let ancestor = sb.to_string()
      match self.match_exact(ancestor, true) {
        Some(rule) => return Some(rule)
        None => ()
      }
    }
  }
  self.match_exact(norm_path, is_dir)
}
