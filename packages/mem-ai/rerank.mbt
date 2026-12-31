///|
/// Configuration for Cohere / BGE / SiliconFlow-compatible `/rerank` endpoints.
#derive(Debug, Eq)
pub(all) struct RerankClientConfig {
  base_url : String
  api_key : String
  model : String
  timeout_ms : Int32
}

///|
pub fn RerankClientConfig::RerankClientConfig(
  base_url~ : String = "",
  api_key~ : String = "",
  model~ : String = "BAAI/bge-reranker-v2-m3",
  timeout_ms~ : Int32 = 2000,
) -> RerankClientConfig {
  { base_url, api_key, model, timeout_ms, }
}

///|
/// Resilient cross-encoder rerank client with constant-sentinel guard and fail-open fallback.
pub struct RerankClient {
  config : RerankClientConfig
  client : &@runtime.HttpClient
  breaker : @resilience.CircuitBreaker
  max_retries : Int32
}

///|
pub fn RerankClient::RerankClient(
  config : RerankClientConfig,
  client? : &@runtime.HttpClient,
  breaker? : @resilience.CircuitBreaker,
  max_retries~ : Int32 = 1,
) -> RerankClient {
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
pub fn RerankClient::config(self : RerankClient) -> RerankClientConfig {
  self.config
}

///|
pub fn RerankClient::breaker(self : RerankClient) -> @resilience.CircuitBreaker {
  self.breaker
}

///|
fn is_constant_sentinel(scores : Array[Double]) -> Bool {
  if scores.length() < 2 {
    return false
  }
  let first = scores[0]
  for i in 1..<scores.length() {
    if (scores[i] - first).abs() > 1.0e-12 {
      return false
    }
  }
  true
}

///|
/// Call `/rerank` and return relevance scores aligned 1:1 with `docs`.
/// Raises `AiError` on transport/HTTP errors, missing indices, non-finite scores,
/// or constant-sentinel outputs (all scores identical when `docs.length() >= 2`).
pub async fn RerankClient::rerank(
  self : RerankClient,
  query : String,
  docs : Array[String],
) -> Array[Double] raise AiError {
  let n = docs.length()
  if n == 0 {
    return []
  }
  if self.config.base_url.trim().is_empty() {
    raise AiError::ParseError("rerank base_url is empty")
  }
  let docs_json : Array[Json] = []
  for d in docs {
    docs_json.push(Json::string(d))
  }
  let body_map : Map[String, Json] = Map([])
  body_map["model"] = Json::string(self.config.model)
  body_map["query"] = Json::string(query)
  body_map["documents"] = Json::array(docs_json)
  body_map["top_n"] = Json::number(n.to_double())
  let endpoint = join_endpoint(self.config.base_url, "/rerank")
  let resp_json = post_json_resilient(
    self.client,
    self.breaker,
    endpoint,
    self.config.api_key,
    Json::object(body_map),
    self.config.timeout_ms,
    max_retries=self.max_retries,
  )
  let items = match resp_json {
    Json::Object(obj) =>
      match obj.get("results") {
        Some(Json::Array(arr)) => arr
        _ =>
          match obj.get("data") {
            Some(Json::Array(arr)) => arr
            _ =>
              raise AiError::ParseError(
                "rerank response missing 'results' array",
              )
          }
      }
    _ => raise AiError::ParseError("rerank response is not a JSON object")
  }
  if items.length() != n {
    raise AiError::ParseError(
      "rerank response length mismatch: expected \{n}, got \{items.length()}",
    )
  }
  let scores = Array::make(n, 0.0)
  let seen = Array::make(n, false)
  let mut seen_count = 0
  for pos in 0..<items.length() {
    match items[pos] {
      Json::Object(item) => {
        let idx = match item.get("index") {
          Some(Json::Number(v, ..)) => {
            if v.is_nan() || v.is_inf() {
              raise AiError::ParseError(
                "rerank item \{pos} has non-finite index",
              )
            }
            v.to_int()
          }
          None => pos
          _ => raise AiError::ParseError("rerank item \{pos} has invalid index")
        }
        if idx < 0 || idx >= n {
          raise AiError::ParseError("rerank item index \{idx} out of bounds")
        }
        if seen[idx] {
          raise AiError::ParseError("duplicate rerank item index \{idx}")
        }
        let score_json = match item.get("relevance_score") {
          Some(v) => v
          None =>
            match item.get("score") {
              Some(v) => v
              None =>
                raise AiError::ParseError(
                  "rerank item \{idx} missing 'relevance_score'",
                )
            }
        }
        let score = match score_json {
          Json::Number(s, ..) => {
            if s.is_nan() || s.is_inf() {
              raise AiError::InvalidVector(
                "non-finite rerank score at index \{idx}",
              )
            }
            s
          }
          _ =>
            raise AiError::ParseError(
              "rerank score at index \{idx} is not a number",
            )
        }
        scores[idx] = score
        seen[idx] = true
        seen_count = seen_count + 1
      }
      _ => raise AiError::ParseError("rerank item \{pos} is not an object")
    }
  }
  if seen_count != n {
    raise AiError::ParseError(
      "rerank response missing scores: got \{seen_count} of \{n}",
    )
  }
  if is_constant_sentinel(scores) {
    raise AiError::InvalidVector(
      "rerank returned identical constant sentinel scores across \{n} documents",
    )
  }
  scores
}

///|
/// Fail-open rerank wrapper for online retrieval.
/// Returns `None` on timeout, HTTP failure, open circuit, malformed lengths,
/// or constant-sentinel outputs (e.g., all `0.5` inference fallback).
pub async fn RerankClient::rerank_fail_open(
  self : RerankClient,
  query : String,
  docs : Array[String],
) -> Array[Double]? noraise {
  if docs.is_empty() {
    return Some([])
  }
  let scores = self.rerank(query, docs) catch { _ => return None }
  Some(scores)
}
