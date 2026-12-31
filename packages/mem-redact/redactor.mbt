///|
/// Opaque wrapper guaranteeing that a string has passed through `Redactor::redact`.
/// External packages cannot construct `Sanitized` directly, enforcing a
/// compile-time redaction boundary on all write paths.
#derive(Eq, Debug)
struct Sanitized {
  value : String
}

///|
/// Extract the underlying redacted text from a `Sanitized` value.
pub fn Sanitized::as_str(self : Sanitized) -> String {
  self.value
}

///|
/// A single detected secret finding mapped to its 0-based `Char` span
/// `[start, end)` in the ANSI/Bidi-cleaned source text.
#derive(Eq, Debug)
pub(all) struct RedactionFinding {
  kind : String
  start : Int32
  end : Int32
}

///|
/// Result of running `Redactor::redact` on an input string.
#derive(Eq, Debug)
pub(all) struct RedactionResult {
  sanitized : Sanitized
  redacted_count : Int32
  findings : Array[RedactionFinding]
}

///|
priv struct CandidateSpan {
  orig_start : Int32
  orig_end : Int32
  kind : String
  replacement : String
  priority : Int32
}

///|
/// Multi-stage secret redactor combining ANSI/Bidi stripping, adversarial
/// shadow-view normalization, Aho-Corasick prefix scanning, linear `@regexp`
/// verification, and partial/full PEM/PGP private key detection.
struct Redactor {
  ac : AhoCorasick
  builtin_count : Int32
  pem_header_re : @regexp.Regexp
  pem_end_re : @regexp.Regexp
  anthropic_re : @regexp.Regexp
  openai_re : @regexp.Regexp
  github_re : @regexp.Regexp
  aws_re : @regexp.Regexp
  slack_re : @regexp.Regexp
  google_re : @regexp.Regexp
  bearer_re : @regexp.Regexp
}

///|
fn compile_static_regexp(
  pattern : StringView,
  flags~ : StringView = "",
) -> @regexp.Regexp {
  @regexp.compile(pattern, flags~) catch {
    err => abort("invalid builtin redactor regexp: \{err}")
  }
}

///|
fn builtin_prefixes() -> Array[String] {
  [
    "-----BEGIN ", // 0: PEM / PGP private key block
     "sk-ant-", // 1: Anthropic key
     "sk-", // 2: OpenAI key
     "ghp_", // 3: GitHub PAT (classic)
     "gho_", // 4: GitHub OAuth token
     "ghu_", // 5: GitHub user-to-server token
     "ghs_", // 6: GitHub server-to-server token
     "ghr_", // 7: GitHub refresh token
     "github_pat_", // 8: GitHub fine-grained PAT
     "AKIA", // 9: AWS access key ID
     "xoxb-", // 10: Slack bot token
     "xoxp-", // 11: Slack user token
     "xoxa-", // 12: Slack app-level token
     "xoxs-", // 13: Slack session token
     "AIza", // 14: Google API key
     "Bearer ", // 15: Bearer token (title case, space)
     "bearer ", // 16: Bearer token (lower case, space)
     "BEARER ", // 17: Bearer token (upper case, space)
     "Bearer\t", // 18: Bearer token (title case, tab)
     "bearer\t", // 19: Bearer token (lower case, tab)
     "BEARER\t", // 20: Bearer token (upper case, tab)
  ]
}

///|
/// Construct a `Redactor` with all built-in credential detectors enabled.
pub fn Redactor::default() -> Redactor {
  Redactor::with_custom_words([])
}

