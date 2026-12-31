///|
const MAX_FTS_QUERY_CHARS : Int32 = 4096

///|
const MAX_FTS_QUERY_TERMS : Int32 = 64

///|
fn is_english_stopword(term : String) -> Bool {
  match term {
    "the"
    | "a"
    | "an"
    | "is"
    | "are"
    | "of"
    | "to"
    | "in"
    | "for"
    | "on"
    | "with"
    | "at"
    | "by"
    | "from"
    | "as"
    | "and"
    | "or"
    | "not"
    | "how"
    | "what"
    | "why"
    | "where"
    | "when" => true
    _ => false
  }
}

///|
fn sanitize_fts_raw_input(raw : String) -> String {
  let sb = StringBuilder()
  let mut count : Int32 = 0
  for ch in raw {
    if count >= MAX_FTS_QUERY_CHARS {
      break
    }
    let code = ch.to_int()
    if code == 0 || ch == ':' || code < 0x20 || code == 0x7F {
      sb.write_char(' ')
    } else {
      sb.write_char(ch)
    }
    count += 1
  }
  sb.to_string()
}

///|
fn quote_fts_term(term : String) -> String {
  let sb = StringBuilder()
  sb.write_char('"')
  for ch in term {
    if ch == '"' {
      sb.write_string("\"\"")
    } else {
      sb.write_char(ch)
    }
  }
  sb.write_char('"')
  sb.to_string()
}

///|
/// Builds an error-proof SQLite FTS5 `MATCH` expression from arbitrary user input.
///
/// - Caps raw input at 4,096 characters and replaces NUL, control characters, and
///   bare `:` with spaces so FTS5 column-filter syntax errors can never occur.
/// - Tokenizes symmetrically via `@mem_parse.tokenize_query_terms` (splitting CJK,
///   camelCase, snake_case, and compound tokens like `PIO-1384`, `core/async`, `1.0.21`).
/// - Drops common English stopwords unless dropping them would leave zero terms.
/// - Double-quotes every token and joins with ` OR ` (capped at 64 terms) so
///   SQLite FTS5 never raises a syntax error on user input.
pub fn build_fts5_query(raw : String) -> String {
  let cleaned = sanitize_fts_raw_input(raw)
  let raw_terms = @mem_parse.tokenize_query_terms(cleaned)
  if raw_terms.is_empty() {
    return ""
  }
  let filtered : Array[String] = []
  for term in raw_terms {
    if !is_english_stopword(term) {
      filtered.push(term)
    }
  }
  let selected = if filtered.is_empty() { raw_terms } else { filtered }
  let limit = if selected.length() > MAX_FTS_QUERY_TERMS {
    MAX_FTS_QUERY_TERMS
  } else {
    selected.length()
  }
  let sb = StringBuilder()
  for i in 0..<limit {
    if i > 0 {
      sb.write_string(" OR ")
    }
    sb.write_string(quote_fts_term(selected[i]))
  }
  sb.to_string()
}
