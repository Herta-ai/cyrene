///|
/// Errors raised by AI HTTP clients (`EmbeddingClient`, `RerankClient`, `ChatClient`).
#derive(Debug, Eq)
pub(all) suberror AiError {
  Timeout(String)
  HttpStatus(Int32, String)
  ParseError(String)
  CircuitOpen(String)
  InvalidVector(String)
}

///|
pub fn AiError::message(self : AiError) -> String {
  match self {
    Timeout(msg) => msg
    HttpStatus(code, msg) => "HTTP \{code}: \{msg}"
    ParseError(msg) => msg
    CircuitOpen(msg) => msg
    InvalidVector(msg) => msg
  }
}

///|
let default_max_response_bytes : Int64 = 8L * 1024L * 1024L

///|
/// Construct a production native HTTP client with redirects disabled and bounded payload size.
pub fn default_http_client(
  timeout_ms~ : Int32 = 15000,
  max_response_bytes~ : Int64 = 8L * 1024L * 1024L,
) -> @ciallo_native.NativeHttpClient {
  @ciallo_native.native_http_client(
    timeout_ms~,
    follow_redirects=false,
    max_response_bytes~,
  )
}

///|
fn join_endpoint(base_url : String, suffix : String) -> String {
  let mut base = base_url.trim().to_owned()
  while base.has_suffix("/") {
    base = base[:base.length() - 1].to_owned()
  }
  if base.has_suffix(suffix) {
    base
  } else {
    "\{base}\{suffix}"
  }
}

///|
fn sanitize_url_for_error(url : String) -> String {
  let trimmed = url.trim().to_owned()
  let no_frag = match trimmed.find("#") {
    Some(idx) => trimmed[:idx].to_owned()
    None => trimmed
  }
  match no_frag.find("?") {
    Some(idx) => no_frag[:idx].to_owned()
    None => no_frag
  }
}

///|
fn truncate_utf8_preview(s : String, max_bytes : Int32) -> String {
  if @utf8.encode(s).length() <= max_bytes {
    return s
  }
  let sb = StringBuilder::StringBuilder()
  let mut used = 0
  for ch in s {
    let ch_bytes = @utf8.encode(ch.to_string()).length()
    if used + ch_bytes > max_bytes {
      break
    }
    sb.write_char(ch)
    used = used + ch_bytes
  }
  sb.write_string("...")
  sb.to_string()
}

///|
fn sanitize_error_text(raw : String, api_key : String) -> String {
  let mut cleaned = raw.trim().to_owned()
  let key_trimmed = api_key.trim().to_owned()
  if !key_trimmed.is_empty() {
    cleaned = cleaned.replace_all(old=key_trimmed, new="[REDACTED]")
  }
  if !api_key.is_empty() && api_key != key_trimmed {
    cleaned = cleaned.replace_all(old=api_key, new="[REDACTED]")
  }
  truncate_utf8_preview(cleaned, 256)
}

///|
fn parse_nonneg_int32(raw : StringView) -> Int32? {
  let trimmed = raw.trim()
  if trimmed.length() == 0 {
    return None
  }
  let mut acc = 0L
  for ch in trimmed {
    let c = ch.to_int()
    if c < 48 || c > 57 {
      return None
    }
    acc = acc * 10L + (c - 48).to_int64()
    if acc > 2147483647L {
      return Some(2147483647)
    }
  }
  Some(acc.to_int())
}

///|
fn parse_retry_after_ms(headers : @http.Headers) -> Int32? {
  match headers.get("retry-after") {
    None => None
    Some(val) =>
      match parse_nonneg_int32(val) {
        None => None
        Some(secs) =>
          if secs <= 0 {
            Some(0)
          } else if secs >= 2 {
            Some(2000)
          } else {
            Some(secs * 1000)
          }
      }
  }
}

///|
fn backoff_delay_ms(attempt : Int32) -> Int32 {
  if attempt <= 0 {
    40
  } else if attempt == 1 {
    120
  } else {
    250
  }
}

///|
priv enum RawHttpOutcome {
  Received(Int32, @http.Headers, String)
  TimedOut(String)
  TransportFailed(String)
}