///|
/// Construct a `Redactor` with all built-in credential detectors plus additional
/// user-defined sensitive literals redacted as `[REDACTED:CUSTOM]`.
pub fn Redactor::with_custom_words(words : Array[String]) -> Redactor {
  let patterns = builtin_prefixes()
  let builtin_count = patterns.length()
  for word in words {
    if !word.is_empty() {
      patterns.push(word)
    }
  }
  {
    ac: AhoCorasick::new(patterns),
    builtin_count,
    pem_header_re: compile_static_regexp(
      "^-----BEGIN (?:[A-Z0-9 -]{0,40} )?PRIVATE KEY(?: BLOCK)?-----[ \t]*",
    ),
    pem_end_re: compile_static_regexp(
      "^[ \t]*-----END (?:[A-Z0-9 -]{0,40} )?PRIVATE KEY(?: BLOCK)?-----[ \t]*$",
    ),
    anthropic_re: compile_static_regexp("^sk-ant-[A-Za-z0-9_-]{20,}"),
    openai_re: compile_static_regexp("^sk-[A-Za-z0-9_-]{20,}"),
    github_re: compile_static_regexp(
      "^(?:ghp_|gho_|ghu_|ghs_|ghr_|github_pat_)[A-Za-z0-9_]{20,}",
    ),
    aws_re: compile_static_regexp("^AKIA[0-9A-Z]{16}"),
    slack_re: compile_static_regexp("^xox[bpas]-[A-Za-z0-9-]{10,}"),
    google_re: compile_static_regexp("^AIza[0-9A-Za-z_-]{35}"),
    bearer_re: compile_static_regexp(
      "^Bearer[ \t]+[A-Za-z0-9._~+/=-]{20,}",
      flags="i",
    ),
  }
}

///|
fn is_ident_char(c : Char) -> Bool {
  c.is_ascii_alphabetic() || c.is_ascii_digit() || c == '_'
}

///|
fn is_token_char(c : Char) -> Bool {
  is_ident_char(c) || c == '-'
}

///|
fn has_valid_left_boundary(chars : Array[Char], pos : Int32) -> Bool {
  if pos <= 0 {
    true
  } else {
    !is_ident_char(chars[pos - 1])
  }
}

///|
fn is_pem_armor_header(chars : Array[Char], start : Int32, end : Int32) -> Bool {
  let mut i = start
  while i < end && (chars[i] == ' ' || chars[i] == '\t') {
    i += 1
  }
  if i >= end || !chars[i].is_ascii_alphabetic() {
    return false
  }
  let key_start = i
  while i < end &&
        (
          chars[i].is_ascii_alphabetic() ||
          chars[i].is_ascii_digit() ||
          chars[i] == '-'
        ) {
    i += 1
  }
  let key_len = i - key_start
  key_len >= 1 &&
  key_len <= 32 &&
  i + 1 < end &&
  chars[i] == ':' &&
  (chars[i + 1] == ' ' || chars[i + 1] == '\t')
}

///|
fn is_pem_body_line(
  chars : Array[Char],
  start : Int32,
  end : Int32,
  has_prior_body : Bool,
) -> Bool {
  let mut lo = start
  let mut hi = end
  while lo < hi && (chars[lo] == ' ' || chars[lo] == '\t') {
    lo += 1
  }
  while hi > lo && (chars[hi - 1] == ' ' || chars[hi - 1] == '\t') {
    hi -= 1
  }
  let len = hi - lo
  if len < 4 {
    return false
  }
  let mut has_upper = false
  let mut has_lower = false
  let mut has_digit = false
  let mut has_b64_sym = false
  for idx in lo..<hi {
    let c = chars[idx]
    if c.is_ascii_uppercase() {
      has_upper = true
    } else if c.is_ascii_lowercase() {
      has_lower = true
    } else if c.is_ascii_digit() {
      has_digit = true
    } else if c == '+' || c == '/' || c == '=' {
      has_b64_sym = true
    } else {
      return false
    }
  }
  has_prior_body ||
  len >= 12 ||
  has_b64_sym ||
  has_digit ||
  (has_upper && has_lower)
}

///|
fn is_blank_slice(chars : Array[Char], start : Int32, end : Int32) -> Bool {
  for idx in start..<end {
    if chars[idx] != ' ' && chars[idx] != '\t' {
      return false
    }
  }
  true
}

