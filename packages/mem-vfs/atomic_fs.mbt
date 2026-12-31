///|
/// Maximum indexable file size (10 MiB). Larger files are skipped during scans
/// and rejected by `read_text_file`.
pub let max_indexable_file_bytes : Int64 = 10L * 1024L * 1024L

///|
/// Racily-clean window in seconds. Files modified within `racy_window_sec` of
/// the scan timestamp are marked `is_racy = true` so the store stores
/// `mtime_ns = -1` and forces a content hash recheck on the next pass.
pub let racy_window_sec : Int64 = 5L

///|
/// Metadata sampled for a single file discovered under a mounted directory.
#derive(Eq, Debug)
pub(all) struct ScannedFile {
  uri : String
  mount_alias : String
  rel_path : String
  local_path : String
  mtime_ns : Int64
  byte_size : Int64
  is_racy : Bool
}

///|
/// Result of scanning a mounted root directory.
/// `root_missing = true` signals that the mount root does not exist or is
/// unreachable and callers MUST abort deletion reconciliation (Fail-Closed).
#derive(Eq, Debug)
pub(all) struct ScanResult {
  mount_alias : String
  files : Array[ScannedFile]
  root_missing : Bool
  skipped_count : Int32
}

///|
fn build_mount_file_uri(mount_alias : String, rel_path : String) -> String {
  if mount_alias == "~" {
    "mem://~/" + rel_path
  } else {
    "mem://resources/" + mount_alias + "/" + rel_path
  }
}

///|
fn is_orphan_temp_name(name : String) -> Bool {
  name.contains(".memtmp.")
}

///|
fn sanitize_nonce(nonce : String) -> String {
  let sb = StringBuilder()
  for ch in nonce {
    if ch.is_ascii_alphabetic() ||
      ch.is_ascii_digit() ||
      ch == '-' ||
      ch == '_' ||
      ch == '.' {
      sb.write_char(ch)
    } else {
      sb.write_char('_')
    }
  }
  let s = sb.to_string()
  if s.is_empty() {
    "0"
  } else {
    s
  }
}

///|
priv struct ScanFrame {
  abs_dir : String
  rel_dir : String
  matcher : IgnoreMatcher
}

