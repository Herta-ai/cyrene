///|
/// Persisted local daemon discovery metadata written atomically to `<home_dir>/daemon.json`.
#derive(Eq, Debug)
pub(all) struct DaemonState {
  pid : Int32
  port : Int32
  token : String
  exe_path : String
  started_at : Int64
}

///|
pub fn DaemonState::to_json(self : DaemonState) -> @json.Json {
  @json.Json::object(
    Map([
      ("pid", @json.Json::number(self.pid.to_double())),
      ("port", @json.Json::number(self.port.to_double())),
      ("token", @json.Json::string(self.token)),
      ("exe_path", @json.Json::string(self.exe_path)),
      ("started_at", @json.Json::number(self.started_at.to_double())),
    ]),
  )
}

///|
pub fn DaemonState::from_json(value : @json.Json) -> DaemonState? {
  match value {
    @json.Json::Object(obj) => {
      let pid = match obj.get("pid") {
        Some(@json.Json::Number(n, ..)) => n.to_int()
        _ => return None
      }
      let port = match obj.get("port") {
        Some(@json.Json::Number(n, ..)) => n.to_int()
        _ => return None
      }
      let token = match obj.get("token") {
        Some(@json.Json::String(s)) => s
        _ => return None
      }
      let exe_path = match obj.get("exe_path") {
        Some(@json.Json::String(s)) => s
        _ => ""
      }
      let started_at = match obj.get("started_at") {
        Some(@json.Json::Number(n, ..)) => n.to_int64()
        _ => 0L
      }
      if pid <= 0 || port <= 0 || token.is_empty() {
        None
      } else {
        Some({ pid, port, token, exe_path, started_at, })
      }
    }
    _ => None
  }
}

///|
fn join_home_path(home_dir : String, rel : String) -> String {
  let norm = @mem_vfs.normalize_local_path(home_dir)
  let clean_rel = rel.replace_all(old="\\", new="/")
  if norm.is_empty() {
    clean_rel
  } else if norm.has_suffix("/") {
    norm + clean_rel
  } else {
    norm + "/" + clean_rel
  }
}

///|
pub fn daemon_state_path(home_dir : String) -> String {
  join_home_path(home_dir, "daemon.json")
}

///|
pub fn daemon_log_path(home_dir : String) -> String {
  join_home_path(home_dir, "daemon.log")
}

///|
pub fn daemon_db_path(home_dir : String) -> String {
  join_home_path(home_dir, "data/cyrene.sqlite")
}

///|
pub fn daemon_db_path_for(
  home_dir : String,
  config : @mem_core.CyreneConfig,
) -> String {
  join_home_path(config.resolve_data_dir(home_dir), "cyrene.sqlite")
}

///|
pub fn daemon_log_path_for(
  home_dir : String,
  config : @mem_core.CyreneConfig,
) -> String {
  join_home_path(config.resolve_data_dir(home_dir), "daemon.log")
}

///|
fn generate_bearer_token() -> String {
  let raw = random_bytes(32)
  if raw.length() == 32 {
    @crypto.bytes_to_hex(raw[:])
  } else {
    let seed = "cyrene:\{current_pid()}:\{now_epoch_sec()}:\{@async.now()}"
    @crypto.sha256_hex(@utf8.encode(seed)[:])
  }
}

///|
pub async fn write_daemon_state(
  home_dir : String,
  state : DaemonState,
) -> Unit raise @mem_vfs.VfsError {
  let path = daemon_state_path(home_dir)
  let body = state.to_json().stringify(indent=2) + "\n"
  let nonce = "dstate_\{state.pid}_\{state.started_at}"
  @mem_vfs.atomic_write_text(path, body, nonce)
}

///|
pub async fn read_daemon_state(home_dir : String) -> DaemonState? {
  let path = daemon_state_path(home_dir)
  let exists = @fs.exists(path) catch { _ => false }
  if !exists {
    return None
  }
  let text = @mem_vfs.read_text_file(path) catch { _ => return None }
  let parsed = @json.parse(text) catch { _ => return None }
  DaemonState::from_json(parsed)
}

