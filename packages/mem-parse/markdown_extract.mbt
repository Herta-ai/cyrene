///|
/// A Markdown heading extracted with exact 1-based line bounds and section SHA-256.
#derive(Eq, Debug)
pub(all) struct HeadingNode {
  level : Int32
  text : String
  line : Int32
  end_line : Int32
  section_sha256 : String
}

///|
/// Deterministic structural summary of a Markdown or source-code document.
#derive(Eq, Debug)
pub(all) struct ExtractedDoc {
  title : String
  l0_abstract : String
  l1_overview : String
  headings : Array[HeadingNode]
  wikilinks : Array[String]
  code_symbols : Array[String]
  keep_tokens : Array[String]
}

///|
/// Computes the lowercase hex SHA-256 digest of a UTF-8 string.
pub fn sha256_text(text : String) -> String {
  let bytes = @utf8.encode(text)
  @crypto.sha256_hex(bytes[:])
}

///|
fn chars_slice_to_string(
  chars : Array[Char],
  start : Int32,
  end : Int32,
) -> String {
  if start >= end {
    return ""
  }
  let sb = StringBuilder()
  for i in start..<end {
    sb.write_char(chars[i])
  }
  sb.to_string()
}

///|
fn strip_leading_bom(content : String) -> String {
  let chars = content.to_array()
  if !chars.is_empty() && chars[0] == '\u{FEFF}' {
    chars_slice_to_string(chars, 1, chars.length())
  } else {
    content
  }
}

///|
/// Splits text into lines after stripping a leading UTF-8 BOM, normalizing
/// CRLF (`\r\n`) and standalone CR (`\r`) so index `i` always corresponds to
/// 1-based line `i + 1`.
fn split_lines_normalized(content : String) -> Array[String] {
  let clean = strip_leading_bom(content)
  if clean.is_empty() {
    return []
  }
  let chars = clean.to_array()
  let n = chars.length()
  let lines : Array[String] = []
  let mut line_start = 0
  let mut i = 0
  while i < n {
    let c = chars[i]
    if c == '\r' {
      lines.push(chars_slice_to_string(chars, line_start, i))
      if i + 1 < n && chars[i + 1] == '\n' {
        i += 2
      } else {
        i += 1
      }
      line_start = i
    } else if c == '\n' {
      lines.push(chars_slice_to_string(chars, line_start, i))
      i += 1
      line_start = i
    } else {
      i += 1
    }
  }
  if line_start < n {
    lines.push(chars_slice_to_string(chars, line_start, n))
  }
  lines
}

///|
fn is_ascii_ws(c : Char) -> Bool {
  c == ' ' || c == '\t' || c == '\r' || c == '\n'
}

///|
fn trim_ascii_ws(s : String) -> String {
  let chars = s.to_array()
  let n = chars.length()
  let mut start = 0
  while start < n && is_ascii_ws(chars[start]) {
    start += 1
  }
  let mut end = n
  while end > start && is_ascii_ws(chars[end - 1]) {
    end -= 1
  }
  chars_slice_to_string(chars, start, end)
}

///|
fn trim_right_ascii_ws(s : String) -> String {
  let chars = s.to_array()
  let mut end = chars.length()
  while end > 0 && is_ascii_ws(chars[end - 1]) {
    end -= 1
  }
  chars_slice_to_string(chars, 0, end)
}

///|
fn is_blank_line(line : String) -> Bool {
  for c in line {
    if !is_ascii_ws(c) {
      return false
    }
  }
  true
}

///|
fn ascii_to_lower(s : String) -> String {
  let sb = StringBuilder()
  for c in s {
    if c.is_ascii_uppercase() {
      sb.write_char(c.to_ascii_lowercase())
    } else {
      sb.write_char(c)
    }
  }
  sb.to_string()
}

///|
fn collapse_ws(s : String) -> String {
  let sb = StringBuilder()
  let mut prev_ws = true
  for c in s {
    if is_ascii_ws(c) {
      if !prev_ws {
        sb.write_char(' ')
        prev_ws = true
      }
    } else {
      sb.write_char(c)
      prev_ws = false
    }
  }
  trim_right_ascii_ws(sb.to_string())
}

///|
fn truncate_chars(s : String, max_chars : Int32) -> String {
  if max_chars <= 0 {
    return ""
  }
  let chars = s.to_array()
  if chars.length() <= max_chars {
    return s
  }
  if max_chars <= 3 {
    return chars_slice_to_string(chars, 0, max_chars)
  }
  let mut cut = max_chars - 3
  // Prefer breaking cleanly on a space near the boundary for prose
  let min_word_cut = if cut > 24 { cut - 24 } else { 0 }
  let mut best_space = -1
  let mut k = cut
  while k > min_word_cut {
    if chars[k] == ' ' {
      best_space = k
      break
    }
    k -= 1
  }
  if best_space > 0 {
    cut = best_space
  }
  chars_slice_to_string(chars, 0, cut) + "..."
}