///|
/// Iteratively scan a mounted directory, enforcing `ROOT_MISSING` protection,
/// `.gitignore`/`.memignore` pruning, symlink skipping, Win32 reserved name
/// filtering, 10 MiB size caps, `YieldBudget` cooperative yielding, and 5-second
/// racily-clean fingerprinting.
pub async fn scan_mount(
  entry : MountEntry,
  ignore : IgnoreMatcher,
  now_sec : Int64,
  budget : @mem_core.YieldBudget,
  only_supported_ext~ : Bool = true,
) -> ScanResult noraise {
  let root = normalize_local_path(entry.local_path)
  let root_ok = try {
    if !@fs.exists(root) {
      false
    } else {
      match @fs.kind(root, follow_symlink=true) {
        @fs.FileKind::Directory => true
        _ => false
      }
    }
  } catch {
    _ => false
  }
  if !root_ok {
    return {
      mount_alias: entry.mount_alias,
      files: [],
      root_missing: true,
      skipped_count: 0,
    }
  }

  let files : Array[ScannedFile] = []
  let mut skipped_count : Int32 = 0
  let stack : Array[ScanFrame] = [
    { abs_dir: root, rel_dir: "", matcher: ignore.clone(), },
  ]

  while !stack.is_empty() {
    let frame = match stack.pop() {
      Some(f) => f
      None => break
    }
    budget.tick()
    let names = @fs.readdir(
      frame.abs_dir,
      include_hidden=true,
      include_special=false,
      sort=false,
    ) catch {
      _ => {
        skipped_count += 1
        continue
      }
    }
    names.sort_by((a, b) => a.lexical_compare(b))

    // Load local `.gitignore` and `.memignore` rules scoped to this directory.
    let mut local_matcher = frame.matcher
    let mut cloned_matcher = false
    for ignore_file in [".gitignore", ".memignore"] {
      if names.contains(ignore_file) {
        let ig_path = join_local_path(frame.abs_dir, ignore_file)
        let ig_kind = @fs.kind(ig_path, follow_symlink=false) catch {
          _ => @fs.FileKind::Unknown
        }
        match ig_kind {
          @fs.FileKind::Regular => {
            let ig_bytes = @fs.read_binary(ig_path) catch {
              _ => Bytes::make(0, b'\x00')
            }
            if !ig_bytes.is_empty() {
              if !cloned_matcher {
                local_matcher = frame.matcher.clone()
                cloned_matcher = true
              }
              let ig_text = @utf8.decode_lossy(ig_bytes[:])
              local_matcher.add_gitignore_text(
                ig_text,
                base_prefix=frame.rel_dir,
              )
            }
          }
          _ => ()
        }
      }
    }

    // Push subdirectories in reverse lexical order so stack pop visits them in
    // deterministic lexical order.
    let subdirs : Array[ScanFrame] = []
    for name in names {
      budget.tick()
      if name == "." || name == ".." {
        continue
      }
      if @mem_core.is_win32_reserved_name(name) || is_orphan_temp_name(name) {
        skipped_count += 1
        continue
      }
      let child_rel = if frame.rel_dir.is_empty() {
        name
      } else {
        frame.rel_dir + "/" + name
      }
      let child_abs = join_local_path(frame.abs_dir, name)
      let fkind = @fs.kind(child_abs, follow_symlink=false) catch {
        _ => {
          skipped_count += 1
          continue
        }
      }
      match fkind {
        @fs.FileKind::SymLink => {
          skipped_count += 1
          continue
        }
        @fs.FileKind::Directory =>
          match local_matcher.is_ignored(child_rel, true) {
            Some(_) => skipped_count += 1
            None =>
              subdirs.push({
                abs_dir: child_abs,
                rel_dir: child_rel,
                matcher: local_matcher,
              })
          }
        @fs.FileKind::Regular => {
          if local_matcher.is_ignored(child_rel, false) is Some(_) {
            skipped_count += 1
            continue
          }
          if only_supported_ext && !is_supported_text_ext(child_rel) {
            skipped_count += 1
            continue
          }
          // Sample (byte_size, mtime) BEFORE any content read.
          let byte_size = @fs.file_size(child_abs) catch {
            _ => {
              skipped_count += 1
              continue
            }
          }
          if byte_size > max_indexable_file_bytes {
            skipped_count += 1
            continue
          }
          let ts = @fs.mtime(child_abs, follow_symlink=false) catch {
            _ => {
              skipped_count += 1
              continue
            }
          }
          let mtime_sec = ts.sec()
          let mtime_ns = mtime_sec * 1_000_000_000L +
            ts.subsec_nanos().to_int64()
          let is_racy = now_sec - mtime_sec < racy_window_sec
          files.push({
            uri: build_mount_file_uri(entry.mount_alias, child_rel),
            mount_alias: entry.mount_alias,
            rel_path: child_rel,
            local_path: child_abs,
            mtime_ns,
            byte_size,
            is_racy,
          })
        }
        _ => skipped_count += 1
      }
    }

    let mut s_idx = subdirs.length() - 1
    while s_idx >= 0 {
      stack.push(subdirs[s_idx])
      s_idx -= 1
    }
  }

  files.sort_by((a, b) => a.rel_path.lexical_compare(b.rel_path))
  { mount_alias: entry.mount_alias, files, root_missing: false, skipped_count, }
}

///|
/// Windows-hardened atomic binary write: creates parent directories, writes to
/// a sibling temporary file `.<filename>.memtmp.<nonce>` with data sync, and
/// atomically renames over `local_path` using a 5-step backoff
/// (`10, 25, 50, 100, 150 ms`) to survive transient Windows sharing locks.
pub async fn atomic_write_bytes(
  local_path : String,
  data : Bytes,
  nonce : String,
) -> Unit raise VfsError {
  let target = normalize_local_path(local_path)
  if target.is_empty() {
    raise VfsError::InvalidUri("empty target path")
  }
  let (parent_dir, file_name) = split_parent_and_name(target)
  if file_name.is_empty() || @mem_core.is_win32_reserved_name(file_name) {
    raise VfsError::PathEscape("invalid target file name: '\{file_name}'")
  }
  if !parent_dir.is_empty() {
    @fs.mkdir(parent_dir, permission=0o755, recursive=true, allow_existing=true) catch {
      err =>
        raise VfsError::IoError(
          "failed to create parent directory '\{parent_dir}': \{err}",
        )
    }
  }
  let safe_nonce = sanitize_nonce(nonce)
  let tmp_name = ".\{file_name}.memtmp.\{safe_nonce}"
  let tmp_path = if parent_dir.is_empty() {
    tmp_name
  } else {
    join_local_path(parent_dir, tmp_name)
  }
  @fs.write_binary(
    tmp_path,
    data[:],
    create_mode=@fs.CreateMode::CreateOrTruncate,
    sync=@fs.SyncMode::Data,
  ) catch {
    err => {
      @fs.remove(tmp_path, allow_missing=true) catch {
        _ => ()
      }
      raise VfsError::IoError("failed to write temp file '\{tmp_path}': \{err}")
    }
  }

  let backoffs : Array[Int32] = [10, 25, 50, 100, 150]
  let mut last_err = "unknown rename error"
  for attempt in 0..<=backoffs.length() {
    let mut renamed = false
    try {
      @fs.rename(tmp_path, target, replace=true)
      renamed = true
    } catch {
      err => {
        last_err = "\{err}"
        if attempt < backoffs.length() {
          @async.sleep(backoffs[attempt])
        }
      }
    }
    if renamed {
      return
    }
  }
  @fs.remove(tmp_path, allow_missing=true) catch {
    _ => ()
  }
  raise VfsError::IoError(
    "atomic rename failed for '\{target}' after 5 retries: \{last_err}",
  )
}