///|
async fn remove_daemon_state_if_owned(
  home_dir : String,
  owner_pid : Int32,
) -> Unit {
  match read_daemon_state(home_dir) {
    Some(st) if st.pid != owner_pid => ()
    _ =>
      @fs.remove(daemon_state_path(home_dir), allow_missing=true) catch {
        _ => ()
      }
  }
}

///|
/// Probes a daemon instance via `GET http://127.0.0.1:<port>/healthz/detail`
/// with Bearer authentication and a tight timeout (default 300ms).
pub async fn probe_daemon(
  state : DaemonState,
  timeout_ms~ : Int32 = 300,
) -> Bool {
  if state.port <= 0 || state.token.is_empty() {
    return false
  }
  let raw_client = @ciallo_native.native_http_client(
    timeout_ms~,
    follow_redirects=false,
    max_response_bytes=1_048_576L,
  )
  defer raw_client.close()
  let client : &@runtime.HttpClient = raw_client
  let url = "http://127.0.0.1:\{state.port}/healthz/detail"
  let headers = @http.Headers::Headers(entries=[
    ("authorization", "Bearer \{state.token}"),
    ("accept", "application/json"),
  ])
  let req = @http.Request::Request(
    meth=@http.Method::Get,
    url~,
    headers~,
    body=@http.Body::Empty,
  ) catch {
    _ => return false
  }
  let opts = @runtime.HttpSendOptions::HttpSendOptions(
    follow_redirects=false,
    total_timeout_ms=timeout_ms,
    max_response_bytes=1_048_576L,
  )
  let ok_opt = @async.with_timeout_opt(timeout_ms, () => {
    let resp = client.send_with_options(req, opts) catch { _ => return false }
    resp.status == 200
  }) catch {
    _ => Some(false)
  }
  ok_opt.unwrap_or(false)
}

///|
/// Ensures a healthy local Cyrene daemon is running for `home_dir`.
/// Probes existing `daemon.json`; if dead or missing, spawns a detached
/// `mem daemon --home <home_dir>` process and polls up to 3 seconds for readiness.
pub async fn ensure_daemon_running(home_dir : String) -> DaemonState? {
  let norm_home = @mem_vfs.normalize_local_path(home_dir)
  match read_daemon_state(norm_home) {
    Some(st) => if probe_daemon(st) { return Some(st) }
    None => ()
  }
  let exe = current_exe_path()
  if exe.is_empty() {
    return None
  }
  @fs.mkdir(norm_home, permission=0o755, recursive=true, allow_existing=true) catch {
    _ => ()
  }
  let args_nul = "daemon\u{0000}--home\u{0000}\{norm_home}"
  let child_pid = spawn_detached_daemon(
    exe,
    args_nul,
    daemon_log_path(norm_home),
  )
  if child_pid <= 0 {
    return None
  }
  // Poll daemon.json + /healthz/detail up to 3000ms
  for _ in 0..<60 {
    @async.sleep(50)
    match read_daemon_state(norm_home) {
      Some(st) => if probe_daemon(st, timeout_ms=300) { return Some(st) }
      None => ()
    }
  }
  None
}

///|
/// Requests graceful shutdown of the running daemon for `home_dir` via
/// authenticated `POST /shutdown`. Returns `true` if a live daemon acknowledged.
pub async fn stop_daemon(home_dir : String) -> Bool {
  let norm_home = @mem_vfs.normalize_local_path(home_dir)
  let state = match read_daemon_state(norm_home) {
    Some(st) => st
    None => return false
  }
  let raw_client = @ciallo_native.native_http_client(
    timeout_ms=2000,
    follow_redirects=false,
    max_response_bytes=65_536L,
  )
  defer raw_client.close()
  let client : &@runtime.HttpClient = raw_client
  let url = "http://127.0.0.1:\{state.port}/shutdown"
  let headers = @http.Headers::Headers(entries=[
    ("authorization", "Bearer \{state.token}"),
    ("accept", "application/json"),
  ])
  let req = @http.Request::Request(
    meth=@http.Method::Post,
    url~,
    headers~,
    body=@http.Body::Empty,
  ) catch {
    _ => return false
  }
  let opts = @runtime.HttpSendOptions::HttpSendOptions(
    follow_redirects=false,
    total_timeout_ms=2000,
    max_response_bytes=65_536L,
  )
  let sent_ok = @async.with_timeout_opt(2000, () => {
    let resp = client.send_with_options(req, opts) catch { _ => return false }
    resp.status == 200
  }) catch {
    _ => Some(false)
  }
  if sent_ok.unwrap_or(false) {
    // Wait briefly for daemon to exit and remove daemon.json
    for _ in 0..<20 {
      @async.sleep(50)
      if !probe_daemon(state, timeout_ms=150) {
        break
      }
    }
    true
  } else {
    // Clean up stale state file when daemon is unreachable
    @fs.remove(daemon_state_path(norm_home), allow_missing=true) catch {
      _ => ()
    }
    false
  }
}

