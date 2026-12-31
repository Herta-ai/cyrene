///|
priv struct PackFrame {
  abs_dir : String
  rel_dir : String
  matcher : IgnoreMatcher
}

///|
priv struct PackFileItem {
  rel_path : String
  abs_path : String
}

///|
fn validate_zip_entry_path(raw_name : String) -> String? raise VfsError {
  if raw_name.is_empty() {
    raise VfsError::PathEscape("empty zip entry name")
  }
  if raw_name.has_prefix("/") || raw_name.has_prefix("\\") {
    raise VfsError::PathEscape("absolute zip entry path: '\{raw_name}'")
  }
  if raw_name.contains(":") {
    raise VfsError::PathEscape("drive/stream colon in zip entry: '\{raw_name}'")
  }
  let is_dir = raw_name.has_suffix("/") || raw_name.has_suffix("\\")
  let clean_rel = @mem_core.validate_rel_path(raw_name) catch {
    err =>
      raise VfsError::PathEscape(
        "unsafe zip entry '\{raw_name}': \{format_uri_error(err)}",
      )
  }
  if is_dir {
    None
  } else if clean_rel.is_empty() {
    raise VfsError::PathEscape("empty normalized zip entry: '\{raw_name}'")
  } else {
    Some(clean_rel)
  }
}

///|
fn build_mempack_manifest(file_paths : Array[String]) -> FixedArray[Byte] {
  let arr : Array[Json] = []
  for p in file_paths {
    arr.push(Json::string(p))
  }
  let obj : Map[String, Json] = Map([])
  obj["format"] = Json::string("cyrene-mempack")
  obj["version"] = Json::number(1.0)
  obj["file_count"] = Json::number(file_paths.length().to_double())
  obj["files"] = Json::array(arr)
  @utf8.encode(Json::object(obj).stringify(indent=2)).to_fixedarray()
}

///|
/// Export all non-ignored files under `root_dir` plus a generated `manifest.json`
/// into a `.mempack` ZIP64 archive at `dest_zip_path` using `@fzip`.
/// Returns the number of packed user files (excluding `manifest.json`).
pub async fn export_mempack(
  root_dir : String,
  dest_zip_path : String,
  ignore : IgnoreMatcher,
) -> Int32 raise VfsError {
  let norm_root = normalize_local_path(root_dir)
  let root_ok = try {
    if !@fs.exists(norm_root) {
      false
    } else {
      match @fs.kind(norm_root, follow_symlink=true) {
        @fs.FileKind::Directory => true
        _ => false
      }
    }
  } catch {
    _ => false
  }
  if !root_ok {
    raise VfsError::RootMissing(norm_root)
  }

  let discovered : Array[PackFileItem] = []
  let stack : Array[PackFrame] = [
    { abs_dir: norm_root, rel_dir: "", matcher: ignore.clone(), },
  ]
  while !stack.is_empty() {
    let frame = match stack.pop() {
      Some(f) => f
      None => break
    }
    let names = @fs.readdir(
      frame.abs_dir,
      include_hidden=true,
      include_special=false,
      sort=false,
    ) catch {
      err =>
        raise VfsError::IoError(
          "failed to read directory '\{frame.abs_dir}' during mempack export: \{err}",
        )
    }
    names.sort_by((a, b) => a.lexical_compare(b))

    let mut local_matcher = frame.matcher
    let mut cloned = false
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
              if !cloned {
                local_matcher = frame.matcher.clone()
                cloned = true
              }
              local_matcher.add_gitignore_text(
                @utf8.decode_lossy(ig_bytes[:]),
                base_prefix=frame.rel_dir,
              )
            }
          }
          _ => ()
        }
      }
    }

    let subdirs : Array[PackFrame] = []
    for name in names {
      if name == "." || name == ".." {
        continue
      }
      if @mem_core.is_win32_reserved_name(name) || is_orphan_temp_name(name) {
        continue
      }
      let child_rel = if frame.rel_dir.is_empty() {
        name
      } else {
        frame.rel_dir + "/" + name
      }
      let child_abs = join_local_path(frame.abs_dir, name)
      let fkind = @fs.kind(child_abs, follow_symlink=false) catch {
        _ => continue
      }
      match fkind {
        @fs.FileKind::SymLink => continue
        @fs.FileKind::Directory =>
          if local_matcher.is_ignored(child_rel, true) is None {
            subdirs.push({
              abs_dir: child_abs,
              rel_dir: child_rel,
              matcher: local_matcher,
            })
          }
        @fs.FileKind::Regular => {
          if child_rel == "manifest.json" {
            continue
          }
          if local_matcher.is_ignored(child_rel, false) is Some(_) {
            continue
          }
          let sz = @fs.file_size(child_abs) catch { _ => continue }
          if sz > max_indexable_file_bytes {
            continue
          }
          discovered.push({ rel_path: child_rel, abs_path: child_abs, })
        }
        _ => ()
      }
    }

    let mut s_idx = subdirs.length() - 1
    while s_idx >= 0 {
      stack.push(subdirs[s_idx])
      s_idx -= 1
    }
  }

  discovered.sort_by((a, b) => a.rel_path.lexical_compare(b.rel_path))
  let entries : Array[(String, FixedArray[Byte])] = []
  let manifest_files : Array[String] = []
  for item in discovered {
    let raw_bytes = read_binary_file(item.abs_path)
    entries.push((item.rel_path, raw_bytes.to_fixedarray()))
    manifest_files.push(item.rel_path)
  }
  entries.push(("manifest.json", build_mempack_manifest(manifest_files)))

  let zipped = @fzip.zip_sync_checked(entries) catch {
    @fzip.FzipError(code~, message~) =>
      raise VfsError::IoError("fzip export failed (\{code}): \{message}")
  }
  atomic_write_bytes(dest_zip_path, Bytes::from_array(zipped), "mempack_export")
  discovered.length()
}