///|
/// Detects leading YAML frontmatter (`---` ... `---` / `...`) starting on line 1.
/// Returns the 0-based line index where the Markdown body begins (`0` if absent).
fn detect_frontmatter_end(lines : Array[String]) -> Int32 {
  let n = lines.length()
  if n < 2 {
    return 0
  }
  if trim_right_ascii_ws(lines[0]) != "---" {
    return 0
  }
  let mut total_chars = 3
  for i in 1..<n {
    let trimmed = trim_right_ascii_ws(lines[i])
    if trimmed == "---" || trimmed == "..." {
      return i + 1
    }
    total_chars += lines[i].char_length() + 1
    if total_chars > 65536 {
      return 0
    }
  }
  0
}

///|
/// Extracts a simple top-level scalar field (e.g. `summary` or `title`) from
/// YAML frontmatter lines `1..<(body_start - 1)`.
fn extract_frontmatter_field(
  lines : Array[String],
  body_start : Int32,
  field : String,
) -> String {
  if body_start < 3 {
    return ""
  }
  let prefix = field + ":"
  for i in 1..<(body_start - 1) {
    let line = lines[i]
    if line.has_prefix(prefix) {
      let chars = line.to_array()
      let raw_val = trim_ascii_ws(
        chars_slice_to_string(chars, prefix.char_length(), chars.length()),
      )
      let vchars = raw_val.to_array()
      let vn = vchars.length()
      if vn >= 2 &&
        (
          (vchars[0] == '"' && vchars[vn - 1] == '"') ||
          (vchars[0] == '\'' && vchars[vn - 1] == '\'')
        ) {
        return trim_ascii_ws(chars_slice_to_string(vchars, 1, vn - 1))
      }
      return raw_val
    }
  }
  ""
}

///|
/// Parses a CommonMark fenced code block opening line (0..3 spaces + >=3 `` ` `` or `~`).
fn parse_fence_open(line : String) -> (Char, Int32)? {
  let chars = line.to_array()
  let n = chars.length()
  let mut i = 0
  while i < n && i < 3 && chars[i] == ' ' {
    i += 1
  }
  if i >= n {
    return None
  }
  let fc = chars[i]
  if fc != '`' && fc != '~' {
    return None
  }
  let mut count = 0
  while i < n && chars[i] == fc {
    count += 1
    i += 1
  }
  if count < 3 {
    return None
  }
  // Per CommonMark, backtick fence info strings cannot contain backticks
  if fc == '`' {
    for k in i..<n {
      if chars[k] == '`' {
        return None
      }
    }
  }
  Some((fc, count))
}

///|
fn is_fence_close(line : String, fence_char : Char, fence_len : Int32) -> Bool {
  let chars = line.to_array()
  let n = chars.length()
  let mut i = 0
  while i < n && i < 3 && chars[i] == ' ' {
    i += 1
  }
  let mut count = 0
  while i < n && chars[i] == fence_char {
    count += 1
    i += 1
  }
  if count < fence_len {
    return false
  }
  while i < n {
    if chars[i] != ' ' && chars[i] != '\t' {
      return false
    }
    i += 1
  }
  true
}

///|
/// Parses a CommonMark ATX heading (`#`..`######` with 0..3 leading spaces).
fn parse_atx_heading(line : String) -> (Int32, String)? {
  let chars = line.to_array()
  let n = chars.length()
  let mut i = 0
  while i < n && i < 3 && chars[i] == ' ' {
    i += 1
  }
  let mut level = 0
  while i < n && chars[i] == '#' && level < 7 {
    level += 1
    i += 1
  }
  if level < 1 || level > 6 {
    return None
  }
  if i < n && chars[i] != ' ' && chars[i] != '\t' {
    return None
  }
  while i < n && (chars[i] == ' ' || chars[i] == '\t') {
    i += 1
  }
  let mut end = n
  while end > i && (chars[end - 1] == ' ' || chars[end - 1] == '\t') {
    end -= 1
  }
  // Optional closing '#' sequence preceded by whitespace
  let mut hash_end = end
  while hash_end > i && chars[hash_end - 1] == '#' {
    hash_end -= 1
  }
  if hash_end < end &&
    (hash_end == i || chars[hash_end - 1] == ' ' || chars[hash_end - 1] == '\t') {
    end = hash_end
    while end > i && (chars[end - 1] == ' ' || chars[end - 1] == '\t') {
      end -= 1
    }
  }
  let text = chars_slice_to_string(chars, i, end)
  Some((level, text))
}

