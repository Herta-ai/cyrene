///|
pub let quant_type_int8_sym : String = "int8_sym"

///|
pub let quant_type_f32_le : String = "f32_le"

///|
/// Compact serialized vector representation stored in SQLite `embedding_cache`.
#derive(Debug, Eq)
pub(all) struct QuantizedVec {
  quant_type : String
  scale_factor : Double
  vec_blob : Bytes
  dim : Int32
}

///|
/// Return the L2-normalized copy of `vec`.
/// Zero, empty, or non-finite vectors normalize safely to an all-zero vector of matching length.
pub fn l2_normalize(vec : Array[Double]) -> Array[Double] {
  let n = vec.length()
  if n == 0 {
    return []
  }
  let mut sum_sq = 0.0
  for i in 0..<n {
    let v = vec[i]
    if v.is_nan() || v.is_inf() {
      return Array::make(n, 0.0)
    }
    sum_sq = sum_sq + v * v
  }
  if sum_sq <= 0.0 || sum_sq.is_nan() || sum_sq.is_inf() {
    return Array::make(n, 0.0)
  }
  let inv_norm = 1.0 / sum_sq.sqrt()
  let out = Array::make(n, 0.0)
  for i in 0..<n {
    out[i] = vec[i] * inv_norm
  }
  out
}

///|
/// Symmetric Int8 quantization after L2 normalization.
/// Uses `scale = max_abs / 127.0` and stores signed values `[-127, 127]` as two's complement bytes.
pub fn quantize_int8_sym(vec : Array[Double]) -> QuantizedVec {
  let norm = l2_normalize(vec)
  let dim = norm.length()
  if dim == 0 {
    return {
      quant_type: quant_type_int8_sym,
      scale_factor: 1.0,
      vec_blob: b"",
      dim: 0,
    }
  }
  let mut max_abs = 0.0
  for i in 0..<dim {
    let a = norm[i].abs()
    if a > max_abs {
      max_abs = a
    }
  }
  if max_abs <= 0.0 || max_abs.is_nan() || max_abs.is_inf() {
    return {
      quant_type: quant_type_int8_sym,
      scale_factor: 1.0,
      vec_blob: Bytes::make(dim, b'\x00'),
      dim,
    }
  }
  let scale = max_abs / 127.0
  let inv_scale = 127.0 / max_abs
  let buf = Array::make(dim, b'\x00')
  for i in 0..<dim {
    let rounded = (norm[i] * inv_scale).round().to_int()
    let clamped = if rounded > 127 {
      127
    } else if rounded < -127 {
      -127
    } else {
      rounded
    }
    buf[i] = (clamped & 0xFF).to_byte()
  }
  {
    quant_type: quant_type_int8_sym,
    scale_factor: scale,
    vec_blob: Bytes::from_array(buf),
    dim,
  }
}

///|
/// L2-normalize `vec` and encode as IEEE 754 float32 little-endian bytes.
pub fn encode_f32_le(vec : Array[Double]) -> QuantizedVec {
  let norm = l2_normalize(vec)
  let dim = norm.length()
  if dim == 0 {
    return {
      quant_type: quant_type_f32_le,
      scale_factor: 1.0,
      vec_blob: b"",
      dim: 0,
    }
  }
  let buf = Array::make(dim * 4, b'\x00')
  for i in 0..<dim {
    let bits = Float::from_double(norm[i]).reinterpret_as_uint()
    let base = i * 4
    buf[base] = (bits & 0xFFU).to_byte()
    buf[base + 1] = ((bits >> 8) & 0xFFU).to_byte()
    buf[base + 2] = ((bits >> 16) & 0xFFU).to_byte()
    buf[base + 3] = ((bits >> 24) & 0xFFU).to_byte()
  }
  {
    quant_type: quant_type_f32_le,
    scale_factor: 1.0,
    vec_blob: Bytes::from_array(buf),
    dim,
  }
}

///|
/// Normalize quantization name to canonical storage tag (`int8_sym` or `f32_le`).
pub fn canonical_quant_type(quant : String) -> String {
  let q = quant.trim().to_owned().to_lower()
  if q == "f32" || q == "f32_le" || q == "fp32" || q == "float32" {
    quant_type_f32_le
  } else {
    quant_type_int8_sym
  }
}

///|
/// Quantize/encode `vec` according to configured quantization mode (`int8`/`int8_sym` or `f32`/`f32_le`).
pub fn quantize_vec(vec : Array[Double], quantization : String) -> QuantizedVec {
  if canonical_quant_type(quantization) == quant_type_f32_le {
    encode_f32_le(vec)
  } else {
    quantize_int8_sym(vec)
  }
}

