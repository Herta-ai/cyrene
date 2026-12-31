///|
/// Cross-modality consensus bonus added when a candidate hits both BM25 and Vector roads
/// (calibrated to the `1 / 60` RRF scale).
pub let consensus_bonus : Double = 0.012

///|
/// Weighted Reciprocal Rank Fusion score for a 0-based rank (`rank = 0` is rank #1).
pub fn rrf_score(
  rank_zero_based : Int32,
  weight : Double,
  k~ : Double = 60.0,
) -> Double {
  let safe_rank = if rank_zero_based < 0 { 0 } else { rank_zero_based }
  let safe_k = if k <= 0.0 || k.is_nan() { 60.0 } else { k }
  let denom = safe_k + (safe_rank + 1).to_double()
  weight / denom
}

///|
/// One-time top-rank bonus based on the candidate's best 0-based rank across retrieval roads:
/// `#1 (0) -> +0.05`, `#2..#3 (1..2) -> +0.02`, otherwise `0.0`.
pub fn top_rank_bonus(best_rank_zero_based : Int32) -> Double {
  if best_rank_zero_based == 0 {
    0.05
  } else if best_rank_zero_based == 1 || best_rank_zero_based == 2 {
    0.02
  } else {
    0.0
  }
}

///|
/// Hub-IDF attenuation factor `1 / ln(1 + df)` preventing high-degree hub entities
/// from flooding 1-hop graph diffusion. Safely clamps `df >= 1`.
pub fn hub_idf_weight(df : Int64) -> Double {
  let safe_df = if df < 1L { 1L } else { df }
  let denom = @math.ln(1.0 + safe_df.to_double())
  if denom <= 0.0 || denom.is_nan() {
    1.0
  } else {
    1.0 / denom
  }
}

///|
/// Computes bounded authority multiplier `[0.55, 1.50]` combining `doc_kind`, `trust_class`
/// (`tool_result` × `0.85`), and `pinned` bias; soft-superseded memories are strongly
/// demoted (`× 0.15`).
pub fn authority_multiplier(
  doc_kind : String,
  trust_class : String,
  pinned : Bool,
  is_superseded : Bool,
) -> Double {
  let kind_base = match doc_kind.trim().to_owned().to_lower() {
    "core_memory" => 1.30
    "semantic" => 1.15
    "skill" => 1.10
    "resource" => 1.00
    "episodic" => 0.90
    _ => 1.00
  }
  let trust_mult = match @mem_core.TrustClass::from_string(trust_class) {
    Some(tc) => tc.trust_weight()
    None => 1.0
  }
  let pin_mult = if pinned { 1.15 } else { 1.0 }
  let raw = kind_base * trust_mult * pin_mult
  let bounded = if raw < 0.55 { 0.55 } else if raw > 1.50 { 1.50 } else { raw }
  if is_superseded {
    bounded * 0.15
  } else {
    bounded
  }
}

///|
/// Recency & activation heat factor for episodic memories:
/// returns `1.0` for non-episodic documents, and
/// `0.6 + 0.4 * sigmoid(ln(1 + active_count)) * 2^(-age_days / 21.0)` for `episodic`.
pub fn episodic_heat_factor(
  doc_kind : String,
  active_count : Int32,
  age_days : Double,
) -> Double {
  if doc_kind.trim().to_owned().to_lower() != "episodic" {
    return 1.0
  }
  let safe_count = if active_count < 0 { 0 } else { active_count }
  let safe_age = if age_days < 0.0 || age_days.is_nan() {
    0.0
  } else {
    age_days
  }
  let x = @math.ln(1.0 + safe_count.to_double())
  let sigmoid = 1.0 / (1.0 + @math.exp(-x))
  let decay = @math.pow(2.0, -safe_age / 21.0)
  0.6 + 0.4 * sigmoid * decay
}

///|
/// Position-aware rerank blend combining RRF reciprocal rank `1 / r` with cross-encoder
/// `rerank_score`:
/// - `r in 1..3`:  `w = 0.75`
/// - `r in 4..10`: `w = 0.60`
/// - `r >= 11`:    `w = 0.40`
pub fn position_aware_rerank_blend(
  rrf_rank_1based : Int32,
  rerank_score : Double,
) -> Double {
  let r = if rrf_rank_1based < 1 { 1 } else { rrf_rank_1based }
  let w = if r <= 3 { 0.75 } else if r <= 10 { 0.60 } else { 0.40 }
  let rr = if rerank_score.is_nan() {
    0.0
  } else if rerank_score < 0.0 {
    0.0
  } else if rerank_score > 1.0 {
    1.0
  } else {
    rerank_score
  }
  w * (1.0 / r.to_double()) + (1.0 - w) * rr
}