///|
/// Windows-hardened atomic UTF-8 text write.
pub async fn atomic_write_text(
  local_path : String,
  content : String,
  nonce : String,
) -> Unit raise VfsError {
  atomic_write_bytes(local_path, @utf8.encode(content), nonce)
}

///|
/// Type-safe atomic text write accepting only a `@mem_redact.Sanitized` value,
/// enforcing compile-time redaction on persisted memory write paths.
pub async fn atomic_write_sanitized(
  local_path : String,
  content : @mem_redact.Sanitized,
  nonce : String,
) -> Unit raise VfsError {
  atomic_write_text(local_path, content.as_str(), nonce)
}

///|
/// Read raw bytes from `local_path`, wrapping OS failures in `VfsError::IoError`.
pub async fn read_binary_file(local_path : String) -> Bytes raise VfsError {
  let target = normalize_local_path(local_path)
  @fs.read_binary(target) catch {
    err => raise VfsError::IoError("failed to read '\{target}': \{err}")
  }
}

///|
/// Read UTF-8 text from `local_path` using lossy decoding, rejecting files
/// exceeding `max_indexable_file_bytes` with `VfsError::FileTooLarge`.
pub async fn read_text_file(local_path : String) -> String raise VfsError {
  let target = normalize_local_path(local_path)
  let sz = @fs.file_size(target) catch {
    err => raise VfsError::IoError("failed to stat '\{target}': \{err}")
  }
  if sz > max_indexable_file_bytes {
    raise VfsError::FileTooLarge(sz)
  }
  let raw = @fs.read_binary(target) catch {
    err => raise VfsError::IoError("failed to read '\{target}': \{err}")
  }
  @utf8.decode_lossy(raw[:])
}

///|
/// Recursively sweep orphan `.memtmp.*` temporary files under `dir` (skipping
/// symlinks). When `min_age_sec > 0`, only files whose mtime is at least
/// `min_age_sec` older than `now_sec` are removed. Returns the count removed.
pub async fn cleanup_orphan_temps(
  dir : String,
  min_age_sec~ : Int64 = 0L,
  now_sec~ : Int64 = 0L,
) -> Int32 noraise {
  let root = normalize_local_path(dir)
  let exists = @fs.exists(root) catch { _ => false }
  if !exists {
    return 0
  }
  let mut removed : Int32 = 0
  let stack : Array[String] = [root]
  while !stack.is_empty() {
    let curr = match stack.pop() {
      Some(d) => d
      None => break
    }
    let names = @fs.readdir(
      curr,
      include_hidden=true,
      include_special=false,
      sort=false,
    ) catch {
      _ => continue
    }
    for name in names {
      if name == "." || name == ".." {
        continue
      }
      let child = join_local_path(curr, name)
      let fkind = @fs.kind(child, follow_symlink=false) catch { _ => continue }
      match fkind {
        @fs.FileKind::Directory => stack.push(child)
        @fs.FileKind::Regular =>
          if is_orphan_temp_name(name) {
            let should_remove = if min_age_sec > 0L {
              let ts = @fs.mtime(child, follow_symlink=false) catch {
                _ => continue
              }
              now_sec - ts.sec() >= min_age_sec
            } else {
              true
            }
            if should_remove {
              let ok = try {
                @fs.remove(child, allow_missing=true)
                true
              } catch {
                _ => false
              }
              if ok {
                removed += 1
              }
            }
          }
        _ => ()
      }
    }
  }
  removed
}