///|
fn is_horizontal_rule(line : String) -> Bool {
  let chars = line.to_array()
  let n = chars.length()
  let mut i = 0
  while i < n && i < 3 && chars[i] == ' ' {
    i += 1
  }
  if i >= n {
    return false
  }
  let marker = chars[i]
  if marker != '-' && marker != '*' && marker != '_' {
    return false
  }
  let mut count = 0
  while i < n {
    let c = chars[i]
    if c == marker {
      count += 1
    } else if c != ' ' && c != '\t' {
      return false
    }
    i += 1
  }
  count >= 3
}

///|
fn is_list_item_line(line : String) -> Bool {
  let chars = line.to_array()
  let n = chars.length()
  let mut i = 0
  while i < n && i < 3 && chars[i] == ' ' {
    i += 1
  }
  if i >= n {
    return false
  }
  let c = chars[i]
  if (c == '-' || c == '*' || c == '+') &&
    i + 1 < n &&
    (chars[i + 1] == ' ' || chars[i + 1] == '\t') {
    return true
  }
  let digit_start = i
  while i < n && chars[i].is_ascii_digit() && i - digit_start < 9 {
    i += 1
  }
  if i > digit_start &&
    i + 1 < n &&
    (chars[i] == '.' || chars[i] == ')') &&
    (chars[i + 1] == ' ' || chars[i + 1] == '\t') {
    return true
  }
  false
}

///|
fn is_indented_code_candidate(line : String) -> Bool {
  let chars = line.to_array()
  let n = chars.length()
  if n == 0 {
    return false
  }
  if chars[0] == '\t' {
    return !is_blank_line(line)
  }
  if n >= 4 &&
    chars[0] == ' ' &&
    chars[1] == ' ' &&
    chars[2] == ' ' &&
    chars[3] == ' ' {
    return !is_blank_line(line)
  }
  false
}

///|
fn match_literal_at(
  chars : Array[Char],
  pos : Int32,
  lit : Array[Char],
) -> Bool {
  let ln = lit.length()
  if pos + ln > chars.length() {
    return false
  }
  for k in 0..<ln {
    if chars[pos + k] != lit[k] {
      return false
    }
  }
  true
}

///|
/// Masks fenced code blocks, indented code blocks, inline code spans, and HTML
/// comments (single-line and multi-line) across body lines.
/// Returns `(is_code_or_comment_line, shielded_prose_lines)`.
fn mask_markdown_lines(
  lines : Array[String],
  body_start : Int32,
) -> (Array[Bool], Array[String]) {
  let n = lines.length()
  let masked : Array[Bool] = Array::make(n, false)
  let shielded : Array[String] = Array::make(n, "")

  for i in 0..<body_start {
    masked[i] = true
    shielded[i] = ""
  }

  let open_comment = ['<', '!', '-', '-']
  let close_comment = ['-', '-', '>']

  let mut in_fence = false
  let mut fence_char = '`'
  let mut fence_len = 0
  let mut in_html_comment = false
  let mut prev_blank_or_indented = true

  for i in body_start..<n {
    let line = lines[i]
    if in_fence {
      masked[i] = true
      shielded[i] = ""
      if is_fence_close(line, fence_char, fence_len) {
        in_fence = false
        prev_blank_or_indented = true
      }
      continue
    }

    if !in_html_comment {
      match parse_fence_open(line) {
        Some((fc, fl)) => {
          in_fence = true
          fence_char = fc
          fence_len = fl
          masked[i] = true
          shielded[i] = ""
          continue
        }
        None => ()
      }

      if is_blank_line(line) {
        masked[i] = false
        shielded[i] = ""
        prev_blank_or_indented = true
        continue
      }

      if prev_blank_or_indented && is_indented_code_candidate(line) {
        masked[i] = true
        shielded[i] = ""
        prev_blank_or_indented = true
        continue
      }
      prev_blank_or_indented = false
    }

    let chars = line.to_array()
    let cn = chars.length()
    let sb = StringBuilder()
    let mut has_visible_prose = false
    let mut j = 0

    while j < cn {
      if in_html_comment {
        if match_literal_at(chars, j, close_comment) {
          sb.write_string("   ")
          j += 3
          in_html_comment = false
        } else {
          sb.write_char(' ')
          j += 1
        }
      } else if match_literal_at(chars, j, open_comment) {
        in_html_comment = true
        sb.write_string("    ")
        j += 4
      } else if chars[j] == '`' {
        let tick_start = j
        while j < cn && chars[j] == '`' {
          j += 1
        }
        let tick_len = j - tick_start
        // Search for matching exact backtick closing run on the same line
        let mut scan = j
        let mut found_close = -1
        while scan < cn {
          if chars[scan] == '`' {
            let cs = scan
            while scan < cn && chars[scan] == '`' {
              scan += 1
            }
            if scan - cs == tick_len {
              found_close = scan
              break
            }
          } else {
            scan += 1
          }
        }
        if found_close >= 0 {
          for _k in tick_start..<found_close {
            sb.write_char(' ')
          }
          j = found_close
          has_visible_prose = true
        } else {
          for k in tick_start..<j {
            sb.write_char(chars[k])
          }
          has_visible_prose = true
        }
      } else {
        let ch = chars[j]
        sb.write_char(ch)
        if !is_ascii_ws(ch) {
          has_visible_prose = true
        }
        j += 1
      }
    }

    shielded[i] = sb.to_string()
    masked[i] = !has_visible_prose
  }

  (masked, shielded)
}

