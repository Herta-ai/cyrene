///|
/// Builds the unified `mem` CLI parser definition via `@cac.new(name="mem")`.
/// Always parsed with `cli.parse(run=false)` so `async fn main` can dispatch
/// subcommands asynchronously without sync callback limitations.
pub fn build_cli(bin_name~ : String = "mem") -> @cac.CAC {
  let cli = @cac.new(name=bin_name)
  ignore(cli.version(@mem_core.version()))
  ignore(cli.help())
  ignore(
    cli.option(
      "--home <dir>",
      "Cyrene home directory (default: ~/.herta-ai/cyrene or $CYRENE_HOME)",
      option_type=@cac.OptionType::String,
    ),
  )
  ignore(
    cli.option(
      "--config <path>",
      "Path to config.toml (default: <home>/config.toml)",
      option_type=@cac.OptionType::String,
    ),
  )

  ignore(
    cli
    .command("mcp", description="Run MCP stdio server (auto-daemon bridge)")
    .option("--direct", "Bypass auto-daemon and run SQLite engine in-process"),
  )

  ignore(
    cli
    .command("daemon", description="Run local HTTP/MCP background daemon")
    .option(
      "--port <port>",
      "TCP port to bind (0 for ephemeral)",
      default=@json.Json::number(0.0),
      option_type=@cac.OptionType::Number,
    )
    .option(
      "--idle-timeout <seconds>",
      "Idle exit timeout in seconds (0 disables auto-exit)",
      default=@json.Json::number(1800.0),
      option_type=@cac.OptionType::Number,
    ),
  )

  ignore(cli.command("stop", description="Gracefully stop the running daemon"))

  ignore(
    cli
    .command(
      "init",
      description="Initialize Cyrene home, skill, and agent setup",
    )
    .option("-y, --yes", "Accept defaults without interactive prompts")
    .option(
      "--agent <agent>",
      "Target coding agent (claude-code, codex, cursor, generic)",
      default=@json.Json::string("claude-code"),
      option_type=@cac.OptionType::String,
    )
    .option(
      "--memories-dir <dir>",
      "Custom directory for Markdown memories (default: <home>/memories)",
      option_type=@cac.OptionType::String,
    )
    .option(
      "--data-dir <dir>",
      "Custom directory for SQLite index, journal & logs (default: <home>/data)",
      option_type=@cac.OptionType::String,
    ),
  )

  ignore(
    cli
    .command("doctor", description="Run non-destructive health diagnostics")
    .option("--json", "Emit machine-readable JSON report"),
  )

  ignore(
    cli
    .command("hook", description="Native single-binary agent hook handler")
    .option(
      "--event <ev>",
      "Hook event: session-start | pre-compact | stop",
      option_type=@cac.OptionType::String,
    )
    .option(
      "--agent <agent>",
      "Host agent identifier",
      default=@json.Json::string("claude-code"),
      option_type=@cac.OptionType::String,
    )
    .option(
      "--source <source>",
      "Event source (e.g. startup, resume, compact)",
      default=@json.Json::string("startup"),
      option_type=@cac.OptionType::String,
    )
    .option(
      "--transcript <path>",
      "Optional path to JSONL conversation transcript",
      option_type=@cac.OptionType::String,
    ),
  )

  ignore(
    cli
    .command("mount <path> <alias>", description="Mount a local directory")
    .option("--readonly", "Mount directory as read-only")
    .option(
      "--context <desc>",
      "Static context description for this mount",
      option_type=@cac.OptionType::String,
    ),
  )

  ignore(
    cli
    .command("sync", description="Reconcile mounted files into SQLite index")
    .option("--embed", "Also backfill missing chunk embeddings when enabled"),
  )

  ignore(
    cli
    .command("search <query>", description="Ranked lightweight memory search")
    .option(
      "--scope <p>",
      "Restrict search to mem:// URI prefix",
      option_type=@cac.OptionType::String,
    )
    .option(
      "--limit <n>",
      "Maximum number of hits",
      default=@json.Json::number(10.0),
      option_type=@cac.OptionType::Number,
    )
    .option("--include-superseded", "Include soft-superseded memories")
    .option("--explain", "Include ranking signal breakdown")
    .option("--json", "Emit JSON results"),
  )

  ignore(
    cli
    .command(
      "context [query]",
      description="Assemble budget-bounded Markdown context",
    )
    .option("--boot", "Assemble compact session-boot context instead of query")
    .option(
      "--scope <p>",
      "Restrict context retrieval to mem:// URI prefix",
      option_type=@cac.OptionType::String,
    )
    .option(
      "--max-tokens <n>",
      "Maximum token budget (default 3000, or 1500 with --boot)",
      option_type=@cac.OptionType::Number,
    )
    .option(
      "--session-id <id>",
      "Session ID for recall deduplication",
      option_type=@cac.OptionType::String,
    )
    .option("--explain", "Include ranking signal breakdown"),
  )

  ignore(
    cli
    .command("read <uri>", description="Read memory by mem:// URI or #docid")
    .option(
      "--level <level>",
      "Detail level: l0 | l1 | l2",
      default=@json.Json::string("l2"),
      option_type=@cac.OptionType::String,
    )
    .option(
      "--start-line <n>",
      "1-based start line for l2 slice",
      option_type=@cac.OptionType::Number,
    )
    .option(
      "--end-line <m>",
      "1-based end line for l2 slice",
      option_type=@cac.OptionType::Number,
    ),
  )

  ignore(
    cli
    .command("ls [uri]", description="List registered mounts or memory tree")
    .option(
      "--depth <n>",
      "Listing recursion depth",
      default=@json.Json::number(2.0),
      option_type=@cac.OptionType::Number,
    ),
  )

  ignore(
    cli
    .command("remember <uri>", description="Persist a redacted atomic memory")
    .option(
      "--summary <s>",
      "Concise L0 summary",
      option_type=@cac.OptionType::String,
    )
    .option(
      "--category <c>",
      "Memory category (e.g. architecture, preferences, episodic)",
      option_type=@cac.OptionType::String,
    )
    .option(
      "--content <text>",
      "Markdown body text",
      option_type=@cac.OptionType::String,
    )
    .option(
      "--entities <csv>",
      "Comma-separated entity tags",
      option_type=@cac.OptionType::String,
    )
    .option(
      "--supersedes <uri>",
      "Prior mem:// URI soft-superseded by this note",
      option_type=@cac.OptionType::String,
    ),
  )

  ignore(
    cli
    .command("undo", description="Roll back recent memory write operations")
    .option(
      "--steps <n>",
      "Number of journal steps to undo",
      default=@json.Json::number(1.0),
      option_type=@cac.OptionType::Number,
    ),
  )

  ignore(
    cli
    .command("dream", description="Run offline memory consolidation & hygiene")
    .option("--apply", "Run Tier-2 consolidation (default is dry-run)")
    .option("--json", "Emit JSON report"),
  )

  ignore(
    cli.command(
      "cleanup",
      description="Sweep orphan temps, GC embedding cache, and vacuum SQLite",
    ),
  )

  ignore(
    cli.command(
      "pack-export <dest>",
      description="Export home vault to a .mempack ZIP64 archive",
    ),
  )

  ignore(
    cli.command(
      "pack-import <src> [dest_dir]",
      description="Import a .mempack archive into home vault or dest_dir",
    ),
  )

  ignore(
    cli.command(
      "add-url <url> <target_uri>",
      description="Fetch web page HTML, extract Markdown, and index as web_import",
    ),
  )

  cli
}

