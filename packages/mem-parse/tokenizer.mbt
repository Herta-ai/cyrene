///|
fn is_ascii_ident_char(c : Char) -> Bool {
  c.is_ascii_alphabetic() || c.is_ascii_digit() || c == '_'
}

///|
fn is_unicode_word_char(c : Char) -> Bool {
  let code = c.to_int()
  if code <= 127 {
    return false
  }
  if @tokenizer.is_cjk_char(c) {
    return false
  }
  // Exclude common Unicode whitespace and punctuation ranges
  if code == 0x00A0 ||
    code == 0xFEFF ||
    (code >= 0x2000 && code <= 0x206F) ||
    (code >= 0x3000 && code <= 0x303F) ||
    (code >= 0xFF00 && code <= 0xFF0F) ||
    (code >= 0xFF1A && code <= 0xFF20) ||
    (code >= 0xFF3B && code <= 0xFF40) ||
    (code >= 0xFF5B && code <= 0xFF65) {
    return false
  }
  true
}

///|
/// Splits an ASCII alphanumeric identifier segment into camelCase / acronym
/// lowercased parts and emits both the full lowercased identifier (when split)
/// and each constituent part.
/// Examples:
/// - `ContextAssembler` -> `["contextassembler", "context", "assembler"]`
/// - `HTTPServer`       -> `["httpserver", "http", "server"]`
/// - `PIO`              -> `["pio"]`
/// - `1384`             -> `["1384"]`
fn emit_camel_tokens(
  chars : Array[Char],
  start : Int32,
  end : Int32,
  out : Array[String],
) -> Unit {
  if start >= end {
    return
  }
  let full_sb = StringBuilder()
  for i in start..<end {
    let c = chars[i]
    full_sb.write_char(
      if c.is_ascii_uppercase() {
        c.to_ascii_lowercase()
      } else {
        c
      },
    )
  }
  let full_lower = full_sb.to_string()
  if full_lower.is_empty() {
    return
  }

  let parts : Array[String] = []
  let mut seg_start = start
  for i in (start + 1)..<end {
    let prev = chars[i - 1]
    let curr = chars[i]
    let mut split_here = false
    if prev.is_ascii_lowercase() && curr.is_ascii_uppercase() {
      // camelCase boundary: context|Assembler
      split_here = true
    } else if prev.is_ascii_uppercase() &&
      curr.is_ascii_uppercase() &&
      i + 1 < end &&
      chars[i + 1].is_ascii_lowercase() {
      // Acronym boundary: HTTP|Server
      split_here = true
    }
    if split_here {
      let part_sb = StringBuilder()
      for k in seg_start..<i {
        let ch = chars[k]
        part_sb.write_char(
          if ch.is_ascii_uppercase() {
            ch.to_ascii_lowercase()
          } else {
            ch
          },
        )
      }
      let p = part_sb.to_string()
      if !p.is_empty() {
        parts.push(p)
      }
      seg_start = i
    }
  }
  if seg_start < end {
    let part_sb = StringBuilder()
    for k in seg_start..<end {
      let ch = chars[k]
      part_sb.write_char(
        if ch.is_ascii_uppercase() {
          ch.to_ascii_lowercase()
        } else {
          ch
        },
      )
    }
    let p = part_sb.to_string()
    if !p.is_empty() {
      parts.push(p)
    }
  }

  out.push(full_lower)
  if parts.length() > 1 {
    for p in parts {
      out.push(p)
    }
  }
}

///|
fn collect_fts_tokens(text : String) -> Array[String] {
  let chars = text.to_array()
  let n = chars.length()
  let out : Array[String] = []
  let mut i = 0

  while i < n {
    let c = chars[i]
    if @tokenizer.is_cjk_char(c) {
      let run_start = i
      while i < n && @tokenizer.is_cjk_char(chars[i]) {
        i += 1
      }
      let run_end = i
      for k in run_start..<run_end {
        out.push(chars[k].to_string())
        if k + 1 < run_end {
          out.push(String::from_array([chars[k], chars[k + 1]]))
        }
      }
    } else if is_ascii_ident_char(c) {
      let run_start = i
      while i < n && is_ascii_ident_char(chars[i]) {
        i += 1
      }
      let run_end = i
      // Split snake_case segments on '_'
      let mut seg_start = run_start
      for k in run_start..<run_end {
        if chars[k] == '_' {
          if seg_start < k {
            emit_camel_tokens(chars, seg_start, k, out)
          }
          seg_start = k + 1
        }
      }
      if seg_start < run_end {
        emit_camel_tokens(chars, seg_start, run_end, out)
      }
    } else if is_unicode_word_char(c) {
      let sb = StringBuilder()
      while i < n && is_unicode_word_char(chars[i]) {
        sb.write_char(chars[i])
        i += 1
      }
      let w = sb.to_string()
      if !w.is_empty() {
        out.push(w)
      }
    } else {
      i += 1
    }
  }

  out
}

///|
fn join_with_space(tokens : Array[String]) -> String {
  let sb = StringBuilder()
  for i in 0..<tokens.length() {
    if i > 0 {
      sb.write_char(' ')
    }
    sb.write_string(tokens[i])
  }
  sb.to_string()
}

///|
/// CJK + English + Code-identifier pre-tokenizer for SQLite FTS5 `unicode61`.
/// Splits camelCase, snake_case, kebab-case, slash paths, and CJK runs into
/// space-separated lowercase tokens (with CJK unigrams and sliding bigrams).
pub fn tokenize_for_fts(text : String) -> String {
  let tokens = collect_fts_tokens(text)
  join_with_space(tokens)
}

///|
/// Extracts deduplicated normalized query terms (preserving first-seen order)
/// suitable for FTS5 query construction and snippet highlighting.
pub fn tokenize_query_terms(text : String) -> Array[String] {
  let raw = collect_fts_tokens(text)
  let out : Array[String] = []
  let seen : Map[String, Bool] = Map([])
  for tok in raw {
    if !tok.is_empty() {
      match seen.get(tok) {
        Some(_) => ()
        None => {
          seen.set(tok, true)
          out.push(tok)
        }
      }
    }
  }
  out
}
