///|
fn tool_error(msg : String) -> @mcp_protocol.CallToolResult {
  @mcp_protocol.CallToolResult::CallToolResult(
    [@mcp_protocol.ContentBlock::text(msg)],
    is_error=true,
  )
}

///|
fn arg_string_req(
  args : Map[String, @json.Json],
  key : String,
) -> Result[String, String] {
  match args.get(key) {
    Some(@json.Json::String(s)) =>
      if s.trim().is_empty() {
        Err("parameter '\{key}' must be a non-empty string")
      } else {
        Ok(s)
      }
    Some(_) => Err("parameter '\{key}' must be a string")
    None => Err("missing required parameter '\{key}'")
  }
}

///|
fn arg_string_opt(
  args : Map[String, @json.Json],
  key : String,
) -> Result[String?, String] {
  match args.get(key) {
    None | Some(@json.Json::Null) => Ok(None)
    Some(@json.Json::String(s)) => Ok(Some(s))
    Some(_) => Err("parameter '\{key}' must be a string")
  }
}

///|
fn arg_bool_opt(
  args : Map[String, @json.Json],
  key : String,
) -> Result[Bool?, String] {
  match args.get(key) {
    None | Some(@json.Json::Null) => Ok(None)
    Some(@json.Json::True) => Ok(Some(true))
    Some(@json.Json::False) => Ok(Some(false))
    Some(_) => Err("parameter '\{key}' must be a boolean")
  }
}

///|
fn arg_int_opt(
  args : Map[String, @json.Json],
  key : String,
) -> Result[Int32?, String] {
  match args.get(key) {
    None | Some(@json.Json::Null) => Ok(None)
    Some(@json.Json::Number(n, ..)) =>
      if n.is_nan() ||
        n.is_inf() ||
        n < -2147483648.0 ||
        n > 2147483647.0 ||
        n.to_int().to_double() != n {
        Err("parameter '\{key}' must be a valid 32-bit integer")
      } else {
        Ok(Some(n.to_int()))
      }
    Some(_) => Err("parameter '\{key}' must be an integer")
  }
}

///|
fn arg_string_array_req(
  args : Map[String, @json.Json],
  key : String,
  min_len~ : Int32 = 1,
  max_len~ : Int32 = 20,
) -> Result[Array[String], String] {
  match args.get(key) {
    Some(@json.Json::Array(items)) => {
      let out : Array[String] = Array(capacity=items.length())
      for item in items {
        match item {
          @json.Json::String(s) => {
            let trimmed = s.trim().to_owned()
            if !trimmed.is_empty() {
              out.push(trimmed)
            }
          }
          _ => return Err("parameter '\{key}' must be an array of strings")
        }
      }
      if out.length() < min_len {
        return Err(
          "parameter '\{key}' must contain at least \{min_len} non-empty string(s)",
        )
      }
      if out.length() > max_len {
        return Err(
          "parameter '\{key}' must contain at most \{max_len} string(s)",
        )
      }
      Ok(out)
    }
    Some(_) => Err("parameter '\{key}' must be an array of strings")
    None => Err("missing required parameter '\{key}'")
  }
}

///|
fn arg_string_array_opt(
  args : Map[String, @json.Json],
  key : String,
) -> Result[Array[String], String] {
  match args.get(key) {
    None | Some(@json.Json::Null) => Ok([])
    Some(@json.Json::Array(items)) => {
      let out : Array[String] = Array(capacity=items.length())
      for item in items {
        match item {
          @json.Json::String(s) => {
            let trimmed = s.trim().to_owned()
            if !trimmed.is_empty() {
              out.push(trimmed)
            }
          }
          _ => return Err("parameter '\{key}' must be an array of strings")
        }
      }
      Ok(out)
    }
    Some(_) => Err("parameter '\{key}' must be an array of strings")
  }
}

