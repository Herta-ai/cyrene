///|
/// Configuration for the scored-breakpoint Markdown chunker.
#derive(Eq, Debug)
pub(all) struct ChunkConfig {
  target_chars : Int32
  overlap_chars : Int32
  window_chars : Int32
}

///|
/// Default chunking parameters: 3600 chars (~900 tokens), 540 chars (~15%) overlap,
/// 800 chars (~200 tokens) lookback window.
pub fn ChunkConfig::default() -> ChunkConfig {
  { target_chars: 3600, overlap_chars: 540, window_chars: 800, }
}

///|
/// A single parsed Markdown chunk ready for SQLite storage and FTS5 indexing.
#derive(Eq, Debug)
pub(all) struct ParsedChunk {
  seq : Int32
  heading_path : String
  start_line : Int32
  end_line : Int32
  token_est : Int32
  chunk_sha256 : String
  content : String
  heading_tokens : String
  body_tokens : String
}

///|
/// Estimates LLM token count for a chunk of text (CJK- and markup-aware).
pub fn estimate_tokens(text : String) -> Int32 {
  if is_blank_line(text) {
    return 0
  }
  @readability.estimate_tokens(text)
}

///|
fn sanitize_breadcrumb_level(raw : String) -> String {
  let sb = StringBuilder()
  let mut prev_ws = true
  for c in raw {
    let code = c.to_int()
    if code < 32 || code == 127 {
      if !prev_ws {
        sb.write_char(' ')
        prev_ws = true
      }
    } else if c == '>' || c == '\u{2192}' {
      if !prev_ws {
        sb.write_char(' ')
        prev_ws = true
      }
    } else if c == ' ' || c == '\t' {
      if !prev_ws {
        sb.write_char(' ')
        prev_ws = true
      }
    } else {
      sb.write_char(c)
      prev_ws = false
    }
  }
  let cleaned = trim_right_ascii_ws(sb.to_string())
  let chars = cleaned.to_array()
  if chars.length() <= 80 {
    cleaned
  } else {
    chars_slice_to_string(chars, 0, 79) + "\u{2026}"
  }
}

///|
/// Formats a bounded heading breadcrumb path:
/// - strips control characters, `>`, and `→` (`\u{2192}`),
/// - caps each level to 80 characters,
/// - collapses deep or overly long paths to `H1 > … > H_leaf`.
pub fn format_heading_breadcrumb(stack : Array[String]) -> String {
  let cleaned : Array[String] = []
  for item in stack {
    let level = sanitize_breadcrumb_level(item)
    if !level.is_empty() {
      cleaned.push(level)
    }
  }
  let n = cleaned.length()
  if n == 0 {
    return ""
  }
  if n == 1 {
    return cleaned[0]
  }
  if n > 3 {
    return cleaned[0] + " > \u{2026} > " + cleaned[n - 1]
  }
  let sb = StringBuilder()
  for i in 0..<n {
    if i > 0 {
      sb.write_string(" > ")
    }
    sb.write_string(cleaned[i])
  }
  let joined = sb.to_string()
  if joined.char_length() > 240 && n >= 3 {
    return cleaned[0] + " > \u{2026} > " + cleaned[n - 1]
  }
  joined
}

///|
fn find_enclosing_fence(
  fences : Array[(Int32, Int32)],
  pos : Int32,
) -> (Int32, Int32)? {
  for f in fences {
    let (fs, fe) = f
    if fs < pos && pos < fe {
      return Some((fs, fe))
    }
  }
  None
}

///|
fn is_inside_any_fence(fences : Array[(Int32, Int32)], pos : Int32) -> Bool {
  find_enclosing_fence(fences, pos) is Some(_)
}

///|
fn classify_breakpoint_score(
  line : String,
  prev_line_blank : Bool,
  is_code_or_comment : Bool,
) -> Double {
  if !is_code_or_comment {
    match parse_atx_heading(line) {
      Some((1, _)) => return 100.0
      Some((2, _)) => return 90.0
      Some((3, _)) => return 80.0
      Some((4, _)) => return 70.0
      Some((5, _)) => return 60.0
      Some((6, _)) => return 50.0
      _ => ()
    }
  }
  if parse_fence_open(line) is Some(_) {
    return 80.0
  }
  if !is_code_or_comment && is_horizontal_rule(line) {
    return 60.0
  }
  if is_blank_line(line) || prev_line_blank {
    return 20.0
  }
  if !is_code_or_comment && is_list_item_line(line) {
    return 5.0
  }
  1.0
}