///|
/// Scan a full or truncated PEM/PGP private key block starting at `s_start` in
/// `shadow`. Requires a valid `-----BEGIN ... PRIVATE KEY[ BLOCK]-----` header
/// followed by a newline and at least 1 base64 body line, up to an optional
/// `-----END ... PRIVATE KEY[ BLOCK]-----` trailer.
fn Redactor::match_pem_block(
  self : Redactor,
  shadow : String,
  shadow_chars : Array[Char],
  u16_offsets : Array[Int32],
  s_start : Int32,
) -> Int32? {
  let tail = shadow.clamped_view(start=u16_offsets[s_start])
  let header_match = match self.pem_header_re.match_(tail) {
    Some(res) =>
      match res.get(0) {
        Some(v) => v
        None => return None
      }
    None => return None
  }
  let mut pos = s_start + header_match.char_length()
  let n = shadow_chars.length()

  // Must be followed by a line break before body lines.
  if pos < n && shadow_chars[pos] == '\r' {
    pos += 1
  }
  if pos >= n || shadow_chars[pos] != '\n' {
    return None
  }
  pos += 1

  let mut body_lines : Int32 = 0
  let mut pre_body_blanks : Int32 = 0
  let mut last_good_end : Int32 = pos

  while pos < n {
    let line_start = pos
    let mut line_end = pos
    while line_end < n &&
          shadow_chars[line_end] != '\n' &&
          shadow_chars[line_end] != '\r' {
      line_end += 1
    }
    let mut next_pos = line_end
    if next_pos < n && shadow_chars[next_pos] == '\r' {
      next_pos += 1
    }
    if next_pos < n && shadow_chars[next_pos] == '\n' {
      next_pos += 1
    }

    let line_view = shadow.clamped_view(
      start=u16_offsets[line_start],
      end=u16_offsets[line_end],
    )
    if self.pem_end_re.match_(line_view) is Some(_) {
      if body_lines >= 1 {
        return Some(line_end)
      }
      return None
    }

    if is_blank_slice(shadow_chars, line_start, line_end) {
      if body_lines >= 1 {
        // Blank line terminates a truncated PEM block before subsequent prose.
        break
      }
      pre_body_blanks += 1
      if pre_body_blanks > 2 {
        break
      }
      pos = next_pos
      continue
    }

    if body_lines == 0 &&
      is_pem_armor_header(shadow_chars, line_start, line_end) {
      pos = next_pos
      continue
    }

    if is_pem_body_line(shadow_chars, line_start, line_end, body_lines >= 1) {
      body_lines += 1
      last_good_end = line_end
      pos = next_pos
      continue
    }

    break
  }

  if body_lines >= 1 {
    Some(last_good_end)
  } else {
    None
  }
}

///|
fn match_anchored_len(re : @regexp.Regexp, tail : StringView) -> Int32? {
  match re.match_(tail) {
    Some(res) =>
      match res.get(0) {
        Some(v) => Some(v.char_length())
        None => None
      }
    None => None
  }
}

///|
fn build_utf16_offsets(chars : Array[Char]) -> Array[Int32] {
  let offsets : Array[Int32] = Array::Array(capacity=chars.length() + 1)
  let mut u16 : Int32 = 0
  offsets.push(0)
  for c in chars {
    u16 += c.utf16_len()
    offsets.push(u16)
  }
  offsets
}