///|
pub fn resolve_home_dir(ctx : @cac.Context) -> String {
  match ctx.string("home") {
    Some(h) if !h.trim().is_empty() => @mem_vfs.normalize_local_path(h)
    _ => {
      let env = @ciallo_native.read_process_env()
      match env.get("CYRENE_HOME") {
        Some(h) if !h.trim().is_empty() => @mem_vfs.normalize_local_path(h)
        _ =>
          match env.get("MEM_HOME") {
            Some(h) if !h.trim().is_empty() => @mem_vfs.normalize_local_path(h)
            _ =>
              match env.get("USERPROFILE") {
                Some(up) if !up.trim().is_empty() =>
                  join_home_path(up, ".herta-ai/cyrene")
                _ =>
                  match env.get("HOME") {
                    Some(hm) if !hm.trim().is_empty() =>
                      join_home_path(hm, ".herta-ai/cyrene")
                    _ => ".herta-ai/cyrene"
                  }
              }
          }
      }
    }
  }
}

///|
async fn load_config_for_cli(
  home_dir : String,
  ctx : @cac.Context,
) -> @mem_core.CyreneConfig {
  let config_path = match ctx.string("config") {
    Some(p) if !p.trim().is_empty() => @mem_vfs.normalize_local_path(p)
    _ => join_home_path(home_dir, "config.toml")
  }
  let exists = @fs.exists(config_path) catch { _ => false }
  if !exists {
    return @mem_core.default_config()
  }
  let text = @mem_vfs.read_text_file(config_path)
  @mem_core.load_config_from_toml(text, @ciallo_native.read_process_env())
}

