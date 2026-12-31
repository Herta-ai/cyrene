///|
fn pearson_correlation(xs : Array[Double], ys : Array[Double]) -> Double {
  let n = xs.length()
  if n == 0 || ys.length() != n {
    return 0.0
  }
  let mut mx = 0.0
  let mut my = 0.0
  for i in 0..<n {
    mx = mx + xs[i]
    my = my + ys[i]
  }
  let nf = n.to_double()
  mx = mx / nf
  my = my / nf
  let mut num = 0.0
  let mut vx = 0.0
  let mut vy = 0.0
  for i in 0..<n {
    let dx = xs[i] - mx
    let dy = ys[i] - my
    num = num + dx * dy
    vx = vx + dx * dx
    vy = vy + dy * dy
  }
  if vx <= 0.0 || vy <= 0.0 {
    return 0.0
  }
  num / (vx.sqrt() * vy.sqrt())
}

///|
fn synth_vector(seed : Int32, dim : Int32) -> Array[Double] {
  let out = Array::make(dim, 0.0)
  let mut state = (seed.to_uint64() + 1UL) * 0x9E3779B97F4A7C15UL
  for i in 0..<dim {
    state = state ^ (state >> 12)
    state = state ^ (state << 25)
    state = state ^ (state >> 27)
    let raw = (state * 0x2545F4914F6CDD1DUL) >> 48
    // Map [0, 65535] -> [-1.0, 1.0]
    out[i] = raw.to_double() / 32767.5 - 1.0
  }
  out
}

///|
test "quantize_int8_sym and encode_f32_le preserve cosine similarity with >0.999 correlation" {
  let dim = 128
  let query = synth_vector(7, dim)
  let query_norm = @mem_ai.l2_normalize(query)

  // Verify unit norm
  let mut norm_sq = 0.0
  for v in query_norm {
    norm_sq = norm_sq + v * v
  }
  assert_true((norm_sq - 1.0).abs() < 1.0e-9)

  // Single-vector decode round-trip checks (including negative two's complement values)
  let sample = [3.0, -4.0, 0.0, 1.5, -0.25, 2.75]
  let q_i8 = @mem_ai.quantize_int8_sym(sample)
  assert_eq(q_i8.quant_type, "int8_sym")
  assert_eq(q_i8.dim, 6)
  assert_eq(q_i8.vec_blob.length(), 6)
  let dec_i8 = @mem_ai.decode_quantized(q_i8)
  assert_true(@mem_ai.cosine_similarity(sample, dec_i8) > 0.9995)

  let q_f32 = @mem_ai.encode_f32_le(sample)
  assert_eq(q_f32.quant_type, "f32_le")
  assert_eq(q_f32.dim, 6)
  assert_eq(q_f32.vec_blob.length(), 24)
  let dec_f32 = @mem_ai.decode_quantized(q_f32)
  assert_true(@mem_ai.cosine_similarity(sample, dec_f32) > 0.999999)

  // Batch dot-product accuracy & correlation across 32 diverse 128-dim vectors
  let exact_scores : Array[Double] = []
  let i8_scores : Array[Double] = []
  let f32_scores : Array[Double] = []
  for k in 0..<32 {
    let doc = synth_vector(100 + k, dim)
    let exact = @mem_ai.cosine_similarity(query, doc)
    let dot_i8 = @mem_ai.dot_quantized(
      query_norm,
      @mem_ai.quantize_int8_sym(doc),
    )
    let dot_f32 = @mem_ai.dot_quantized(query_norm, @mem_ai.encode_f32_le(doc))
    assert_true((exact - dot_i8).abs() < 0.01)
    assert_true((exact - dot_f32).abs() < 1.0e-5)
    exact_scores.push(exact)
    i8_scores.push(dot_i8)
    f32_scores.push(dot_f32)
  }
  assert_true(pearson_correlation(exact_scores, i8_scores) > 0.999)
  assert_true(pearson_correlation(exact_scores, f32_scores) > 0.99999)
}