///|
fn arg_links_opt(
  args : Map[String, @json.Json],
  key : String,
) -> Result[Array[@mem_core.FrontmatterLink], String] {
  match args.get(key) {
    None | Some(@json.Json::Null) => Ok([])
    Some(@json.Json::Array(items)) => {
      let out : Array[@mem_core.FrontmatterLink] = Array(
        capacity=items.length(),
      )
      for item in items {
        match item {
          @json.Json::Object(obj) => {
            let rel = match obj.get("rel") {
              Some(@json.Json::String(s)) if !s.trim().is_empty() =>
                s.trim().to_owned()
              _ =>
                return Err(
                  "each entry in '\{key}' requires a non-empty string 'rel'",
                )
            }
            let target = match obj.get("target") {
              Some(@json.Json::String(s)) if !s.trim().is_empty() =>
                s.trim().to_owned()
              _ =>
                return Err(
                  "each entry in '\{key}' requires a non-empty string 'target'",
                )
            }
            let detail = match obj.get("detail") {
              None | Some(@json.Json::Null) => ""
              Some(@json.Json::String(s)) => s
              _ =>
                return Err("field 'detail' in '\{key}' entry must be a string")
            }
            out.push({ rel, target, detail, })
          }
          _ =>
            return Err(
              "parameter '\{key}' must be an array of {rel, target, detail?} objects",
            )
        }
      }
      Ok(out)
    }
    Some(_) => Err("parameter '\{key}' must be an array of link objects")
  }
}

///|
fn parse_ascii_int64(s : String) -> Int64? {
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
    if ch < '0' || ch > '9' {
      return None
    }
    let d = (ch.to_int() - '0'.to_int()).to_int64()
    acc = acc * 10L + d
    idx += 1
  }
  Some(if neg { -acc } else { acc })
}

///|
fn parse_fixed_uint(chars : Array[Char], start : Int32, len : Int32) -> Int64? {
  if start < 0 || start + len > chars.length() {
    return None
  }
  let mut acc : Int64 = 0L
  for i in 0..<len {
    let ch = chars[start + i]
    if ch < '0' || ch > '9' {
      return None
    }
    acc = acc * 10L + (ch.to_int() - '0'.to_int()).to_int64()
  }
  Some(acc)
}

///|
fn days_from_civil(year : Int64, month : Int64, day : Int64) -> Int64 {
  let y = if month <= 2L { year - 1L } else { year }
  let era = (if y >= 0L { y } else { y - 399L }) / 400L
  let yoe = y - era * 400L
  let mp = if month > 2L { month - 3L } else { month + 9L }
  let doy = (153L * mp + 2L) / 5L + day - 1L
  let doe = yoe * 365L + yoe / 4L - yoe / 100L + doy
  era * 146097L + doe - 719468L
}

///|
fn parse_iso_date_to_epoch(s : String) -> Int64? {
  let trimmed = s.trim().to_owned()
  let chars = trimmed.to_array()
  if chars.length() < 10 {
    return None
  }
  if chars[4] != '-' || chars[7] != '-' {
    return None
  }
  let year = match parse_fixed_uint(chars, 0, 4) {
    Some(v) => v
    None => return None
  }
  let month = match parse_fixed_uint(chars, 5, 2) {
    Some(v) if v >= 1L && v <= 12L => v
    _ => return None
  }
  let day = match parse_fixed_uint(chars, 8, 2) {
    Some(v) if v >= 1L && v <= 31L => v
    _ => return None
  }
  let mut secs = days_from_civil(year, month, day) * 86400L
  if chars.length() >= 19 && (chars[10] == 'T' || chars[10] == ' ') {
    if chars[13] == ':' && chars[16] == ':' {
      match
        (
          parse_fixed_uint(chars, 11, 2),
          parse_fixed_uint(chars, 14, 2),
          parse_fixed_uint(chars, 17, 2),
        ) {
        (Some(hh), Some(mm), Some(ss)) if hh <= 23L && mm <= 59L && ss <= 59L =>
          secs = secs + hh * 3600L + mm * 60L + ss
        _ => return None
      }
    }
  }
  Some(secs)
}

///|
fn arg_valid_from_opt(
  args : Map[String, @json.Json],
  key : String,
) -> Result[Int64?, String] {
  match args.get(key) {
    None | Some(@json.Json::Null) => Ok(None)
    Some(@json.Json::Number(n, ..)) =>
      if n.is_nan() || n.is_inf() {
        Err("parameter '\{key}' must be a valid timestamp")
      } else {
        Ok(Some(n.to_int64()))
      }
    Some(@json.Json::String(s)) => {
      let trimmed = s.trim().to_owned()
      if trimmed.is_empty() {
        return Ok(None)
      }
      match parse_ascii_int64(trimmed) {
        Some(ts) => Ok(Some(ts))
        None =>
          match parse_iso_date_to_epoch(trimmed) {
            Some(ts) => Ok(Some(ts))
            None =>
              Err(
                "parameter '\{key}' must be an ISO date (YYYY-MM-DD) or Unix epoch seconds",
              )
          }
      }
    }
    Some(_) => Err("parameter '\{key}' must be a string or integer timestamp")
  }
}

