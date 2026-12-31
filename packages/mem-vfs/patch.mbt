///|
/// Result of applying a unique search/replace patch to a document.
#derive(Eq, Debug)
pub(all) struct PatchResult {
  patched_content : String
  replaced_start_line : Int32
  replaced_end_line : Int32
}

///|
priv struct MatchSpan {
  start_offset : Int32
  end_offset : Int32
  start_line : Int32
  end_line : Int32
}

///|
fn count_newlines_in_prefix(s : String, end_offset : Int32) -> Int32 {
  let prefix = s[:end_offset]
  let mut count : Int32 = 0
  for ch in prefix {
    if ch == '\n' {
      count += 1
    }
  }
  count
}

///|
fn compute_end_line(start_line : Int32, matched : String) -> Int32 {
  let effective = if matched.length() > 1 && matched.has_suffix("\n") {
    matched[:matched.length() - 1].to_owned()
  } else {
    matched
  }
  let mut extra : Int32 = 0
  for ch in effective {
    if ch == '\n' {
      extra += 1
    }
  }
  start_line + extra
}

///|
fn format_line_range(start_line : Int32, end_line : Int32) -> String {
  if start_line == end_line {
    "L\{start_line}"
  } else {
    "L\{start_line}-L\{end_line}"
  }
}

///|
fn find_all_exact_matches(
  haystack : String,
  needle : String,
) -> Array[MatchSpan] {
  let matches : Array[MatchSpan] = []
  let h_len = haystack.length()
  let n_len = needle.length()
  if n_len == 0 || n_len > h_len {
    return matches
  }
  let mut cursor : Int32 = 0
  while cursor <= h_len - n_len {
    let tail = haystack.clamped_view(start=cursor)
    match tail.find(needle) {
      Some(rel_idx) => {
        let abs_start = cursor + rel_idx
        let abs_end = abs_start + n_len
        let start_line = 1 + count_newlines_in_prefix(haystack, abs_start)
        let end_line = compute_end_line(start_line, needle)
        matches.push({
          start_offset: abs_start,
          end_offset: abs_end,
          start_line,
          end_line,
        })
        let step = match haystack.get_char(abs_start) {
          Some(ch) => ch.utf16_len()
          None => 1
        }
        cursor = abs_start + (if step > 0 { step } else { 1 })
      }
      None => break
    }
  }
  matches
}

///|
fn split_lines_lf(text : String) -> Array[String] {
  let out : Array[String] = []
  for line_view in text.split("\n") {
    out.push(line_view.to_owned())
  }
  out
}

///|
fn truncate_preview(line : String, max_chars : Int32) -> String {
  let chars = line.to_array()
  if chars.length() <= max_chars {
    return line
  }
  let sb = StringBuilder()
  for i in 0..<max_chars {
    sb.write_char(chars[i])
  }
  sb.write_string("...")
  sb.to_string()
}

