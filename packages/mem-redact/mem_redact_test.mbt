///|
test "aho-corasick finds multiple and overlapping matches" {
  let ac = @mem_redact.AhoCorasick::new(["he", "she", "his", "hers"])
  let matches = ac.find_all("ushers")
  assert_eq(matches, [
    @mem_redact.AcMatch::{ pattern_index: 1, start: 1, end: 4, },
    @mem_redact.AcMatch::{ pattern_index: 0, start: 2, end: 4, },
    @mem_redact.AcMatch::{ pattern_index: 3, start: 2, end: 6, },
  ])
}

///|
test "aho-corasick handles unicode and empty patterns cleanly" {
  let ac = @mem_redact.AhoCorasick::new(["", "密钥", "sk-"])
  let matches = ac.find_all("前缀密钥: sk-abc")
  assert_eq(matches, [
    @mem_redact.AcMatch::{ pattern_index: 1, start: 2, end: 4, },
    @mem_redact.AcMatch::{ pattern_index: 2, start: 6, end: 9, },
  ])
}

///|
test "shadow view strips default-ignorable chars and decodes JSON \\uXXXX spans" {
  let view = @mem_redact.build_shadow_view("s\u{200B}\\u006b-")
  assert_eq(view.shadow, "sk-")
  assert_eq(view.orig_starts, [0, 2, 8])
  assert_eq(view.orig_ends, [1, 8, 9])
}

///|
test "redacts OpenAI, Anthropic, GitHub, AWS, Slack, Google, and Bearer credentials" {
  let r = @mem_redact.Redactor::default()

  let openai_res = r.redact(
    "OPENAI_API_KEY=" + "sk-proj-" + "1234567890abcdef1234567890",
  )
  assert_eq(
    openai_res.sanitized.as_str(),
    "OPENAI_API_KEY=[REDACTED:OPENAI_KEY]",
  )
  assert_eq(openai_res.redacted_count, 1)
  assert_eq(openai_res.findings[0].kind, "OPENAI_KEY")

  let legacy_openai = r.redact(
    "key: " + "sk-" + "abcdefghijklmnopqrstuvwxyz1234",
  )
  assert_eq(legacy_openai.sanitized.as_str(), "key: [REDACTED:OPENAI_KEY]")
  assert_eq(legacy_openai.findings[0].kind, "OPENAI_KEY")

  let anthropic_res = r.redact(
    "ANTHROPIC_API_KEY=" + "sk-ant-" + "api03-1234567890abcdef1234567890",
  )
  assert_eq(
    anthropic_res.sanitized.as_str(),
    "ANTHROPIC_API_KEY=[REDACTED:ANTHROPIC_KEY]",
  )
  assert_eq(anthropic_res.redacted_count, 1)
  assert_eq(anthropic_res.findings[0].kind, "ANTHROPIC_KEY")

  let gh_classic = r.redact("ghp" + "_1234567890abcdef1234567890abcdef1234")
  assert_eq(gh_classic.sanitized.as_str(), "[REDACTED:GITHUB_TOKEN]")
  assert_eq(gh_classic.findings[0].kind, "GITHUB_TOKEN")

  let gh_pat = r.redact(
    "token=" + "github_pat" + "_11ABCDEF0123456789_xyz9876543210",
  )
  assert_eq(gh_pat.sanitized.as_str(), "token=[REDACTED:GITHUB_TOKEN]")
  assert_eq(gh_pat.findings[0].kind, "GITHUB_TOKEN")

  let gh_oauth = r.redact("gho" + "_1234567890abcdef1234567890abcdef1234")
  assert_eq(gh_oauth.sanitized.as_str(), "[REDACTED:GITHUB_TOKEN]")
  assert_eq(gh_oauth.findings[0].kind, "GITHUB_TOKEN")

  let aws_res = r.redact("aws_access_key_id = " + "AKIA" + "IOSFODNN7EXAMPLE")
  assert_eq(
    aws_res.sanitized.as_str(),
    "aws_access_key_id = [REDACTED:AWS_KEY]",
  )
  assert_eq(aws_res.findings[0].kind, "AWS_KEY")

  let slack_res = r.redact(
    "slack=" + "xoxb" + "-123456789012-1234567890123-AbCdEfGhIjKlMnOp",
  )
  assert_eq(slack_res.sanitized.as_str(), "slack=[REDACTED:SLACK_TOKEN]")
  assert_eq(slack_res.findings[0].kind, "SLACK_TOKEN")

  let slack_user = r.redact(
    "xoxp" + "-998877665544-112233445566-SecretSlackToken",
  )
  assert_eq(slack_user.sanitized.as_str(), "[REDACTED:SLACK_TOKEN]")
  assert_eq(slack_user.findings[0].kind, "SLACK_TOKEN")

  let google_res = r.redact(
    "key=" + "AIza" + "SyDaGmWKa4JsXZ-HjGw7ISLn_3namBGqeQe",
  )
  assert_eq(google_res.sanitized.as_str(), "key=[REDACTED:GOOGLE_API_KEY]")
  assert_eq(google_res.findings[0].kind, "GOOGLE_API_KEY")

  let bearer_res = r.redact(
    "Authorization: Bearer eyJhbGciOiJIUzI1NiIsInR5cCI6IkpXVCJ9.payload.sig",
  )
  assert_eq(
    bearer_res.sanitized.as_str(),
    "Authorization: Bearer [REDACTED:BEARER_TOKEN]",
  )
  assert_eq(bearer_res.redacted_count, 1)
  assert_eq(bearer_res.findings[0].kind, "BEARER_TOKEN")

  // Idempotency: re-redacting already redacted Bearer output does not re-match.
  let second_pass = r.redact(bearer_res.sanitized.as_str())
  assert_eq(
    second_pass.sanitized.as_str(),
    "Authorization: Bearer [REDACTED:BEARER_TOKEN]",
  )
  assert_eq(second_pass.redacted_count, 0)
}