///|
fn opt_string_json(v : String?) -> @json.Json {
  match v {
    Some(s) => @json.Json::string(s)
    None => @json.Json::null()
  }
}

///|
fn format_score_3(v : Double) -> String {
  if v.is_nan() {
    return "0.000"
  }
  let neg = v < 0.0
  let abs_v = if neg { -v } else { v }
  let scaled = (abs_v * 1000.0).round().to_int64()
  let whole = scaled / 1000L
  let frac = scaled % 1000L
  let frac_str = frac.to_string().pad_start(3, '0')
  let sign = if neg { "-" } else { "" }
  "\{sign}\{whole}.\{frac_str}"
}

///|
fn format_search_hits_text(hits : Array[@mem_engine.SearchHitItem]) -> String {
  if hits.is_empty() {
    return "No matching memories found."
  }
  let sb = StringBuilder()
  for i in 0..<hits.length() {
    let h = hits[i]
    if i > 0 {
      sb.write_char('\n')
    }
    sb.write_string(
      "\{i + 1}. \{h.uri} (#\{h.doc_id}) [L\{h.start_line}-L\{h.end_line}] [origin: \{h.origin}] (score=\{format_score_3(h.score)})",
    )
    if h.superseded {
      sb.write_string(" [superseded]")
    }
    if !h.l0_abstract.is_empty() {
      sb.write_string("\n   summary: \{h.l0_abstract}")
    }
    if !h.explain.is_empty() {
      sb.write_string("\n   explain: \{h.explain}")
    }
  }
  sb.to_string()
}

///|
fn format_read_items_text(items : Array[@mem_engine.ReadResultItem]) -> String {
  if items.is_empty() {
    return "No documents requested."
  }
  let sb = StringBuilder()
  for i in 0..<items.length() {
    let it = items[i]
    if i > 0 {
      sb.write_string("\n\n")
    }
    if it.found {
      sb.write_string(
        "## \{it.uri} (#\{it.doc_id}) [level: \{it.level}] [origin: \{it.origin}] [L\{it.start_line}-L\{it.end_line}/\{it.total_lines}]\n\{it.content}",
      )
    } else {
      sb.write_string("## \{it.requested} [NOT FOUND]\n")
      sb.write_string("Error: \{it.error_message}")
      match it.excluded_by_ignore {
        Some(rule) => sb.write_string("\nExcluded by ignore rule: \{rule}")
        None => ()
      }
      if !it.similar_uris.is_empty() {
        sb.write_string("\nSimilar URIs: ")
        for j in 0..<it.similar_uris.length() {
          if j > 0 {
            sb.write_string(", ")
          }
          sb.write_string(it.similar_uris[j])
        }
      }
    }
  }
  sb.to_string()
}

///|
fn format_ls_entries_text(entries : Array[@mem_engine.LsEntry]) -> String {
  if entries.is_empty() {
    return "No entries found."
  }
  let sb = StringBuilder()
  for i in 0..<entries.length() {
    let e = entries[i]
    if i > 0 {
      sb.write_char('\n')
    }
    if e.is_dir {
      sb.write_string("[dir] \{e.uri} (\{e.child_count} files)")
    } else {
      sb.write_string("[file] \{e.uri}")
    }
    if !e.l0_abstract.is_empty() {
      sb.write_string(" — \{e.l0_abstract}")
    }
  }
  sb.to_string()
}

