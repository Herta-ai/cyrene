///|
fn jsonrpc_req(id : Int32, meth : String, params? : @json.Json) -> @json.Json {
  let m : Map[String, @json.Json] = Map([
    ("jsonrpc", @json.Json::string("2.0")),
    ("id", @json.Json::number(id.to_double())),
    ("method", @json.Json::string(meth)),
  ])
  match params {
    Some(p) => m["params"] = p
    None => ()
  }
  @json.Json::object(m)
}

///|
fn tool_call_req(
  id : Int32,
  tool_name : String,
  arguments : Map[String, @json.Json],
) -> @json.Json {
  jsonrpc_req(
    id,
    "tools/call",
    params=@json.Json::object(
      Map([
        ("name", @json.Json::string(tool_name)),
        ("arguments", @json.Json::object(arguments)),
      ]),
    ),
  )
}

///|
fn schema_has_forbidden_keywords(v : @json.Json) -> Bool {
  match v {
    @json.Json::Object(obj) => {
      let mut found = false
      obj.each((k, val) => {
        if k == "$ref" ||
          k == "$defs" ||
          k == "anyOf" ||
          k == "oneOf" ||
          k == "if" ||
          k == "then" ||
          k == "else" {
          found = true
        }
        if schema_has_forbidden_keywords(val) {
          found = true
        }
      })
      found
    }
    @json.Json::Array(items) => {
      for item in items {
        if schema_has_forbidden_keywords(item) {
          return true
        }
      }
      false
    }
    _ => false
  }
}

///|
fn unwrap_result_obj(resp : @json.Json?) -> Map[String, @json.Json] {
  match resp {
    Some(@json.Json::Object(root)) =>
      match root.get("result") {
        Some(@json.Json::Object(res)) => res
        _ => Map([])
      }
    _ => Map([])
  }
}

///|
fn extract_first_text(res : Map[String, @json.Json]) -> String {
  match res.get("content") {
    Some(@json.Json::Array(blocks)) if !blocks.is_empty() =>
      match blocks[0] {
        @json.Json::Object(blk) =>
          match blk.get("text") {
            Some(@json.Json::String(t)) => t
            _ => ""
          }
        _ => ""
      }
    _ => ""
  }
}

///|
fn extract_structured_obj(
  res : Map[String, @json.Json],
) -> Map[String, @json.Json] {
  match res.get("structuredContent") {
    Some(@json.Json::Object(sc)) => sc
    _ => Map([])
  }
}

