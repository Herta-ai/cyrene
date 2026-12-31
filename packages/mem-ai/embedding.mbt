///|
/// Configuration for OpenAI-compatible `/embeddings` (Ollama, OpenAI, SiliconFlow, etc.).
#derive(Debug, Eq)
pub(all) struct EmbeddingClientConfig {
  base_url : String
  api_key : String
  model : String
  dimension : Int32
  quantization : String
  timeout_ms : Int32
}

///|
pub fn EmbeddingClientConfig::EmbeddingClientConfig(
  base_url~ : String = "http://127.0.0.1:11434/v1",
  api_key~ : String = "",
  model~ : String = "bge-m3",
  dimension~ : Int32 = 1024,
  quantization~ : String = "int8",
  timeout_ms~ : Int32 = 1500,
) -> EmbeddingClientConfig {
  { base_url, api_key, model, dimension, quantization, timeout_ms, }
}

///|
/// Resilient OpenAI-compatible embeddings client supporting both production `NativeHttpClient`
/// and test `MockHttpClient`.
pub struct EmbeddingClient {
  config : EmbeddingClientConfig
  client : &@runtime.HttpClient
  breaker : @resilience.CircuitBreaker
  max_retries : Int32
}

///|
pub fn EmbeddingClient::EmbeddingClient(
  config : EmbeddingClientConfig,
  client? : &@runtime.HttpClient,
  breaker? : @resilience.CircuitBreaker,
  max_retries~ : Int32 = 2,
) -> EmbeddingClient {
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
pub fn EmbeddingClient::config(self : EmbeddingClient) -> EmbeddingClientConfig {
  self.config
}

///|
pub fn EmbeddingClient::breaker(
  self : EmbeddingClient,
) -> @resilience.CircuitBreaker {
  self.breaker
}

///|
/// Deterministic model fingerprint (SHA-256 hex) excluding API keys.
pub fn EmbeddingClient::fingerprint(
  self : EmbeddingClient,
  chunk_cfg~ : String = "c3600_o540",
) -> String {
  compute_embed_fingerprint(
    self.config.base_url,
    self.config.model,
    self.config.dimension,
    self.config.quantization,
    chunk_cfg~,
  )
}

///|
fn parse_embedding_vector(
  raw : Json,
  expected_dim : Int32,
  idx : Int32,
) -> Array[Double] raise AiError {
  match raw {
    Json::Array(elems) => {
      let len = elems.length()
      if len == 0 {
        raise AiError::InvalidVector(
          "embedding vector at index \{idx} is empty",
        )
      }
      if expected_dim > 0 && len != expected_dim {
        raise AiError::InvalidVector(
          "embedding dimension mismatch at index \{idx}: expected \{expected_dim}, got \{len}",
        )
      }
      let out = Array::make(len, 0.0)
      let mut sum_sq = 0.0
      for i in 0..<len {
        match elems[i] {
          Json::Number(v, ..) => {
            if v.is_nan() || v.is_inf() {
              raise AiError::InvalidVector(
                "non-finite value at index \{idx}, dim \{i}",
              )
            }
            out[i] = v
            sum_sq = sum_sq + v * v
          }
          _ =>
            raise AiError::ParseError(
              "non-numeric embedding element at index \{idx}, dim \{i}",
            )
        }
      }
      if sum_sq <= 0.0 || sum_sq.is_nan() || sum_sq.is_inf() {
        raise AiError::InvalidVector(
          "zero-norm embedding vector at index \{idx}",
        )
      }
      out
    }
    _ =>
      raise AiError::ParseError(
        "embedding field at index \{idx} is not an array",
      )
  }
}

///|
/// Embed a batch of texts via OpenAI-compatible `/embeddings`.
/// Handles empty input without network I/O, sorts `data[]` by `index`,
/// and validates finite, non-zero vectors matching the configured dimension (if > 0).
pub async fn EmbeddingClient::embed_batch(
  self : EmbeddingClient,
  texts : Array[String],
  timeout_ms? : Int32,
) -> Array[Array[Double]] raise AiError {
  if texts.is_empty() {
    return []
  }
  if self.config.base_url.trim().is_empty() {
    raise AiError::ParseError("embedding base_url is empty")
  }
  let input_json : Array[Json] = []
  for t in texts {
    input_json.push(Json::string(t))
  }
  let body_map : Map[String, Json] = Map([])
  body_map["model"] = Json::string(self.config.model)
  body_map["input"] = Json::array(input_json)
  let endpoint = join_endpoint(self.config.base_url, "/embeddings")
  let eff_timeout = match timeout_ms {
    Some(ms) if ms > 0 => ms
    _ => self.config.timeout_ms
  }
  let resp_json = post_json_resilient(
    self.client,
    self.breaker,
    endpoint,
    self.config.api_key,
    Json::object(body_map),
    eff_timeout,
    max_retries=self.max_retries,
  )
  let data_items = match resp_json {
    Json::Object(obj) =>
      match obj.get("data") {
        Some(Json::Array(arr)) => arr
        _ =>
          raise AiError::ParseError("embedding response missing 'data' array")
      }
    _ => raise AiError::ParseError("embedding response is not a JSON object")
  }
  let expected_count = texts.length()
  if data_items.length() != expected_count {
    raise AiError::ParseError(
      "embedding response count mismatch: expected \{expected_count}, got \{data_items.length()}",
    )
  }
  let indexed : Array[(Int32, Array[Double])] = []
  for pos in 0..<data_items.length() {
    match data_items[pos] {
      Json::Object(item) => {
        let idx = match item.get("index") {
          Some(Json::Number(n, ..)) => {
            if n.is_nan() || n.is_inf() {
              raise AiError::ParseError(
                "invalid non-finite index in embedding item \{pos}",
              )
            }
            n.to_int()
          }
          None => pos
          _ =>
            raise AiError::ParseError(
              "invalid index type in embedding item \{pos}",
            )
        }
        let emb_json = match item.get("embedding") {
          Some(v) => v
          None =>
            raise AiError::ParseError(
              "embedding item at index \{idx} missing 'embedding' field",
            )
        }
        let vec = parse_embedding_vector(emb_json, self.config.dimension, idx)
        indexed.push((idx, vec))
      }
      _ =>
        raise AiError::ParseError(
          "embedding data item at position \{pos} is not an object",
        )
    }
  }
  indexed.sort_by((a, b) => a.0.compare(b.0))
  let out : Array[Array[Double]] = []
  for i in 0..<expected_count {
    if indexed[i].0 != i {
      raise AiError::ParseError(
        "embedding response indices do not form a contiguous 0..\{expected_count - 1} range",
      )
    }
    out.push(indexed[i].1)
  }
  out
}

///|
/// Fail-open single-text embedding helper for online query paths.
/// Catches any `AiError` and returns `None` so retrieval degrades gracefully to BM25.
pub async fn EmbeddingClient::embed_one_fail_open(
  self : EmbeddingClient,
  text : String,
) -> Array[Double]? noraise {
  let vecs = self.embed_batch([text]) catch { _ => return None }
  if vecs.length() == 1 {
    Some(vecs[0])
  } else {
    None
  }
}

///|
/// Fail-open batch embedding helper for multi-query retrieval paths.
pub async fn EmbeddingClient::embed_batch_fail_open(
  self : EmbeddingClient,
  texts : Array[String],
) -> Array[Array[Double]]? noraise {
  if texts.is_empty() {
    return Some([])
  }
  let vecs = self.embed_batch(texts) catch { _ => return None }
  Some(vecs)
}