///|
fn push_unique(
  arr : Array[String],
  seen : Map[String, Bool],
  item : String,
  limit : Int32,
) -> Unit {
  if item.is_empty() || arr.length() >= limit {
    return
  }
  match seen.get(item) {
    Some(_) => ()
    None => {
      seen.set(item, true)
      arr.push(item)
    }
  }
}

///|
fn extract_wikilinks_from_line(
  shielded_line : String,
  out : Array[String],
  seen : Map[String, Bool],
) -> Unit {
  let chars = shielded_line.to_array()
  let n = chars.length()
  let mut i = 0
  while i + 1 < n {
    if chars[i] == '[' && chars[i + 1] == '[' {
      let start = i + 2
      let mut j = start
      let mut found_end = -1
      while j + 1 < n {
        if chars[j] == ']' && chars[j + 1] == ']' {
          found_end = j
          break
        }
        if chars[j] == '[' && chars[j + 1] == '[' {
          break
        }
        j += 1
      }
      if found_end > start {
        // Support [[Target|Alias]] by taking the target before '|'
        let mut pipe_pos = found_end
        for k in start..<found_end {
          if chars[k] == '|' {
            pipe_pos = k
            break
          }
        }
        let target = trim_ascii_ws(
          chars_slice_to_string(chars, start, pipe_pos),
        )
        push_unique(out, seen, target, 256)
        i = found_end + 2
      } else {
        i += 2
      }
    } else {
      i += 1
    }
  }
}

///|
/// Extracts unique `[[Wikilink]]` / `[[Target|Alias]]` targets from Markdown
/// after blanking out fenced code blocks, indented code blocks, inline code
/// spans, and HTML comments.
pub fn extract_wikilinks(content : String) -> Array[String] {
  let lines = split_lines_normalized(content)
  let body_start = detect_frontmatter_end(lines)
  let (_masked, shielded) = mask_markdown_lines(lines, body_start)
  let out : Array[String] = []
  let seen : Map[String, Bool] = Map([])
  for i in body_start..<lines.length() {
    extract_wikilinks_from_line(shielded[i], out, seen)
  }
  out
}

///|
fn is_keep_token_char(c : Char) -> Bool {
  c.is_ascii_alphabetic() ||
  c.is_ascii_digit() ||
  c == '_' ||
  c == '-' ||
  c == '/' ||
  c == '.' ||
  c == ':' ||
  c == '~'
}

///|
fn is_error_or_ticket_code(tok : String) -> Bool {
  let chars = tok.to_array()
  let n = chars.length()
  if n < 4 || n > 48 {
    return false
  }
  let mut has_upper = false
  let mut has_digit = false
  let mut has_sep = false
  let mut has_lower = false
  for c in chars {
    if c.is_ascii_uppercase() {
      has_upper = true
    } else if c.is_ascii_digit() {
      has_digit = true
    } else if c == '-' || c == '_' {
      has_sep = true
    } else if c.is_ascii_lowercase() {
      has_lower = true
    } else {
      return false
    }
  }
  if has_lower {
    return false
  }
  // E.g. PIO-1384, ERR_TIMEOUT, ROOT_MISSING, SQLITE_BUSY
  has_upper && has_sep && (has_digit || n >= 6)
}

