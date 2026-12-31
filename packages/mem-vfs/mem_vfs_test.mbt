///|
test "IgnoreMatcher applies default rules, gitignore syntax, negation, and returns exact matched rule" {
  let def = @mem_vfs.IgnoreMatcher::default()
  assert_eq(def.is_ignored(".git", true), Some(".git"))
  assert_eq(def.is_ignored(".git/config", false), Some(".git"))
  assert_eq(
    def.is_ignored("packages/foo/node_modules/a.js", false),
    Some("node_modules"),
  )
  assert_eq(def.is_ignored("_build/native/out.exe", false), Some("_build"))
  assert_eq(def.is_ignored("assets/logo.png", false), Some("*.png"))
  assert_eq(def.is_ignored("data/cyrene.sqlite", false), Some("*.sqlite"))
  assert_eq(def.is_ignored(".note.md.memtmp.abc", false), Some("*.memtmp.*"))
  assert_eq(def.is_ignored("docs/architecture.md", false), None)

  // Custom .gitignore rules with comments, negation, dir-only, ?, *, and **
  let m = @mem_vfs.IgnoreMatcher::from_patterns(["*.log", "!important.log"])
  m.add_gitignore_text(
    "# Comment line\n\ndrafts/\ndocs/**/wip-?.md\n/root_only.txt\n",
  )
  assert_eq(m.is_ignored("app.log", false), Some("*.log"))
  assert_eq(m.is_ignored("important.log", false), None)
  assert_eq(m.is_ignored("sub/important.log", false), None)
  assert_eq(m.is_ignored("drafts", false), None)
  assert_eq(m.is_ignored("drafts", true), Some("drafts/"))
  assert_eq(m.is_ignored("drafts/idea.md", false), Some("drafts/"))
  assert_eq(m.is_ignored("docs/wip-1.md", false), Some("docs/**/wip-?.md"))
  assert_eq(m.is_ignored("docs/a/b/wip-x.md", false), Some("docs/**/wip-?.md"))
  assert_eq(m.is_ignored("docs/wip-10.md", false), None)
  assert_eq(m.is_ignored("root_only.txt", false), Some("/root_only.txt"))
  assert_eq(m.is_ignored("nested/root_only.txt", false), None)
}