///|
fn build_no_match_diagnostics(
  norm_orig : String,
  norm_search : String,
) -> String {
  let orig_lines = split_lines_lf(norm_orig)
  let search_lines = split_lines_lf(norm_search)
  let mut anchor = ""
  for line in search_lines {
    let t = line.trim().to_owned()
    if !t.is_empty() {
      anchor = t
      break
    }
  }
  if anchor.is_empty() && !search_lines.is_empty() {
    anchor = search_lines[0]
  }

  let trimmed_lines : Array[String] = []
  let line_index : Map[String, Array[Int32]] = Map([])
  for i in 0..<orig_lines.length() {
    let t = orig_lines[i].trim().to_owned()
    if !t.is_empty() {
      let line_no = i + 1
      match line_index.get(t) {
        Some(nums) => nums.push(line_no)
        None => {
          line_index[t] = [line_no]
          trimmed_lines.push(t)
        }
      }
    }
  }

  let close_lines = if !anchor.is_empty() && !trimmed_lines.is_empty() {
    @difflib.get_close_matches(anchor, trimmed_lines, n=3, cutoff=0.4) catch {
      _ => []
    }
  } else {
    []
  }

  let sb = StringBuilder()
  sb.write_string("search_block not found in target file.")
  if !close_lines.is_empty() {
    sb.write_string(" Closest matching lines:")
    for cand in close_lines {
      match line_index.get(cand) {
        Some(nums) =>
          for idx in 0..<nums.length() {
            if idx >= 2 {
              break
            }
            let ln = nums[idx]
            let preview = truncate_preview(orig_lines[ln - 1], 100)
            sb.write_string("\n  L\{ln}: \{preview}")
          }
        None => ()
      }
    }
    return sb.to_string()
  }

  // Fallback: multi-line sliding-window comparison via difflib for small/medium files.
  let win_size = search_lines.length()
  if win_size > 1 &&
    orig_lines.length() >= win_size &&
    orig_lines.length() <= 1000 {
    let windows : Array[String] = []
    let win_start_line : Map[String, Int32] = Map([])
    let limit = orig_lines.length() - win_size + 1
    for i in 0..<limit {
      let wsb = StringBuilder()
      for j in 0..<win_size {
        if j > 0 {
          wsb.write_char('\n')
        }
        wsb.write_string(orig_lines[i + j])
      }
      let win_str = wsb.to_string()
      if win_start_line.get(win_str) is None {
        win_start_line[win_str] = i + 1
        windows.push(win_str)
      }
    }
    let close_wins = @difflib.get_close_matches(
      norm_search,
      windows,
      n=2,
      cutoff=0.4,
    ) catch {
      _ => []
    }
    if !close_wins.is_empty() {
      sb.write_string(" Closest matching blocks:")
      for w in close_wins {
        match win_start_line.get(w) {
          Some(start_ln) => {
            let end_ln = start_ln + win_size - 1
            let first_line = truncate_preview(orig_lines[start_ln - 1], 100)
            sb.write_string("\n  L\{start_ln}-L\{end_ln}: \{first_line}")
          }
          None => ()
        }
      }
      return sb.to_string()
    }
  }

  sb.write_string(
    " No close matches found; verify the current file content with mem_read.",
  )
  sb.to_string()
}

///|
/// Apply a unique search-and-replace patch to `original`, normalizing `\r\n` to
/// `\n` during matching while preserving CRLF line endings when present.
///
/// - 0 matches: raises `VfsError::PatchError` with `@difflib.get_close_matches`
///   line-number hints and previews.
/// - >1 matches: raises `VfsError::PatchError` listing every matching line range.
/// - 1 match: replaces cleanly and returns `PatchResult`.
pub fn apply_unique_patch(
  original : String,
  search_block : String,
  replace_block : String,
) -> PatchResult raise VfsError {
  if search_block.is_empty() {
    raise VfsError::PatchError("search_block must not be empty")
  }
  let uses_crlf = original.contains("\r\n")
  let norm_orig = original.replace_all(old="\r\n", new="\n")
  let norm_search = search_block.replace_all(old="\r\n", new="\n")
  let norm_replace = replace_block.replace_all(old="\r\n", new="\n")

  let matches = find_all_exact_matches(norm_orig, norm_search)
  if matches.is_empty() {
    raise VfsError::PatchError(
      build_no_match_diagnostics(norm_orig, norm_search),
    )
  }
  if matches.length() > 1 {
    let sb = StringBuilder()
    sb.write_string(
      "search_block is ambiguous: matched \{matches.length()} locations (",
    )
    for i in 0..<matches.length() {
      if i > 0 {
        sb.write_string(", ")
      }
      sb.write_string(
        format_line_range(matches[i].start_line, matches[i].end_line),
      )
    }
    sb.write_string(
      "); include more surrounding context to uniquely identify the target block",
    )
    raise VfsError::PatchError(sb.to_string())
  }

  let m = matches[0]
  let prefix = norm_orig[:m.start_offset].to_owned()
  let suffix = norm_orig[m.end_offset:].to_owned()
  let norm_patched = prefix + norm_replace + suffix
  let patched_content = if uses_crlf {
    norm_patched.replace_all(old="\n", new="\r\n")
  } else {
    norm_patched
  }
  {
    patched_content,
    replaced_start_line: m.start_line,
    replaced_end_line: m.end_line,
  }
}
