///|
test "build_cli parses subcommands and options with run=false" {
  let cli = build_cli()

  // 1. mcp --direct --home /tmp/m
  match cli.parse(argv=["mcp", "--direct", "--home", "/tmp/m"], run=false) {
    @cac.ParseOutcome::Matched(ctx) => {
      assert_eq(ctx.command_name, "mcp")
      assert_eq(ctx.bool("direct"), true)
      assert_eq(ctx.string("home"), Some("/tmp/m"))
    }
    _ => fail("expected Matched for mcp")
  }

  // 2. search with scope, limit, include-superseded, explain, json
  match
    cli.parse(
      argv=[
        "search", "hybrid rrf", "--scope", "mem://~/", "--limit", "5", "--include-superseded",
        "--explain", "--json",
      ],
      run=false,
    ) {
    @cac.ParseOutcome::Matched(ctx) => {
      assert_eq(ctx.command_name, "search")
      assert_eq(ctx.arg("query"), Some("hybrid rrf"))
      assert_eq(ctx.string("scope"), Some("mem://~/"))
      assert_eq(ctx.int("limit"), Some(5))
      assert_eq(ctx.bool("includeSuperseded"), true)
      assert_eq(ctx.bool("explain"), true)
      assert_eq(ctx.bool("json"), true)
    }
    _ => fail("expected Matched for search")
  }

  // 3. context --boot --max-tokens 1500
  match
    cli.parse(argv=["context", "--boot", "--max-tokens", "1500"], run=false) {
    @cac.ParseOutcome::Matched(ctx) => {
      assert_eq(ctx.command_name, "context")
      assert_eq(ctx.bool("boot"), true)
      assert_eq(ctx.int("maxTokens"), Some(1500))
      assert_eq(ctx.arg("query"), None)
    }
    _ => fail("expected Matched for context --boot")
  }

  // 4. remember with summary, category, content, entities, supersedes
  match
    cli.parse(
      argv=[
        "remember", "mem://~/memories/arch/daemon.md", "--summary", "Auto-daemon",
        "--category", "architecture", "--content", "Details here", "--entities",
        "daemon,sqlite", "--supersedes", "mem://~/memories/arch/old.md",
      ],
      run=false,
    ) {
    @cac.ParseOutcome::Matched(ctx) => {
      assert_eq(ctx.command_name, "remember")
      assert_eq(ctx.arg("uri"), Some("mem://~/memories/arch/daemon.md"))
      assert_eq(ctx.string("summary"), Some("Auto-daemon"))
      assert_eq(ctx.string("category"), Some("architecture"))
      assert_eq(ctx.string("content"), Some("Details here"))
      assert_eq(ctx.string("entities"), Some("daemon,sqlite"))
      assert_eq(ctx.string("supersedes"), Some("mem://~/memories/arch/old.md"))
    }
    _ => fail("expected Matched for remember")
  }

  // 5. hook --event session-start --agent claude-code --source compact
  match
    cli.parse(
      argv=[
        "hook", "--event", "session-start", "--agent", "claude-code", "--source",
        "compact",
      ],
      run=false,
    ) {
    @cac.ParseOutcome::Matched(ctx) => {
      assert_eq(ctx.command_name, "hook")
      assert_eq(ctx.string("event"), Some("session-start"))
      assert_eq(ctx.string("agent"), Some("claude-code"))
      assert_eq(ctx.string("source"), Some("compact"))
    }
    _ => fail("expected Matched for hook")
  }

  // 6. dream --apply --json
  match cli.parse(argv=["dream", "--apply", "--json"], run=false) {
    @cac.ParseOutcome::Matched(ctx) => {
      assert_eq(ctx.command_name, "dream")
      assert_eq(ctx.bool("apply"), true)
      assert_eq(ctx.bool("json"), true)
    }
    _ => fail("expected Matched for dream")
  }
}

///|
test "upsert_managed_block skips markers inside closed Markdown code fences and is idempotent" {
  let doc =
    #|# Agent Guide
    #|
    #|Example docs showing markers inside a code fence:
    #|
    #|```markdown
    #|<!-- cyrene:start -->
    #|DO NOT TOUCH THIS FENCED EXAMPLE
    #|<!-- cyrene:end -->
    #|```
    #|
    #|Real section below:
    #|
    #|<!-- cyrene:start -->
    #|OLD BODY
    #|<!-- cyrene:end -->
    #|
    #|Footer text.
    #|

  let updated = upsert_managed_block(doc, "NEW BODY LINE 1\nNEW BODY LINE 2")
  assert_true(updated.contains("DO NOT TOUCH THIS FENCED EXAMPLE"))
  assert_true(updated.contains("NEW BODY LINE 1\nNEW BODY LINE 2"))
  assert_false(updated.contains("OLD BODY"))
  assert_true(updated.contains("Footer text."))

  // Idempotent on second application
  let updated_again = upsert_managed_block(
    updated, "NEW BODY LINE 1\nNEW BODY LINE 2",
  )
  assert_eq(updated_again, updated)

  // Appends cleanly when only fenced markers exist
  let fenced_only =
    #|# Guide
    #|
    #|~~~md
    #|<!-- cyrene:start -->
    #|quoted example
    #|<!-- cyrene:end -->
    #|~~~
    #|
  let appended = upsert_managed_block(fenced_only, "LIVE BLOCK")
  assert_true(appended.contains("quoted example"))
  assert_true(appended.contains("LIVE BLOCK"))
  assert_eq(upsert_managed_block(appended, "LIVE BLOCK"), appended)
}

