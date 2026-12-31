///|
/// Shadow text view mapping each character in `shadow` back to its half-open
/// character span `[orig_starts[k], orig_ends[k])` in the cleaned source text.
///
/// Built by stripping Unicode `Default_Ignorable_Code_Point` characters and
/// decoding one layer of JSON `\uXXXX` escapes so secrets split with zero-width
/// characters or Unicode escapes can be matched whole and replaced in the
/// original cleaned text without disturbing benign text.
#derive(Eq, Debug)
pub(all) struct ShadowView {
  shadow : String
  orig_starts : Array[Int32]
  orig_ends : Array[Int32]
}

///|
/// Return true when `c` is a Unicode bidirectional override, embedding,
/// isolate, or directional mark commonly abused in visual spoofing attacks.
pub fn is_bidi_control(c : Char) -> Bool {
  let cp = c.to_int()
  (cp >= 0x202A && cp <= 0x202E) ||
  (cp >= 0x2066 && cp <= 0x2069) ||
  cp == 0x200E ||
  cp == 0x200F ||
  cp == 0x061C
}

///|
/// Return true when `c` is a Unicode `Default_Ignorable_Code_Point` such as
/// zero-width space (`U+200B`), ZWNJ (`U+200C`), ZWJ (`U+200D`), soft hyphen
/// (`U+00AD`), BOM (`U+FEFF`), word joiner (`U+2060`), variation selectors, or
/// Unicode tag characters.
pub fn is_default_ignorable(c : Char) -> Bool {
  let cp = c.to_int()
  cp == 0x00AD ||
  cp == 0x034F ||
  cp == 0x061C ||
  cp == 0x115F ||
  cp == 0x1160 ||
  cp == 0x17B4 ||
  cp == 0x17B5 ||
  (cp >= 0x180B && cp <= 0x180F) ||
  (cp >= 0x200B && cp <= 0x200F) ||
  (cp >= 0x202A && cp <= 0x202E) ||
  (cp >= 0x2060 && cp <= 0x206F) ||
  cp == 0x3164 ||
  (cp >= 0xFE00 && cp <= 0xFE0F) ||
  cp == 0xFEFF ||
  cp == 0xFFA0 ||
  (cp >= 0xFFF0 && cp <= 0xFFF8) ||
  (cp >= 0x1BCA0 && cp <= 0x1BCA3) ||
  (cp >= 0x1D173 && cp <= 0x1D17A) ||
  (cp >= 0xE0000 && cp <= 0xE0FFF)
}

///|
/// Strip ANSI/VT terminal escape sequences (CSI, OSC, C1 CSI, 2-byte ESC
/// sequences) and Unicode Bidi control/override characters from `text`.
pub fn strip_ansi_and_bidi(text : String) -> String {
  let chars = text.to_array()
  let n = chars.length()
  let sb = StringBuilder::StringBuilder(capacity=text.length())
  let mut i : Int32 = 0

  while i < n {
    let c = chars[i]
    let cp = c.to_int()

    // ESC-initiated ANSI/VT sequence
    if cp == 0x1B {
      if i + 1 < n {
        let next_cp = chars[i + 1].to_int()
        if next_cp == 0x5B {
          // CSI: ESC [ <params 0x30..0x3F>* <interm 0x20..0x2F>* <final 0x40..0x7E>
          let mut j = i + 2
          while j < n {
            let b = chars[j].to_int()
            if b >= 0x30 && b <= 0x3F {
              j += 1
            } else {
              break
            }
          }
          while j < n {
            let b = chars[j].to_int()
            if b >= 0x20 && b <= 0x2F {
              j += 1
            } else {
              break
            }
          }
          if j < n {
            let final_b = chars[j].to_int()
            if final_b >= 0x40 && final_b <= 0x7E {
              i = j + 1
              continue
            }
          }
          // Unterminated CSI: strip just the ESC byte.
          i += 1
          continue
        } else if next_cp == 0x5D {
          // OSC: ESC ] ... (BEL 0x07 | ST ESC \)
          let mut j = i + 2
          let mut terminated = false
          while j < n {
            let b = chars[j].to_int()
            if b == 0x07 {
              i = j + 1
              terminated = true
              break
            } else if b == 0x1B && j + 1 < n && chars[j + 1].to_int() == 0x5C {
              i = j + 2
              terminated = true
              break
            } else if b == 0x0A {
              // Do not swallow across lines if OSC is unterminated.
              break
            }
            j += 1
          }
          if terminated {
            continue
          }
          i += 1
          continue
        } else if (
            next_cp == 0x28 ||
            next_cp == 0x29 ||
            next_cp == 0x2A ||
            next_cp == 0x2B
          ) &&
          i + 2 < n {
          // Charset designation: ESC ( B, ESC ) 0, etc.
          let third = chars[i + 2].to_int()
          if third >= 0x20 && third <= 0x7E {
            i += 3
            continue
          }
        } else if next_cp >= 0x40 && next_cp <= 0x7E {
          // 2-byte Fe/Fs/Fp ESC sequence
          i += 2
          continue
        }
      }
      // Bare ESC control character
      i += 1
      continue
    }

    // Single-byte C1 CSI (U+009B)
    if cp == 0x009B {
      let mut j = i + 1
      while j < n {
        let b = chars[j].to_int()
        if b >= 0x30 && b <= 0x3F {
          j += 1
        } else {
          break
        }
      }
      while j < n {
        let b = chars[j].to_int()
        if b >= 0x20 && b <= 0x2F {
          j += 1
        } else {
          break
        }
      }
      if j < n {
        let final_b = chars[j].to_int()
        if final_b >= 0x40 && final_b <= 0x7E {
          i = j + 1
          continue
        }
      }
      i += 1
      continue
    }

    // Unicode Bidi control/override characters
    if is_bidi_control(c) {
      i += 1
      continue
    }

    sb.write_char(c)
    i += 1
  }

  sb.to_string()
}