///|
/// Finds the 0-based body line index containing `char_pos`.
fn find_line_index_for_char_pos(
  line_starts : Array[Int32],
  char_pos : Int32,
) -> Int32 {
  let n = line_starts.length()
  if n == 0 {
    return 0
  }
  let mut lo = 0
  let mut hi = n - 1
  while lo < hi {
    let mid = lo + (hi - lo + 1) / 2
    if line_starts[mid] <= char_pos {
      lo = mid
    } else {
      hi = mid - 1
    }
  }
  lo
}

///|
fn find_next_line_start(
  line_starts : Array[Int32],
  min_pos : Int32,
  max_pos : Int32,
) -> Int32 {
  for ls in line_starts {
    if ls >= min_pos && ls <= max_pos {
      return ls
    }
    if ls > max_pos {
      break
    }
  }
  max_pos
}

///|
fn find_last_newline_before(
  body_chars : Array[Char],
  min_pos : Int32,
  max_pos : Int32,
) -> Int32? {
  let mut idx = max_pos - 1
  while idx >= min_pos {
    if body_chars[idx] == '\n' {
      return Some(idx + 1)
    }
    idx -= 1
  }
  None
}

///|
fn find_first_newline_after(
  body_chars : Array[Char],
  start_pos : Int32,
  limit_pos : Int32,
) -> Int32? {
  let end = if limit_pos < body_chars.length() {
    limit_pos
  } else {
    body_chars.length()
  }
  for idx in start_pos..<end {
    if body_chars[idx] == '\n' {
      return Some(idx + 1)
    }
  }
  None
}

///|
fn find_last_space_in_range(
  body_chars : Array[Char],
  min_pos : Int32,
  max_pos : Int32,
) -> Int32? {
  let mut idx = max_pos - 1
  while idx >= min_pos {
    if body_chars[idx] == ' ' || body_chars[idx] == '\t' {
      return Some(idx + 1)
    }
    idx -= 1
  }
  None
}