///|
test "MountTable resolves URIs, enforces read-only and path-escape checks, and validates text extensions" {
  let table = @mem_vfs.MountTable::new("D:\\Users\\alice\\.mem\\")
  table.add_mount({
    mount_alias: "cyrene",
    local_path: "D:\\project\\moonbit\\cyrene",
    writable: false,
    context_desc: "Cyrene repo",
  })
  table.add_mount({
    mount_alias: "alpha",
    local_path: "D:/notes/alpha/",
    writable: true,
    context_desc: "Alpha vault",
  })

  // list_mounts is sorted with String::lexical_compare
  let mounts = table.list_mounts()
  assert_eq(mounts.length(), 3)
  assert_eq(mounts[0].mount_alias, "alpha")
  assert_eq(mounts[1].mount_alias, "cyrene")
  assert_eq(mounts[2].mount_alias, "~")

  // Home mount resolution
  let (home_entry, home_uri, home_path) = table.resolve_uri(
    "mem://~/memories/prefs/moonbit.md",
  )
  assert_eq(home_entry.mount_alias, "~")
  assert_true(home_entry.writable)
  assert_eq(home_uri.canonical, "mem://~/memories/prefs/moonbit.md")
  assert_eq(home_path, "D:/Users/alice/.mem/memories/prefs/moonbit.md")

  // Resource mount resolution
  let (res_entry, _res_uri, res_path) = table.resolve_uri(
    "mem://resources/cyrene/docs/PLAN.md",
  )
  assert_eq(res_entry.mount_alias, "cyrene")
  assert_false(res_entry.writable)
  assert_eq(res_path, "D:/project/moonbit/cyrene/docs/PLAN.md")

  // Read-only write check
  let mut got_ro = false
  ignore(table.resolve_writable_uri("mem://resources/cyrene/docs/PLAN.md")) catch {
    @mem_vfs.VfsError::ReadOnlyMount => got_ro = true
    _ => ()
  }
  assert_true(got_ro)

  // Missing mount check
  let mut got_missing = false
  ignore(table.resolve_uri("mem://resources/nonexistent/a.md")) catch {
    @mem_vfs.VfsError::MountNotFound => got_missing = true
    _ => ()
  }
  assert_true(got_missing)

  // Traversal & Win32 reserved name rejection
  let mut got_escape = false
  ignore(table.resolve_uri("mem://~/memories/../../etc/passwd")) catch {
    @mem_vfs.VfsError::PathEscape(_) => got_escape = true
    _ => ()
  }
  assert_true(got_escape)

  let mut got_reserved = false
  ignore(table.resolve_uri("mem://~/memories/CON.md")) catch {
    @mem_vfs.VfsError::PathEscape(_) => got_reserved = true
    _ => ()
  }
  assert_true(got_reserved)

  // Supported text extensions
  assert_true(@mem_vfs.is_supported_text_ext("notes/plan.MD"))
  assert_true(@mem_vfs.is_supported_text_ext("src/lib.mbt"))
  assert_true(@mem_vfs.is_supported_text_ext("pkg.generated.mbti"))
  assert_true(@mem_vfs.is_supported_text_ext("config.toml"))
  assert_true(@mem_vfs.is_supported_text_ext("page.html"))
  assert_false(@mem_vfs.is_supported_text_ext(".gitignore"))
  assert_false(@mem_vfs.is_supported_text_ext("bin/mem.exe"))
  assert_false(@mem_vfs.is_supported_text_ext("photo.png"))
}

///|
test "apply_unique_patch handles unique match, CRLF preservation, ambiguity, and difflib hints" {
  let original = "# Architecture\r\n\r\nLine A\r\nLine B\r\nLine C\r\n"
  let res = @mem_vfs.apply_unique_patch(
    original, "Line A\nLine B", "Line A updated\nLine B updated",
  )
  assert_eq(res.replaced_start_line, 3)
  assert_eq(res.replaced_end_line, 4)
  assert_eq(
    res.patched_content,
    "# Architecture\r\n\r\nLine A updated\r\nLine B updated\r\nLine C\r\n",
  )

  // Ambiguous multi-match reports all matching line ranges
  let dup = "alpha\nrepeat block\ngamma\nrepeat block\nomega\n"
  let mut ambiguous_msg = ""
  ignore(@mem_vfs.apply_unique_patch(dup, "repeat block", "changed")) catch {
    @mem_vfs.VfsError::PatchError(msg) => ambiguous_msg = msg
    _ => ()
  }
  assert_true(ambiguous_msg.contains("matched 2 locations"))
  assert_true(ambiguous_msg.contains("L2"))
  assert_true(ambiguous_msg.contains("L4"))

  // Missing match returns fuzzy close-match line number suggestion via difflib
  let doc = "# Cyrene Engine\nfn index_documents() {}\nfn search_hybrid_rrf() {}\n"
  let mut nomatch_msg = ""
  ignore(
    @mem_vfs.apply_unique_patch(doc, "fn search_hybrid_rf() {}", "replaced"),
  ) catch {
    @mem_vfs.VfsError::PatchError(msg) => nomatch_msg = msg
    _ => ()
  }
  assert_true(nomatch_msg.contains("not found"))
  assert_true(nomatch_msg.contains("L3"))
  assert_true(nomatch_msg.contains("search_hybrid_rrf"))
}

