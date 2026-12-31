///|
/// Synchronous size-capped rolling file log sink implementing `@ciallo_log.LogSink`.
/// Rotates `<log_path>` to `<log_path>.1` once size would exceed `max_bytes`.
pub struct RollingFileSink {
  log_path : String
  max_bytes : Int64
}

///|
pub fn RollingFileSink::new(
  log_path : String,
  max_bytes~ : Int64 = 5L * 1024L * 1024L,
) -> RollingFileSink {
  { log_path, max_bytes, }
}

///|
pub impl @ciallo_log.LogSink for RollingFileSink with fn write(
  self,
  line : String,
) -> Unit {
  append_rolling_log(self.log_path, line, self.max_bytes)
}

///|
/// Builds a JSONL logger writing exclusively to stderr (fd 2), keeping stdout
/// strictly reserved for MCP JSON-RPC 2.0 frames or CLI structured output.
pub fn make_stderr_logger(
  min_level~ : @ciallo_log.LogLevel = @ciallo_log.LogLevel::Info,
) -> @ciallo_log.Logger {
  @ciallo_log.Logger::stderr(min_level~, format=@ciallo_log.LogFormat::Jsonl)
}

///|
/// Builds a JSONL logger writing to a rolling daemon log file.
pub fn make_daemon_logger(
  log_path : String,
  min_level~ : @ciallo_log.LogLevel = @ciallo_log.LogLevel::Info,
  max_bytes~ : Int64 = 5L * 1024L * 1024L,
) -> @ciallo_log.Logger {
  let sink = RollingFileSink::new(log_path, max_bytes~)
  @ciallo_log.Logger::Logger(
    min_level~,
    format=@ciallo_log.LogFormat::Jsonl,
    sink~,
  )
}