///|
/// Strip ANSI/Bidi attacks, scan for secrets across the adversarial shadow
/// view, redact all matches in-place in the cleaned text, and return a
/// type-enforced `Sanitized` result with finding metadata.
pub fn Redactor::redact(self : Redactor, text : String) -> RedactionResult {
  let cleaned = strip_ansi_and_bidi(text)
  let cleaned_chars = cleaned.to_array()
  let shadow_view = build_shadow_view(cleaned)
  let shadow = shadow_view.shadow
  let shadow_chars = shadow.to_array()

  if shadow_chars.is_empty() {
    return { sanitized: { value: cleaned, }, redacted_count: 0, findings: [], }
  }

  let u16_offsets = build_utf16_offsets(shadow_chars)
  let ac_matches = self.ac.find_all_chars(shadow_chars)
  let candidates : Array[CandidateSpan] = []

  for m in ac_matches {
    let s_start = m.start
    if m.pattern_index >= self.builtin_count {
      // Custom sensitive word matched directly in shadow view.
      let s_end = m.end
      if s_end > s_start {
        candidates.push({
          orig_start: shadow_view.orig_starts[s_start],
          orig_end: shadow_view.orig_ends[s_end - 1],
          kind: "CUSTOM",
          replacement: "[REDACTED:CUSTOM]",
          priority: 8,
        })
      }
      continue
    }

    let tail = shadow.clamped_view(start=u16_offsets[s_start])
    match m.pattern_index {
      0 =>
        // PEM / PGP private key block (full or partial)
        match self.match_pem_block(shadow, shadow_chars, u16_offsets, s_start) {
          Some(s_end) if s_end > s_start =>
            candidates.push({
              orig_start: shadow_view.orig_starts[s_start],
              orig_end: shadow_view.orig_ends[s_end - 1],
              kind: "PRIVATE_KEY",
              replacement: "[REDACTED:PRIVATE_KEY]",
              priority: 0,
            })
          _ => ()
        }
      1 =>
        // Anthropic API key (sk-ant-...)
        if has_valid_left_boundary(shadow_chars, s_start) {
          match match_anchored_len(self.anthropic_re, tail) {
            Some(len) if len > 0 => {
              let s_end = s_start + len
              candidates.push({
                orig_start: shadow_view.orig_starts[s_start],
                orig_end: shadow_view.orig_ends[s_end - 1],
                kind: "ANTHROPIC_KEY",
                replacement: "[REDACTED:ANTHROPIC_KEY]",
                priority: 1,
              })
            }
            _ => ()
          }
        }
      2 =>
        // OpenAI API key (sk-proj-... / sk-...)
        if has_valid_left_boundary(shadow_chars, s_start) {
          match match_anchored_len(self.openai_re, tail) {
            Some(len) if len > 0 => {
              let s_end = s_start + len
              candidates.push({
                orig_start: shadow_view.orig_starts[s_start],
                orig_end: shadow_view.orig_ends[s_end - 1],
                kind: "OPENAI_KEY",
                replacement: "[REDACTED:OPENAI_KEY]",
                priority: 2,
              })
            }
            _ => ()
          }
        }
      3 | 4 | 5 | 6 | 7 | 8 =>
        // GitHub tokens (ghp_, gho_, ghu_, ghs_, ghr_, github_pat_)
        if has_valid_left_boundary(shadow_chars, s_start) {
          match match_anchored_len(self.github_re, tail) {
            Some(len) if len > 0 => {
              let s_end = s_start + len
              candidates.push({
                orig_start: shadow_view.orig_starts[s_start],
                orig_end: shadow_view.orig_ends[s_end - 1],
                kind: "GITHUB_TOKEN",
                replacement: "[REDACTED:GITHUB_TOKEN]",
                priority: 3,
              })
            }
            _ => ()
          }
        }
      9 =>
        // AWS access key ID (AKIA[0-9A-Z]{16})
        if has_valid_left_boundary(shadow_chars, s_start) {
          match match_anchored_len(self.aws_re, tail) {
            Some(len) if len > 0 => {
              let s_end = s_start + len
              let right_ok = s_end >= shadow_chars.length() ||
                !is_ident_char(shadow_chars[s_end])
              if right_ok {
                candidates.push({
                  orig_start: shadow_view.orig_starts[s_start],
                  orig_end: shadow_view.orig_ends[s_end - 1],
                  kind: "AWS_KEY",
                  replacement: "[REDACTED:AWS_KEY]",
                  priority: 4,
                })
              }
            }
            _ => ()
          }
        }
      10 | 11 | 12 | 13 =>
        // Slack tokens (xoxb-, xoxp-, xoxa-, xoxs-)
        if has_valid_left_boundary(shadow_chars, s_start) {
          match match_anchored_len(self.slack_re, tail) {
            Some(len) if len > 0 => {
              let s_end = s_start + len
              candidates.push({
                orig_start: shadow_view.orig_starts[s_start],
                orig_end: shadow_view.orig_ends[s_end - 1],
                kind: "SLACK_TOKEN",
                replacement: "[REDACTED:SLACK_TOKEN]",
                priority: 5,
              })
            }
            _ => ()
          }
        }
      14 =>
        // Google API key (AIza[0-9A-Za-z_-]{35})
        if has_valid_left_boundary(shadow_chars, s_start) {
          match match_anchored_len(self.google_re, tail) {
            Some(len) if len > 0 => {
              let s_end = s_start + len
              let right_ok = s_end >= shadow_chars.length() ||
                !is_token_char(shadow_chars[s_end])
              if right_ok {
                candidates.push({
                  orig_start: shadow_view.orig_starts[s_start],
                  orig_end: shadow_view.orig_ends[s_end - 1],
                  kind: "GOOGLE_API_KEY",
                  replacement: "[REDACTED:GOOGLE_API_KEY]",
                  priority: 6,
                })
              }
            }
            _ => ()
          }
        }
      15 | 16 | 17 | 18 | 19 | 20 =>
        // Bearer token (Bearer <token >= 20 chars>)
        if has_valid_left_boundary(shadow_chars, s_start) {
          match match_anchored_len(self.bearer_re, tail) {
            Some(len) if len > 0 => {
              let s_end = s_start + len
              candidates.push({
                orig_start: shadow_view.orig_starts[s_start],
                orig_end: shadow_view.orig_ends[s_end - 1],
                kind: "BEARER_TOKEN",
                replacement: "Bearer [REDACTED:BEARER_TOKEN]",
                priority: 7,
              })
            }
            _ => ()
          }
        }
      _ => ()
    }
  }

  if candidates.is_empty() {
    return { sanitized: { value: cleaned, }, redacted_count: 0, findings: [], }
  }

  // Sort by earliest start, then longest span, then highest rule priority.
  candidates.sort_by((a, b) => {
    if a.orig_start != b.orig_start {
      a.orig_start.compare(b.orig_start)
    } else {
      let len_a = a.orig_end - a.orig_start
      let len_b = b.orig_end - b.orig_start
      if len_a != len_b {
        len_b.compare(len_a)
      } else {
        a.priority.compare(b.priority)
      }
    }
  })

  // Greedily select non-overlapping spans.
  let selected : Array[CandidateSpan] = []
  let mut cursor : Int32 = 0
  for cand in candidates {
    if cand.orig_start >= cursor && cand.orig_end > cand.orig_start {
      selected.push(cand)
      cursor = cand.orig_end
    }
  }

  // Apply replacements onto the cleaned character array so benign text stays intact.
  let sb = StringBuilder::StringBuilder(capacity=cleaned.length())
  let findings : Array[RedactionFinding] = Array::Array(
    capacity=selected.length(),
  )
  let mut pos : Int32 = 0
  for cand in selected {
    for i in pos..<cand.orig_start {
      sb.write_char(cleaned_chars[i])
    }
    sb.write_string(cand.replacement)
    findings.push({
      kind: cand.kind,
      start: cand.orig_start,
      end: cand.orig_end,
    })
    pos = cand.orig_end
  }
  for i in pos..<cleaned_chars.length() {
    sb.write_char(cleaned_chars[i])
  }

  {
    sanitized: { value: sb.to_string(), },
    redacted_count: findings.length(),
    findings,
  }
}