///|
test "render_skill_md stays compact under 400 tokens with all 5 writing rules" {
  let skill = render_skill_md()
  let tokens = @mem_core.estimate_tokens(skill)
  assert_true(tokens > 0 && tokens < 400)
  assert_true(skill.contains("1500"))
  assert_true(skill.contains("YYYY-MM-DD"))
  assert_true(skill.contains("supersedes"))
}

///|
test "extract_last_turn_from_jsonl tolerates malformed lines and skips tool_result user frames" {
  let jsonl =
    #|{"type":"user","message":{"role":"user","content":"First question"}}
    #|NOT VALID JSON {{{ broken line
    #|{"type":"assistant","message":{"role":"assistant","content":"First answer"}}
    #|{"type":"user","message":{"role":"user","content":"Please refactor cmd/mem daemon lifecycle"}}
    #|{"type":"assistant","message":{"role":"assistant","content":[{"type":"tool_use","id":"t1","name":"read_file"}]}}
    #|{"type":"user","message":{"role":"user","content":[{"type":"tool_result","tool_use_id":"t1","content":"file contents here"}]}}
    #|{"broken_json":
    #|{"type":"assistant","message":{"role":"assistant","content":[{"type":"text","text":"Refactored daemon.mbt with graceful shutdown."}]}}
    #|

  let (user_opt, asst_opt) = extract_last_turn_from_jsonl(jsonl)
  assert_eq(user_opt, Some("Please refactor cmd/mem daemon lifecycle"))
  assert_eq(asst_opt, Some("Refactored daemon.mbt with graceful shutdown."))
}

///|
async test "run_init_wizard creates profile.md, config.toml, SKILL.md and run_hook returns valid Claude Code JSON" {
  let tmp = @fs.tmpdir(prefix="cyrene_cmd_init_")
  defer (@async.protect_from_cancel(() => {
    @fs.remove(tmp, recursive=true, allow_missing=true)
  }) catch {
    _ => ()
  })

  let vt = @clack.VirtualTerminal([], tty=false)
  let session = @clack.Session(
    term=vt,
    non_interactive=@clack.NonInteractivePolicy::UseDefaults,
  )
  run_init_wizard(tmp, non_interactive=true, agent="claude-code", session~)

  let profile_path = join_home_path(tmp, "memories/profile.md")
  let config_path = join_home_path(tmp, "config.toml")
  let skill_path = join_home_path(tmp, "skills/cyrene-memory/SKILL.md")
  assert_true(@fs.exists(profile_path))
  assert_true(@fs.exists(config_path))
  assert_true(@fs.exists(skill_path))

  // Config written by init must parse cleanly with mem-core
  let cfg_text = @mem_vfs.read_text_file(config_path)
  let cfg = @mem_core.load_config_from_toml(cfg_text, Map([]))
  assert_eq(cfg.daemon.host, "127.0.0.1")

  // Hook session-start must return valid Claude Code hookSpecificOutput JSON
  let hook_out = run_hook(tmp, cfg, "session-start", "claude-code")
  let parsed = @json.parse(hook_out)
  match parsed {
    @json.Json::Object(root) =>
      match root.get("hookSpecificOutput") {
        Some(@json.Json::Object(hso)) => {
          assert_eq(
            hso.get("hookEventName"),
            Some(@json.Json::string("SessionStart")),
          )
          match hso.get("additionalContext") {
            Some(@json.Json::String(ctx_str)) =>
              assert_true(ctx_str.contains("Cyrene Boot Context"))
            _ => fail("expected non-empty additionalContext")
          }
        }
        _ => fail("expected hookSpecificOutput object")
      }
    _ => fail("expected JSON object from run_hook")
  }

  // Post-compaction hook injects Post-Compaction Anchor
  let compact_out = run_hook(
    tmp,
    cfg,
    "session-start",
    "claude-code",
    source="compact",
  )
  assert_true(compact_out.contains("Post-Compaction Anchor"))
}

///|
async test "RollingFileSink writes log lines and rotates to .1 when exceeding max_bytes" {
  let tmp = @fs.tmpdir(prefix="cyrene_cmd_log_")
  defer (@async.protect_from_cancel(() => {
    @fs.remove(tmp, recursive=true, allow_missing=true)
  }) catch {
    _ => ()
  })

  let log_path = join_home_path(tmp, "daemon.log")
  let rotated_path = log_path + ".1"
  let logger = make_daemon_logger(log_path, max_bytes=120L)
  logger.info("first-log-entry-with-enough-bytes-to-fill-buffer-111111111111")
  logger.info("second-log-entry-with-enough-bytes-to-trigger-rotation-222222")
  logger.info("third-log-entry-after-rotation-333333333333333333333333333333")

  assert_true(@fs.exists(log_path))
  assert_true(@fs.exists(rotated_path))
  let current_text = @mem_vfs.read_text_file(log_path)
  let rotated_text = @mem_vfs.read_text_file(rotated_path)
  assert_true(current_text.contains("third-log-entry"))
  assert_true(!rotated_text.is_empty())
}