///|
/// Runs the local Cyrene background HTTP/MCP daemon for `home_dir`.
/// Opens `CyreneEngine`, runs initial mount sync (and background embedding backfill
/// when enabled), publishes `daemon.json` upon listen, and shuts down cleanly on
/// `POST /shutdown`, idle timeout, or process cancellation.
pub async fn run_daemon(
  home_dir : String,
  config : @mem_core.CyreneConfig,
  port~ : Int32 = 0,
  idle_timeout_sec~ : Int32 = 1800,
) -> Unit {
  let norm_home = @mem_vfs.normalize_local_path(home_dir)
  let data_dir = @mem_vfs.normalize_local_path(
    config.resolve_data_dir(norm_home),
  )
  @fs.mkdir(data_dir, permission=0o755, recursive=true, allow_existing=true)
  let logger = make_daemon_logger(daemon_log_path_for(norm_home, config))
  let my_pid = current_pid()
  let started_at = now_epoch_sec()

  let engine = @mem_engine.CyreneEngine::open(
    norm_home,
    daemon_db_path_for(norm_home, config),
    config,
    now_sec=started_at,
  )
  defer (@async.protect_from_cancel(() => {
    remove_daemon_state_if_owned(norm_home, my_pid)
    engine.close()
  }) catch {
    _ => ()
  })

  // Initial mount synchronization (fail-open per mount)
  let summaries = engine.sync_all(started_at) catch {
    err => {
      logger.warn("Initial daemon sync failed", fields=[
        ("error", @json.Json::string(err.message())),
      ])
      []
    }
  }
  let mut total_indexed : Int32 = 0
  for s in summaries {
    total_indexed += s.indexed
  }
  logger.info("Cyrene daemon initialized", fields=[
    ("pid", @json.Json::number(my_pid.to_double())),
    ("mounts", @json.Json::number(summaries.length().to_double())),
    ("indexed", @json.Json::number(total_indexed.to_double())),
  ])

  let token = generate_bearer_token()
  let shutdown_requested = Ref(false)
  let shutdown_cond = @async.Cond::Cond()
  let last_activity_sec = Ref(now_epoch_sec())
  let bound_port = Ref(0)
  let listen_cond = @async.Cond::Cond()

  let app = @mem_mcp.build_daemon_http_app(
    engine,
    token,
    on_shutdown=() => {
      shutdown_requested.val = true
      shutdown_cond.broadcast()
    },
    now_sec=() => {
      let now = now_epoch_sec()
      last_activity_sec.val = now
      now
    },
    local_only=true,
  )

  let host = if config.daemon.host.trim().is_empty() {
    "127.0.0.1"
  } else {
    config.daemon.host.trim().to_owned()
  }
  let eff_idle = if idle_timeout_sec >= 0 {
    idle_timeout_sec
  } else {
    config.daemon.idle_exit_seconds
  }

  @async.with_task_group(group => {
    // Background embedding backfill when enabled
    if config.embedding.enabled {
      group.spawn_bg(no_wait=true, allow_failure=true, () => {
        let emb_res = engine.sync_embeddings(now_epoch_sec()) catch {
          err => {
            logger.warn("Background embedding sync failed", fields=[
              ("error", @json.Json::string(err.message())),
            ])
            return
          }
        }
        logger.info("Background embedding sync finished", fields=[
          ("processed", @json.Json::number(emb_res.processed.to_double())),
          ("failed", @json.Json::boolean(emb_res.failed)),
        ])
      })
    }

    let server_task = group.spawn(allow_failure=true, () => {
      @ciallo_native.serve(
        app,
        options=@ciallo_native.NativeServerOptions::NativeServerOptions(
          host~,
          port~,
          shutdown_timeout_ms=5000,
        ),
        on_listen=actual_port => {
          bound_port.val = actual_port
          listen_cond.broadcast()
        },
      )
    })

    // Publish daemon.json atomically right after socket listen succeeds
    group.spawn_bg(no_wait=true, allow_failure=true, () => {
      while bound_port.val <= 0 && !shutdown_requested.val {
        listen_cond.wait()
      }
      if bound_port.val > 0 {
        let state : DaemonState = {
          pid: my_pid,
          port: bound_port.val,
          token,
          exe_path: current_exe_path(),
          started_at,
        }
        write_daemon_state(norm_home, state) catch {
          err =>
            logger.error("Failed to write daemon.json", fields=[
              ("error", @json.Json::string("\{err}")),
            ])
        }
        logger.info("Cyrene daemon listening", fields=[
          ("host", @json.Json::string(host)),
          ("port", @json.Json::number(bound_port.val.to_double())),
        ])
      }
    })

    // Shutdown + idle timeout supervisor
    group.spawn_bg(no_wait=true, allow_failure=true, () => {
      for ;; {
        if shutdown_requested.val {
          // Brief grace window so HTTP 200 for POST /shutdown flushes cleanly
          @async.sleep(50)
          logger.info("Cyrene daemon stopping on /shutdown request")
          server_task.cancel()
          break
        }
        if eff_idle > 0 {
          let idle_for = now_epoch_sec() - last_activity_sec.val
          if idle_for >= eff_idle.to_int64() {
            logger.info("Cyrene daemon exiting after idle timeout", fields=[
              ("idle_sec", @json.Json::number(idle_for.to_double())),
            ])
            server_task.cancel()
            break
          }
        }
        ignore(
          @async.with_timeout_opt(500, () => shutdown_cond.wait()) catch {
            _ => None
          },
        )
      }
    })

    ignore(server_task.wait()) catch {
      _ => ()
    }
  })
}