///|
/// Splits a Markdown document into scored-breakpoint chunks with squared-distance
/// decay, fenced code-block shielding, bounded heading breadcrumbs, exact 1-based
/// line numbers (accounting for BOM, CRLF, and YAML frontmatter), SHA-256 digests,
/// and FTS5 pre-tokenized heading/body fields.
pub fn chunk_markdown(
  content : String,
  config~ : ChunkConfig = ChunkConfig::default(),
) -> Array[ParsedChunk] {
  let lines = split_lines_normalized(content)
  let total_doc_lines = lines.length()
  if total_doc_lines == 0 {
    return []
  }

  let body_start = detect_frontmatter_end(lines)
  if body_start >= total_doc_lines {
    return []
  }

  let body_line_count = total_doc_lines - body_start
  let (masked, _shielded) = mask_markdown_lines(lines, body_start)

  // Build normalized body string and exact char offsets for each body line
  let body_sb = StringBuilder()
  let line_starts : Array[Int32] = Array::make(body_line_count, 0)
  let line_ends : Array[Int32] = Array::make(body_line_count, 0)
  let mut offset = 0
  for j in 0..<body_line_count {
    line_starts[j] = offset
    let line = lines[body_start + j]
    body_sb.write_string(line)
    offset += line.char_length()
    line_ends[j] = offset
    if j + 1 < body_line_count {
      body_sb.write_char('\n')
      offset += 1
    }
  }
  let body = body_sb.to_string()
  if is_blank_line(body) {
    return []
  }
  let body_chars = body.to_array()
  let total_chars = body_chars.length()

  // Scan paired fenced code block char intervals [fs, fe]
  let fences : Array[(Int32, Int32)] = []
  let mut in_fence = false
  let mut f_char = '`'
  let mut f_len = 0
  let mut f_start_char = 0
  for j in 0..<body_line_count {
    let line = lines[body_start + j]
    if in_fence {
      if is_fence_close(line, f_char, f_len) {
        let end_char = if j + 1 < body_line_count {
          line_starts[j + 1]
        } else {
          total_chars
        }
        fences.push((f_start_char, end_char))
        in_fence = false
      }
    } else {
      match parse_fence_open(line) {
        Some((fc, fl)) => {
          in_fence = true
          f_char = fc
          f_len = fl
          f_start_char = line_starts[j]
        }
        None => ()
      }
    }
  }
  if in_fence {
    fences.push((f_start_char, total_chars))
  }

  // Precompute bounded heading breadcrumb at every body line
  let heading_stack : Array[(Int32, String)] = []
  let heading_paths : Array[String] = Array::make(body_line_count, "")
  for j in 0..<body_line_count {
    let doc_idx = body_start + j
    if !masked[doc_idx] {
      match parse_atx_heading(lines[doc_idx]) {
        Some((lvl, txt)) => {
          while !heading_stack.is_empty() {
            let (top_lvl, _top_txt) = heading_stack[heading_stack.length() - 1]
            if top_lvl >= lvl {
              let _ = heading_stack.pop()
            } else {
              break
            }
          }
          heading_stack.push((lvl, txt))
        }
        None => ()
      }
    }
    let stack_texts : Array[String] = []
    for pair in heading_stack {
      let (_lvl, txt) = pair
      stack_texts.push(txt)
    }
    heading_paths[j] = format_heading_breadcrumb(stack_texts)
  }

  // Precompute scored candidate breakpoints at line boundaries outside fences
  let breakpoints : Array[(Int32, Double)] = []
  for j in 1..<body_line_count {
    let bp_pos = line_starts[j]
    if is_inside_any_fence(fences, bp_pos) {
      continue
    }
    let doc_idx = body_start + j
    let prev_blank = is_blank_line(lines[doc_idx - 1])
    let score = classify_breakpoint_score(
      lines[doc_idx],
      prev_blank,
      masked[doc_idx],
    )
    breakpoints.push((bp_pos, score))
  }

  let target_chars = if config.target_chars < 1 {
    1
  } else {
    config.target_chars
  }
  let overlap_chars = if config.overlap_chars < 0 {
    0
  } else if config.overlap_chars >= target_chars {
    target_chars / 2
  } else {
    config.overlap_chars
  }
  let window_chars = if config.window_chars < 0 {
    0
  } else {
    config.window_chars
  }
  let max_single_fence = target_chars * 2

  let chunks : Array[ParsedChunk] = []
  let mut pos = 0
  let mut prev_end_pos = 0
  let mut seq = 0

  while pos < total_chars {
    let mut end_pos = pos + target_chars
    if end_pos >= total_chars {
      end_pos = total_chars
    } else {
      let min_progress = if prev_end_pos > pos {
        prev_end_pos + 1
      } else {
        pos + 1
      }
      let win_start = if end_pos - window_chars > min_progress {
        end_pos - window_chars
      } else {
        min_progress
      }

      // Check if target lands strictly inside a fenced code block
      let enclosing = find_enclosing_fence(fences, end_pos)
      let mut chosen = -1

      match enclosing {
        Some((fs, fe)) =>
          if fe - fs <= max_single_fence {
            // Never split inside this fenced code block
            let search_hi = if fs < end_pos { fs } else { end_pos }
            if search_hi >= win_start {
              let mut best_score = -1.0
              for bp in breakpoints {
                let (bp_pos, base_score) = bp
                if bp_pos < win_start {
                  continue
                }
                if bp_pos > search_hi {
                  break
                }
                let d = (end_pos - bp_pos).to_double()
                let ratio = if window_chars > 0 {
                  d / window_chars.to_double()
                } else {
                  0.0
                }
                let decayed = base_score * (1.0 - 0.7 * ratio * ratio)
                if decayed >= best_score {
                  best_score = decayed
                  chosen = bp_pos
                }
              }
            }
            if chosen < 0 {
              if fs >= min_progress {
                chosen = fs
              } else {
                // Fence already started before min_progress: keep entire block intact
                chosen = fe
              }
            }
            // Giant code block (> 2 * target_chars): prefer cutting before it if possible,
            // otherwise split safely on a newline inside the block.
          } else if fs >= min_progress && fs >= win_start {
            chosen = fs
          } else {
            match find_last_newline_before(body_chars, min_progress, end_pos) {
              Some(nl_pos) => chosen = nl_pos
              None =>
                match find_first_newline_after(body_chars, end_pos, fe) {
                  Some(nl_after) => chosen = nl_after
                  None =>
                    chosen = if end_pos >= min_progress {
                      end_pos
                    } else {
                      min_progress
                    }
                }
            }
          }
        None => {
          let mut best_score = -1.0
          for bp in breakpoints {
            let (bp_pos, base_score) = bp
            if bp_pos < win_start {
              continue
            }
            if bp_pos > end_pos {
              break
            }
            let d = (end_pos - bp_pos).to_double()
            let ratio = if window_chars > 0 {
              d / window_chars.to_double()
            } else {
              0.0
            }
            let decayed = base_score * (1.0 - 0.7 * ratio * ratio)
            if decayed >= best_score {
              best_score = decayed
              chosen = bp_pos
            }
          }
          if chosen < 0 {
            match find_last_space_in_range(body_chars, win_start, end_pos) {
              Some(sp) => chosen = sp
              None =>
                chosen = if end_pos >= min_progress {
                  end_pos
                } else {
                  min_progress
                }
            }
          }
        }
      }

      end_pos = if chosen > total_chars { total_chars } else { chosen }
      if end_pos <= pos {
        end_pos = if pos + target_chars < total_chars {
          pos + target_chars
        } else {
          total_chars
        }
      }
    }

    // Compute exact line range and trim leading/trailing blank lines accurately
    let start_j0 = find_line_index_for_char_pos(line_starts, pos)
    let end_char_incl = if end_pos > pos { end_pos - 1 } else { pos }
    let mut end_j0 = find_line_index_for_char_pos(line_starts, end_char_incl)
    // If end_pos lands exactly at the start of a line (right after '\n'),
    // end_char_incl is that '\n', which belongs to the previous line.
    if end_pos < total_chars &&
      end_j0 > start_j0 &&
      line_starts[end_j0] == end_pos {
      end_j0 -= 1
    }

    let mut trim_start_j = start_j0
    while trim_start_j <= end_j0 &&
          is_blank_line(lines[body_start + trim_start_j]) {
      trim_start_j += 1
    }
    let mut trim_end_j = end_j0
    while trim_end_j >= trim_start_j &&
          is_blank_line(lines[body_start + trim_end_j]) {
      trim_end_j -= 1
    }

    if trim_start_j <= trim_end_j {
      // Slice exact characters within [pos, end_pos) trimmed to [trim_start_j..=trim_end_j]
      let slice_start = if line_starts[trim_start_j] > pos {
        line_starts[trim_start_j]
      } else {
        pos
      }
      let slice_end = if line_ends[trim_end_j] < end_pos {
        line_ends[trim_end_j]
      } else {
        end_pos
      }
      let chunk_text = chars_slice_to_string(body_chars, slice_start, slice_end)
      if !is_blank_line(chunk_text) {
        let heading_path = heading_paths[trim_start_j]
        let start_line_1 = body_start + trim_start_j + 1
        let end_line_1 = body_start + trim_end_j + 1
        chunks.push({
          seq,
          heading_path,
          start_line: start_line_1,
          end_line: end_line_1,
          token_est: estimate_tokens(chunk_text),
          chunk_sha256: sha256_text(chunk_text),
          content: chunk_text,
          heading_tokens: tokenize_for_fts(heading_path),
          body_tokens: tokenize_for_fts(chunk_text),
        })
        seq += 1
      }
    }

    if end_pos >= total_chars {
      break
    }

    prev_end_pos = end_pos
    if overlap_chars <= 0 {
      pos = end_pos
    } else {
      let raw_next = end_pos - overlap_chars
      let candidate_min = if raw_next > pos + 1 { raw_next } else { pos + 1 }
      let mut next_pos = find_next_line_start(
        line_starts, candidate_min, end_pos,
      )
      // Never start the next chunk inside a fenced code block
      match find_enclosing_fence(fences, next_pos) {
        Some((_fs, fe)) => next_pos = if fe <= end_pos { fe } else { end_pos }
        None => ()
      }
      if next_pos <= pos {
        next_pos = end_pos
      }
      pos = next_pos
    }
  }

  chunks
}
