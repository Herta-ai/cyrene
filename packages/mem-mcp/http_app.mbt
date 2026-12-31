///|
fn constant_time_eq(a : String, b : String) -> Bool {
  if a.length() != b.length() {
    return false
  }
  let mut diff : Int32 = 0
  for i in 0..<a.length() {
    if a.code_unit_at(i) != b.code_unit_at(i) {
      diff = diff | 1
    }
  }
  diff == 0
}

///|
fn extract_bearer_token(header_val : String) -> String? {
  let trimmed = header_val.trim().to_owned()
  match trimmed.strip_prefix("Bearer ") {
    Some(rest) => {
      let tok = rest.trim().to_owned()
      if tok.is_empty() {
        None
      } else {
        Some(tok)
      }
    }
    None => {
      let chars = trimmed.to_array()
      if chars.length() < 7 {
        return None
      }
      let pfx = StringBuilder()
      for i in 0..<7 {
        pfx.write_char(chars[i])
      }
      if pfx.to_string().to_lower() != "bearer " {
        return None
      }
      let rest_sb = StringBuilder()
      for i in 7..<chars.length() {
        rest_sb.write_char(chars[i])
      }
      let tok = rest_sb.to_string().trim().to_owned()
      if tok.is_empty() {
        None
      } else {
        Some(tok)
      }
    }
  }
}

///|
fn unauthorized_response() -> @http.Response {
  @http.Response::json(
    @json.Json::object(Map([("error", @json.Json::string("unauthorized"))])),
    status=401,
    headers=@http.Headers::Headers(entries=[("www-authenticate", "Bearer")]),
  )
}

///|
fn bearer_auth_guard(expected_token : String) -> @core.EarlyHook {
  ctx => {
    if expected_token.is_empty() {
      return None
    }
    match ctx.header("authorization") {
      Some(raw) =>
        match extract_bearer_token(raw) {
          Some(actual) if constant_time_eq(actual, expected_token) => None
          _ => Some(unauthorized_response())
        }
      None => Some(unauthorized_response())
    }
  }
}

///|
/// Builds the local daemon HTTP `@core.App`:
/// - `GET /healthz`: unauthenticated liveness check (`200 {"status":"ok"}`, zero info disclosure).
/// - `GET /healthz/detail`: Bearer-protected corpus/index `StoreStats` JSON.
/// - `POST /shutdown`: Bearer-protected graceful shutdown trigger invoking `on_shutdown()`.
/// - `POST /mcp`: Bearer-protected (when `bearer_token != ""`) Streamable HTTP MCP endpoint
///   mounted in JSON response mode with default loopback DNS-rebinding defense.
pub fn build_daemon_http_app(
  engine : @mem_engine.CyreneEngine,
  bearer_token : String,
  on_shutdown~ : () -> Unit = () => (),
  now_sec~ : () -> Int64 = () => 0L,
  local_only~ : Bool = true,
) -> @core.App raise @core.AppBuildError {
  let app = @core.App::App()

  // Unauthenticated minimal liveness endpoint (zero info disclosure)
  ignore(
    app.get("/healthz", _ctx => {
      @http.Response::json(
        @json.Json::object(Map([("status", @json.Json::string("ok"))])),
        status=200,
      )
    }),
  )

  let auth_guard = bearer_auth_guard(bearer_token)
  let guards : Array[@core.EarlyHook] = if bearer_token.is_empty() {
    []
  } else {
    [auth_guard]
  }
  let mcp_server = build_mcp_server(engine, now_sec~, local_only~)

  ignore(
    app.guard_group(before_handle=guards, sub => {
      ignore(
        sub.get("/healthz/detail", _ctx => {
          let stats = engine.stats() catch {
            err =>
              return @http.Response::json(
                @json.Json::object(
                  Map([("error", @json.Json::string(err.message()))]),
                ),
                status=500,
              )
          }
          let body = @json.Json::object(
            Map([
              ("file_count", @json.Json::number(stats.file_count.to_double())),
              ("chunk_count", @json.Json::number(stats.chunk_count.to_double())),
              ("edge_count", @json.Json::number(stats.edge_count.to_double())),
              (
                "entity_count",
                @json.Json::number(stats.entity_count.to_double()),
              ),
              (
                "embed_cache_count",
                @json.Json::number(stats.embed_cache_count.to_double()),
              ),
              (
                "corpus_version",
                @json.Json::number(stats.corpus_version.to_double()),
              ),
              (
                "active_embed_fingerprint",
                @json.Json::string(stats.active_embed_fingerprint),
              ),
            ]),
          )
          @http.Response::json(body, status=200)
        }),
      )

      ignore(
        sub.post("/shutdown", _ctx => {
          on_shutdown()
          @http.Response::json(
            @json.Json::object(
              Map([("status", @json.Json::string("shutting_down"))]),
            ),
            status=200,
          )
        }),
      )

      ignore(
        @mcp_http.mount_http(
          mcp_server,
          sub,
          path="/mcp",
          options=@mcp_protocol.McpHttpOptions::McpHttpOptions(
            response_mode=@mcp_protocol.HttpResponseMode::Json,
          ),
        ),
      )
    }),
  )

  app
}