///|
async fn open_cli_engine(
  home_dir : String,
  config : @mem_core.CyreneConfig,
) -> @mem_engine.CyreneEngine {
  let norm_home = @mem_vfs.normalize_local_path(home_dir)
  let data_dir = @mem_vfs.normalize_local_path(
    config.resolve_data_dir(norm_home),
  )
  @fs.mkdir(data_dir, permission=0o755, recursive=true, allow_existing=true)
  @mem_engine.CyreneEngine::open(
    norm_home,
    daemon_db_path_for(norm_home, config),
    config,
    now_sec=now_epoch_sec(),
  )
}

///|
fn parse_csv_entities(raw : String?) -> Array[String] {
  match raw {
    None => []
    Some(s) => {
      let out : Array[String] = []
      for part in s.split(",") {
        let item = part.trim().to_owned()
        if !item.is_empty() && !out.contains(item) {
          out.push(item)
        }
      }
      out
    }
  }
}

///|
fn escape_toml_str(s : String) -> String {
  s
  .replace_all(old="\\", new="/")
  .replace_all(old="\"", new="\\\"")
  .replace_all(old="\r", new="")
  .replace_all(old="\n", new=" ")
}

///|
async fn persist_mount_in_config(
  home_dir : String,
  mount_alias : String,
  local_path : String,
  writable : Bool,
  context_desc : String,
) -> Unit {
  let config_path = join_home_path(home_dir, "config.toml")
  let existing = if (@fs.exists(config_path) catch { _ => false }) {
    @mem_vfs.read_text_file(config_path) catch {
      _ => ""
    }
  } else {
    ""
  }
  let section_header = "[mounts.\{mount_alias}]"
  if existing.contains(section_header) {
    return
  }
  let sb = StringBuilder()
  if !existing.trim().is_empty() {
    sb.write_string(existing.trim_end(chars="\n").to_owned())
    sb.write_string("\n\n")
  }
  sb.write_string("\{section_header}\n")
  sb.write_string("path = \"\{escape_toml_str(local_path)}\"\n")
  let w_str = if writable { "true" } else { "false" }
  sb.write_string("writable = \{w_str}\n")
  sb.write_string("context = \"\{escape_toml_str(context_desc)}\"\n")
  @mem_vfs.atomic_write_text(
    config_path,
    sb.to_string(),
    "mount_\{mount_alias}",
  )
}