///|
fn is_file_path_token(tok : String) -> Bool {
  let chars = tok.to_array()
  let n = chars.length()
  if n < 4 || n > 120 {
    return false
  }
  if tok.has_prefix("http://") || tok.has_prefix("https://") {
    return false
  }
  let mut slash_count = 0
  let mut has_dot = false
  let mut has_alpha = false
  for c in chars {
    if c == '/' {
      slash_count += 1
    } else if c == '.' {
      has_dot = true
    } else if c.is_ascii_alphabetic() {
      has_alpha = true
    }
  }
  has_alpha && slash_count >= 1 && (has_dot || slash_count >= 2)
}

///|
fn is_camel_or_snake_ident(tok : String) -> Bool {
  let chars = tok.to_array()
  let n = chars.length()
  if n < 4 || n > 64 {
    return false
  }
  if !chars[0].is_ascii_alphabetic() && chars[0] != '_' {
    return false
  }
  let mut has_upper = false
  let mut has_lower = false
  let mut has_underscore = false
  for c in chars {
    if c.is_ascii_uppercase() {
      has_upper = true
    } else if c.is_ascii_lowercase() {
      has_lower = true
    } else if c == '_' {
      has_underscore = true
    } else if !c.is_ascii_digit() {
      return false
    }
  }
  (has_upper && has_lower && chars[0].is_ascii_uppercase()) ||
  (has_underscore && has_lower)
}

///|
fn strip_edge_punctuation(tok : String) -> String {
  let chars = tok.to_array()
  let n = chars.length()
  let mut start = 0
  while start < n &&
        (chars[start] == '.' || chars[start] == ':' || chars[start] == '-') {
    start += 1
  }
  let mut end = n
  while end > start &&
        (
          chars[end - 1] == '.' ||
          chars[end - 1] == ':' ||
          chars[end - 1] == '-' ||
          chars[end - 1] == '/'
        ) {
    end -= 1
  }
  chars_slice_to_string(chars, start, end)
}

///|
fn extract_keep_tokens_from_lines(
  lines : Array[String],
  body_start : Int32,
  limit : Int32,
) -> Array[String] {
  let out : Array[String] = []
  let seen : Map[String, Bool] = Map([])
  for i in body_start..<lines.length() {
    if out.length() >= limit {
      break
    }
    let chars = lines[i].to_array()
    let n = chars.length()
    let mut j = 0
    while j < n && out.length() < limit {
      if is_keep_token_char(chars[j]) {
        let start = j
        while j < n && is_keep_token_char(chars[j]) {
          j += 1
        }
        let raw = strip_edge_punctuation(chars_slice_to_string(chars, start, j))
        if !raw.is_empty() &&
          (
            is_file_path_token(raw) ||
            is_error_or_ticket_code(raw) ||
            is_camel_or_snake_ident(raw)
          ) {
          push_unique(out, seen, raw, limit)
        }
      } else {
        j += 1
      }
    }
  }
  out
}

///|
fn extract_inline_code_symbols(
  line : String,
  out : Array[String],
  seen : Map[String, Bool],
  limit : Int32,
) -> Unit {
  let chars = line.to_array()
  let n = chars.length()
  let mut j = 0
  while j < n && out.length() < limit {
    if chars[j] == '`' {
      let tick_start = j
      while j < n && chars[j] == '`' {
        j += 1
      }
      let tick_len = j - tick_start
      let span_start = j
      let mut scan = j
      let mut found_end = -1
      while scan < n {
        if chars[scan] == '`' {
          let cs = scan
          while scan < n && chars[scan] == '`' {
            scan += 1
          }
          if scan - cs == tick_len {
            found_end = cs
            j = scan
            break
          }
        } else {
          scan += 1
        }
      }
      if found_end > span_start {
        let candidate = trim_ascii_ws(
          chars_slice_to_string(chars, span_start, found_end),
        )
        let cc = candidate.to_array()
        let cn = cc.length()
        if cn >= 2 && cn <= 64 && (cc[0].is_ascii_alphabetic() || cc[0] == '_') {
          let mut valid = true
          for ch in cc {
            if !ch.is_ascii_alphabetic() &&
              !ch.is_ascii_digit() &&
              ch != '_' &&
              ch != ':' {
              valid = false
              break
            }
          }
          if valid {
            push_unique(out, seen, candidate, limit)
          }
        }
      } else {
        break
      }
    } else {
      j += 1
    }
  }
}

///|
fn strip_prefix_if_present(s : String, prefix : String) -> (Bool, String) {
  if s.has_prefix(prefix) {
    let chars = s.to_array()
    (true, chars_slice_to_string(chars, prefix.char_length(), chars.length()))
  } else {
    (false, s)
  }
}