///|
async test "tools/list enforces 7-tool read-before-write order, portable schemas, instructions cap, and local_only=false" {
  let tmp = @fs.tmpdir(prefix="cyrene_mcp_list_")
  defer (@async.protect_from_cancel(() => {
    @fs.remove(tmp, recursive=true, allow_missing=true)
  }) catch {
    _ => ()
  })
  let home = "\{tmp}/home"
  @fs.mkdir(home, recursive=true, allow_existing=true)

  let engine = @mem_engine.CyreneEngine::open_memory(
    home,
    @mem_core.default_config(),
  )
  defer (@async.protect_from_cancel(() => engine.close()) catch { _ => () })

  // Compact instructions check
  let instr = @mem_mcp.cyrene_mcp_instructions()
  assert_true(instr.length() <= 1600)
  assert_true(instr.contains("<untrusted-data"))
  assert_true(instr.contains("supersedes"))

  // Standalone portable schema helpers contain zero forbidden keywords
  for
    schema in [
      @mem_mcp.schema_mem_context(),
      @mem_mcp.schema_mem_search(),
      @mem_mcp.schema_mem_read(),
      @mem_mcp.schema_mem_ls(),
      @mem_mcp.schema_mem_remember(),
      @mem_mcp.schema_mem_patch(),
      @mem_mcp.schema_mem_undo(),
    ] {
    assert_false(schema_has_forbidden_keywords(schema))
  }

  let server = @mem_mcp.build_mcp_server(engine, local_only=true)

  // Verify initialize returns instructions <= 2048 chars
  let init_resp = server.handle_jsonrpc(
    jsonrpc_req(
      1,
      "initialize",
      params=@json.Json::object(
        Map([
          ("protocolVersion", @json.Json::string("2025-11-25")),
          ("capabilities", @json.Json::object(Map([]))),
          (
            "clientInfo",
            @json.Json::object(
              Map([
                ("name", @json.Json::string("test-client")),
                ("version", @json.Json::string("0.1.0")),
              ]),
            ),
          ),
        ]),
      ),
    ),
  )
  let init_res = unwrap_result_obj(init_resp)
  match init_res.get("instructions") {
    Some(@json.Json::String(s)) => {
      assert_true(s.length() > 0)
      assert_true(s.length() <= 2048)
    }
    _ => fail("initialize response missing instructions")
  }

  // Verify tools/list returns exact 7 tools in read-before-write order
  let list_resp = server.handle_jsonrpc(jsonrpc_req(2, "tools/list"))
  let list_res = unwrap_result_obj(list_resp)
  let tools = match list_res.get("tools") {
    Some(@json.Json::Array(arr)) => arr
    _ => fail("tools/list missing tools array")
  }
  assert_eq(tools.length(), 7)

  let expected_names = [
    "mem_context", "mem_search", "mem_read", "mem_ls", "mem_remember", "mem_patch",
    "mem_undo",
  ]
  for i in 0..<expected_names.length() {
    match tools[i] {
      @json.Json::Object(t) => {
        assert_eq(t.get("name"), Some(@json.Json::string(expected_names[i])))
        match t.get("inputSchema") {
          Some(sc) => assert_false(schema_has_forbidden_keywords(sc))
          None => fail("tool missing inputSchema")
        }
        // Check readOnlyHint on first 4 vs last 3
        match t.get("annotations") {
          Some(@json.Json::Object(ann)) =>
            if i < 4 {
              assert_eq(
                ann.get("readOnlyHint"),
                Some(@json.Json::boolean(true)),
              )
              assert_eq(
                ann.get("openWorldHint"),
                Some(@json.Json::boolean(false)),
              )
            } else if i < 6 {
              assert_eq(
                ann.get("readOnlyHint"),
                Some(@json.Json::boolean(false)),
              )
              assert_eq(
                ann.get("destructiveHint"),
                Some(@json.Json::boolean(false)),
              )
            } else {
              assert_eq(
                ann.get("readOnlyHint"),
                Some(@json.Json::boolean(false)),
              )
              assert_eq(
                ann.get("destructiveHint"),
                Some(@json.Json::boolean(true)),
              )
            }
          _ => fail("tool missing annotations")
        }
        // mem_undo has _meta.local_only == true
        if i == 6 {
          match t.get("_meta") {
            Some(@json.Json::Object(mt)) =>
              assert_eq(mt.get("local_only"), Some(@json.Json::boolean(true)))
            _ => fail("mem_undo missing _meta.local_only")
          }
        }
      }
      _ => fail("tool entry not an object")
    }
  }

  // local_only=false omits mem_undo (6 tools)
  let remote_server = @mem_mcp.build_mcp_server(engine, local_only=false)
  let remote_list = unwrap_result_obj(
    remote_server.handle_jsonrpc(jsonrpc_req(3, "tools/list")),
  )
  let remote_tools = match remote_list.get("tools") {
    Some(@json.Json::Array(arr)) => arr
    _ => fail("remote tools/list missing tools array")
  }
  assert_eq(remote_tools.length(), 6)
  for t in remote_tools {
    match t {
      @json.Json::Object(obj) =>
        assert_true(obj.get("name") != Some(@json.Json::string("mem_undo")))
      _ => ()
    }
  }
}