///|
priv enum StdinFrame {
  Line(Bytes)
  TooLarge
  Eof
}

///|
fn is_blank_line_bytes(bytes : Array[Byte]) -> Bool {
  for b in bytes {
    if b != b' ' && b != b'\t' && b != b'\r' && b != b'\n' {
      return false
    }
  }
  true
}

///|
async fn read_stdin_bounded_line(
  reader : &@io.BinaryReader,
  max_bytes : Int32,
) -> StdinFrame {
  let buf : Array[Byte] = []
  let mut too_large = false
  for ;; {
    let view_opt = reader.peek() catch { _ => None }
    match view_opt {
      None =>
        if too_large {
          return TooLarge
        } else {
          if !buf.is_empty() && buf[buf.length() - 1] == b'\r' {
            ignore(buf.pop())
          }
          if is_blank_line_bytes(buf) {
            return Eof
          }
          return Line(Bytes::from_array(buf))
        }
      Some(view) => {
        let len = view.length()
        let mut nl_idx : Int32 = -1
        for i in 0..<len {
          if view[i] == b'\n' {
            nl_idx = i
            break
          }
        }
        if nl_idx >= 0 {
          if !too_large {
            if buf.length() + nl_idx > max_bytes {
              too_large = true
              buf.clear()
            } else {
              for i in 0..<nl_idx {
                buf.push(view[i])
              }
            }
          }
          reader.drop_exactly(nl_idx + 1) catch {
            _ => ()
          }
          if too_large {
            return TooLarge
          }
          if !buf.is_empty() && buf[buf.length() - 1] == b'\r' {
            ignore(buf.pop())
          }
          if is_blank_line_bytes(buf) {
            buf.clear()
            continue
          }
          return Line(Bytes::from_array(buf))
        } else {
          if !too_large {
            if buf.length() + len > max_bytes {
              too_large = true
              buf.clear()
            } else {
              for i in 0..<len {
                buf.push(view[i])
              }
            }
          }
          reader.drop_exactly(len) catch {
            _ => return Eof
          }
        }
      }
    }
  }
}