///|
/// Extracts a declaration symbol name from a MoonBit / Python / JS / TS / Rust / Go
/// signature line (returns `None` for comments and non-declaration lines).
fn extract_code_decl_symbol(line : String) -> String? {
  let chars = line.to_array()
  let n = chars.length()
  let mut indent = 0
  while indent < n && chars[indent] == ' ' {
    indent += 1
  }
  if indent > 4 || indent >= n {
    return None
  }
  let trimmed = trim_ascii_ws(line)
  if trimmed.is_empty() ||
    trimmed.has_prefix("//") ||
    trimmed.has_prefix("#") ||
    trimmed.has_prefix("/*") ||
    trimmed.has_prefix("*") {
    return None
  }

  let mut rest = trimmed
  let mut had_export = false

  let (has_pub_all, r1) = strip_prefix_if_present(rest, "pub(all) ")
  if has_pub_all {
    rest = trim_ascii_ws(r1)
  } else {
    let (has_pub_open, r2) = strip_prefix_if_present(rest, "pub(open) ")
    if has_pub_open {
      rest = trim_ascii_ws(r2)
    } else {
      let (has_pub, r3) = strip_prefix_if_present(rest, "pub ")
      if has_pub {
        rest = trim_ascii_ws(r3)
      }
    }
  }

  let (has_exp_def, r4) = strip_prefix_if_present(rest, "export default ")
  if has_exp_def {
    had_export = true
    rest = trim_ascii_ws(r4)
  } else {
    let (has_exp, r5) = strip_prefix_if_present(rest, "export ")
    if has_exp {
      had_export = true
      rest = trim_ascii_ws(r5)
    }
  }

  let (has_async, r6) = strip_prefix_if_present(rest, "async ")
  if has_async {
    rest = trim_ascii_ws(r6)
  }

  let keywords = [
    "fn ", "struct ", "enum ", "trait ", "type ", "suberror ", "def ", "class ",
    "function ", "interface ", "func ",
  ]
  let mut after_kw : String? = None
  for kw in keywords {
    let (matched, rem) = strip_prefix_if_present(rest, kw)
    if matched {
      after_kw = Some(trim_ascii_ws(rem))
      break
    }
  }
  if after_kw is None && had_export {
    let (matched_const, rem_const) = strip_prefix_if_present(rest, "const ")
    if matched_const {
      after_kw = Some(trim_ascii_ws(rem_const))
    }
  }

  match after_kw {
    None => None
    Some(sig_rest) => {
      let rchars = sig_rest.to_array()
      let rn = rchars.length()
      if rn == 0 {
        return None
      }
      let sb = StringBuilder()
      let mut i = 0
      while i < rn {
        let c = rchars[i]
        if c.is_ascii_alphabetic() || c.is_ascii_digit() || c == '_' {
          sb.write_char(c)
          i += 1
        } else if c == ':' && i + 1 < rn && rchars[i + 1] == ':' {
          sb.write_string("::")
          i += 2
        } else {
          break
        }
      }
      let sym = sb.to_string()
      if sym.is_empty() {
        None
      } else {
        Some(sym)
      }
    }
  }
}

///|
fn first_sentence(text : String, max_chars : Int32) -> String {
  let clean = collapse_ws(text)
  if clean.is_empty() {
    return ""
  }
  let chars = clean.to_array()
  let n = chars.length()
  let mut end = n
  for i in 0..<n {
    let c = chars[i]
    if c == '。' || c == '！' || c == '？' {
      end = i + 1
      break
    }
    if (c == '.' || c == '!' || c == '?') && (i + 1 >= n || chars[i + 1] == ' ') {
      // Avoid breaking on short numeric/version dots like "1.0"
      if !(c == '.' &&
        i > 0 &&
        chars[i - 1].is_ascii_digit() &&
        i + 1 < n &&
        chars[i + 1].is_ascii_digit()) {
        end = i + 1
        break
      }
    }
  }
  truncate_chars(chars_slice_to_string(chars, 0, end), max_chars)
}

///|
fn extract_first_prose_paragraph(
  lines : Array[String],
  masked : Array[Bool],
  start_idx : Int32,
  end_idx : Int32,
) -> String {
  let sb = StringBuilder()
  let mut started = false
  for i in start_idx..<end_idx {
    if masked[i] {
      if started {
        break
      }
      continue
    }
    let line = lines[i]
    if is_blank_line(line) {
      if started {
        break
      }
      continue
    }
    if parse_atx_heading(line) is Some(_) || is_horizontal_rule(line) {
      if started {
        break
      }
      continue
    }
    let trimmed = trim_ascii_ws(line)
    if trimmed.is_empty() {
      if started {
        break
      }
      continue
    }
    if started {
      sb.write_char(' ')
    }
    sb.write_string(trimmed)
    started = true
  }
  collapse_ws(sb.to_string())
}