///|
/// Decode a `QuantizedVec` back into a `Double` array (useful for inspection and tests).
pub fn decode_quantized(qv : QuantizedVec) -> Array[Double] {
  let n = qv.dim
  if n <= 0 {
    return []
  }
  let out = Array::make(n, 0.0)
  let blob = qv.vec_blob
  if qv.quant_type == quant_type_int8_sym {
    if blob.length() < n {
      return []
    }
    for i in 0..<n {
      let raw = blob[i].to_int()
      let signed = if raw >= 128 { raw - 256 } else { raw }
      out[i] = signed.to_double() * qv.scale_factor
    }
    out
  } else if qv.quant_type == quant_type_f32_le {
    if blob.length() < n * 4 {
      return []
    }
    for i in 0..<n {
      let base = i * 4
      let bits = blob[base].to_uint() |
        (blob[base + 1].to_uint() << 8) |
        (blob[base + 2].to_uint() << 16) |
        (blob[base + 3].to_uint() << 24)
      out[i] = Float::reinterpret_from_uint(bits).to_double() * qv.scale_factor
    }
    out
  } else {
    []
  }
}

///|
/// Allocation-free dot product between a normalized query vector and a `QuantizedVec`.
/// Supports both `int8_sym` and `f32_le`. Returns `0.0` on dimension or format mismatch.
pub fn dot_quantized(query_norm : Array[Double], qv : QuantizedVec) -> Double {
  let n = qv.dim
  if n <= 0 || query_norm.length() != n {
    return 0.0
  }
  let blob = qv.vec_blob
  if qv.quant_type == quant_type_int8_sym {
    if blob.length() < n {
      return 0.0
    }
    let mut acc = 0.0
    for i in 0..<n {
      let raw = blob[i].to_int()
      let signed = if raw >= 128 { raw - 256 } else { raw }
      acc = acc + query_norm[i] * signed.to_double()
    }
    acc * qv.scale_factor
  } else if qv.quant_type == quant_type_f32_le {
    if blob.length() < n * 4 {
      return 0.0
    }
    let mut acc = 0.0
    for i in 0..<n {
      let base = i * 4
      let bits = blob[base].to_uint() |
        (blob[base + 1].to_uint() << 8) |
        (blob[base + 2].to_uint() << 16) |
        (blob[base + 3].to_uint() << 24)
      let v = Float::reinterpret_from_uint(bits).to_double()
      acc = acc + query_norm[i] * v
    }
    acc * qv.scale_factor
  } else {
    0.0
  }
}

///|
/// Cosine similarity between two dense vectors (returns `0.0` for empty, mismatched, or zero-norm inputs).
pub fn cosine_similarity(a : Array[Double], b : Array[Double]) -> Double {
  let n = a.length()
  if n == 0 || b.length() != n {
    return 0.0
  }
  let mut dot = 0.0
  let mut na = 0.0
  let mut nb = 0.0
  for i in 0..<n {
    let x = a[i]
    let y = b[i]
    if x.is_nan() || x.is_inf() || y.is_nan() || y.is_inf() {
      return 0.0
    }
    dot = dot + x * y
    na = na + x * x
    nb = nb + y * y
  }
  if na <= 0.0 || nb <= 0.0 {
    return 0.0
  }
  dot / (na.sqrt() * nb.sqrt())
}

///|
fn normalize_fingerprint_url(base_url : String) -> String {
  let trimmed = base_url.trim().to_owned()
  let no_frag = match trimmed.find("#") {
    Some(idx) => trimmed[:idx].to_owned()
    None => trimmed
  }
  let no_query = match no_frag.find("?") {
    Some(idx) => no_frag[:idx].to_owned()
    None => no_frag
  }
  let mut out = no_query
  while out.has_suffix("/") {
    out = out[:out.length() - 1].to_owned()
  }
  out
}

///|
/// Compute deterministic SHA-256 model fingerprint for fail-closed embedding cache isolation.
/// Deliberately excludes API keys and URL query parameters.
pub fn compute_embed_fingerprint(
  base_url : String,
  model : String,
  dim : Int32,
  quant : String,
  chunk_cfg~ : String = "c3600_o540",
) -> String {
  let norm_url = normalize_fingerprint_url(base_url)
  let norm_model = model.trim().to_owned()
  let norm_quant = canonical_quant_type(quant)
  let norm_chunk = chunk_cfg.trim().to_owned()
  let material = "\{norm_url}|\{norm_model}|\{dim}|raw|\{norm_chunk}|\{norm_quant}"
  @crypto.sha256_hex(@utf8.encode(material))
}
