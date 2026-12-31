///|
extern "c" fn cyrene_now_epoch_sec() -> Int64 = "cyrene_now_epoch_sec"

///|
extern "c" fn cyrene_current_pid() -> Int32 = "cyrene_current_pid"

///|
extern "c" fn cyrene_current_exe_path() -> Bytes = "cyrene_current_exe_path"

///|
extern "c" fn cyrene_random_bytes(len : Int32) -> Bytes = "cyrene_random_bytes"

///|
#borrow(exe_utf8, args_utf8, log_path_utf8)
extern "c" fn cyrene_spawn_detached(
  exe_utf8 : Bytes,
  args_utf8 : Bytes,
  args_len : Int32,
  log_path_utf8 : Bytes,
) -> Int32 = "cyrene_spawn_detached"

///|
#borrow(log_path_utf8, line_utf8)
extern "c" fn cyrene_append_rolling_log(
  log_path_utf8 : Bytes,
  line_utf8 : Bytes,
  line_len : Int32,
  max_bytes : Int64,
) -> Unit = "cyrene_append_rolling_log"

///|
/// Returns the current Unix epoch timestamp in seconds.
pub fn now_epoch_sec() -> Int64 {
  cyrene_now_epoch_sec()
}

///|
/// Returns the current OS process identifier.
pub fn current_pid() -> Int32 {
  cyrene_current_pid()
}

///|
/// Returns the absolute path to the currently executing `mem` binary.
pub fn current_exe_path() -> String {
  let raw = cyrene_current_exe_path()
  @utf8.decode_lossy(raw[:])
}

///|
/// Returns `len` OS-sourced random bytes (clamped to `[0, 1024]`).
pub fn random_bytes(len : Int32) -> Bytes {
  cyrene_random_bytes(len)
}

///|
/// Spawns a detached background daemon process with stdin redirected to NUL/devnull
/// and stdout/stderr appended to `log_path`. Returns child PID > 0 on success or -1.
pub fn spawn_detached_daemon(
  exe : String,
  args_joined_nul_or_cmdline : String,
  log_path : String,
) -> Int32 {
  let exe_bytes = @utf8.encode(exe)
  let args_bytes = @utf8.encode(args_joined_nul_or_cmdline)
  let log_bytes = @utf8.encode(log_path)
  cyrene_spawn_detached(exe_bytes, args_bytes, args_bytes.length(), log_bytes)
}

///|
/// Synchronously appends `line` + `\n` to `log_path`, rotating to `<log_path>.1`
/// whenever the file size would exceed `max_bytes`.
pub fn append_rolling_log(
  log_path : String,
  line : String,
  max_bytes : Int64,
) -> Unit {
  let path_bytes = @utf8.encode(log_path)
  let line_bytes = @utf8.encode(line)
  cyrene_append_rolling_log(
    path_bytes,
    line_bytes,
    line_bytes.length(),
    max_bytes,
  )
}
