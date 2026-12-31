///|
test "FTS pre-tokenizer handles camelCase, snake_case, paths, ticket codes, and CJK" {
  assert_eq(
    @mem_parse.tokenize_for_fts("ContextAssembler"),
    "contextassembler context assembler",
  )
  assert_eq(@mem_parse.tokenize_for_fts("HTTPServer"), "httpserver http server")
  assert_eq(@mem_parse.tokenize_for_fts("core/async"), "core async")
  assert_eq(@mem_parse.tokenize_for_fts("PIO-1384"), "pio 1384")
  assert_eq(@mem_parse.tokenize_for_fts("chunk_sha256"), "chunk sha256")

  let cjk_tokens = @mem_parse.tokenize_for_fts("异步防火墙")
  assert_true(cjk_tokens.contains("异步"))
  assert_true(cjk_tokens.contains("步防"))
  assert_true(cjk_tokens.contains("防火"))
  assert_true(cjk_tokens.contains("火墙"))
  assert_true(cjk_tokens.contains("异"))
  assert_true(cjk_tokens.contains("墙"))

  let terms = @mem_parse.tokenize_query_terms(
    "PIO-1384 pio 1384 异步防火墙",
  )
  assert_true(terms.contains("pio"))
  assert_true(terms.contains("1384"))
  assert_true(terms.contains("异步"))
  assert_true(terms.contains("防火"))
  // Verify deduplication: "pio" appears only once
  let mut pio_count = 0
  for t in terms {
    if t == "pio" {
      pio_count += 1
    }
  }
  assert_eq(pio_count, 1)
}

///|
test "code-fence, indented-code, inline-code, and HTML-comment shielding" {
  let doc_text = "\u{FEFF}---\n" +
    "title: Frontmatter Title\n" +
    "summary: Concise frontmatter summary for L0.\n" +
    "---\n" +
    "# Real Title\n" +
    "\n" +
    "Link to [[MemStore]] and [[AsyncFirewall|异步防火墙]], ignore `[[fake_inline]]`.\n" +
    "\n" +
    "```markdown\n" +
    "# Fake Backtick Heading\n" +
    "[[fake_backtick_link]]\n" +
    "```\n" +
    "\n" +
    "~~~\n" +
    "## Fake Tilde Heading\n" +
    "[[fake_tilde_link]]\n" +
    "~~~\n" +
    "\n" +
    "    # Fake Indented Heading\n" +
    "    [[fake_indented_link]]\n" +
    "\n" +
    "<!--\n" +
    "# Fake Multiline Comment Heading\n" +
    "[[fake_multiline_comment_link]]\n" +
    "-->\n" +
    "<!-- # Fake Inline Comment Heading [[fake_inline_comment]] -->\n" +
    "\n" +
    "## Real Architecture\n" +
    "Fixes PIO-1384 in packages/mem-parse/chunker.mbt with `ContextAssembler`.\n"

  let doc = @mem_parse.extract_markdown_doc(doc_text)
  assert_eq(doc.title, "Real Title")
  assert_eq(doc.l0_abstract, "Concise frontmatter summary for L0.")
  assert_true(doc.l0_abstract.char_length() <= 256)
  assert_true(doc.l1_overview.char_length() <= 3000)

  // Only the two real headings should be extracted
  assert_eq(doc.headings.length(), 2)
  assert_eq(doc.headings[0].level, 1)
  assert_eq(doc.headings[0].text, "Real Title")
  assert_eq(doc.headings[0].line, 5)
  assert_eq(doc.headings[0].end_line, 29)
  assert_eq(doc.headings[0].section_sha256.length(), 64)

  assert_eq(doc.headings[1].level, 2)
  assert_eq(doc.headings[1].text, "Real Architecture")
  assert_eq(doc.headings[1].line, 28)
  assert_eq(doc.headings[1].end_line, 29)

  // Only real wikilinks should be extracted (alias stripped from Target|Alias)
  assert_eq(doc.wikilinks, ["MemStore", "AsyncFirewall"])
  assert_eq(@mem_parse.extract_wikilinks(doc_text), [
    "MemStore", "AsyncFirewall",
  ])

  // Keep tokens & code symbols extracted
  assert_true(doc.keep_tokens.contains("PIO-1384"))
  assert_true(doc.keep_tokens.contains("packages/mem-parse/chunker.mbt"))
  assert_true(doc.code_symbols.contains("ContextAssembler"))
  assert_true(doc.l1_overview.contains("(L5-L29)"))
  assert_true(doc.l1_overview.contains("(L28-L29)"))
}