///|
test "compute_embed_fingerprint is deterministic, normalizes URL/quant, and excludes API key" {
  let fp1 = @mem_ai.compute_embed_fingerprint(
    "http://127.0.0.1:11434/v1", "bge-m3", 1024, "int8",
  )
  let fp2 = @mem_ai.compute_embed_fingerprint(
    "http://127.0.0.1:11434/v1/", "bge-m3", 1024, "int8_sym",
  )
  assert_eq(fp1, fp2)
  assert_eq(fp1.length(), 64)

  // Changing API key on EmbeddingClient must NOT change fingerprint
  let mock = @runtime.MockHttpClient::MockHttpClient(_req => {
    @http.Response::text("{}", status=200)
  })
  let c_a = @mem_ai.EmbeddingClient::EmbeddingClient(
    @mem_ai.EmbeddingClientConfig::EmbeddingClientConfig(
      base_url="https://api.example.test/v1",
      api_key="sk-secret-alpha-111",
      model="text-embedding-3-small",
      dimension=512,
      quantization="int8",
    ),
    client=mock,
  )
  let c_b = @mem_ai.EmbeddingClient::EmbeddingClient(
    @mem_ai.EmbeddingClientConfig::EmbeddingClientConfig(
      base_url="https://api.example.test/v1/",
      api_key="sk-secret-beta-999",
      model="text-embedding-3-small",
      dimension=512,
      quantization="int8_sym",
    ),
    client=mock,
  )
  assert_eq(c_a.fingerprint(), c_b.fingerprint())
  assert_false(c_a.fingerprint().contains("sk-secret"))

  // Changing model, dimension, quantization, or chunk_cfg DOES change fingerprint
  let fp_other_model = @mem_ai.compute_embed_fingerprint(
    "http://127.0.0.1:11434/v1", "nomic-embed-text", 1024, "int8",
  )
  let fp_other_quant = @mem_ai.compute_embed_fingerprint(
    "http://127.0.0.1:11434/v1", "bge-m3", 1024, "f32",
  )
  let fp_other_chunk = @mem_ai.compute_embed_fingerprint(
    "http://127.0.0.1:11434/v1",
    "bge-m3",
    1024,
    "int8",
    chunk_cfg="c1800_o270",
  )
  assert_true(fp1 != fp_other_model)
  assert_true(fp1 != fp_other_quant)
  assert_true(fp1 != fp_other_chunk)
}