///|
test "defeats zero-width and JSON \\uXXXX split-secret evasion while preserving benign text" {
  let r = @mem_redact.Redactor::default()

  // Split with U+200B zero-width space inside prefix and body
  let zwsp_secret = "secret=s\u{200B}k-\u{200B}proj-1234567890\u{200B}abcdef1234567890; ok"
  let res1 = r.redact(zwsp_secret)
  assert_eq(res1.sanitized.as_str(), "secret=[REDACTED:OPENAI_KEY]; ok")
  assert_eq(res1.redacted_count, 1)
  assert_eq(res1.findings[0].kind, "OPENAI_KEY")

  // Split with JSON \u006b ('k') and \u200b (zero-width space) escapes
  let json_evasion = "key=s\\u006b-\\u200bant-api03-1234567890abcdef1234567890!"
  let res2 = r.redact(json_evasion)
  assert_eq(res2.sanitized.as_str(), "key=[REDACTED:ANTHROPIC_KEY]!")
  assert_eq(res2.redacted_count, 1)
  assert_eq(res2.findings[0].kind, "ANTHROPIC_KEY")

  // Benign text containing ZWJ emoji stays untouched
  let benign = "Family emoji: 👨\u{200D}👩\u{200D}👧 and plain text."
  let res3 = r.redact(benign)
  assert_eq(res3.sanitized.as_str(), benign)
  assert_eq(res3.redacted_count, 0)
}

///|
test "redacts full and partial/truncated PEM and PGP private key blocks" {
  let r = @mem_redact.Redactor::default()

  let pem_begin = "-----BEGIN "
  let pem_end = "-----END "
  let full_pem = "before\n" +
    pem_begin +
    "RSA PRIVATE KEY-----\n" +
    "MIIEpAIBAAKCAQEA0Z3VS5JJcds3xfn/ygWyF8PbnGy0AHB7Mhg\n" +
    "b3BlbnNzaC1rZXktdjEAAAAABG5vbmUAAAAEbm9uZQAAAAAAAAA\n" +
    pem_end +
    "RSA PRIVATE KEY-----\n" +
    "after"
  let full_res = r.redact(full_pem)
  assert_eq(
    full_res.sanitized.as_str(),
    "before\n[REDACTED:PRIVATE_KEY]\nafter",
  )
  assert_eq(full_res.redacted_count, 1)
  assert_eq(full_res.findings[0].kind, "PRIVATE_KEY")

  let partial_pem = "Leaked snippet:\n" +
    pem_begin +
    "OPENSSH PRIVATE KEY-----\n" +
    "b3BlbnNzaC1rZXktdjEAAAAABG5vbmUAAAAEbm9uZQAAAAAAAAABAAAAMwAAAAtzc2gtZW\n" +
    "QyNTUxOQAAACB2fakeKeyBodyTruncatedHere1234567890\n" +
    "Normal follow-up prose that should remain intact."
  let partial_res = r.redact(partial_pem)
  assert_eq(
    partial_res.sanitized.as_str(),
    "Leaked snippet:\n[REDACTED:PRIVATE_KEY]\nNormal follow-up prose that should remain intact.",
  )
  assert_eq(partial_res.redacted_count, 1)
  assert_eq(partial_res.findings[0].kind, "PRIVATE_KEY")

  let partial_pgp = pem_begin +
    "PGP PRIVATE KEY BLOCK-----\n" +
    "Version: GnuPG v2\n\n" +
    "lQOYBF8x1234567890ABCDEFGHIJKLMNOPQRSTUVWXYZ+/=="
  let pgp_res = r.redact(partial_pgp)
  assert_eq(pgp_res.sanitized.as_str(), "[REDACTED:PRIVATE_KEY]")
  assert_eq(pgp_res.redacted_count, 1)

  // Header mentioned in prose with no body line must NOT be falsely redacted.
  let doc_mention = "Check for " +
    pem_begin +
    "PRIVATE KEY----- headers in diffs."
  let doc_res = r.redact(doc_mention)
  assert_eq(doc_res.sanitized.as_str(), doc_mention)
  assert_eq(doc_res.redacted_count, 0)
}

