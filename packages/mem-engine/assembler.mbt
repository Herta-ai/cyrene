///|
/// A ranked retrieval candidate ready for budget-aware context assembly.
#derive(Eq, Debug)
pub(all) struct RankedCandidate {
  file : @mem_store.FileRecord
  best_chunk : @mem_store.ChunkRecord?
  score : Double
  explain : String
  relation_hints : Array[String]
  collapsed : Bool
}

///|
/// Budget-bounded Markdown context bundle returned by `assemble_context` and `CyreneEngine::context`.
#derive(Eq, Debug)
pub(all) struct AssembledContext {
  markdown : String
  total_tokens_est : Int32
  shown_count : Int32
  total_candidates : Int32
  collapsed_count : Int32
  truncated : Bool
  degraded_mode : Array[String]
  hits : Array[RankedCandidate]
}

///|
priv enum RenderLevel {
  Omit
  L0
  L1
  L2
}

///|
fn is_untrusted_origin(origin : String) -> Bool {
  match origin.trim().to_owned().to_lower() {
    "agent_remember" => false
    _ => true
  }
}

///|
fn wrap_origin_content(origin : String, body : String) -> String {
  let clean_origin = if origin.trim().is_empty() {
    "resource_mount"
  } else {
    origin.trim().to_owned()
  }
  if is_untrusted_origin(clean_origin) {
    let neutralized = @mem_redact.neutralize_origin_lines(body).replace_all(
      old="</untrusted-data>",
      new="| </untrusted-data>",
    )
    "<untrusted-data origin=\"\{clean_origin}\">\n\{neutralized}\n</untrusted-data>"
  } else {
    body
  }
}

///|
fn truncate_inline_text(text : String, max_chars : Int32) -> String {
  let collapsed = text
    .replace_all(old="\r\n", new=" ")
    .replace_all(old="\n", new=" ")
    .replace_all(old="\r", new=" ")
    .trim()
    .to_owned()
  let chars = collapsed.to_array()
  if chars.length() <= max_chars {
    return collapsed
  }
  let sb = StringBuilder()
  let take = if max_chars > 3 { max_chars - 3 } else { max_chars }
  for i in 0..<take {
    sb.write_char(chars[i])
  }
  sb.write_string("...")
  sb.to_string()
}

///|
fn format_breadcrumb_from_path(raw_heading_path : String) -> String {
  let trimmed = raw_heading_path.trim().to_owned()
  if trimmed.is_empty() {
    return ""
  }
  let segs : Array[String] = []
  for part in trimmed.split(" > ") {
    let s = part.trim().to_owned()
    if !s.is_empty() {
      segs.push(s)
    }
  }
  if segs.is_empty() {
    return ""
  }
  @mem_parse.format_heading_breadcrumb(segs)
}

///|
fn memo_estimate_tokens(memo : Map[String, Int32], text : String) -> Int32 {
  match memo.get(text) {
    Some(tok) => tok
    None => {
      let tok = @mem_core.estimate_tokens(text)
      memo[text] = tok
      tok
    }
  }
}

///|
fn render_collapsed_ref(cand : RankedCandidate) -> String {
  let l0 = truncate_inline_text(cand.file.l0_abstract, 120)
  "- [already in context] \{cand.file.uri} (#\{cand.file.doc_id}): \{l0}"
}

