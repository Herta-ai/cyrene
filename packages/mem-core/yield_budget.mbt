///|
/// Cooperative scheduler yield tracker for single-threaded `core/async` loops.
/// Calls `@async.pause()` whenever `ops` reaches `threshold` and resets `ops = 0`.
pub(all) struct YieldBudget {
  mut ops : Int32
  threshold : Int32
}

///|
pub fn YieldBudget::new(threshold~ : Int32 = 256) -> YieldBudget {
  let safe_threshold = if threshold <= 0 { 1 } else { threshold }
  { ops: 0, threshold: safe_threshold, }
}

///|
pub async fn YieldBudget::tick(self : YieldBudget) -> Unit noraise {
  self.ops += 1
  if self.ops >= self.threshold {
    self.ops = 0
    @async.pause()
  }
}

///|
pub async fn YieldBudget::tick_n(
  self : YieldBudget,
  count : Int32,
) -> Unit noraise {
  if count <= 0 {
    return
  }
  self.ops += count
  if self.ops >= self.threshold {
    self.ops = 0
    @async.pause()
  }
}

///|
pub fn YieldBudget::reset(self : YieldBudget) -> Unit {
  self.ops = 0
}

///|
fn is_cjk_char(ch : Char) -> Bool {
  let code = ch.to_int()
  (code >= 0x3000 && code <= 0x30FF) || // CJK punctuation, Hiragana, Katakana
  (code >= 0x3400 && code <= 0x4DBF) || // CJK Extension A
  (code >= 0x4E00 && code <= 0x9FFF) || // CJK Unified Ideographs
  (code >= 0xAC00 && code <= 0xD7AF) || // Hangul Syllables
  (code >= 0x1100 && code <= 0x11FF) || // Hangul Jamo
  (code >= 0xF900 && code <= 0xFAFF) || // CJK Compatibility Ideographs
  (code >= 0xFF00 && code <= 0xFFEF) || // Halfwidth & Fullwidth Forms
  (code >= 0x20000 && code <= 0x2FA1F) // CJK Extensions B..F
}

///|
/// CJK-aware token count estimator:
/// ASCII/Latin ~4 chars/token, CJK ~1.5 chars/token.
pub fn estimate_tokens(text : String) -> Int32 {
  if text.is_empty() {
    return 0
  }
  let mut cjk_chars : Int64 = 0L
  let mut other_chars : Int64 = 0L
  for ch in text {
    if is_cjk_char(ch) {
      cjk_chars += 1L
    } else {
      other_chars += 1L
    }
  }
  // Exact ceiling of (cjk_chars / 1.5 + other_chars / 4.0)
  // = ceil((8 * cjk_chars + 3 * other_chars) / 12)
  let numerator = 8L * cjk_chars + 3L * other_chars
  ((numerator + 11L) / 12L).to_int()
}