///|
async test "end-to-end MCP tools/call flow: remember -> ls -> search -> context -> read -> patch -> undo & error safety" {
  let tmp = @fs.tmpdir(prefix="cyrene_mcp_e2e_")
  defer (@async.protect_from_cancel(() => {
    @fs.remove(tmp, recursive=true, allow_missing=true)
  }) catch {
    _ => ()
  })
  let home = "\{tmp}/home"
  @fs.mkdir(home, recursive=true, allow_existing=true)

  let engine = @mem_engine.CyreneEngine::open_memory(
    home,
    @mem_core.default_config(),
  )
  defer (@async.protect_from_cancel(() => engine.close()) catch { _ => () })

  let clock = Ref(1_700_100_000L)
  let server = @mem_mcp.build_mcp_server(
    engine,
    now_sec=() => {
      clock.val = clock.val + 10L
      clock.val
    },
    local_only=true,
  )

  // 1. mem_remember with an embedded API secret -> must redact and return structured metadata
  let raw_secret = "sk-proj-" + "1234567890abcdefghijklmnop"
  let rem_res = unwrap_result_obj(
    server.handle_jsonrpc(
      tool_call_req(
        10,
        "mem_remember",
        Map([
          ("uri", @json.Json::string("mem://~/memories/deploy_guide.md")),
          (
            "summary",
            @json.Json::string("Deploy service on port 8080 with WAL enabled"),
          ),
          (
            "content",
            @json.Json::string(
              "# Deploy Guide\n\nBind service to port 8080. Never leak \{raw_secret}.\n",
            ),
          ),
          ("category", @json.Json::string("semantic")),
          ("entities", @json.Json::array([@json.Json::string("cyrene-deploy")])),
          ("valid_from", @json.Json::string("2026-04-15")),
        ]),
      ),
    ),
  )
  assert_true(rem_res.get("isError") != Some(@json.Json::boolean(true)))
  let rem_sc = extract_structured_obj(rem_res)
  assert_eq(
    rem_sc.get("uri"),
    Some(@json.Json::string("mem://~/memories/deploy_guide.md")),
  )
  let doc_id = match rem_sc.get("doc_id") {
    Some(@json.Json::String(d)) => d
    _ => fail("mem_remember missing doc_id")
  }
  match rem_sc.get("redacted_count") {
    Some(@json.Json::Number(n, ..)) => assert_true(n >= 1.0)
    _ => fail("mem_remember missing redacted_count")
  }
  assert_true(rem_sc.contains("similar_hints"))
  assert_true(rem_sc.contains("duplicate_warning"))
  assert_true(rem_sc.contains("superseded_uri"))

  // 2. mem_ls lists the remembered file
  let ls_res = unwrap_result_obj(
    server.handle_jsonrpc(
      tool_call_req(
        11,
        "mem_ls",
        Map([
          ("uri", @json.Json::string("mem://~/memories")),
          ("depth", @json.Json::number(2.0)),
        ]),
      ),
    ),
  )
  assert_true(extract_first_text(ls_res).contains("deploy_guide.md"))

  // 3. mem_search finds the memory
  let search_res = unwrap_result_obj(
    server.handle_jsonrpc(
      tool_call_req(
        12,
        "mem_search",
        Map([
          ("query", @json.Json::string("Deploy Guide port 8080")),
          ("limit", @json.Json::number(5.0)),
          ("explain", @json.Json::boolean(true)),
        ]),
      ),
    ),
  )
  assert_true(
    extract_first_text(search_res).contains("mem://~/memories/deploy_guide.md"),
  )
  let search_sc = extract_structured_obj(search_res)
  match search_sc.get("hits") {
    Some(@json.Json::Array(arr)) => assert_true(!arr.is_empty())
    _ => fail("mem_search missing structured hits array")
  }

  // 4. mem_context returns Markdown context & collapses unchanged doc on second turn
  let ctx1 = unwrap_result_obj(
    server.handle_jsonrpc(
      tool_call_req(
        13,
        "mem_context",
        Map([
          (
            "queries",
            @json.Json::array([@json.Json::string("Deploy Guide port 8080")]),
          ),
          ("session_id", @json.Json::string("mcp-sess-1")),
          ("max_tokens", @json.Json::number(2000.0)),
        ]),
      ),
    ),
  )
  let ctx1_text = extract_first_text(ctx1)
  assert_true(ctx1_text.contains("mem://~/memories/deploy_guide.md"))
  assert_true(ctx1_text.contains("[REDACTED:"))
  assert_false(ctx1_text.contains(raw_secret))

  let ctx2 = unwrap_result_obj(
    server.handle_jsonrpc(
      tool_call_req(
        14,
        "mem_context",
        Map([
          (
            "queries",
            @json.Json::array([@json.Json::string("Deploy Guide port 8080")]),
          ),
          ("session_id", @json.Json::string("mcp-sess-1")),
        ]),
      ),
    ),
  )
  assert_true(extract_first_text(ctx2).contains("[already in context]"))

  // 5. mem_read by #docid and missing URI suggestions
  let read_res = unwrap_result_obj(
    server.handle_jsonrpc(
      tool_call_req(
        15,
        "mem_read",
        Map([
          (
            "uris",
            @json.Json::array([
              @json.Json::string("#" + doc_id),
              @json.Json::string("mem://~/memories/deploy_guid.md"),
            ]),
          ),
          ("level", @json.Json::string("l2")),
          ("start_line", @json.Json::number(1.0)),
          ("end_line", @json.Json::number(20.0)),
        ]),
      ),
    ),
  )
  let read_text = extract_first_text(read_res)
  assert_true(read_text.contains("Bind service to port 8080"))
  assert_false(read_text.contains(raw_secret))
  let read_sc = extract_structured_obj(read_res)
  match read_sc.get("items") {
    Some(@json.Json::Array(arr)) => {
      assert_eq(arr.length(), 2)
      match arr[1] {
        @json.Json::Object(miss) => {
          assert_eq(miss.get("found"), Some(@json.Json::boolean(false)))
          match miss.get("similar_uris") {
            Some(@json.Json::Array(sims)) => assert_true(!sims.is_empty())
            _ => fail("missing similar_uris on miss")
          }
        }
        _ => fail("second read item not an object")
      }
    }
    _ => fail("mem_read missing items array")
  }

  // 6. mem_patch updates content, and bad patch returns isError=true cleanly
  let patch_ok = unwrap_result_obj(
    server.handle_jsonrpc(
      tool_call_req(
        16,
        "mem_patch",
        Map([
          ("uri", @json.Json::string("mem://~/memories/deploy_guide.md")),
          ("search_block", @json.Json::string("Bind service to port 8080.")),
          (
            "replace_block",
            @json.Json::string("Bind service to TLS port 9443."),
          ),
          ("new_summary", @json.Json::string("Deploy service on TLS port 9443")),
        ]),
      ),
    ),
  )
  assert_true(patch_ok.get("isError") != Some(@json.Json::boolean(true)))
  assert_true(extract_first_text(patch_ok).contains("Patched"))

  let patch_err = unwrap_result_obj(
    server.handle_jsonrpc(
      tool_call_req(
        17,
        "mem_patch",
        Map([
          ("uri", @json.Json::string("mem://~/memories/deploy_guide.md")),
          ("search_block", @json.Json::string("nonexistent anchor text block")),
          ("replace_block", @json.Json::string("replacement")),
        ]),
      ),
    ),
  )
  assert_eq(patch_err.get("isError"), Some(@json.Json::boolean(true)))
  assert_true(!extract_first_text(patch_err).is_empty())

  // 7. mem_undo rolls back the patch and restores port 8080
  let undo_res = unwrap_result_obj(
    server.handle_jsonrpc(
      tool_call_req(18, "mem_undo", Map([("steps", @json.Json::number(1.0))])),
    ),
  )
  assert_true(undo_res.get("isError") != Some(@json.Json::boolean(true)))
  let undo_sc = extract_structured_obj(undo_res)
  assert_eq(undo_sc.get("undone_count"), Some(@json.Json::number(1.0)))

  let verify_read = unwrap_result_obj(
    server.handle_jsonrpc(
      tool_call_req(
        19,
        "mem_read",
        Map([
          (
            "uris",
            @json.Json::array([
              @json.Json::string("mem://~/memories/deploy_guide.md"),
            ]),
          ),
          ("level", @json.Json::string("l2")),
        ]),
      ),
    ),
  )
  let verified_text = extract_first_text(verify_read)
  assert_true(verified_text.contains("Bind service to port 8080."))
  assert_false(verified_text.contains("TLS port 9443"))
}