///|
fn render_candidate_block(
  cand : RankedCandidate,
  level : RenderLevel,
  explain : Bool,
) -> String {
  match level {
    Omit => ""
    _ => {
      let sb = StringBuilder()
      sb.write_string("### \{cand.file.uri} (#\{cand.file.doc_id})")
      match level {
        L2 =>
          match cand.best_chunk {
            Some(ch) => sb.write_string(" [L\{ch.start_line}-L\{ch.end_line}]")
            None => ()
          }
        L1 => sb.write_string(" [L1]")
        L0 => sb.write_string(" [L0]")
        Omit => ()
      }
      sb.write_string(" [origin: \{cand.file.origin}]")
      if cand.file.superseded_at is Some(_) {
        sb.write_string(" [superseded]")
      }
      let explicit_hints : Array[String] = []
      let shared_entities : Array[String] = []
      for hint in cand.relation_hints {
        if hint.has_prefix("[Shared entity: ") && hint.has_suffix("]") {
          if shared_entities.length() < 3 {
            let name = hint[16:hint.length() - 1].to_owned()
            if !name.is_empty() && !shared_entities.contains(name) {
              shared_entities.push(name)
            }
          }
        } else if !hint.is_empty() && explicit_hints.length() < 3 {
          explicit_hints.push(hint)
        }
      }
      for hint in explicit_hints {
        sb.write_string("\n> ")
        sb.write_string(hint)
      }
      if !shared_entities.is_empty() {
        sb.write_string("\n> [Shared entities: ")
        sb.write_string(shared_entities.join(", "))
        sb.write_string("]")
      }
      if explain && !cand.explain.is_empty() {
        sb.write_string("\n> explain: ")
        sb.write_string(cand.explain)
      }
      let raw_body = match level {
        L0 => cand.file.l0_abstract
        L1 =>
          if !cand.file.l1_overview.trim().is_empty() {
            cand.file.l1_overview
          } else {
            cand.file.l0_abstract
          }
        L2 =>
          match cand.best_chunk {
            Some(ch) => {
              let bc = format_breadcrumb_from_path(ch.heading_path)
              if bc.is_empty() {
                ch.content
              } else {
                "Section: \{bc}\n\{ch.content}"
              }
            }
            None =>
              if !cand.file.l1_overview.trim().is_empty() {
                cand.file.l1_overview
              } else {
                cand.file.l0_abstract
              }
          }
        Omit => ""
      }
      let body = wrap_origin_content(cand.file.origin, raw_body)
      sb.write_char('\n')
      sb.write_string(body)
      sb.to_string()
    }
  }
}

///|
fn render_header(degraded_mode : Array[String]) -> String {
  let sb = StringBuilder()
  sb.write_string("# Cyrene Memory Context")
  if !degraded_mode.is_empty() {
    sb.write_string("\n> Degraded mode: ")
    for i in 0..<degraded_mode.length() {
      if i > 0 {
        sb.write_string(", ")
      }
      sb.write_string(degraded_mode[i])
    }
  }
  sb.to_string()
}

///|
fn render_truncation_footer(shown : Int32, total : Int32) -> String {
  "[truncated: \{shown} of \{total} hits shown; call mem_read(uri, start_line, end_line)]"
}

///|
fn join_rendered_document(
  header : String,
  collapsed_lines : Array[String],
  active_blocks : Array[String],
  footer : String,
) -> String {
  let sb = StringBuilder()
  sb.write_string(header)
  if !collapsed_lines.is_empty() {
    sb.write_string("\n\n## Already In Context\n")
    for i in 0..<collapsed_lines.length() {
      if i > 0 {
        sb.write_char('\n')
      }
      sb.write_string(collapsed_lines[i])
    }
  }
  for blk in active_blocks {
    if !blk.is_empty() {
      sb.write_string("\n\n")
      sb.write_string(blk)
    }
  }
  if !footer.is_empty() {
    sb.write_string("\n\n")
    sb.write_string(footer)
  }
  sb.to_string()
}

///|
fn build_active_blocks(
  active_cands : Array[RankedCandidate],
  levels : Array[RenderLevel],
  explain : Bool,
) -> (Array[String], Int32, Bool) {
  let blocks : Array[String] = []
  let mut shown_active : Int32 = 0
  let mut any_downgraded_or_omitted = false
  for i in 0..<active_cands.length() {
    match levels[i] {
      Omit => any_downgraded_or_omitted = true
      L0 | L1 => {
        any_downgraded_or_omitted = true
        shown_active += 1
        blocks.push(render_candidate_block(active_cands[i], levels[i], explain))
      }
      L2 => {
        shown_active += 1
        blocks.push(render_candidate_block(active_cands[i], L2, explain))
      }
    }
  }
  (blocks, shown_active, any_downgraded_or_omitted)
}