///|
fn is_emphasis_marker(c : Char) -> Bool {
  c == '*' || c == '_' || c == '`'
}

///|
fn is_spoofed_origin_line(line : StringView) -> Bool {
  let chars = line.to_array()
  let n = chars.length()
  let mut i : Int32 = 0

  // Skip leading whitespace, default-ignorable chars, and Markdown emphasis/code markers.
  while i < n {
    let c = chars[i]
    if c.is_whitespace() || is_default_ignorable(c) || is_emphasis_marker(c) {
      i += 1
    } else {
      break
    }
  }

  // Match case-insensitive "origin", ignoring embedded default-ignorable chars.
  let target : Array[Char] = ['o', 'r', 'i', 'g', 'i', 'n']
  let mut t : Int32 = 0
  while t < target.length() {
    while i < n && is_default_ignorable(chars[i]) {
      i += 1
    }
    if i >= n || chars[i].to_ascii_lowercase() != target[t] {
      return false
    }
    i += 1
    t += 1
  }

  // Skip optional closing emphasis/code markers and horizontal whitespace before ':'.
  while i < n {
    let c = chars[i]
    if is_emphasis_marker(c) || c == ' ' || c == '\t' || is_default_ignorable(c) {
      i += 1
    } else {
      break
    }
  }

  i < n && chars[i] == ':'
}

///|
/// Prefix any line whose trimmed/unbolded text starts with `origin:`
/// (case-insensitive, including `**Origin:**`, `_Origin:_`, `Origin:`) with
/// `| ` to defend against prompt-injection metadata spoofing.
pub fn neutralize_origin_lines(text : String) -> String {
  if text.is_empty() {
    return text
  }
  let sb = StringBuilder::StringBuilder(capacity=text.length())
  let mut first = true
  for line in text.split("\n") {
    if !first {
      sb.write_char('\n')
    }
    first = false
    if is_spoofed_origin_line(line) {
      sb.write_string("| ")
    }
    sb.write_view(line)
  }
  sb.to_string()
}