///|
fn extract_jsonrpc_id(raw_bytes : Bytes) -> @json.Json? {
  let text = @utf8.decode(raw_bytes) catch { _ => return None }
  let parsed = @json.parse(text) catch { _ => return None }
  match parsed {
    @json.Json::Object(obj) => obj.get("id")
    _ => None
  }
}

///|
fn build_jsonrpc_error_line(
  id : @json.Json,
  code : Int32,
  message : String,
) -> Bytes {
  let obj = @json.Json::object(
    Map([
      ("jsonrpc", @json.Json::string("2.0")),
      ("id", id),
      (
        "error",
        @json.Json::object(
          Map([
            ("code", @json.Json::number(code.to_double())),
            ("message", @json.Json::string(message)),
          ]),
        ),
      ),
    ]),
  )
  @utf8.encode(obj.stringify() + "\n")
}

///|
async fn forward_one_mcp_frame(
  client : &@runtime.HttpClient,
  state : DaemonState,
  raw_bytes : Bytes,
  mcp_session_id : Ref[String?],
) -> Result[(Int32, String), String] {
  let url = "http://127.0.0.1:\{state.port}/mcp"
  let headers = @http.Headers::Headers(entries=[
    ("content-type", "application/json"),
    ("accept", "application/json"),
    ("authorization", "Bearer \{state.token}"),
    ("content-length", "\{raw_bytes.length()}"),
  ])
  match mcp_session_id.val {
    Some(sid) if !sid.is_empty() => headers.set("mcp-session-id", sid)
    _ => ()
  }
  let req = @http.Request::Request(
    meth=@http.Method::Post,
    url~,
    headers~,
    body=@http.Body::Bytes(raw_bytes),
  ) catch {
    err => return Err("invalid daemon MCP URL: \{Repr(err)}")
  }
  let opts = @runtime.HttpSendOptions::HttpSendOptions(
    follow_redirects=false,
    total_timeout_ms=30_000,
    max_response_bytes=16_777_216L,
  )
  let resp = client.send_with_options(req, opts) catch {
    err => return Err("\{Repr(err)}")
  }
  match resp.headers.get("mcp-session-id") {
    Some(sid) if !sid.trim().is_empty() =>
      mcp_session_id.val = Some(sid.trim().to_owned())
    _ => ()
  }
  let text = resp.body.read_all_text(max_bytes=16_777_216L) catch {
    err => return Err("failed to read daemon response body: \{Repr(err)}")
  }
  Ok((resp.status, text))
}