///|
async test "EmbeddingClient::embed_batch sorts by index, retries 429, and fails open on 503" {
  let calls = Ref(0)
  let seen_auth = Ref("")
  let mock = @runtime.MockHttpClient::MockHttpClient(req => {
    calls.val = calls.val + 1
    seen_auth.val = req.header("authorization").unwrap_or("")
    if calls.val == 1 {
      // Simulate 429 with numeric Retry-After: 0 for fast deterministic test
      return @http.Response::text(
        "{\"error\":\"rate limited\"}",
        status=429,
        headers=@http.Headers::Headers(entries=[("retry-after", "0")]),
      )
    }
    // Return data items intentionally out-of-order (index 1 before index 0)
    @http.Response::text(
      "{\"object\":\"list\",\"data\":[{\"object\":\"embedding\",\"index\":1,\"embedding\":[0.0,1.0,0.0,0.0]},{\"object\":\"embedding\",\"index\":0,\"embedding\":[1.0,0.0,0.0,0.0]}]}",
      status=200,
    )
  })
  let cfg = @mem_ai.EmbeddingClientConfig::EmbeddingClientConfig(
    base_url="http://127.0.0.1:11434/v1",
    api_key="sk-embed-test-key",
    model="bge-m3",
    dimension=4,
    quantization="int8",
    timeout_ms=1000,
  )
  let emb = @mem_ai.EmbeddingClient::EmbeddingClient(cfg, client=mock)

  // Empty batch does not make any HTTP call
  let empty_res = emb.embed_batch([])
  assert_eq(empty_res.length(), 0)
  assert_eq(calls.val, 0)

  // Batch retries 429 and returns vectors sorted by index
  let vecs = emb.embed_batch(["hello", "world"])
  assert_eq(calls.val, 2)
  assert_eq(seen_auth.val, "Bearer sk-embed-test-key")
  assert_eq(vecs.length(), 2)
  assert_eq(vecs[0], [1.0, 0.0, 0.0, 0.0])
  assert_eq(vecs[1], [0.0, 1.0, 0.0, 0.0])

  // 503 outage -> embed_one_fail_open returns None cleanly and error never leaks API key
  let outage_calls = Ref(0)
  let secret = "sk-super-secret-do-not-leak"
  let mock_503 = @runtime.MockHttpClient::MockHttpClient(_req => {
    outage_calls.val = outage_calls.val + 1
    @http.Response::text("backend failed for token \{secret}", status=503)
  })
  let cb = @resilience.CircuitBreaker::CircuitBreaker(
    config=@resilience.CircuitBreakerConfig::CircuitBreakerConfig(
      failure_threshold=2,
      reset_timeout_ms=60000L,
    ),
  )
  let emb_down = @mem_ai.EmbeddingClient::EmbeddingClient(
    @mem_ai.EmbeddingClientConfig::EmbeddingClientConfig(
      base_url="http://127.0.0.1:11434/v1",
      api_key=secret,
      model="bge-m3",
      dimension=4,
      timeout_ms=500,
    ),
    client=mock_503,
    breaker=cb,
    max_retries=1,
  )
  let fail_open_res = emb_down.embed_one_fail_open("query")
  assert_true(fail_open_res is None)
  assert_eq(outage_calls.val, 2)
  assert_eq(cb.state(), @resilience.CircuitState::Open)

  // Subsequent direct call fails fast with CircuitOpen without hitting MockHttpClient
  let mut got_circuit_open = false
  ignore(emb_down.embed_batch(["after-open"])) catch {
    @mem_ai.AiError::CircuitOpen(msg) => {
      got_circuit_open = true
      assert_false(msg.contains(secret))
    }
    _ => ()
  }
  assert_true(got_circuit_open)
  assert_eq(outage_calls.val, 2)

  // Direct error on HTTP 401 scrubs echoed API key
  let mock_401 = @runtime.MockHttpClient::MockHttpClient(_req => {
    @http.Response::text("invalid key: \{secret}", status=401)
  })
  let emb_401 = @mem_ai.EmbeddingClient::EmbeddingClient(
    @mem_ai.EmbeddingClientConfig::EmbeddingClientConfig(
      base_url="https://api.example.test/v1",
      api_key=secret,
      model="bge-m3",
      dimension=4,
      timeout_ms=500,
    ),
    client=mock_401,
    max_retries=2,
  )
  let mut scrubbed = false
  ignore(emb_401.embed_batch(["auth-check"])) catch {
    @mem_ai.AiError::HttpStatus(code, msg) => {
      assert_eq(code, 401)
      assert_false(msg.contains(secret))
      assert_true(msg.contains("[REDACTED]"))
      scrubbed = true
    }
    _ => ()
  }
  assert_true(scrubbed)
}

