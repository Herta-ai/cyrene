///|
fn score_line_terms(line : String, lower_terms : Array[String]) -> Int32 {
  if lower_terms.is_empty() {
    return 0
  }
  let lowered = ascii_to_lower(line)
  let mut score = 0
  for term in lower_terms {
    if lowered.contains(term) {
      score += 1
    }
  }
  score
}

///|
/// Extracts a diff-style anchored snippet around `[anchor_start_line, anchor_end_line]`
/// (1-based, inclusive) with header:
/// `@@ -<start>,<count> @@ (<before> before, <after> after)`.
/// When no lexical term matches inside the anchor range (e.g. a semantic hit),
/// the snippet stays strictly anchored at `anchor_start_line` rather than falling
/// back to the top of the file.
pub fn extract_snippet(
  content : String,
  query_terms : Array[String],
  anchor_start_line : Int32,
  anchor_end_line : Int32,
  max_lines~ : Int32 = 8,
) -> String {
  let lines = split_lines_normalized(content)
  let total_lines = lines.length()
  if total_lines == 0 {
    return ""
  }

  let limit = if max_lines < 1 { 1 } else { max_lines }
  let a_start_1 = if anchor_start_line < 1 {
    1
  } else if anchor_start_line > total_lines {
    total_lines
  } else {
    anchor_start_line
  }
  let a_end_1 = if anchor_end_line < a_start_1 {
    a_start_1
  } else if anchor_end_line > total_lines {
    total_lines
  } else {
    anchor_end_line
  }

  let a_start = a_start_1 - 1
  let a_end = a_end_1 - 1

  let lower_terms : Array[String] = []
  let seen : Map[String, Bool] = Map([])
  for term in query_terms {
    let cleaned = ascii_to_lower(trim_ascii_ws(term))
    if !cleaned.is_empty() {
      match seen.get(cleaned) {
        Some(_) => ()
        None => {
          seen.set(cleaned, true)
          lower_terms.push(cleaned)
        }
      }
    }
  }

  let anchor_len = a_end - a_start + 1
  let (win_start, win_end) = if anchor_len <= limit {
    (a_start, a_end)
  } else {
    let mut best_idx = a_start
    let mut best_score = 0
    for idx in a_start..<(a_end + 1) {
      let sc = score_line_terms(lines[idx], lower_terms)
      if sc > best_score {
        best_score = sc
        best_idx = idx
      }
    }
    if best_score == 0 {
      // Semantic hit with zero lexical matches: stay strictly anchored at anchor_start_line
      (a_start, a_start + limit - 1)
    } else {
      let context_before = (limit - 1) / 3
      let mut ws = best_idx - context_before
      if ws < a_start {
        ws = a_start
      }
      let mut we = ws + limit - 1
      if we > a_end {
        we = a_end
        ws = we - limit + 1
        if ws < a_start {
          ws = a_start
        }
      }
      (ws, we)
    }
  }

  let start_1 = win_start + 1
  let count = win_end - win_start + 1
  let before = win_start
  let after = total_lines - (win_end + 1)

  let sb = StringBuilder()
  sb.write_string("@@ -")
  sb.write_string(start_1.to_string())
  sb.write_char(',')
  sb.write_string(count.to_string())
  sb.write_string(" @@ (")
  sb.write_string(before.to_string())
  sb.write_string(" before, ")
  sb.write_string(after.to_string())
  sb.write_string(" after)")
  for idx in win_start..<(win_end + 1) {
    sb.write_char('\n')
    sb.write_string(lines[idx])
  }
  sb.to_string()
}