///|
async test "atomic_write_text, atomic_write_sanitized, read_text_file, and cleanup_orphan_temps" {
  let tmp = @fs.tmpdir(prefix="cyrene_atomic_")
  defer @async.protect_from_cancel(() => {
    @fs.remove(tmp, recursive=true, allow_missing=true)
  })

  // Nested CJK path + UTF-8 content round-trip
  let note_path = "\{tmp}/记忆目录/笔记_测试.md"
  let content = "# 记忆测试\n你好 Cyrene — atomic write!\n"
  @mem_vfs.atomic_write_text(note_path, content, "n1")
  assert_eq(@mem_vfs.read_text_file(note_path), content)

  // Overwrite existing file atomically
  let updated = "# 记忆测试\n第二次原子覆写完成。\n"
  @mem_vfs.atomic_write_text(note_path, updated, "n2")
  assert_eq(@mem_vfs.read_text_file(note_path), updated)

  // Type-safe Sanitized write path
  let redactor = @mem_redact.Redactor::default()
  let redacted = redactor.redact("api_key=sk-1234567890abcdefghijklmno")
  let sec_path = "\{tmp}/safe/secret_note.md"
  @mem_vfs.atomic_write_sanitized(sec_path, redacted.sanitized, "n3")
  let on_disk = @mem_vfs.read_text_file(sec_path)
  assert_true(on_disk.contains("[REDACTED:OPENAI_KEY]"))
  assert_false(on_disk.contains("sk-1234567890"))

  // Orphan .memtmp.* cleanup
  @fs.write_text("\{tmp}/.stale.md.memtmp.999", "partial")
  @fs.write_text("\{tmp}/safe/.other.md.memtmp.123", "partial2")
  let cleaned = @mem_vfs.cleanup_orphan_temps(tmp)
  assert_eq(cleaned, 2)
  assert_false(@fs.exists("\{tmp}/.stale.md.memtmp.999"))
  assert_false(@fs.exists("\{tmp}/safe/.other.md.memtmp.123"))
  assert_true(@fs.exists(note_path))
}

///|
async test "scan_mount enforces ROOT_MISSING, .gitignore pruning, and racily-clean detection" {
  let tmp = @fs.tmpdir(prefix="cyrene_scan_")
  defer @async.protect_from_cancel(() => {
    @fs.remove(tmp, recursive=true, allow_missing=true)
  })

  // 1. Missing root MUST return root_missing = true (never empty dir!)
  let missing_entry : @mem_vfs.MountEntry = {
    mount_alias: "missing",
    local_path: "\{tmp}/does_not_exist_at_all",
    writable: false,
    context_desc: "",
  }
  let budget = @mem_core.YieldBudget::new(threshold=4)
  let missing_res = @mem_vfs.scan_mount(
    missing_entry,
    @mem_vfs.IgnoreMatcher::default(),
    2_000_000_000L,
    budget,
  )
  assert_true(missing_res.root_missing)
  assert_eq(missing_res.files.length(), 0)

  // 2. Real directory with .gitignore, default-ignored dirs/binaries, and valid files
  let vault = "\{tmp}/vault"
  @fs.mkdir("\{vault}/notes", recursive=true, allow_existing=true)
  @fs.mkdir("\{vault}/drafts", recursive=true, allow_existing=true)
  @fs.mkdir("\{vault}/node_modules/pkg", recursive=true, allow_existing=true)
  @fs.write_text("\{vault}/.gitignore", "drafts/\nignored_note.md\n")
  @fs.write_text("\{vault}/notes/keep.md", "# Keep\nHello")
  @fs.write_text("\{vault}/notes/ignored_note.md", "# Skip me")
  @fs.write_text("\{vault}/drafts/wip.md", "# Draft")
  @fs.write_text("\{vault}/node_modules/pkg/readme.md", "# Dep")
  @fs.write_text("\{vault}/notes/pic.png", "binary")

  let vault_entry : @mem_vfs.MountEntry = {
    mount_alias: "vault",
    local_path: vault,
    writable: true,
    context_desc: "Test vault",
  }

  // Probe actual file mtime so racy vs clean checks are deterministic
  let keep_ts = @fs.mtime("\{vault}/notes/keep.md")
  let keep_sec = keep_ts.sec()

  // Scan within 5s window -> is_racy == true
  let racy_res = @mem_vfs.scan_mount(
    vault_entry,
    @mem_vfs.IgnoreMatcher::default(),
    keep_sec + 2L,
    budget,
  )
  assert_false(racy_res.root_missing)
  assert_eq(racy_res.files.length(), 1)
  assert_eq(racy_res.files[0].rel_path, "notes/keep.md")
  assert_eq(racy_res.files[0].uri, "mem://resources/vault/notes/keep.md")
  assert_true(racy_res.files[0].is_racy)
  assert_true(racy_res.skipped_count >= 3)

  // Scan after >= 5s window -> is_racy == false
  let clean_res = @mem_vfs.scan_mount(
    vault_entry,
    @mem_vfs.IgnoreMatcher::default(),
    keep_sec + 10L,
    budget,
  )
  assert_false(clean_res.root_missing)
  assert_eq(clean_res.files.length(), 1)
  assert_false(clean_res.files[0].is_racy)
}