///|
/// Send a resilient JSON POST request over `&@runtime.HttpClient`.
///
/// Uses `send_with_options` with explicit `total_timeout_ms`, disabled redirects, and 8 MiB response cap.
/// Retries HTTP `429` (honoring numeric `Retry-After` up to 2s), `5xx`, timeouts, and transient I/O errors
/// while maintaining `CircuitBreaker` state and scrubbing `api_key` from all error messages.
pub async fn post_json_resilient(
  client : &@runtime.HttpClient,
  breaker : @resilience.CircuitBreaker,
  url : String,
  api_key : String,
  payload : Json,
  timeout_ms : Int32,
  max_retries~ : Int32 = 2,
) -> Json raise AiError {
  let eff_timeout = if timeout_ms <= 0 { 1500 } else { timeout_ms }
  let retries = if max_retries < 0 { 0 } else { max_retries }
  let safe_url = sanitize_url_for_error(url)
  let body_str = payload.stringify()
  let body_len = @utf8.encode(body_str).length()
  let trimmed_key = api_key.trim().to_owned()
  let opts = @runtime.HttpSendOptions::HttpSendOptions(
    total_timeout_ms=eff_timeout,
    follow_redirects=false,
    max_response_bytes=default_max_response_bytes,
  )
  let mut attempt = 0
  for ;; {
    breaker.allow_request() catch {
      @resilience.ResilienceError::CircuitOpen(retry_after_ms~) =>
        raise AiError::CircuitOpen(
          "circuit breaker open for \{safe_url} (retry after \{retry_after_ms}ms)",
        )
      _ =>
        raise AiError::CircuitOpen(
          "circuit breaker rejected request for \{safe_url}",
        )
    }
    let headers = @http.Headers::Headers(entries=[
      ("content-type", "application/json"),
      ("accept", "application/json"),
      ("content-length", "\{body_len}"),
    ])
    if !trimmed_key.is_empty() {
      headers.set("authorization", "Bearer \{trimmed_key}")
    }
    let req = @http.Request::Request(
      meth=@http.Method::Post,
      url~,
      headers~,
      body=@http.Body::Text(body_str),
    ) catch {
      _ => {
        if !@async.is_being_cancelled() {
          breaker.record_failure()
        }
        raise AiError::ParseError("invalid request URL \{safe_url}")
      }
    }
    let timed : RawHttpOutcome? = @async.with_timeout_opt(eff_timeout, () => {
      try {
        let resp = client.send_with_options(req, opts)
        let text = resp.body.read_all_text(max_bytes=default_max_response_bytes)
        RawHttpOutcome::Received(resp.status, resp.headers, text)
      } catch {
        @runtime.RuntimeError::Timeout(msg) => RawHttpOutcome::TimedOut(msg)
        @runtime.RuntimeError::IoFailure(msg) =>
          RawHttpOutcome::TransportFailed(msg)
        @runtime.RuntimeError::Unavailable(msg) =>
          RawHttpOutcome::TransportFailed(msg)
        err => RawHttpOutcome::TransportFailed(err.to_string())
      }
    }) catch {
      err => Some(RawHttpOutcome::TransportFailed(err.to_string()))
    }
    let outcome = match timed {
      Some(v) => v
      None => RawHttpOutcome::TimedOut("exceeded \{eff_timeout}ms deadline")
    }
    match outcome {
      RawHttpOutcome::Received(status, resp_headers, resp_text) =>
        if status >= 200 && status < 300 {
          let parsed = @json.parse(resp_text) catch {
            err => {
              if !@async.is_being_cancelled() {
                breaker.record_failure()
              }
              raise AiError::ParseError(
                "invalid JSON response from \{safe_url}: \{sanitize_error_text(err.to_string(), api_key)}",
              )
            }
          }
          breaker.record_success()
          return parsed
        } else if status == 429 {
          if !@async.is_being_cancelled() {
            breaker.record_failure()
          }
          let err = AiError::HttpStatus(
            429,
            "rate limited by \{safe_url}: \{sanitize_error_text(resp_text, api_key)}",
          )
          if attempt >= retries {
            raise err
          }
          let delay = parse_retry_after_ms(resp_headers).unwrap_or(
            backoff_delay_ms(attempt),
          )
          if delay > 0 {
            @async.sleep(delay)
          }
          attempt = attempt + 1
        } else if status >= 500 && status <= 599 {
          if !@async.is_being_cancelled() {
            breaker.record_failure()
          }
          let err = AiError::HttpStatus(
            status,
            "upstream \{status} from \{safe_url}: \{sanitize_error_text(resp_text, api_key)}",
          )
          if attempt >= retries {
            raise err
          }
          let delay = backoff_delay_ms(attempt)
          if delay > 0 {
            @async.sleep(delay)
          }
          attempt = attempt + 1
        } else {
          if !@async.is_being_cancelled() {
            breaker.record_failure()
          }
          raise AiError::HttpStatus(
            status,
            "HTTP \{status} from \{safe_url}: \{sanitize_error_text(resp_text, api_key)}",
          )
        }
      RawHttpOutcome::TimedOut(msg) => {
        if !@async.is_being_cancelled() {
          breaker.record_failure()
        }
        let err = AiError::Timeout(
          "request to \{safe_url} timed out: \{sanitize_error_text(msg, api_key)}",
        )
        if attempt >= retries {
          raise err
        }
        let delay = backoff_delay_ms(attempt)
        if delay > 0 {
          @async.sleep(delay)
        }
        attempt = attempt + 1
      }
      RawHttpOutcome::TransportFailed(msg) => {
        if !@async.is_being_cancelled() {
          breaker.record_failure()
        }
        let err = AiError::HttpStatus(
          0,
          "transport failure calling \{safe_url}: \{sanitize_error_text(msg, api_key)}",
        )
        if attempt >= retries {
          raise err
        }
        let delay = backoff_delay_ms(attempt)
        if delay > 0 {
          @async.sleep(delay)
        }
        attempt = attempt + 1
      }
    }
  }
}