///|
fn format_score_3_cli(v : Double) -> String {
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
async fn fetch_url_html(url : String) -> String {
  let raw_client = @ciallo_native.native_http_client(
    timeout_ms=15_000,
    follow_redirects=true,
    max_response_bytes=8_388_608L,
  )
  defer raw_client.close()
  let client : &@runtime.HttpClient = raw_client
  let req = @http.Request::Request(
    meth=@http.Method::Get,
    url~,
    headers=@http.Headers::Headers(entries=[
      ("accept", "text/html, text/plain, */*"),
      ("user-agent", "cyrene-mem/\{@mem_core.version()}"),
    ]),
    body=@http.Body::Empty,
  )
  let opts = @runtime.HttpSendOptions::HttpSendOptions(
    follow_redirects=true,
    total_timeout_ms=15_000,
    max_response_bytes=8_388_608L,
  )
  let resp = client.send_with_options(req, opts)
  if resp.status < 200 || resp.status >= 300 {
    fail("HTTP \{resp.status} fetching \{url}")
  }
  resp.body.read_all_text(max_bytes=8_388_608L)
}

///|
/// Asynchronous subcommand dispatcher invoked by `main` after `@cac.CAC::parse(run=false)`.
pub async fn dispatch_command(
  ctx : @cac.Context,
  bin_name~ : String = "mem",
) -> Unit {
  let home_dir = resolve_home_dir(ctx)

  match ctx.command_name {
    "mcp" => {
      let config = load_config_for_cli(home_dir, ctx)
      run_mcp_stdio(home_dir, config, direct=ctx.bool("direct"))
    }
    "daemon" => {
      let config = load_config_for_cli(home_dir, ctx)
      let port = ctx.int("port").unwrap_or(0)
      let idle_timeout_sec = ctx
        .int("idleTimeout")
        .unwrap_or(config.daemon.idle_exit_seconds)
      run_daemon(home_dir, config, port~, idle_timeout_sec~)
    }
    "stop" =>
      if stop_daemon(home_dir) {
        println("Stopped Cyrene daemon for \{home_dir}.")
      } else {
        println("No running Cyrene daemon found for \{home_dir}.")
      }
    "init" =>
      run_init_wizard(
        home_dir,
        non_interactive=ctx.bool("yes"),
        agent=ctx.string("agent").unwrap_or("claude-code"),
        memories_dir=ctx.string("memoriesDir").unwrap_or(""),
        data_dir=ctx.string("dataDir").unwrap_or(""),
        bin_name~,
      )
    "doctor" => {
      let config = load_config_for_cli(home_dir, ctx)
      run_doctor(home_dir, config, json_output=ctx.bool("json"))
    }
    "hook" => {
      let config = load_config_for_cli(home_dir, ctx) catch {
        _ => @mem_core.default_config()
      }
      let event = ctx.string("event").unwrap_or("")
      let agent = ctx.string("agent").unwrap_or("claude-code")
      let source = ctx.string("source").unwrap_or("startup")
      let transcript_path = ctx.string("transcript").unwrap_or("")
      let out_json = run_hook(
        home_dir,
        config,
        event,
        agent,
        source~,
        transcript_path~,
      )
      println(out_json)
    }
    "mount" => {
      let local_path = ctx.require_arg("path")
      let mount_alias = ctx.require_arg("alias")
      let writable = !ctx.bool("readonly")
      let context_desc = ctx.string("context").unwrap_or("")
      let config = load_config_for_cli(home_dir, ctx)
      let engine = open_cli_engine(home_dir, config)
      defer (@async.protect_from_cancel(() => engine.close()) catch { _ => () })
      let summary = engine.mount_directory(
        mount_alias,
        local_path,
        writable~,
        context_desc~,
        now_sec=now_epoch_sec(),
      )
      persist_mount_in_config(
        home_dir,
        mount_alias,
        @mem_vfs.normalize_local_path(local_path),
        writable,
        context_desc,
      )
      println(
        "Mounted '\{summary.mount_alias}' -> \{@mem_vfs.normalize_local_path(local_path)} (scanned=\{summary.scanned}, indexed=\{summary.indexed}, unchanged=\{summary.unchanged})",
      )
    }
    "sync" => {
      let config = load_config_for_cli(home_dir, ctx)
      let engine = open_cli_engine(home_dir, config)
      defer (@async.protect_from_cancel(() => engine.close()) catch { _ => () })
      let now = now_epoch_sec()
      let summaries = engine.sync_all(now)
      for s in summaries {
        println(
          "[\{s.mount_alias}] scanned=\{s.scanned} indexed=\{s.indexed} unchanged=\{s.unchanged} deleted=\{s.deleted} root_missing=\{s.root_missing}",
        )
      }
      if ctx.bool("embed") {
        let emb = engine.sync_embeddings(now)
        println(
          "[embeddings] processed=\{emb.processed} cached_skipped=\{emb.cached_skipped} failed=\{emb.failed}",
        )
      }
    }
    "search" => {
      let query = ctx.require_arg("query")
      let config = load_config_for_cli(home_dir, ctx)
      let engine = open_cli_engine(home_dir, config)
      defer (@async.protect_from_cancel(() => engine.close()) catch { _ => () })
      let hits = engine.search(
        query,
        path_prefix=ctx.string("scope").unwrap_or(""),
        include_superseded=ctx.bool("includeSuperseded"),
        limit=ctx.int("limit").unwrap_or(10),
        explain=ctx.bool("explain"),
        now_sec=now_epoch_sec(),
      )
      if ctx.bool("json") {
        let arr : Array[@json.Json] = Array(capacity=hits.length())
        for h in hits {
          arr.push(
            @json.Json::object(
              Map([
                ("uri", @json.Json::string(h.uri)),
                ("doc_id", @json.Json::string(h.doc_id)),
                ("l0_abstract", @json.Json::string(h.l0_abstract)),
                ("start_line", @json.Json::number(h.start_line.to_double())),
                ("end_line", @json.Json::number(h.end_line.to_double())),
                ("score", @json.Json::number(h.score)),
                ("origin", @json.Json::string(h.origin)),
                ("superseded", @json.Json::boolean(h.superseded)),
                ("explain", @json.Json::string(h.explain)),
              ]),
            ),
          )
        }
        println(@json.Json::array(arr).stringify(indent=2))
      } else if hits.is_empty() {
        println("No matching memories found.")
      } else {
        for i in 0..<hits.length() {
          let h = hits[i]
          let sup_tag = if h.superseded { " [superseded]" } else { "" }
          println(
            "\{i + 1}. \{h.uri} (#\{h.doc_id}) [L\{h.start_line}-L\{h.end_line}] (score=\{format_score_3_cli(h.score)})\{sup_tag}",
          )
          if !h.l0_abstract.is_empty() {
            println("   summary: \{h.l0_abstract}")
          }
          if !h.explain.is_empty() {
            println("   explain: \{h.explain}")
          }
        }
      }
    }
    "context" => {
      let config = load_config_for_cli(home_dir, ctx)
      let engine = open_cli_engine(home_dir, config)
      defer (@async.protect_from_cancel(() => engine.close()) catch { _ => () })
      let is_boot = ctx.bool("boot")
      if is_boot {
        let max_tokens = ctx.int("maxTokens").unwrap_or(1500)
        let md = engine.boot_context(max_tokens~, now_sec=now_epoch_sec())
        println(md)
      } else {
        let query = match ctx.arg("query") {
          Some(q) if !q.trim().is_empty() => q
          _ => fail("`mem context` requires <query> or `--boot`")
        }
        let max_tokens = ctx.int("maxTokens").unwrap_or(3000)
        let res = engine.context(
          [query],
          scope=ctx.string("scope").unwrap_or(""),
          max_tokens~,
          session_id=ctx.string("sessionId").unwrap_or(""),
          explain=ctx.bool("explain"),
          now_sec=now_epoch_sec(),
        )
        println(res.markdown)
      }
    }
    "read" => {
      let uri = ctx.require_arg("uri")
      let config = load_config_for_cli(home_dir, ctx)
      let engine = open_cli_engine(home_dir, config)
      defer (@async.protect_from_cancel(() => engine.close()) catch { _ => () })
      let items = engine.read(
        [uri],
        level=ctx.string("level").unwrap_or("l2"),
        start_line?=ctx.int("startLine"),
        end_line?=ctx.int("endLine"),
      )
      for it in items {
        if it.found {
          println(
            "## \{it.uri} (#\{it.doc_id}) [level: \{it.level}] [L\{it.start_line}-L\{it.end_line}/\{it.total_lines}]\n\{it.content}",
          )
        } else {
          println("Not found: \{it.error_message}")
          if !it.similar_uris.is_empty() {
            println("Similar URIs: " + it.similar_uris.join(", "))
          }
        }
      }
    }
    "ls" => {
      let config = load_config_for_cli(home_dir, ctx)
      let engine = open_cli_engine(home_dir, config)
      defer (@async.protect_from_cancel(() => engine.close()) catch { _ => () })
      let entries = engine.ls(
        uri_prefix=ctx.arg("uri").unwrap_or(""),
        depth=ctx.int("depth").unwrap_or(2),
      )
      if entries.is_empty() {
        println("No entries found.")
      } else {
        for e in entries {
          let label = if e.is_dir {
            "[dir] \{e.uri} (\{e.child_count} files)"
          } else {
            "[file] \{e.uri}"
          }
          if e.l0_abstract.is_empty() {
            println(label)
          } else {
            println("\{label} — \{e.l0_abstract}")
          }
        }
      }
    }
    "remember" => {
      let uri = ctx.require_arg("uri")
      let summary = match ctx.string("summary") {
        Some(s) if !s.trim().is_empty() => s
        _ => fail("`mem remember` requires `--summary <s>`")
      }
      let category = match ctx.string("category") {
        Some(c) if !c.trim().is_empty() => c
        _ => fail("`mem remember` requires `--category <c>`")
      }
      let content = match ctx.string("content") {
        Some(c) if !c.trim().is_empty() => c
        _ => summary
      }
      let entities = parse_csv_entities(ctx.string("entities"))
      let supersedes = ctx.string("supersedes")
      let config = load_config_for_cli(home_dir, ctx)
      let engine = open_cli_engine(home_dir, config)
      defer (@async.protect_from_cancel(() => engine.close()) catch { _ => () })
      let res = engine.remember(
        uri,
        summary,
        content,
        category,
        entities~,
        supersedes?,
        now_sec=now_epoch_sec(),
      )
      println("Remembered \{res.uri} (#\{res.doc_id})")
      if res.redacted_count > 0 {
        println("  redacted: \{res.redacted_count} secret(s)")
      }
      match res.superseded_uri {
        Some(old_u) => println("  superseded: \{old_u}")
        None => ()
      }
      match res.duplicate_warning {
        Some(warn) => println("  warning: \{warn}")
        None => ()
      }
    }
    "undo" => {
      let config = load_config_for_cli(home_dir, ctx)
      let engine = open_cli_engine(home_dir, config)
      defer (@async.protect_from_cancel(() => engine.close()) catch { _ => () })
      let res = engine.undo(
        steps=ctx.int("steps").unwrap_or(1),
        now_sec=now_epoch_sec(),
      )
      println("Undid \{res.undone_count} step(s).")
      if !res.restored_uris.is_empty() {
        println("  restored: " + res.restored_uris.join(", "))
      }
      if !res.removed_uris.is_empty() {
        println("  removed: " + res.removed_uris.join(", "))
      }
    }
    "dream" => {
      let config = load_config_for_cli(home_dir, ctx)
      let engine = open_cli_engine(home_dir, config)
      defer (@async.protect_from_cancel(() => engine.close()) catch { _ => () })
      let rep = engine.dream(
        dry_run=!ctx.bool("apply"),
        now_sec=now_epoch_sec(),
      )
      if ctx.bool("json") {
        let links_json = rep.missing_link_candidates.map(c => {
          @json.Json::object(
            Map([
              ("uri_a", @json.Json::string(c.uri_a)),
              ("uri_b", @json.Json::string(c.uri_b)),
              ("reason", @json.Json::string(c.reason)),
              ("score", @json.Json::number(c.score)),
            ]),
          )
        })
        let dups_json = rep.duplicate_candidates.map(d => {
          @json.Json::object(
            Map([
              ("uri_a", @json.Json::string(d.uri_a)),
              ("uri_b", @json.Json::string(d.uri_b)),
              ("similarity", @json.Json::number(d.similarity)),
            ]),
          )
        })
        let out = @json.Json::object(
          Map([
            ("dry_run", @json.Json::boolean(rep.dry_run)),
            (
              "stale_episodic_uris",
              @json.Json::array(
                rep.stale_episodic_uris.map(u => @json.Json::string(u)),
              ),
            ),
            (
              "dirty_derived_uris",
              @json.Json::array(
                rep.dirty_derived_uris.map(u => @json.Json::string(u)),
              ),
            ),
            ("missing_link_candidates", @json.Json::array(links_json)),
            ("duplicate_candidates", @json.Json::array(dups_json)),
            (
              "tier2_summaries",
              @json.Json::array(
                rep.tier2_summaries.map(s => @json.Json::string(s)),
              ),
            ),
          ]),
        )
        println(out.stringify(indent=2))
      } else {
        println(
          "Dream report (dry_run=\{rep.dry_run}): stale=\{rep.stale_episodic_uris.length()}, dirty_derived=\{rep.dirty_derived_uris.length()}, link_candidates=\{rep.missing_link_candidates.length()}, duplicate_candidates=\{rep.duplicate_candidates.length()}",
        )
        for s in rep.tier2_summaries {
          println("  - \{s}")
        }
      }
    }
    "cleanup" => {
      let config = load_config_for_cli(home_dir, ctx)
      let engine = open_cli_engine(home_dir, config)
      defer (@async.protect_from_cancel(() => engine.close()) catch { _ => () })
      let pruned = engine.cleanup()
      println(
        "Cleanup complete (pruned \{pruned} unreferenced embedding cache row(s)).",
      )
    }
    "pack-export" => {
      let dest = ctx.require_arg("dest")
      let count = @mem_vfs.export_mempack(
        home_dir,
        dest,
        @mem_vfs.IgnoreMatcher::default(),
      )
      println("Exported \{count} file(s) from \{home_dir} -> \{dest}")
    }
    "pack-import" => {
      let src = ctx.require_arg("src")
      let target_dir = match ctx.arg("dest_dir") {
        Some(d) if !d.trim().is_empty() => @mem_vfs.normalize_local_path(d)
        _ => home_dir
      }
      let count = @mem_vfs.import_mempack(src, target_dir)
      if target_dir == home_dir {
        let config = load_config_for_cli(home_dir, ctx)
        let engine = open_cli_engine(home_dir, config)
        defer (@async.protect_from_cancel(() => engine.close()) catch {
          _ => ()
        })
        ignore(engine.sync_all(now_epoch_sec()))
      }
      println("Imported \{count} file(s) from \{src} -> \{target_dir}")
    }
    "add-url" => {
      let url = ctx.require_arg("url")
      let target_uri = ctx.require_arg("target_uri")
      let html = fetch_url_html(url)
      let config = load_config_for_cli(home_dir, ctx)
      let engine = open_cli_engine(home_dir, config)
      defer (@async.protect_from_cancel(() => engine.close()) catch { _ => () })
      let res = engine.add_url_html(
        url,
        html,
        target_uri,
        now_sec=now_epoch_sec(),
      )
      println(
        "Imported \{url} -> \{res.uri} (#\{res.doc_id}, redacted=\{res.redacted_count})",
      )
    }
    other => fail("Unknown command: \{other}")
  }
}