///|
fn hex_digit_value(c : Char) -> Int32? {
  let cp = c.to_int()
  if cp >= 0x30 && cp <= 0x39 {
    Some(cp - 0x30)
  } else if cp >= 0x41 && cp <= 0x46 {
    Some(cp - 0x41 + 10)
  } else if cp >= 0x61 && cp <= 0x66 {
    Some(cp - 0x61 + 10)
  } else {
    None
  }
}

///|
fn parse_u4_escape(chars : Array[Char], pos : Int32) -> Int32? {
  if pos + 5 >= chars.length() {
    return None
  }
  if chars[pos] != '\\' || chars[pos + 1] != 'u' {
    return None
  }
  match
    (
      hex_digit_value(chars[pos + 2]),
      hex_digit_value(chars[pos + 3]),
      hex_digit_value(chars[pos + 4]),
      hex_digit_value(chars[pos + 5]),
    ) {
    (Some(d0), Some(d1), Some(d2), Some(d3)) =>
      Some((d0 << 12) | (d1 << 8) | (d2 << 4) | d3)
    _ => None
  }
}

///|
/// Build a `ShadowView` over `cleaned` by decoding one layer of JSON `\uXXXX`
/// escapes (including UTF-16 surrogate pairs) and dropping Unicode
/// `Default_Ignorable_Code_Point` characters while recording exact original
/// character spans `[orig_starts[k], orig_ends[k])` into `cleaned.to_array()`.
pub fn build_shadow_view(cleaned : String) -> ShadowView {
  let chars = cleaned.to_array()
  let n = chars.length()
  let sb = StringBuilder::StringBuilder(capacity=cleaned.length())
  let orig_starts : Array[Int32] = Array::Array(capacity=n)
  let orig_ends : Array[Int32] = Array::Array(capacity=n)
  let mut i : Int32 = 0

  while i < n {
    match parse_u4_escape(chars, i) {
      Some(code) =>
        if code >= 0xD800 && code <= 0xDBFF {
          // Leading surrogate: check for immediately following trailing surrogate \uDC00..\uDFFF.
          match parse_u4_escape(chars, i + 6) {
            Some(low) if low >= 0xDC00 && low <= 0xDFFF => {
              let scalar = 0x10000 + ((code - 0xD800) << 10) + (low - 0xDC00)
              match scalar.to_char() {
                Some(decoded) => {
                  if !is_default_ignorable(decoded) {
                    sb.write_char(decoded)
                    orig_starts.push(i)
                    orig_ends.push(i + 12)
                  }
                  i += 12
                  continue
                }
                None => ()
              }
            }
            _ => ()
          }
        } else if code < 0xD800 || code > 0xDFFF {
          match code.to_char() {
            Some(decoded) => {
              if !is_default_ignorable(decoded) {
                sb.write_char(decoded)
                orig_starts.push(i)
                orig_ends.push(i + 6)
              }
              i += 6
              continue
            }
            None => ()
          }
        }
      None => ()
    }

    let c = chars[i]
    if !is_default_ignorable(c) {
      sb.write_char(c)
      orig_starts.push(i)
      orig_ends.push(i + 1)
    }
    i += 1
  }

  { shadow: sb.to_string(), orig_starts, orig_ends, }
}