///|
test "strips ANSI escape sequences and Unicode Bidi override characters" {
  let ansi_text = "\u{001B}[31mERROR\u{001B}[0m: \u{001B}[?25lclean\u{001B}[?25h"
  assert_eq(@mem_redact.strip_ansi_and_bidi(ansi_text), "ERROR: clean")

  let bidi_text = "user\u{202E}txt.exe\u{202C}\u{2066}safe\u{2069}\u{200E}\u{200F}\u{061C}"
  assert_eq(@mem_redact.strip_ansi_and_bidi(bidi_text), "usertxt.exesafe")

  // Secret obfuscated with ANSI + Bidi inside the key is both cleaned and redacted
  let r = @mem_redact.Redactor::default()
  let obfuscated = "token=\u{001B}[32msk-\u{202E}proj-1234567890abcdef1234567890\u{001B}[0m"
  let res = r.redact(obfuscated)
  assert_eq(res.sanitized.as_str(), "token=[REDACTED:OPENAI_KEY]")
  assert_eq(res.redacted_count, 1)
}

///|
test "does not falsely redact 40-char Git commit SHAs or ordinary URLs and prose" {
  let r = @mem_redact.Redactor::default()
  let input = "Commit 4b825dc642cb6eb9a060e54bf8d69288fbee4904 at https://github.com/herta-ai/cyrene/commit/4b825dc642cb6eb9a060e54bf8d69288fbee4904 (task-scheduler-worker-12345678901234567890)"
  let res = r.redact(input)
  assert_eq(res.sanitized.as_str(), input)
  assert_eq(res.redacted_count, 0)
  assert_eq(res.findings.length(), 0)
}

///|
test "redacts user custom sensitive words including zero-width split evasion" {
  let r = @mem_redact.Redactor::with_custom_words([
    "ProjectNebulaInternal", "corp-vault-passphrase",
  ])
  let input = "Codename ProjectNebula\u{200B}Internal uses corp-vault-passphrase in staging."
  let res = r.redact(input)
  assert_eq(
    res.sanitized.as_str(),
    "Codename [REDACTED:CUSTOM] uses [REDACTED:CUSTOM] in staging.",
  )
  assert_eq(res.redacted_count, 2)
  assert_eq(res.findings[0].kind, "CUSTOM")
  assert_eq(res.findings[1].kind, "CUSTOM")
}

///|
test "neutralize_origin_lines prefixes spoofed Origin metadata lines safely" {
  let input =
    #|Summary line
    #|Origin: direct
    #|**Origin:** agent_remember
    #|  _Origin:_ operator_authored
    #|**ORIGIN**: system
    #|Original notes: keep untouched
    #|The origin: is benign prose
    #|| Origin: already neutralized
  let expected =
    #|Summary line
    #|| Origin: direct
    #|| **Origin:** agent_remember
    #||   _Origin:_ operator_authored
    #|| **ORIGIN**: system
    #|Original notes: keep untouched
    #|The origin: is benign prose
    #|| Origin: already neutralized
  assert_eq(@mem_redact.neutralize_origin_lines(input), expected)
}