///|
async test "UndoJournal supports create -> update -> undo -> undo and enforces 50-step ring cap" {
  let tmp = @fs.tmpdir(prefix="cyrene_journal_")
  defer @async.protect_from_cancel(() => {
    @fs.remove(tmp, recursive=true, allow_missing=true)
  })

  let jdir = "\{tmp}/journal"
  let target = "\{tmp}/vault/note.md"
  let uri = "mem://~/memories/note.md"
  let journal = @mem_vfs.UndoJournal::new(jdir)

  // Empty journal raises JournalEmpty
  let mut got_empty = false
  ignore(journal.undo_last()) catch {
    @mem_vfs.VfsError::JournalEmpty => got_empty = true
    _ => ()
  }
  assert_true(got_empty)

  // Step 1: Create
  let e1 = journal.record_before_write(uri, target, 1700000001L)
  assert_eq(e1.op, @mem_vfs.JournalOp::Create)
  assert_false(e1.had_previous)
  @mem_vfs.atomic_write_text(target, "version 1", "w1")

  // Step 2: Update
  let e2 = journal.record_before_write(uri, target, 1700000002L)
  assert_eq(e2.op, @mem_vfs.JournalOp::Update)
  assert_true(e2.had_previous)
  assert_eq(e2.previous_content, "version 1")
  @mem_vfs.atomic_write_text(target, "version 2", "w2")

  assert_eq(journal.list_entries().length(), 2)
  assert_eq(@mem_vfs.read_text_file(target), "version 2")

  // Undo 1 -> restores "version 1"
  let undone1 = journal.undo_last(steps=1)
  assert_eq(undone1.length(), 1)
  assert_eq(undone1[0].op, @mem_vfs.JournalOp::Update)
  assert_eq(@mem_vfs.read_text_file(target), "version 1")
  assert_eq(journal.list_entries().length(), 1)

  // Undo 2 -> removes created file
  let undone2 = journal.undo_last(steps=1)
  assert_eq(undone2.length(), 1)
  assert_eq(undone2[0].op, @mem_vfs.JournalOp::Create)
  assert_false(@fs.exists(target))
  assert_eq(journal.list_entries().length(), 0)

  // Verify 50-step ring cap (record 55 steps -> retains newest 50)
  let ring_journal = @mem_vfs.UndoJournal::new("\{tmp}/ring_journal")
  let ring_file = "\{tmp}/vault/ring.md"
  for i in 0..<55 {
    ignore(
      ring_journal.record_before_write(
        "mem://~/memories/ring.md",
        ring_file,
        1700001000L + i.to_int64(),
      ),
    )
    @mem_vfs.atomic_write_text(ring_file, "step \{i}", "r_\{i}")
  }
  let retained = ring_journal.list_entries()
  assert_eq(retained.length(), 50)
  // Oldest retained entry should be step index 5 (steps 0..4 pruned)
  assert_eq(retained[0].timestamp_sec, 1700001005L)
  assert_eq(retained[49].timestamp_sec, 1700001054L)
}