///|
test "deterministic L0 fallback without frontmatter summary respects 256-char cap" {
  let long_para = "Cyrene Personal Edition is a single-binary local memory and hybrid retrieval engine built in MoonBit with SQLite WAL, FTS5 full-text indexing, 1-hop graph expansion, and deterministic hierarchical summaries that never require an external LLM to stay fast and accurate across every workspace session."
  let md = "# Cyrene Overview\n\n" + long_para + "\n"
  let doc = @mem_parse.extract_markdown_doc(md)
  assert_eq(doc.title, "Cyrene Overview")
  assert_true(doc.l0_abstract.has_prefix("Cyrene Overview: "))
  assert_true(doc.l0_abstract.char_length() <= 256)
  assert_true(doc.l0_abstract.has_suffix("..."))
}

///|
test "extract_code_doc builds deterministic MoonBit code skeleton with 1-based lines" {
  let src =
    #|///|
    #|pub(all) struct YieldBudget {
    #|  mut ops : Int32
    #|  threshold : Int32
    #|}
    #|
    #|///|
    #|// pub fn commented_out_helper() -> Unit {}
    #|pub fn YieldBudget::new(threshold : Int32) -> YieldBudget {
    #|  { ops: 0, threshold }
    #|}
    #|
    #|///|
    #|fn internal_tick(b : YieldBudget) -> Bool {
    #|  b.ops >= b.threshold
    #|}
    #|
    #|///|
    #|pub enum TrustClass {
    #|  OperatorAuthored
    #|  ModelGenerated
    #|}
  let doc = @mem_parse.extract_code_doc("packages/mem-core/budget.mbt", src)
  assert_eq(doc.title, "packages/mem-core/budget.mbt")
  assert_true(doc.code_symbols.contains("YieldBudget"))
  assert_true(doc.code_symbols.contains("YieldBudget::new"))
  assert_true(doc.code_symbols.contains("internal_tick"))
  assert_true(doc.code_symbols.contains("TrustClass"))
  assert_false(doc.code_symbols.contains("commented_out_helper"))
  assert_true(doc.l1_overview.contains("L2: pub(all) struct YieldBudget"))
  assert_true(doc.l1_overview.contains("L9: pub fn YieldBudget::new"))
  assert_true(doc.l1_overview.contains("L14: fn internal_tick"))
  assert_true(doc.l1_overview.contains("L19: pub enum TrustClass"))
  assert_true(doc.l0_abstract.char_length() <= 256)
  assert_true(doc.l1_overview.char_length() <= 3000)
}

///|
test "scored-breakpoint chunker prefers headings over plain newlines and shields code fences" {
  let intro = "Alpha sentence about local memory indexing and deterministic chunking.\n" +
    "Beta sentence continuing the first section before the heading.\n" +
    "Gamma sentence adding more body text here.\n"
  let section2 = "## High Priority Heading\n" +
    "Delta line right under the heading.\n" +
    "Epsilon line filling past the target size boundary.\n" +
    "Zeta line continuing well past target chars.\n" +
    "Eta line concluding the second section cleanly.\n"
  let md = "# Document Root\n\n" + intro + section2

  let cfg : @mem_parse.ChunkConfig = {
    target_chars: 280,
    overlap_chars: 40,
    window_chars: 180,
  }
  let chunks = @mem_parse.chunk_markdown(md, config=cfg)
  assert_true(chunks.length() >= 2)
  // Chunk 0 should break cleanly before "## High Priority Heading" rather than on a closer plain newline
  assert_false(chunks[0].content.contains("## High Priority Heading"))
  assert_true(chunks[1].content.contains("## High Priority Heading"))

  // Verify fenced code blocks are never cut in half when <= 2 * target_chars
  let fence_doc = "# Code Shield Test\n\n" +
    "Intro prose line one describing the setup in moderate detail.\n" +
    "Intro prose line two approaching the target character budget.\n\n" +
    "```moonbit\n" +
    "pub fn keep_whole_block() -> Int32 {\n" +
    "  let a = 100\n" +
    "  let b = 200\n" +
    "  a + b\n" +
    "}\n" +
    "```\n\n" +
    "Outro paragraph explaining the result after the fenced code block.\n"

  let fence_cfg : @mem_parse.ChunkConfig = {
    target_chars: 180,
    overlap_chars: 20,
    window_chars: 100,
  }
  let fence_chunks = @mem_parse.chunk_markdown(fence_doc, config=fence_cfg)
  assert_true(fence_chunks.length() >= 2)
  for ch in fence_chunks {
    let mut fence_lines = 0
    for line in ch.content.split("\n") {
      if line.to_owned().has_prefix("```") {
        fence_lines += 1
      }
    }
    // Every chunk must have an even number of ``` fence markers (0 or 2)
    assert_eq(fence_lines % 2, 0)
  }
}

