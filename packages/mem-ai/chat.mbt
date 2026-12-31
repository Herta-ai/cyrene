///|
/// Configuration for optional OpenAI-compatible `/chat/completions` endpoints.
#derive(Debug, Eq)
pub(all) struct ChatClientConfig {
  base_url : String
  api_key : String
  model : String
  timeout_ms : Int32
  temperature : Double
  max_tokens : Int32?
}

///|
pub fn ChatClientConfig::ChatClientConfig(
  base_url~ : String = "",
  api_key~ : String = "",
  model~ : String = "",
  timeout_ms~ : Int32 = 15000,
  temperature~ : Double = 0.0,
  max_tokens? : Int32,
) -> ChatClientConfig {
  { base_url, api_key, model, timeout_ms, temperature, max_tokens, }
}

///|
/// Optional OpenAI-compatible chat completion client with markdown-fence stripping
/// and automatic malformed JSON repair via `ZSY2221/json_repair`.
pub struct ChatClient {
  config : ChatClientConfig
  client : &@runtime.HttpClient
  breaker : @resilience.CircuitBreaker
  max_retries : Int32
}

///|
pub fn ChatClient::ChatClient(
  config : ChatClientConfig,
  client? : &@runtime.HttpClient,
  breaker? : @resilience.CircuitBreaker,
  max_retries~ : Int32 = 2,
) -> ChatClient {
  let http_client : &@runtime.HttpClient = match client {
    Some(c) => c
    None => default_http_client(timeout_ms=config.timeout_ms)
  }
  let cb = match breaker {
    Some(b) => b
    None =>
      @resilience.CircuitBreaker::CircuitBreaker(
        config=@resilience.CircuitBreakerConfig::CircuitBreakerConfig(
          failure_threshold=3,
          reset_timeout_ms=30000L,
        ),
      )
  }
  { config, client: http_client, breaker: cb, max_retries, }
}

///|
pub fn ChatClient::config(self : ChatClient) -> ChatClientConfig {
  self.config
}

///|
pub fn ChatClient::breaker(self : ChatClient) -> @resilience.CircuitBreaker {
  self.breaker
}

///|
/// Strip surrounding triple-backtick markdown code fences (e.g. ```` ```json ... ``` ````).
pub fn strip_markdown_fences(raw : String) -> String {
  let trimmed = raw.trim().to_owned()
  if !trimmed.has_prefix("```") {
    return trimmed
  }
  let after_open = match trimmed.find("\n") {
    Some(nl) => trimmed[nl + 1:].to_owned()
    None => return trimmed
  }
  let body = match after_open.rev_find("```") {
    Some(close_idx) => after_open[:close_idx].to_owned()
    None => after_open
  }
  body.trim().to_owned()
}

///|
/// Parse LLM JSON output after stripping markdown fences, falling back to `@json_repair.repair`.
pub fn parse_or_repair_json(raw : String) -> Json raise AiError {
  let cleaned = strip_markdown_fences(raw)
  if cleaned.is_empty() {
    raise AiError::ParseError("chat completion returned empty JSON content")
  }
  let direct : Json? = Some(@json.parse(cleaned)) catch { _ => None }
  match direct {
    Some(val) => return val
    None => ()
  }
  match @json_repair.repair(cleaned) {
    Ok(report) => report.value
    Err(err) =>
      if cleaned != raw {
        match @json_repair.repair(raw) {
          Ok(report) => report.value
          Err(err2) =>
            raise AiError::ParseError(
              "failed to parse or repair chat JSON: \{err2.message}",
            )
        }
      } else {
        raise AiError::ParseError(
          "failed to parse or repair chat JSON: \{err.message}",
        )
      }
  }
}

///|
fn extract_choice_content(resp_json : Json) -> String raise AiError {
  let choices = match resp_json {
    Json::Object(obj) =>
      match obj.get("choices") {
        Some(Json::Array(arr)) => arr
        _ =>
          raise AiError::ParseError(
            "chat completion response missing 'choices' array",
          )
      }
    _ => raise AiError::ParseError("chat completion response is not an object")
  }
  if choices.is_empty() {
    raise AiError::ParseError("chat completion returned empty 'choices' array")
  }
  let msg_obj = match choices[0] {
    Json::Object(c0) =>
      match c0.get("message") {
        Some(Json::Object(m)) => m
        _ =>
          raise AiError::ParseError(
            "chat completion choices[0] missing 'message' object",
          )
      }
    _ =>
      raise AiError::ParseError("chat completion choices[0] is not an object")
  }
  match msg_obj.get("content") {
    Some(Json::String(text)) => text
    Some(Json::Array(parts)) => {
      let sb = StringBuilder::StringBuilder()
      for part in parts {
        match part {
          Json::Object(p) =>
            match p.get("text") {
              Some(Json::String(t)) => sb.write_string(t)
              _ => ()
            }
          Json::String(t) => sb.write_string(t)
          _ => ()
        }
      }
      let out = sb.to_string()
      if out.is_empty() {
        raise AiError::ParseError(
          "chat completion message content parts contained no text",
        )
      }
      out
    }
    _ =>
      raise AiError::ParseError(
        "chat completion choices[0].message missing 'content'",
      )
  }
}

///|
/// Execute an OpenAI-compatible `/chat/completions` request and return raw assistant text.
pub async fn ChatClient::complete_text(
  self : ChatClient,
  system_prompt : String,
  user_prompt : String,
) -> String raise AiError {
  if self.config.base_url.trim().is_empty() {
    raise AiError::ParseError("chat base_url is empty")
  }
  let sys_msg : Map[String, Json] = Map([])
  sys_msg["role"] = Json::string("system")
  sys_msg["content"] = Json::string(system_prompt)
  let usr_msg : Map[String, Json] = Map([])
  usr_msg["role"] = Json::string("user")
  usr_msg["content"] = Json::string(user_prompt)
  let body_map : Map[String, Json] = Map([])
  body_map["model"] = Json::string(self.config.model)
  body_map["temperature"] = Json::number(self.config.temperature)
  body_map["messages"] = Json::array([
    Json::object(sys_msg),
    Json::object(usr_msg),
  ])
  match self.config.max_tokens {
    Some(mt) if mt > 0 => body_map["max_tokens"] = Json::number(mt.to_double())
    _ => ()
  }
  let endpoint = join_endpoint(self.config.base_url, "/chat/completions")
  let resp_json = post_json_resilient(
    self.client,
    self.breaker,
    endpoint,
    self.config.api_key,
    Json::object(body_map),
    self.config.timeout_ms,
    max_retries=self.max_retries,
  )
  extract_choice_content(resp_json)
}

///|
/// Request structured JSON output from `/chat/completions`.
/// Automatically strips markdown code fences and repairs malformed JSON via `@json_repair.repair`.
pub async fn ChatClient::complete_json(
  self : ChatClient,
  system_prompt : String,
  user_prompt : String,
) -> Json raise AiError {
  let raw = self.complete_text(system_prompt, user_prompt)
  parse_or_repair_json(raw)
}

///|
/// Fail-open wrapper around `complete_json` returning `None` on any `AiError`.
pub async fn ChatClient::complete_json_fail_open(
  self : ChatClient,
  system_prompt : String,
  user_prompt : String,
) -> Json? noraise {
  let parsed = self.complete_json(system_prompt, user_prompt) catch {
    _ => return None
  }
  Some(parsed)
}