///|
/// Import a `.mempack` ZIP64 archive from `src_zip_path` into `dest_dir`.
/// Every archive entry path is validated against traversal (`..`), absolute
/// paths, drive/stream colons, control characters, and Win32 reserved names
/// BEFORE any file is written (Fail-Closed). Extracted files are written via
/// `atomic_write_bytes`. Returns the number of extracted user files.
pub async fn import_mempack(
  src_zip_path : String,
  dest_dir : String,
) -> Int32 raise VfsError {
  let norm_dest = normalize_local_path(dest_dir)
  if norm_dest.is_empty() {
    raise VfsError::InvalidUri("empty import destination directory")
  }
  let raw_zip = read_binary_file(src_zip_path)
  let unzipped = @fzip.unzip_sync(
    raw_zip.to_fixedarray(),
    opts=@fzip.UnzipOptions::default(),
  ) catch {
    @fzip.FzipError(code~, message~) =>
      if message.contains("unsafe path") {
        raise VfsError::PathEscape(message)
      } else {
        raise VfsError::IoError("fzip import failed (\{code}): \{message}")
      }
  }

  // Pass 1: validate EVERY archive entry before touching dest_dir on disk.
  let validated : Array[(String, FixedArray[Byte])] = []
  for pair in unzipped {
    let (raw_name, payload) = pair
    match validate_zip_entry_path(raw_name) {
      None => ()
      Some(clean_rel) => {
        let target_path = join_local_path(norm_dest, clean_rel)
        verify_within_root(norm_dest, target_path)
        if clean_rel != "manifest.json" {
          validated.push((target_path, payload))
        }
      }
    }
  }

  @fs.mkdir(norm_dest, permission=0o755, recursive=true, allow_existing=true) catch {
    err =>
      raise VfsError::IoError(
        "failed to create destination dir '\{norm_dest}': \{err}",
      )
  }

  // Pass 2: atomically extract all validated files.
  let mut extracted : Int32 = 0
  for i in 0..<validated.length() {
    let (target_path, payload) = validated[i]
    atomic_write_bytes(
      target_path,
      Bytes::from_array(payload),
      "mempack_imp_\{i}",
    )
    extracted += 1
  }
  extracted
}