///|
test "chunker tracks accurate 1-based start_line..end_line with BOM, YAML frontmatter, and CRLF" {
  let crlf_md = "\u{FEFF}---\r\n" +
    "title: CRLF Doc\r\n" +
    "category: engineering\r\n" +
    "---\r\n" +
    "# Main Heading\r\n" +
    "First body line with ContextAssembler.\r\n" +
    "\r\n" +
    "## Sub Heading\r\n" +
    "Final line nine.\r\n"

  let chunks = @mem_parse.chunk_markdown(crlf_md)
  assert_eq(chunks.length(), 1)
  assert_eq(chunks[0].seq, 0)
  assert_eq(chunks[0].start_line, 5)
  assert_eq(chunks[0].end_line, 9)
  assert_eq(chunks[0].heading_path, "Main Heading")
  assert_eq(chunks[0].chunk_sha256.length(), 64)
  assert_true(chunks[0].token_est > 0)
  assert_true(chunks[0].heading_tokens.contains("main"))
  assert_true(chunks[0].body_tokens.contains("contextassembler"))
  assert_true(chunks[0].body_tokens.contains("assembler"))
}

///|
test "format_heading_breadcrumb sanitizes delimiters, caps level length, and collapses deep paths" {
  assert_eq(
    @mem_parse.format_heading_breadcrumb(["H1", "H2", "H3"]),
    "H1 > H2 > H3",
  )
  assert_eq(
    @mem_parse.format_heading_breadcrumb(["H1", "H2", "H3", "H4"]),
    "H1 > \u{2026} > H4",
  )
  assert_eq(
    @mem_parse.format_heading_breadcrumb(["Root > Inject \u{2192}\nTab\tEnd"]),
    "Root Inject Tab End",
  )

  let long_level = String::from_array(Array::make(100, 'A'))
  let capped = @mem_parse.format_heading_breadcrumb([long_level])
  assert_true(capped.char_length() <= 80)
  assert_true(capped.has_suffix("\u{2026}"))
}

///|
test "extract_snippet emits diff-style 1-based anchor header and preserves semantic anchor" {
  let content = "line 1\nline 2\nline 3\nline 4\nline 5\nline 6\nline 7\nline 8\n" +
    "line 9\nline 10\nline 11 async firewall hit\nline 12\nline 13\nline 14\nline 15"

  let lex_snip = @mem_parse.extract_snippet(
    content,
    ["async", "firewall"],
    8,
    15,
    max_lines=4,
  )
  assert_true(lex_snip.has_prefix("@@ -10,4 @@ (9 before, 2 after)\n"))
  assert_true(lex_snip.contains("line 11 async firewall hit"))

  // Semantic hit with zero lexical match stays anchored at line 8 (not line 1)
  let sem_snip = @mem_parse.extract_snippet(
    content,
    ["unmatched_token"],
    8,
    15,
    max_lines=4,
  )
  assert_true(sem_snip.has_prefix("@@ -8,4 @@ (7 before, 4 after)\n"))
  assert_true(sem_snip.contains("line 8"))
  assert_false(sem_snip.contains("line 1\n"))
}

///|
test "extract_web_markdown wraps readability with clean extraction and fallback" {
  let article_html =
    #|<!DOCTYPE html>
    #|<html lang="en">
    #|<head><title>Cyrene Architecture Notes</title><script>var bad = 1;</script></head>
    #|<body>
    #|  <nav><a href="/">Home</a><a href="/about">About</a></nav>
    #|  <main>
    #|    <h1>Cyrene Architecture Notes</h1>
    #|    <p>Cyrene combines deterministic Markdown parsing with SQLite FTS5 and bounded 1-hop graph expansion for reliable personal AI memory.</p>
    #|    <p>Because Markdown files remain the single source of truth on disk, the local index can always be rebuilt cleanly without lock-in or opaque cloud storage.</p>
    #|    <p>Every ingestion pass strips navigation noise and converts web content into compact Markdown chunks ready for hybrid retrieval.</p>
    #|  </main>
    #|  <footer>Copyright 2026</footer>
    #|</body>
    #|</html>
  let (title, md) = @mem_parse.extract_web_markdown(
    article_html,
    url="https://example.com/cyrene",
  )
  assert_eq(title, "Cyrene Architecture Notes")
  assert_true(md.contains("SQLite FTS5"))
  assert_false(md.contains("Copyright 2026"))

  // Minimal snippet exercises fallback path cleanly
  let minimal_html = "<html><head><title>Short Note</title></head><body><p>Hello fallback world.</p></body></html>"
  let (fb_title, fb_md) = @mem_parse.extract_web_markdown(minimal_html)
  assert_eq(fb_title, "Short Note")
  assert_true(fb_md.contains("Hello fallback world."))
}