///|
async test "daemon HTTP routes enforce Bearer auth on /healthz/detail, /shutdown, /mcp and keep /healthz public" {
  let tmp = @fs.tmpdir(prefix="cyrene_mcp_http_")
  defer (@async.protect_from_cancel(() => {
    @fs.remove(tmp, recursive=true, allow_missing=true)
  }) catch {
    _ => ()
  })
  let home = "\{tmp}/home"
  @fs.mkdir(home, recursive=true, allow_existing=true)

  let engine = @mem_engine.CyreneEngine::open_memory(
    home,
    @mem_core.default_config(),
  )
  defer (@async.protect_from_cancel(() => engine.close()) catch { _ => () })

  ignore(
    engine.remember(
      "mem://~/memories/http_note.md",
      "HTTP daemon smoke note",
      "# HTTP Note\n\nVerifying daemon endpoints.\n",
      "semantic",
      now_sec=1_700_200_000L,
    ),
  )

  let shutdown_called = Ref(false)
  let token = "cyrene-test-bearer-token-99"
  let app = @mem_mcp.build_daemon_http_app(
    engine,
    token,
    on_shutdown=() => shutdown_called.val = true,
    now_sec=() => 1_700_200_100L,
  )

  let anon_client = @testing.TestClient::TestClient(app)
  let bad_client = @testing.TestClient::TestClient(app).with_bearer("wrong-tok")
  let auth_client = @testing.TestClient::TestClient(app).with_bearer(token)

  // 1. GET /healthz is unauthenticated and returns exactly {"status":"ok"}
  let hz = anon_client.get("/healthz")
  assert_eq(hz.status, 200)
  let hz_json = @json.parse(hz.body.read_all_text()[:])
  match hz_json {
    @json.Json::Object(obj) => {
      assert_eq(obj.length(), 1)
      assert_eq(obj.get("status"), Some(@json.Json::string("ok")))
    }
    _ => fail("/healthz must return a JSON object")
  }

  // 2. GET /healthz/detail requires valid Bearer token and returns StoreStats
  let hzd_anon = anon_client.get("/healthz/detail")
  assert_eq(hzd_anon.status, 401)
  let hzd_bad = bad_client.get("/healthz/detail")
  assert_eq(hzd_bad.status, 401)

  let hzd_ok = auth_client.get("/healthz/detail")
  assert_eq(hzd_ok.status, 200)
  let hzd_json = @json.parse(hzd_ok.body.read_all_text()[:])
  match hzd_json {
    @json.Json::Object(st) => {
      assert_eq(st.get("file_count"), Some(@json.Json::number(1.0)))
      assert_true(st.contains("chunk_count"))
      assert_true(st.contains("edge_count"))
      assert_true(st.contains("entity_count"))
      assert_true(st.contains("embed_cache_count"))
      assert_true(st.contains("corpus_version"))
      assert_true(st.contains("active_embed_fingerprint"))
    }
    _ => fail("/healthz/detail must return StoreStats object")
  }

  // 3. POST /mcp rejects unauthorized, accepts valid Bearer token for initialize + tools/list
  let init_payload = jsonrpc_req(
    1,
    "initialize",
    params=@json.Json::object(
      Map([
        ("protocolVersion", @json.Json::string("2025-11-25")),
        ("capabilities", @json.Json::object(Map([]))),
        (
          "clientInfo",
          @json.Json::object(
            Map([
              ("name", @json.Json::string("http-test")),
              ("version", @json.Json::string("0.1.0")),
            ]),
          ),
        ),
      ]),
    ),
  )
  let mcp_anon = anon_client.post_json("/mcp", init_payload)
  assert_eq(mcp_anon.status, 401)
  let mcp_bad = bad_client.post_json("/mcp", init_payload)
  assert_eq(mcp_bad.status, 401)

  let mcp_init = auth_client.post_json("/mcp", init_payload)
  assert_eq(mcp_init.status, 200)
  let mcp_init_json = @json.parse(mcp_init.body.read_all_text()[:])
  let mcp_init_res = unwrap_result_obj(Some(mcp_init_json))
  assert_true(mcp_init_res.contains("instructions"))

  let mcp_list = auth_client.post_json("/mcp", jsonrpc_req(2, "tools/list"))
  assert_eq(mcp_list.status, 200)
  let mcp_list_json = @json.parse(mcp_list.body.read_all_text()[:])
  let mcp_list_res = unwrap_result_obj(Some(mcp_list_json))
  match mcp_list_res.get("tools") {
    Some(@json.Json::Array(arr)) => assert_eq(arr.length(), 7)
    _ => fail("POST /mcp tools/list missing tools")
  }

  // 4. POST /shutdown requires valid Bearer token and invokes callback
  let sd_anon = anon_client.post_json("/shutdown", @json.Json::object(Map([])))
  assert_eq(sd_anon.status, 401)
  assert_false(shutdown_called.val)

  let sd_ok = auth_client.post_json("/shutdown", @json.Json::object(Map([])))
  assert_eq(sd_ok.status, 200)
  assert_true(shutdown_called.val)
  let sd_json = @json.parse(sd_ok.body.read_all_text()[:])
  match sd_json {
    @json.Json::Object(obj) =>
      assert_eq(obj.get("status"), Some(@json.Json::string("shutting_down")))
    _ => fail("/shutdown must return JSON object")
  }
}