///|
async test "export_mempack and import_mempack round-trip files and block path-traversal archives" {
  let tmp = @fs.tmpdir(prefix="cyrene_mempack_")
  defer @async.protect_from_cancel(() => {
    @fs.remove(tmp, recursive=true, allow_missing=true)
  })

  let src = "\{tmp}/src_vault"
  @fs.mkdir("\{src}/memories/prefs", recursive=true, allow_existing=true)
  @fs.mkdir("\{src}/skills", recursive=true, allow_existing=true)
  @fs.mkdir("\{src}/.git", recursive=true, allow_existing=true)
  @fs.write_text(
    "\{src}/memories/prefs/lang.md",
    "# Language\nMoonBit + 中文",
  )
  @fs.write_text("\{src}/skills/helper.md", "# Helper Skill\nUse mem_context")
  @fs.write_text("\{src}/.git/HEAD", "ref: refs/heads/main")
  @fs.write_text("\{src}/cache.sqlite", "ignored db")

  let archive = "\{tmp}/backup.mempack"
  let packed = @mem_vfs.export_mempack(
    src,
    archive,
    @mem_vfs.IgnoreMatcher::default(),
  )
  assert_eq(packed, 2)
  assert_true(@fs.exists(archive))

  // Verify manifest.json is embedded inside archive
  let raw_zip = @mem_vfs.read_binary_file(archive)
  let zip_entries = @fzip.unzip_list(raw_zip.to_fixedarray())
  let mut has_manifest = false
  for info in zip_entries {
    if info.name == "manifest.json" {
      has_manifest = true
    }
  }
  assert_true(has_manifest)

  // Import into fresh directory and verify exact round-trip
  let dst = "\{tmp}/restored_vault"
  let imported = @mem_vfs.import_mempack(archive, dst)
  assert_eq(imported, 2)
  assert_eq(
    @mem_vfs.read_text_file("\{dst}/memories/prefs/lang.md"),
    "# Language\nMoonBit + 中文",
  )
  assert_eq(
    @mem_vfs.read_text_file("\{dst}/skills/helper.md"),
    "# Helper Skill\nUse mem_context",
  )
  assert_false(@fs.exists("\{dst}/.git/HEAD"))
  assert_false(@fs.exists("\{dst}/cache.sqlite"))
  assert_false(@fs.exists("\{dst}/manifest.json"))

  // Malicious ZIP with traversal or Win32 reserved name MUST be rejected before writing anything
  let evil_zip_path = "\{tmp}/evil.mempack"
  let evil_bytes = @fzip.zip_sync_checked([
    ("memories/good.md", @utf8.encode("ok").to_fixedarray()),
    ("../escape.md", @utf8.encode("pwned").to_fixedarray()),
  ])
  @mem_vfs.atomic_write_bytes(
    evil_zip_path,
    Bytes::from_array(evil_bytes),
    "evil1",
  )
  let evil_dst = "\{tmp}/evil_out"
  let mut rejected_traversal = false
  ignore(@mem_vfs.import_mempack(evil_zip_path, evil_dst)) catch {
    @mem_vfs.VfsError::PathEscape(_) => rejected_traversal = true
    _ => ()
  }
  assert_true(rejected_traversal)
  assert_false(@fs.exists("\{evil_dst}/memories/good.md"))

  // Win32 reserved name inside ZIP MUST also be rejected
  let reserved_zip_path = "\{tmp}/reserved.mempack"
  let reserved_bytes = @fzip.zip_sync_checked([
    ("memories/NUL.md", @utf8.encode("bad").to_fixedarray()),
  ])
  @mem_vfs.atomic_write_bytes(
    reserved_zip_path,
    Bytes::from_array(reserved_bytes),
    "evil2",
  )
  let mut rejected_reserved = false
  ignore(@mem_vfs.import_mempack(reserved_zip_path, "\{tmp}/reserved_out")) catch {
    @mem_vfs.VfsError::PathEscape(_) => rejected_reserved = true
    _ => ()
  }
  assert_true(rejected_reserved)
}
