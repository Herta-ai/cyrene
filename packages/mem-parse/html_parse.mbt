///|
/// Extracts `(title, markdown)` from raw HTML using `fatedawn/readability`,
/// with graceful fallback to direct HTML-to-Markdown or plain-text extraction
/// when readability scoring returns no main article.
pub fn extract_web_markdown(html : String, url? : String) -> (String, String) {
  let parsed = match url {
    Some(u) => @readability.parse(html, base_url=u)
    None => @readability.parse(html)
  }
  match parsed {
    Some(article) => {
      let body = if !article.markdown.is_empty() {
        article.markdown
      } else {
        article.text_content
      }
      if !body.is_empty() {
        return (article.title, body)
      }
    }
    None => ()
  }

  let doc = @readability.parse_html(html)
  let meta = @readability.extract_metadata(doc)
  let fallback_md = match url {
    Some(u) => @readability.html_to_markdown(html, base_url=u)
    None => @readability.html_to_markdown(html)
  }
  if !fallback_md.is_empty() {
    return (meta.title, fallback_md)
  }
  let fallback_text = @readability.normalize_whitespace(
    @readability.node_text(doc),
  )
  (meta.title, fallback_text)
}