///|
async fn run_stdio_http_bridge(
  home_dir : String,
  initial_state : DaemonState,
  logger : @ciallo_log.Logger,
) -> Unit {
  let raw_client = @ciallo_native.native_http_client(
    timeout_ms=30_000,
    follow_redirects=false,
    max_response_bytes=16_777_216L,
  )
  defer raw_client.close()
  let client : &@runtime.HttpClient = raw_client
  let mut active_state = initial_state
  let mcp_session_id : Ref[String?] = Ref(None)
  let max_msg_bytes : Int32 = 16 * 1024 * 1024

  for ;; {
    match read_stdin_bounded_line(@stdio.stdin, max_msg_bytes) {
      Eof => break
      TooLarge => {
        let frame = build_jsonrpc_error_line(
          @json.Json::null(),
          -32600,
          "Invalid Request: message exceeds max size",
        )
        @stdio.stdout.write(frame) catch {
          _ => break
        }
      }
      Line(raw_bytes) => {
        let mut res = forward_one_mcp_frame(
          client, active_state, raw_bytes, mcp_session_id,
        )
        match res {
          Err(first_err) => {
            logger.warn("Daemon bridge forward failed; attempting reconnect", fields=[
              ("error", @json.Json::string(first_err)),
            ])
            match ensure_daemon_running(home_dir) {
              Some(restarted) => {
                active_state = restarted
                mcp_session_id.val = None
                res = forward_one_mcp_frame(
                  client, active_state, raw_bytes, mcp_session_id,
                )
              }
              None => ()
            }
          }
          Ok(_) => ()
        }
        match res {
          Ok((status, body_text)) => {
            let trimmed = body_text.trim().to_owned()
            if status == 202 || trimmed.is_empty() {
              continue
            }
            if status >= 200 && status < 300 {
              let compact = match
                (Some(@json.parse(trimmed)) catch { _ => None }) {
                Some(parsed) => parsed.stringify()
                None =>
                  trimmed
                  .replace_all(old="\r", new="")
                  .replace_all(old="\n", new=" ")
              }
              @stdio.stdout.write(@utf8.encode(compact + "\n")) catch {
                _ => break
              }
            } else {
              logger.warn("Daemon returned non-2xx HTTP status", fields=[
                ("status", @json.Json::number(status.to_double())),
              ])
              match extract_jsonrpc_id(raw_bytes) {
                Some(id) => {
                  let frame = build_jsonrpc_error_line(
                    id,
                    -32603,
                    "Cyrene daemon returned HTTP \{status}",
                  )
                  @stdio.stdout.write(frame) catch {
                    _ => break
                  }
                }
                None => ()
              }
            }
          }
          Err(err_msg) => {
            logger.error("Daemon bridge request failed", fields=[
              ("error", @json.Json::string(err_msg)),
            ])
            match extract_jsonrpc_id(raw_bytes) {
              Some(id) => {
                let frame = build_jsonrpc_error_line(
                  id,
                  -32603,
                  "Cyrene daemon bridge error: \{err_msg}",
                )
                @stdio.stdout.write(frame) catch {
                  _ => break
                }
              }
              None => ()
            }
          }
        }
      }
    }
  }
}

///|
/// Runs the MCP Stdio server entry point (`mem mcp`).
/// Unless `direct=true`, attempts to attach to (or spawn) the local Auto-Daemon
/// and run the lightweight Stdio↔HTTP forwarding bridge. Falls back seamlessly
/// to an in-process `CyreneEngine` + `@mcp_stdio.serve_stdio` when `direct=true`
/// or when daemon startup is blocked by sandbox restrictions.
pub async fn run_mcp_stdio(
  home_dir : String,
  config : @mem_core.CyreneConfig,
  direct~ : Bool = false,
) -> Unit {
  let norm_home = @mem_vfs.normalize_local_path(home_dir)
  let logger = make_stderr_logger()

  if !direct {
    match ensure_daemon_running(norm_home) {
      Some(state) => {
        logger.info("Attached MCP stdio bridge to local daemon", fields=[
          ("pid", @json.Json::number(state.pid.to_double())),
          ("port", @json.Json::number(state.port.to_double())),
        ])
        run_stdio_http_bridge(norm_home, state, logger)
        return
      }
      None =>
        logger.warn(
          "Auto-daemon unavailable; falling back to direct in-process MCP stdio mode",
        )
    }
  }

  let data_dir = @mem_vfs.normalize_local_path(
    config.resolve_data_dir(norm_home),
  )
  @fs.mkdir(data_dir, permission=0o755, recursive=true, allow_existing=true)
  let engine = @mem_engine.CyreneEngine::open(
    norm_home,
    daemon_db_path_for(norm_home, config),
    config,
    now_sec=now_epoch_sec(),
  )
  defer (@async.protect_from_cancel(() => engine.close()) catch { _ => () })
  ignore(engine.sync_all(now_epoch_sec()) catch { _ => [] })

  let server = @mem_mcp.build_mcp_server(
    engine,
    now_sec=now_epoch_sec,
    local_only=true,
  )
  @mcp_stdio.serve_stdio(
    server,
    options=@mcp_stdio.StdioServerOptions::StdioServerOptions(),
  )
}