///|
fn join_lines_range(
  lines : Array[String],
  start : Int32,
  end : Int32,
) -> String {
  let sb = StringBuilder()
  for i in start..<end {
    if i > start {
      sb.write_char('\n')
    }
    sb.write_string(lines[i])
  }
  sb.to_string()
}

///|
/// Extracts headings (with 1-based line ranges and section SHA-256), wikilinks,
/// code symbols, keep-tokens, and deterministic L0 (`<= 256` chars) and L1
/// (`<= 3000` chars) summaries from a Markdown document.
/// Strips leading UTF-8 BOM, skips leading YAML frontmatter while keeping exact
/// 1-based line numbers, and blanks out fenced/indented code blocks, inline code
/// spans, and HTML comments before extracting headings and wikilinks.
pub fn extract_markdown_doc(
  content : String,
  frontmatter_summary~ : String = "",
  fallback_title~ : String = "",
) -> ExtractedDoc {
  let lines = split_lines_normalized(content)
  let total_lines = lines.length()
  let body_start = detect_frontmatter_end(lines)
  let fm_summary = if !trim_ascii_ws(frontmatter_summary).is_empty() {
    trim_ascii_ws(frontmatter_summary)
  } else {
    extract_frontmatter_field(lines, body_start, "summary")
  }
  let fm_title = extract_frontmatter_field(lines, body_start, "title")

  let (masked, shielded) = mask_markdown_lines(lines, body_start)

  // 1. Collect raw headings (level, text, 1-based line)
  let raw_headings : Array[(Int32, String, Int32)] = []
  let wikilinks : Array[String] = []
  let wiki_seen : Map[String, Bool] = Map([])
  let code_symbols : Array[String] = []
  let sym_seen : Map[String, Bool] = Map([])

  for i in body_start..<total_lines {
    if !masked[i] {
      match parse_atx_heading(lines[i]) {
        Some((level, text)) => raw_headings.push((level, text, i + 1))
        None => ()
      }
      extract_wikilinks_from_line(shielded[i], wikilinks, wiki_seen)
      extract_inline_code_symbols(lines[i], code_symbols, sym_seen, 64)
    } else {
      match extract_code_decl_symbol(lines[i]) {
        Some(sym) => push_unique(code_symbols, sym_seen, sym, 64)
        None => ()
      }
    }
  }

  // 2. Compute heading end_line and section_sha256
  let headings : Array[HeadingNode] = []
  let hn = raw_headings.length()
  for k in 0..<hn {
    let (level, text, line_1) = raw_headings[k]
    let mut end_line_1 = total_lines
    for next_k in (k + 1)..<hn {
      let (next_level, _nt, next_line_1) = raw_headings[next_k]
      if next_level <= level {
        end_line_1 = next_line_1 - 1
        break
      }
    }
    if end_line_1 < line_1 {
      end_line_1 = line_1
    }
    let section_text = join_lines_range(lines, line_1 - 1, end_line_1)
    headings.push({
      level,
      text,
      line: line_1,
      end_line: end_line_1,
      section_sha256: sha256_text(section_text),
    })
  }

  // 3. Determine title
  let mut title = ""
  for h in headings {
    if h.level == 1 && !h.text.is_empty() {
      title = h.text
      break
    }
  }
  if title.is_empty() && !fm_title.is_empty() {
    title = fm_title
  }
  if title.is_empty() && !headings.is_empty() {
    title = headings[0].text
  }
  if title.is_empty() {
    title = trim_ascii_ws(fallback_title)
  }

  // 4. Deterministic L0 abstract (<= 256 chars)
  let first_para = extract_first_prose_paragraph(
    lines, masked, body_start, total_lines,
  )
  let l0_raw = if !fm_summary.is_empty() {
    collapse_ws(fm_summary)
  } else if !title.is_empty() && !first_para.is_empty() {
    title + ": " + first_para
  } else if !title.is_empty() {
    title
  } else {
    first_para
  }
  let l0_abstract = truncate_chars(l0_raw, 256)

  // 5. Keep tokens
  let keep_tokens = extract_keep_tokens_from_lines(lines, body_start, 32)

  // 6. Deterministic L1 overview (<= 3000 chars)
  let l1_sb = StringBuilder()
  let mut has_l1_content = false
  if !headings.is_empty() {
    has_l1_content = true
    for k in 0..<headings.length() {
      let h = headings[k]
      if k > 0 {
        l1_sb.write_char('\n')
      }
      for _sp in 0..<(h.level - 1) {
        l1_sb.write_string("  ")
      }
      l1_sb.write_string("- H")
      l1_sb.write_string(h.level.to_string())
      l1_sb.write_char(' ')
      l1_sb.write_string(h.text)
      l1_sb.write_string(" (L")
      l1_sb.write_string(h.line.to_string())
      l1_sb.write_string("-L")
      l1_sb.write_string(h.end_line.to_string())
      l1_sb.write_char(')')

      // First sentence of top-level / early sections
      if k < 8 {
        let sec_para = extract_first_prose_paragraph(
          lines,
          masked,
          h.line,
          h.end_line,
        )
        let lead = first_sentence(sec_para, 160)
        if !lead.is_empty() {
          l1_sb.write_char('\n')
          for _sp in 0..<h.level {
            l1_sb.write_string("  ")
          }
          l1_sb.write_string("> ")
          l1_sb.write_string(lead)
        }
      }
    }
  } else if !first_para.is_empty() {
    has_l1_content = true
    l1_sb.write_string(first_sentence(first_para, 400))
  }

  if !keep_tokens.is_empty() {
    if has_l1_content {
      l1_sb.write_string("\n\n")
    }
    has_l1_content = true
    l1_sb.write_string("Keep tokens: ")
    for i in 0..<keep_tokens.length() {
      if i > 0 {
        l1_sb.write_string(", ")
      }
      l1_sb.write_string(keep_tokens[i])
    }
  }

  if !wikilinks.is_empty() {
    if has_l1_content {
      l1_sb.write_char('\n')
    }
    l1_sb.write_string("Wikilinks: ")
    let max_links = if wikilinks.length() > 16 {
      16
    } else {
      wikilinks.length()
    }
    for i in 0..<max_links {
      if i > 0 {
        l1_sb.write_string(", ")
      }
      l1_sb.write_string("[[")
      l1_sb.write_string(wikilinks[i])
      l1_sb.write_string("]]")
    }
  }

  let l1_overview = truncate_chars(l1_sb.to_string(), 3000)

  {
    title,
    l0_abstract,
    l1_overview,
    headings,
    wikilinks,
    code_symbols,
    keep_tokens,
  }
}