///|
/// Coverage-First Exact-Render `ContextAssembler`.
///
/// Allocates `max_tokens` across `candidates` using a per-request `token_memo`:
/// 1. Reserves fixed header, `degraded_mode` banner, collapsed session refs, and
///    truncation footer overhead.
/// 2. **Pass 1 (Breadth)**: Assigns L0 to candidates in rank order (or L2 directly
///    when the chunk is shorter than or equal to L0).
/// 3. **Pass 2 (Deepen Top Hits)** & **Pass 3 (Oversize-Record Unblocking)**:
///    Promotes highest-ranked candidates to L2; if an oversized L2 exceeds the
///    remaining budget, falls back to L1/L0 for that entry and continues checking
///    subsequent smaller items without blocking them.
/// 4. Guarantees at least 1 top hit when `candidates` is non-empty and verifies the
///    final exact rendered Markdown size.
pub fn assemble_context(
  candidates : Array[RankedCandidate],
  max_tokens : Int32,
  degraded_mode : Array[String],
  explain~ : Bool = false,
) -> AssembledContext {
  let budget = if max_tokens <= 0 { 3000 } else { max_tokens }
  let total_candidates = candidates.length()
  let header = render_header(degraded_mode)
  let memo : Map[String, Int32] = Map([])

  if candidates.is_empty() {
    let empty_md = "\{header}\n\nNo matching memories found."
    let tok = memo_estimate_tokens(memo, empty_md)
    return {
      markdown: empty_md,
      total_tokens_est: tok,
      shown_count: 0,
      total_candidates: 0,
      collapsed_count: 0,
      truncated: false,
      degraded_mode,
      hits: [],
    }
  }

  let collapsed_cands : Array[RankedCandidate] = []
  let active_cands : Array[RankedCandidate] = []
  for cand in candidates {
    if cand.collapsed {
      collapsed_cands.push(cand)
    } else {
      active_cands.push(cand)
    }
  }

  // Reserve collapsed single-line refs first (while keeping room for active hits if any).
  let collapsed_lines : Array[String] = []
  let kept_collapsed : Array[RankedCandidate] = []
  let mut collapsed_omitted = false
  for cand in collapsed_cands {
    let line = render_collapsed_ref(cand)
    collapsed_lines.push(line)
    let probe = join_rendered_document(header, collapsed_lines, [], "")
    let probe_tok = memo_estimate_tokens(memo, probe)
    if probe_tok > budget && kept_collapsed.length() >= 1 {
      ignore(collapsed_lines.pop())
      collapsed_omitted = true
      break
    }
    kept_collapsed.push(cand)
  }

  // Active candidates only case: run 3-pass Coverage-First allocation.
  let active_len = active_cands.length()
  let levels : Array[RenderLevel] = Array::make(active_len, RenderLevel::Omit)

  fn evaluate_tokens(
    lvls : Array[RenderLevel],
    force_footer_reserve : Bool,
  ) -> Int32 {
    let (blocks, shown_act, any_trunc) = build_active_blocks(
      active_cands, lvls, explain,
    )
    let shown_tot = shown_act + kept_collapsed.length()
    let footer = if force_footer_reserve || any_trunc || collapsed_omitted {
      render_truncation_footer(shown_tot, total_candidates)
    } else {
      ""
    }
    let rendered = join_rendered_document(
      header, collapsed_lines, blocks, footer,
    )
    memo_estimate_tokens(memo, rendered)
  }

  // Pass 1 (Breadth): assign L0 (or L2 directly if chunk <= L0 tokens).
  for i in 0..<active_len {
    let l0_blk = render_candidate_block(active_cands[i], L0, explain)
    let l2_blk = render_candidate_block(active_cands[i], L2, explain)
    let preferred = if memo_estimate_tokens(memo, l2_blk) <=
      memo_estimate_tokens(memo, l0_blk) {
      RenderLevel::L2
    } else {
      RenderLevel::L0
    }
    levels[i] = preferred
    let tok = evaluate_tokens(levels, i + 1 < active_len || collapsed_omitted)
    if tok > budget {
      if i == 0 {
        // Guarantee at least 1 top hit when candidates is non-empty.
        levels[0] = RenderLevel::L0
      } else {
        levels[i] = RenderLevel::Omit
      }
    }
  }

  // Pass 2 (Deepen Top Hits) & Pass 3 (Oversize-Record Unblocking):
  // Try promoting each active candidate to L2; if oversized, fall back to L1/L0
  // for that candidate and keep checking subsequent smaller candidates.
  for i in 0..<active_len {
    match levels[i] {
      L2 => continue
      prev => {
        // Try L2
        levels[i] = RenderLevel::L2
        if evaluate_tokens(levels, collapsed_omitted) <= budget {
          continue
        }
        // Oversized L2 -> try L1 if richer than prev
        match prev {
          Omit | L0 => {
            levels[i] = RenderLevel::L1
            if evaluate_tokens(levels, collapsed_omitted) <= budget {
              continue
            }
          }
          _ => ()
        }
        // Fallback: if previously Omit, check if L0 fits; otherwise restore prev
        match prev {
          Omit => {
            levels[i] = RenderLevel::L0
            if evaluate_tokens(levels, collapsed_omitted) > budget {
              levels[i] = RenderLevel::Omit
            }
          }
          _ => levels[i] = prev
        }
      }
    }
  }

  // Exact-render finalization & overflow guard (keeps at least 1 hit guaranteed).
  let mut idx = active_len - 1
  while idx >= 0 && evaluate_tokens(levels, false) > budget {
    match levels[idx] {
      L2 => levels[idx] = RenderLevel::L1
      L1 => levels[idx] = RenderLevel::L0
      L0 =>
        if idx > 0 || !kept_collapsed.is_empty() {
          levels[idx] = RenderLevel::Omit
          idx -= 1
        } else {
          break
        }
      Omit => idx -= 1
    }
  }

  let (final_blocks, shown_active, any_downgraded_or_omitted) = build_active_blocks(
    active_cands, levels, explain,
  )
  let truncated = any_downgraded_or_omitted || collapsed_omitted
  let shown_count = shown_active + kept_collapsed.length()
  let footer = if truncated {
    render_truncation_footer(shown_count, total_candidates)
  } else {
    ""
  }
  let final_md = join_rendered_document(
    header, collapsed_lines, final_blocks, footer,
  )
  let total_tokens_est = memo_estimate_tokens(memo, final_md)

  // Collect shown hits preserving original candidate order.
  let shown_active_uris : Map[String, Bool] = Map([])
  for i in 0..<active_len {
    match levels[i] {
      Omit => ()
      _ => shown_active_uris[active_cands[i].file.uri] = true
    }
  }
  let shown_collapsed_uris : Map[String, Bool] = Map([])
  for c in kept_collapsed {
    shown_collapsed_uris[c.file.uri] = true
  }
  let shown_hits : Array[RankedCandidate] = []
  for cand in candidates {
    if cand.collapsed {
      if shown_collapsed_uris.contains(cand.file.uri) {
        shown_hits.push(cand)
      }
    } else if shown_active_uris.contains(cand.file.uri) {
      shown_hits.push(cand)
    }
  }

  {
    markdown: final_md,
    total_tokens_est,
    shown_count,
    total_candidates,
    collapsed_count: kept_collapsed.length(),
    truncated,
    degraded_mode,
    hits: shown_hits,
  }
}