///|
async test "RerankClient::rerank_fail_open scores normally, rejects constant 0.5 sentinel, and fails open on timeout" {
  // 1. Normal out-of-order Cohere/BGE response is aligned back to input doc order
  let mock_ok = @runtime.MockHttpClient::MockHttpClient(_req => {
    @http.Response::text(
      "{\"results\":[{\"index\":2,\"relevance_score\":0.92},{\"index\":0,\"relevance_score\":0.41},{\"index\":1,\"relevance_score\":0.73}]}",
      status=200,
    )
  })
  let rr_ok = @mem_ai.RerankClient::RerankClient(
    @mem_ai.RerankClientConfig::RerankClientConfig(
      base_url="https://rerank.example.test/v1",
      api_key="sk-rr",
      model="BAAI/bge-reranker-v2-m3",
      timeout_ms=1000,
    ),
    client=mock_ok,
  )
  let scores = rr_ok.rerank_fail_open("moonbit async", ["doc0", "doc1", "doc2"])
  assert_eq(scores, Some([0.41, 0.73, 0.92]))

  // 2. Constant 0.5 sentinel across >= 2 docs must return None (Fail-Open)
  let mock_sentinel = @runtime.MockHttpClient::MockHttpClient(_req => {
    @http.Response::text(
      "{\"results\":[{\"index\":0,\"relevance_score\":0.5},{\"index\":1,\"relevance_score\":0.5},{\"index\":2,\"relevance_score\":0.5}]}",
      status=200,
    )
  })
  let rr_sentinel = @mem_ai.RerankClient::RerankClient(
    @mem_ai.RerankClientConfig::RerankClientConfig(
      base_url="https://rerank.example.test/v1",
      model="BAAI/bge-reranker-v2-m3",
      timeout_ms=1000,
    ),
    client=mock_sentinel,
  )
  let sentinel_res = rr_sentinel.rerank_fail_open("moonbit async", [
    "a", "b", "c",
  ])
  assert_true(sentinel_res is None)

  // 3. Slow upstream exceeding timeout_ms returns None (Fail-Open)
  let mock_slow = @runtime.MockHttpClient::MockHttpClient(_req => {
    @async.sleep(300)
    @http.Response::text(
      "{\"results\":[{\"index\":0,\"relevance_score\":0.9},{\"index\":1,\"relevance_score\":0.1}]}",
      status=200,
    )
  })
  let rr_slow = @mem_ai.RerankClient::RerankClient(
    @mem_ai.RerankClientConfig::RerankClientConfig(
      base_url="https://rerank.example.test/v1",
      model="BAAI/bge-reranker-v2-m3",
      timeout_ms=40,
    ),
    client=mock_slow,
    max_retries=0,
  )
  let slow_res = rr_slow.rerank_fail_open("moonbit async", ["a", "b"])
  assert_true(slow_res is None)
}

///|
async test "ChatClient::complete_json strips markdown fences and repairs malformed LLM JSON" {
  let malformed_content = "```json\n{title: 'Cyrene Note', tags: ['moonbit', 'rag',], score: 42,}\n```"
  let msg_obj : Map[String, Json] = Map([])
  msg_obj["role"] = Json::string("assistant")
  msg_obj["content"] = Json::string(malformed_content)
  let choice_obj : Map[String, Json] = Map([])
  choice_obj["index"] = Json::number(0.0)
  choice_obj["message"] = Json::object(msg_obj)
  let resp_obj : Map[String, Json] = Map([])
  resp_obj["choices"] = Json::array([Json::object(choice_obj)])
  let resp_body = Json::object(resp_obj).stringify()

  let mock = @runtime.MockHttpClient::MockHttpClient(_req => {
    @http.Response::text(resp_body, status=200)
  })
  let chat = @mem_ai.ChatClient::ChatClient(
    @mem_ai.ChatClientConfig::ChatClientConfig(
      base_url="https://chat.example.test/v1",
      api_key="sk-chat-test",
      model="gpt-4o-mini",
      timeout_ms=2000,
    ),
    client=mock,
  )
  let parsed = chat.complete_json("Return JSON only.", "Summarize note.")
  match parsed {
    Json::Object(obj) => {
      assert_eq(obj.get("title"), Some(Json::string("Cyrene Note")))
      assert_eq(obj.get("score"), Some(Json::number(42.0)))
      match obj.get("tags") {
        Some(Json::Array(tags)) => {
          assert_eq(tags.length(), 2)
          assert_eq(tags[0], Json::string("moonbit"))
          assert_eq(tags[1], Json::string("rag"))
        }
        _ => fail("expected repaired 'tags' array")
      }
    }
    _ => fail("expected repaired JSON object")
  }
}