///|
/// Builds the Cyrene MCP server with 7 portable-schema tools registered in strict
/// safety order (4 read-only tools first, then 3 write/undo tools; `mem_undo` is
/// omitted when `local_only=false`).
pub fn build_mcp_server(
  engine : @mem_engine.CyreneEngine,
  now_sec~ : () -> Int64 = () => 0L,
  local_only~ : Bool = true,
) -> @ciallo_mcp.McpServer {
  let server = @ciallo_mcp.McpServer::McpServer(
    info=@mcp_protocol.McpImplementation::McpImplementation(
      name="cyrene",
      version=@mem_core.version(),
      title="Cyrene Personal Memory Engine",
      description="Local AI memory and hybrid RAG MCP server",
    ),
    instructions=cyrene_mcp_instructions(),
  )

  // 1. mem_context (Read-only #1)
  ignore(
    server.register_tool(
      name="mem_context",
      title="Assemble Memory Context",
      description="Primary hybrid retrieval tool. Runs BM25 + optional vector RRF + 1-hop graph diffusion and assembles budget-bounded Markdown context with origin fences and session deduplication.",
      input_schema=schema_mem_context(),
      portable_schema=true,
      annotations=@mcp_protocol.ToolAnnotations::ToolAnnotations(
        title="Assemble Memory Context",
        read_only_hint=true,
        destructive_hint=false,
        idempotent_hint=true,
        open_world_hint=false,
      ),
      handler=(args, _ctx) => {
        let queries = match
          arg_string_array_req(args, "queries", min_len=1, max_len=3) {
          Ok(v) => v
          Err(msg) => return tool_error(msg)
        }
        let scope = match arg_string_opt(args, "scope") {
          Ok(v) => v.unwrap_or("")
          Err(msg) => return tool_error(msg)
        }
        let max_tokens = match arg_int_opt(args, "max_tokens") {
          Ok(Some(v)) =>
            if v <= 0 {
              return tool_error("parameter 'max_tokens' must be positive")
            } else {
              v
            }
          Ok(None) => 3000
          Err(msg) => return tool_error(msg)
        }
        let session_id = match arg_string_opt(args, "session_id") {
          Ok(v) => v.unwrap_or("")
          Err(msg) => return tool_error(msg)
        }
        let include_superseded = match
          arg_bool_opt(args, "include_superseded") {
          Ok(v) => v.unwrap_or(false)
          Err(msg) => return tool_error(msg)
        }
        let explain = match arg_bool_opt(args, "explain") {
          Ok(v) => v.unwrap_or(false)
          Err(msg) => return tool_error(msg)
        }
        let res = engine.context(
          queries,
          scope~,
          max_tokens~,
          session_id~,
          include_superseded~,
          explain~,
          now_sec=now_sec(),
        ) catch {
          err => return tool_error(err.message())
        }
        let hit_items : Array[@json.Json] = Array(capacity=res.hits.length())
        for h in res.hits {
          let hm : Map[String, @json.Json] = Map([
            ("uri", @json.Json::string(h.file.uri)),
            ("doc_id", @json.Json::string(h.file.doc_id)),
            ("origin", @json.Json::string(h.file.origin)),
            ("score", @json.Json::number(h.score)),
            ("collapsed", @json.Json::boolean(h.collapsed)),
            ("superseded", @json.Json::boolean(h.file.superseded_at is Some(_))),
            ("l0_abstract", @json.Json::string(h.file.l0_abstract)),
            (
              "relation_hints",
              @json.Json::array(
                h.relation_hints.map(r => @json.Json::string(r)),
              ),
            ),
          ])
          match h.best_chunk {
            Some(ch) => {
              hm["start_line"] = @json.Json::number(ch.start_line.to_double())
              hm["end_line"] = @json.Json::number(ch.end_line.to_double())
            }
            None => ()
          }
          if explain && !h.explain.is_empty() {
            hm["explain"] = @json.Json::string(h.explain)
          }
          hit_items.push(@json.Json::object(hm))
        }
        let structured = @json.Json::object(
          Map([
            (
              "total_tokens_est",
              @json.Json::number(res.total_tokens_est.to_double()),
            ),
            ("shown_count", @json.Json::number(res.shown_count.to_double())),
            (
              "total_candidates",
              @json.Json::number(res.total_candidates.to_double()),
            ),
            (
              "collapsed_count",
              @json.Json::number(res.collapsed_count.to_double()),
            ),
            ("truncated", @json.Json::boolean(res.truncated)),
            (
              "degraded_mode",
              @json.Json::array(
                res.degraded_mode.map(d => @json.Json::string(d)),
              ),
            ),
            ("hits", @json.Json::array(hit_items)),
          ]),
        )
        @mcp_protocol.CallToolResult::CallToolResult(
          [@mcp_protocol.ContentBlock::text(res.markdown)],
          structured_content=structured,
        )
      },
    ),
  )

  // 2. mem_search (Read-only #2)
  ignore(
    server.register_tool(
      name="mem_search",
      title="Search Memories",
      description="Lightweight ranked search returning matching memory URIs, #docid handles, line ranges, L0 summaries, and snippets.",
      input_schema=schema_mem_search(),
      portable_schema=true,
      annotations=@mcp_protocol.ToolAnnotations::ToolAnnotations(
        title="Search Memories",
        read_only_hint=true,
        destructive_hint=false,
        idempotent_hint=true,
        open_world_hint=false,
      ),
      handler=(args, _ctx) => {
        let query = match arg_string_req(args, "query") {
          Ok(v) => v
          Err(msg) => return tool_error(msg)
        }
        let path_prefix = match arg_string_opt(args, "path_prefix") {
          Ok(v) => v.unwrap_or("")
          Err(msg) => return tool_error(msg)
        }
        let include_superseded = match
          arg_bool_opt(args, "include_superseded") {
          Ok(v) => v.unwrap_or(false)
          Err(msg) => return tool_error(msg)
        }
        let limit = match arg_int_opt(args, "limit") {
          Ok(Some(v)) =>
            if v <= 0 {
              return tool_error("parameter 'limit' must be positive")
            } else if v > 100 {
              100
            } else {
              v
            }
          Ok(None) => 10
          Err(msg) => return tool_error(msg)
        }
        let explain = match arg_bool_opt(args, "explain") {
          Ok(v) => v.unwrap_or(false)
          Err(msg) => return tool_error(msg)
        }
        let hits = engine.search(
          query,
          path_prefix~,
          include_superseded~,
          limit~,
          explain~,
          now_sec=now_sec(),
        ) catch {
          err => return tool_error(err.message())
        }
        let hit_arr : Array[@json.Json] = Array(capacity=hits.length())
        for h in hits {
          hit_arr.push(
            @json.Json::object(
              Map([
                ("uri", @json.Json::string(h.uri)),
                ("doc_id", @json.Json::string(h.doc_id)),
                ("l0_abstract", @json.Json::string(h.l0_abstract)),
                ("start_line", @json.Json::number(h.start_line.to_double())),
                ("end_line", @json.Json::number(h.end_line.to_double())),
                ("heading_path", @json.Json::string(h.heading_path)),
                ("snippet", @json.Json::string(h.snippet)),
                ("score", @json.Json::number(h.score)),
                ("origin", @json.Json::string(h.origin)),
                ("superseded", @json.Json::boolean(h.superseded)),
                ("explain", @json.Json::string(h.explain)),
              ]),
            ),
          )
        }
        let structured = @json.Json::object(
          Map([
            ("count", @json.Json::number(hits.length().to_double())),
            ("hits", @json.Json::array(hit_arr)),
          ]),
        )
        @mcp_protocol.CallToolResult::CallToolResult(
          [@mcp_protocol.ContentBlock::text(format_search_hits_text(hits))],
          structured_content=structured,
        )
      },
    ),
  )

  // 3. mem_read (Read-only #3)
  ignore(
    server.register_tool(
      name="mem_read",
      title="Read Memory Documents",
      description="Reads documents by canonical mem:// URI or 6-hex #docid at level 'l0', 'l1', or 'l2' with optional 1-based line slicing and miss diagnostics.",
      input_schema=schema_mem_read(),
      portable_schema=true,
      annotations=@mcp_protocol.ToolAnnotations::ToolAnnotations(
        title="Read Memory Documents",
        read_only_hint=true,
        destructive_hint=false,
        idempotent_hint=true,
        open_world_hint=false,
      ),
      handler=(args, _ctx) => {
        let uris = match
          arg_string_array_req(args, "uris", min_len=1, max_len=20) {
          Ok(v) => v
          Err(msg) => return tool_error(msg)
        }
        let level = match arg_string_opt(args, "level") {
          Ok(None) => "l2"
          Ok(Some(raw)) =>
            match raw.trim().to_owned().to_lower() {
              "l0" => "l0"
              "l1" => "l1"
              "l2" => "l2"
              _ =>
                return tool_error(
                  "parameter 'level' must be 'l0', 'l1', or 'l2'",
                )
            }
          Err(msg) => return tool_error(msg)
        }
        let start_line = match arg_int_opt(args, "start_line") {
          Ok(Some(v)) =>
            if v < 1 {
              return tool_error("parameter 'start_line' must be >= 1")
            } else {
              Some(v)
            }
          Ok(None) => None
          Err(msg) => return tool_error(msg)
        }
        let end_line = match arg_int_opt(args, "end_line") {
          Ok(Some(v)) =>
            if v < 1 {
              return tool_error("parameter 'end_line' must be >= 1")
            } else {
              Some(v)
            }
          Ok(None) => None
          Err(msg) => return tool_error(msg)
        }
        let items = engine.read(uris, level~, start_line?, end_line?) catch {
          err => return tool_error(err.message())
        }
        let item_arr : Array[@json.Json] = Array(capacity=items.length())
        for it in items {
          item_arr.push(
            @json.Json::object(
              Map([
                ("requested", @json.Json::string(it.requested)),
                ("uri", @json.Json::string(it.uri)),
                ("doc_id", @json.Json::string(it.doc_id)),
                ("found", @json.Json::boolean(it.found)),
                ("level", @json.Json::string(it.level)),
                ("origin", @json.Json::string(it.origin)),
                ("content", @json.Json::string(it.content)),
                ("start_line", @json.Json::number(it.start_line.to_double())),
                ("end_line", @json.Json::number(it.end_line.to_double())),
                ("total_lines", @json.Json::number(it.total_lines.to_double())),
                ("excluded_by_ignore", opt_string_json(it.excluded_by_ignore)),
                (
                  "similar_uris",
                  @json.Json::array(
                    it.similar_uris.map(u => @json.Json::string(u)),
                  ),
                ),
                ("error_message", @json.Json::string(it.error_message)),
              ]),
            ),
          )
        }
        let structured = @json.Json::object(
          Map([
            ("count", @json.Json::number(items.length().to_double())),
            ("items", @json.Json::array(item_arr)),
          ]),
        )
        @mcp_protocol.CallToolResult::CallToolResult(
          [@mcp_protocol.ContentBlock::text(format_read_items_text(items))],
          structured_content=structured,
        )
      },
    ),
  )

  // 4. mem_ls (Read-only #4)
  ignore(
    server.register_tool(
      name="mem_ls",
      title="List Memory Tree",
      description="Lists registered mounts or indexed files and directories under a mem:// URI prefix with L0 summaries.",
      input_schema=schema_mem_ls(),
      portable_schema=true,
      annotations=@mcp_protocol.ToolAnnotations::ToolAnnotations(
        title="List Memory Tree",
        read_only_hint=true,
        destructive_hint=false,
        idempotent_hint=true,
        open_world_hint=false,
      ),
      handler=(args, _ctx) => {
        let uri_prefix = match arg_string_opt(args, "uri") {
          Ok(v) => v.unwrap_or("")
          Err(msg) => return tool_error(msg)
        }
        let depth = match arg_int_opt(args, "depth") {
          Ok(Some(v)) =>
            if v < 1 {
              return tool_error("parameter 'depth' must be >= 1")
            } else {
              v
            }
          Ok(None) => 2
          Err(msg) => return tool_error(msg)
        }
        let entries = engine.ls(uri_prefix~, depth~) catch {
          err => return tool_error(err.message())
        }
        let entry_arr : Array[@json.Json] = Array(capacity=entries.length())
        for e in entries {
          entry_arr.push(
            @json.Json::object(
              Map([
                ("uri", @json.Json::string(e.uri)),
                ("name", @json.Json::string(e.name)),
                ("is_dir", @json.Json::boolean(e.is_dir)),
                ("l0_abstract", @json.Json::string(e.l0_abstract)),
                ("updated_at", @json.Json::number(e.updated_at.to_double())),
                ("child_count", @json.Json::number(e.child_count.to_double())),
              ]),
            ),
          )
        }
        let structured = @json.Json::object(
          Map([
            ("count", @json.Json::number(entries.length().to_double())),
            ("entries", @json.Json::array(entry_arr)),
          ]),
        )
        @mcp_protocol.CallToolResult::CallToolResult(
          [@mcp_protocol.ContentBlock::text(format_ls_entries_text(entries))],
          structured_content=structured,
        )
      },
    ),
  )

  // 5. mem_remember (Write #5)
  ignore(
    server.register_tool(
      name="mem_remember",
      title="Remember Atomic Memory",
      description="Persists a redacted atomic Markdown memory with Frontmatter, Undo Journal snapshot, Core token budget enforcement, optional supersedes soft-invalidation, and duplicate hints.",
      input_schema=schema_mem_remember(),
      portable_schema=true,
      annotations=@mcp_protocol.ToolAnnotations::ToolAnnotations(
        title="Remember Atomic Memory",
        read_only_hint=false,
        destructive_hint=false,
        idempotent_hint=false,
        open_world_hint=false,
      ),
      handler=(args, _ctx) => {
        let uri = match arg_string_req(args, "uri") {
          Ok(v) => v
          Err(msg) => return tool_error(msg)
        }
        let summary = match arg_string_req(args, "summary") {
          Ok(v) => v
          Err(msg) => return tool_error(msg)
        }
        let content = match arg_string_req(args, "content") {
          Ok(v) => v
          Err(msg) => return tool_error(msg)
        }
        let category = match arg_string_req(args, "category") {
          Ok(v) => v
          Err(msg) => return tool_error(msg)
        }
        let entities = match arg_string_array_opt(args, "entities") {
          Ok(v) => v
          Err(msg) => return tool_error(msg)
        }
        let links = match arg_links_opt(args, "links") {
          Ok(v) => v
          Err(msg) => return tool_error(msg)
        }
        let supersedes = match arg_string_opt(args, "supersedes") {
          Ok(v) => v
          Err(msg) => return tool_error(msg)
        }
        let valid_from = match arg_valid_from_opt(args, "valid_from") {
          Ok(v) => v
          Err(msg) => return tool_error(msg)
        }
        let res = engine.remember(
          uri,
          summary,
          content,
          category,
          entities~,
          links~,
          supersedes?,
          valid_from?,
          now_sec=now_sec(),
        ) catch {
          err => return tool_error(err.message())
        }
        let sb = StringBuilder()
        sb.write_string("Remembered \{res.uri} (#\{res.doc_id})")
        if res.redacted_count > 0 {
          sb.write_string(" [redacted: \{res.redacted_count} secret(s)]")
        }
        match res.superseded_uri {
          Some(old_u) => sb.write_string("\nSuperseded: \{old_u}")
          None => ()
        }
        match res.duplicate_warning {
          Some(warn) => sb.write_string("\nWarning: \{warn}")
          None => ()
        }
        if !res.similar_uris.is_empty() {
          sb.write_string("\nSimilar hints: ")
          for i in 0..<res.similar_uris.length() {
            if i > 0 {
              sb.write_string(", ")
            }
            sb.write_string(res.similar_uris[i])
          }
        }
        let structured = @json.Json::object(
          Map([
            ("uri", @json.Json::string(res.uri)),
            ("doc_id", @json.Json::string(res.doc_id)),
            ("local_path", @json.Json::string(res.local_path)),
            (
              "redacted_count",
              @json.Json::number(res.redacted_count.to_double()),
            ),
            ("superseded_uri", opt_string_json(res.superseded_uri)),
            ("duplicate_warning", opt_string_json(res.duplicate_warning)),
            (
              "similar_hints",
              @json.Json::array(
                res.similar_uris.map(u => @json.Json::string(u)),
              ),
            ),
          ]),
        )
        @mcp_protocol.CallToolResult::CallToolResult(
          [@mcp_protocol.ContentBlock::text(sb.to_string())],
          structured_content=structured,
        )
      },
    ),
  )

  // 6. mem_patch (Write #6)
  ignore(
    server.register_tool(
      name="mem_patch",
      title="Patch Memory Document",
      description="Applies a unique search-and-replace patch to a writable memory document with secret redaction, optional section SHA verification, Undo Journal snapshot, and immediate re-indexing.",
      input_schema=schema_mem_patch(),
      portable_schema=true,
      annotations=@mcp_protocol.ToolAnnotations::ToolAnnotations(
        title="Patch Memory Document",
        read_only_hint=false,
        destructive_hint=false,
        idempotent_hint=false,
        open_world_hint=false,
      ),
      handler=(args, _ctx) => {
        let uri = match arg_string_req(args, "uri") {
          Ok(v) => v
          Err(msg) => return tool_error(msg)
        }
        let search_block = match arg_string_req(args, "search_block") {
          Ok(v) => v
          Err(msg) => return tool_error(msg)
        }
        let replace_block = match arg_string_opt(args, "replace_block") {
          Ok(Some(v)) => v
          Ok(None) =>
            return tool_error("missing required parameter 'replace_block'")
          Err(msg) => return tool_error(msg)
        }
        let expected_section_sha = match
          arg_string_opt(args, "expected_section_sha") {
          Ok(v) => v
          Err(msg) => return tool_error(msg)
        }
        let new_summary = match arg_string_opt(args, "new_summary") {
          Ok(v) => v
          Err(msg) => return tool_error(msg)
        }
        let res = engine.patch(
          uri,
          search_block,
          replace_block,
          expected_section_sha?,
          new_summary?,
          now_sec=now_sec(),
        ) catch {
          err => return tool_error(err.message())
        }
        let sb = StringBuilder()
        sb.write_string(
          "Patched \{res.uri} (#\{res.doc_id}) at L\{res.replaced_start_line}-L\{res.replaced_end_line}",
        )
        if res.redacted_count > 0 {
          sb.write_string(" [redacted: \{res.redacted_count} secret(s)]")
        }
        let structured = @json.Json::object(
          Map([
            ("uri", @json.Json::string(res.uri)),
            ("doc_id", @json.Json::string(res.doc_id)),
            (
              "replaced_start_line",
              @json.Json::number(res.replaced_start_line.to_double()),
            ),
            (
              "replaced_end_line",
              @json.Json::number(res.replaced_end_line.to_double()),
            ),
            (
              "redacted_count",
              @json.Json::number(res.redacted_count.to_double()),
            ),
          ]),
        )
        @mcp_protocol.CallToolResult::CallToolResult(
          [@mcp_protocol.ContentBlock::text(sb.to_string())],
          structured_content=structured,
        )
      },
    ),
  )

  // 7. mem_undo (Local-only rollback #7)
  if local_only {
    ignore(
      server.register_tool(
        name="mem_undo",
        title="Undo Recent Memory Writes",
        description="Atomically rolls back recent local write mutations from the Undo Journal and synchronizes the SQLite index.",
        input_schema=schema_mem_undo(),
        portable_schema=true,
        annotations=@mcp_protocol.ToolAnnotations::ToolAnnotations(
          title="Undo Recent Memory Writes",
          read_only_hint=false,
          destructive_hint=true,
          idempotent_hint=false,
          open_world_hint=false,
        ),
        meta=Map([("local_only", @json.Json::boolean(true))]),
        handler=(args, _ctx) => {
          let steps = match arg_int_opt(args, "steps") {
            Ok(Some(v)) =>
              if v < 1 {
                return tool_error("parameter 'steps' must be >= 1")
              } else {
                v
              }
            Ok(None) => 1
            Err(msg) => return tool_error(msg)
          }
          let res = engine.undo(steps~, now_sec=now_sec()) catch {
            err => return tool_error(err.message())
          }
          let sb = StringBuilder()
          sb.write_string("Undid \{res.undone_count} step(s).")
          if !res.restored_uris.is_empty() {
            sb.write_string("\nRestored: ")
            for i in 0..<res.restored_uris.length() {
              if i > 0 {
                sb.write_string(", ")
              }
              sb.write_string(res.restored_uris[i])
            }
          }
          if !res.removed_uris.is_empty() {
            sb.write_string("\nRemoved: ")
            for i in 0..<res.removed_uris.length() {
              if i > 0 {
                sb.write_string(", ")
              }
              sb.write_string(res.removed_uris[i])
            }
          }
          let structured = @json.Json::object(
            Map([
              ("undone_count", @json.Json::number(res.undone_count.to_double())),
              (
                "restored_uris",
                @json.Json::array(
                  res.restored_uris.map(u => @json.Json::string(u)),
                ),
              ),
              (
                "removed_uris",
                @json.Json::array(
                  res.removed_uris.map(u => @json.Json::string(u)),
                ),
              ),
            ]),
          )
          @mcp_protocol.CallToolResult::CallToolResult(
            [@mcp_protocol.ContentBlock::text(sb.to_string())],
            structured_content=structured,
          )
        },
      ),
    )
  }

  server
}