///|
/// Extracts a deterministic code-file skeleton (`code_symbols`, 1-based line
/// signature outline in `l1_overview`, and concise `l0_abstract`) for MoonBit,
/// Python, JS/TS, Rust, and Go source files.
pub fn extract_code_doc(filename : String, content : String) -> ExtractedDoc {
  let lines = split_lines_normalized(content)
  let total_lines = lines.length()
  let code_symbols : Array[String] = []
  let sym_seen : Map[String, Bool] = Map([])
  let sig_entries : Array[(Int32, String)] = []

  for i in 0..<total_lines {
    match extract_code_decl_symbol(lines[i]) {
      Some(sym) => {
        push_unique(code_symbols, sym_seen, sym, 128)
        let sig_line = truncate_chars(collapse_ws(lines[i]), 140)
        sig_entries.push((i + 1, sig_line))
      }
      None => ()
    }
  }

  let keep_tokens = extract_keep_tokens_from_lines(lines, 0, 32)
  let title = trim_ascii_ws(filename)

  // Deterministic L0 (<= 256 chars)
  let l0_sb = StringBuilder()
  l0_sb.write_string(title)
  if !code_symbols.is_empty() {
    l0_sb.write_string(": ")
    let show_n = if code_symbols.length() > 8 {
      8
    } else {
      code_symbols.length()
    }
    for i in 0..<show_n {
      if i > 0 {
        l0_sb.write_string(", ")
      }
      l0_sb.write_string(code_symbols[i])
    }
  }
  let l0_abstract = truncate_chars(l0_sb.to_string(), 256)

  // Deterministic L1 skeleton (<= 3000 chars)
  let l1_sb = StringBuilder()
  l1_sb.write_string("# ")
  l1_sb.write_string(title)
  for entry in sig_entries {
    let (line_1, sig) = entry
    l1_sb.write_string("\nL")
    l1_sb.write_string(line_1.to_string())
    l1_sb.write_string(": ")
    l1_sb.write_string(sig)
  }
  if !keep_tokens.is_empty() {
    l1_sb.write_string("\n\nKeep tokens: ")
    for i in 0..<keep_tokens.length() {
      if i > 0 {
        l1_sb.write_string(", ")
      }
      l1_sb.write_string(keep_tokens[i])
    }
  }
  let l1_overview = truncate_chars(l1_sb.to_string(), 3000)

  {
    title,
    l0_abstract,
    l1_overview,
    headings: [],
    wikilinks: [],
    code_symbols,
    keep_tokens,
  }
}
