///|
/// Errors raised when parsing or validating `~/.mem/config.toml`.
#derive(Eq, Debug)
pub(all) suberror CyreneConfigError {
  TomlError(String)
  InvalidType(field~ : String, expected~ : String)
  InvalidValue(field~ : String, detail~ : String)
}

///|
#derive(Eq, Debug)
pub(all) struct StorageConfig {
  memories_dir : String
  data_dir : String
}

///|
#derive(Eq, Debug)
pub(all) struct DaemonConfig {
  host : String
  idle_exit_seconds : Int32
}

///|
#derive(Eq, Debug)
pub(all) struct MountConfig {
  mount_alias : String
  path : String
  writable : Bool
  context : String
}

///|
#derive(Eq, Debug)
pub(all) struct EmbeddingConfig {
  enabled : Bool
  provider : String
  base_url : String
  api_key : String
  model : String
  dimension : Int32
  quantization : String
  timeout_ms : Int32
}

///|
#derive(Eq, Debug)
pub(all) struct RerankConfig {
  enabled : Bool
  base_url : String
  api_key : String
  model : String
  timeout_ms : Int32
}

///|
#derive(Eq, Debug)
pub(all) struct ChatConfig {
  enabled : Bool
  base_url : String
  api_key : String
  model : String
  timeout_ms : Int32
}

///|
#derive(Eq, Debug)
pub(all) struct CyreneConfig {
  storage : StorageConfig
  daemon : DaemonConfig
  mounts : Array[MountConfig]
  embedding : EmbeddingConfig
  rerank : RerankConfig
  chat : ChatConfig
}

///|
fn normalize_config_dir(raw : String) -> String {
  let mut norm = raw.trim().to_owned().replace_all(old="\\", new="/")
  while norm.length() > 1 && norm.has_suffix("/") {
    // Keep Windows drive roots like "D:/" intact
    if norm.length() == 3 && norm[1] == ':' {
      break
    }
    norm = norm[:norm.length() - 1].to_owned()
  }
  norm
}

///|
fn join_config_subdir(base : String, child : String) -> String {
  let norm = normalize_config_dir(base)
  if norm.is_empty() {
    child
  } else if norm.has_suffix("/") {
    norm + child
  } else {
    norm + "/" + child
  }
}

///|
/// Resolves the effective Markdown memories root directory (`[storage].memories_dir`
/// if configured, otherwise `<home_dir>/memories`).
pub fn CyreneConfig::resolve_memories_dir(
  self : CyreneConfig,
  home_dir : String,
) -> String {
  let custom = normalize_config_dir(self.storage.memories_dir)
  if !custom.is_empty() {
    custom
  } else {
    join_config_subdir(home_dir, "memories")
  }
}

///|
/// Resolves the effective derived data directory for SQLite WAL index, Undo Journal,
/// and daemon logs (`[storage].data_dir` if configured, otherwise `<home_dir>/data`).
pub fn CyreneConfig::resolve_data_dir(
  self : CyreneConfig,
  home_dir : String,
) -> String {
  let custom = normalize_config_dir(self.storage.data_dir)
  if !custom.is_empty() {
    custom
  } else {
    join_config_subdir(home_dir, "data")
  }
}

///|
/// Resolves the personal skills directory (`<home_dir>/skills`).
pub fn CyreneConfig::resolve_skills_dir(
  _self : CyreneConfig,
  home_dir : String,
) -> String {
  join_config_subdir(home_dir, "skills")
}

///|
/// Zero-LLM default configuration allowing Cyrene to run with no config file.
pub fn default_config() -> CyreneConfig {
  {
    storage: { memories_dir: "", data_dir: "", },
    daemon: { host: "127.0.0.1", idle_exit_seconds: 1800, },
    mounts: [],
    embedding: {
      enabled: false,
      provider: "openai_compat",
      base_url: "http://127.0.0.1:11434/v1",
      api_key: "",
      model: "bge-m3",
      dimension: 1024,
      quantization: "int8",
      timeout_ms: 1500,
    },
    rerank: {
      enabled: false,
      base_url: "",
      api_key: "",
      model: "BAAI/bge-reranker-v2-m3",
      timeout_ms: 2000,
    },
    chat: {
      enabled: false,
      base_url: "",
      api_key: "",
      model: "",
      timeout_ms: 15000,
    },
  }
}

///|
fn is_env_var_start(ch : Char) -> Bool {
  ch.is_ascii_alphabetic() || ch == '_'
}

///|
fn is_env_var_char(ch : Char) -> Bool {
  ch.is_ascii_alphabetic() || ch.is_ascii_digit() || ch == '_'
}

///|
fn expand_env_string(s : String, env : Map[String, String]) -> String {
  if !s.contains("${") {
    return s
  }
  let chars = s.to_array()
  let n = chars.length()
  let sb = StringBuilder()
  let mut i : Int32 = 0
  while i < n {
    if chars[i] == '$' && i + 1 < n && chars[i + 1] == '{' {
      let mut j = i + 2
      if j < n && is_env_var_start(chars[j]) {
        let name_sb = StringBuilder()
        while j < n && is_env_var_char(chars[j]) {
          name_sb.write_char(chars[j])
          j += 1
        }
        if j < n && chars[j] == '}' {
          let var_name = name_sb.to_string()
          match env.get(var_name) {
            Some(val) => sb.write_string(val)
            None => ()
          }
          i = j + 1
          continue
        }
        // Support `${VAR:-default}` syntax
        if j + 1 < n && chars[j] == ':' && chars[j + 1] == '-' {
          let mut k = j + 2
          let def_sb = StringBuilder()
          while k < n && chars[k] != '}' {
            def_sb.write_char(chars[k])
            k += 1
          }
          if k < n && chars[k] == '}' {
            let var_name = name_sb.to_string()
            match env.get(var_name) {
              Some(val) =>
                if !val.is_empty() {
                  sb.write_string(val)
                } else {
                  sb.write_string(def_sb.to_string())
                }
              None => sb.write_string(def_sb.to_string())
            }
            i = k + 1
            continue
          }
        }
      }
    }
    sb.write_char(chars[i])
    i += 1
  }
  sb.to_string()
}

///|
/// Recursively expands `${VAR_NAME}` (and `${VAR_NAME:-default}`) inside all JSON
/// string leaves using `env`. Unset variables expand to empty strings.
pub fn interpolate_env_json(
  value : @json.Json,
  env : Map[String, String],
) -> @json.Json {
  match value {
    @json.Json::String(s) => @json.Json::string(expand_env_string(s, env))
    @json.Json::Array(items) => {
      let out : Array[@json.Json] = []
      for item in items {
        out.push(interpolate_env_json(item, env))
      }
      @json.Json::array(out)
    }
    @json.Json::Object(obj) => {
      let out : Map[String, @json.Json] = Map([])
      obj.each((k, v) => out[k] = interpolate_env_json(v, env))
      @json.Json::object(out)
    }
    other => other
  }
}

///|
fn get_opt_string(
  obj : Map[String, @json.Json],
  key : String,
  path : String,
  default_val : String,
) -> String raise CyreneConfigError {
  match obj.get(key) {
    None => default_val
    Some(@json.Json::String(s)) => s
    Some(_) =>
      raise CyreneConfigError::InvalidType(field=path, expected="string")
  }
}

///|
fn get_opt_bool(
  obj : Map[String, @json.Json],
  key : String,
  path : String,
  default_val : Bool,
) -> Bool raise CyreneConfigError {
  match obj.get(key) {
    None => default_val
    Some(@json.Json::True) => true
    Some(@json.Json::False) => false
    Some(_) =>
      raise CyreneConfigError::InvalidType(field=path, expected="boolean")
  }
}

///|
fn get_opt_int32(
  obj : Map[String, @json.Json],
  key : String,
  path : String,
  default_val : Int32,
) -> Int32 raise CyreneConfigError {
  match obj.get(key) {
    None => default_val
    Some(@json.Json::Number(n, ..)) => n.to_int()
    Some(_) =>
      raise CyreneConfigError::InvalidType(field=path, expected="integer")
  }
}

///|
fn get_opt_object(
  obj : Map[String, @json.Json],
  key : String,
  path : String,
) -> Map[String, @json.Json]? raise CyreneConfigError {
  match obj.get(key) {
    None => None
    Some(@json.Json::Object(m)) => Some(m)
    Some(_) =>
      raise CyreneConfigError::InvalidType(field=path, expected="table")
  }
}

///|
/// Parses `~/.mem/config.toml` via `@ciallo_config.parse_toml`, expands `${ENV}`
/// placeholders across all string leaves, and builds a validated `CyreneConfig`.
pub fn load_config_from_toml(
  toml_text : String,
  env : Map[String, String],
) -> CyreneConfig raise CyreneConfigError {
  let defaults = default_config()
  if toml_text.trim().is_empty() {
    return defaults
  }
  let raw_json = @ciallo_config.parse_toml(toml_text[:]) catch {
    @ciallo_config.ConfigError::ParseError(source~, message~) =>
      raise CyreneConfigError::TomlError("\{source}: \{message}")
    @ciallo_config.ConfigError::DecodeFailed(msg) =>
      raise CyreneConfigError::TomlError(msg)
    _ => raise CyreneConfigError::TomlError("TOML parse error")
  }
  let expanded = interpolate_env_json(raw_json, env)
  let root = match expanded {
    @json.Json::Object(m) => m
    _ => raise CyreneConfigError::InvalidType(field="<root>", expected="table")
  }
  let storage : StorageConfig = match
    get_opt_object(root, "storage", "storage") {
    None => defaults.storage
    Some(m) => {
      let memories_dir = normalize_config_dir(
        get_opt_string(
          m,
          "memories_dir",
          "storage.memories_dir",
          defaults.storage.memories_dir,
        ),
      )
      let data_dir = normalize_config_dir(
        get_opt_string(
          m,
          "data_dir",
          "storage.data_dir",
          defaults.storage.data_dir,
        ),
      )
      { memories_dir, data_dir, }
    }
  }
  let daemon : DaemonConfig = match get_opt_object(root, "daemon", "daemon") {
    None => defaults.daemon
    Some(m) => {
      let host = get_opt_string(m, "host", "daemon.host", defaults.daemon.host)
      let idle_exit_seconds = get_opt_int32(
        m,
        "idle_exit_seconds",
        "daemon.idle_exit_seconds",
        defaults.daemon.idle_exit_seconds,
      )
      if idle_exit_seconds < 0 {
        raise CyreneConfigError::InvalidValue(
          field="daemon.idle_exit_seconds",
          detail="must be >= 0",
        )
      }
      { host, idle_exit_seconds, }
    }
  }
  let mounts : Array[MountConfig] = []
  match get_opt_object(root, "mounts", "mounts") {
    None => ()
    Some(mounts_tbl) => {
      let aliases : Array[String] = []
      for alias_key in mounts_tbl.keys() {
        aliases.push(alias_key)
      }
      aliases.sort_by((a, b) => a.lexical_compare(b))
      for mount_alias in aliases {
        let field_prefix = "mounts." + mount_alias
        let entry = match mounts_tbl.get(mount_alias) {
          Some(@json.Json::Object(m)) => m
          _ =>
            raise CyreneConfigError::InvalidType(
              field=field_prefix,
              expected="table",
            )
        }
        let raw_path = get_opt_string(entry, "path", field_prefix + ".path", "")
        let norm_path = raw_path
          .trim()
          .to_owned()
          .replace_all(old="\\", new="/")
        if norm_path.is_empty() {
          raise CyreneConfigError::InvalidValue(
            field=field_prefix + ".path",
            detail="mount path must not be empty",
          )
        }
        let writable = get_opt_bool(
          entry,
          "writable",
          field_prefix + ".writable",
          true,
        )
        let context = get_opt_string(
          entry,
          "context",
          field_prefix + ".context",
          "",
        )
        mounts.push({ mount_alias, path: norm_path, writable, context, })
      }
    }
  }
  let embedding : EmbeddingConfig = match
    get_opt_object(root, "embedding", "embedding") {
    None => defaults.embedding
    Some(m) => {
      let enabled = get_opt_bool(
        m,
        "enabled",
        "embedding.enabled",
        defaults.embedding.enabled,
      )
      let provider = get_opt_string(
        m,
        "provider",
        "embedding.provider",
        defaults.embedding.provider,
      )
      let base_url = get_opt_string(
        m,
        "base_url",
        "embedding.base_url",
        defaults.embedding.base_url,
      )
      let api_key = get_opt_string(
        m,
        "api_key",
        "embedding.api_key",
        defaults.embedding.api_key,
      )
      let model = get_opt_string(
        m,
        "model",
        "embedding.model",
        defaults.embedding.model,
      )
      let dimension = get_opt_int32(
        m,
        "dimension",
        "embedding.dimension",
        defaults.embedding.dimension,
      )
      if dimension <= 0 {
        raise CyreneConfigError::InvalidValue(
          field="embedding.dimension",
          detail="must be > 0",
        )
      }
      let quantization = get_opt_string(
        m,
        "quantization",
        "embedding.quantization",
        defaults.embedding.quantization,
      )
      if quantization != "int8" && quantization != "f32" {
        raise CyreneConfigError::InvalidValue(
          field="embedding.quantization",
          detail="must be 'int8' or 'f32'",
        )
      }
      let timeout_ms = get_opt_int32(
        m,
        "timeout_ms",
        "embedding.timeout_ms",
        defaults.embedding.timeout_ms,
      )
      if timeout_ms <= 0 {
        raise CyreneConfigError::InvalidValue(
          field="embedding.timeout_ms",
          detail="must be > 0",
        )
      }
      {
        enabled,
        provider,
        base_url,
        api_key,
        model,
        dimension,
        quantization,
        timeout_ms,
      }
    }
  }
  let rerank : RerankConfig = match get_opt_object(root, "rerank", "rerank") {
    None => defaults.rerank
    Some(m) => {
      let enabled = get_opt_bool(
        m,
        "enabled",
        "rerank.enabled",
        defaults.rerank.enabled,
      )
      let base_url = get_opt_string(
        m,
        "base_url",
        "rerank.base_url",
        defaults.rerank.base_url,
      )
      let api_key = get_opt_string(
        m,
        "api_key",
        "rerank.api_key",
        defaults.rerank.api_key,
      )
      let model = get_opt_string(
        m,
        "model",
        "rerank.model",
        defaults.rerank.model,
      )
      let timeout_ms = get_opt_int32(
        m,
        "timeout_ms",
        "rerank.timeout_ms",
        defaults.rerank.timeout_ms,
      )
      if timeout_ms <= 0 {
        raise CyreneConfigError::InvalidValue(
          field="rerank.timeout_ms",
          detail="must be > 0",
        )
      }
      { enabled, base_url, api_key, model, timeout_ms, }
    }
  }
  let chat : ChatConfig = match get_opt_object(root, "chat", "chat") {
    None => defaults.chat
    Some(m) => {
      let enabled = get_opt_bool(
        m,
        "enabled",
        "chat.enabled",
        defaults.chat.enabled,
      )
      let base_url = get_opt_string(
        m,
        "base_url",
        "chat.base_url",
        defaults.chat.base_url,
      )
      let api_key = get_opt_string(
        m,
        "api_key",
        "chat.api_key",
        defaults.chat.api_key,
      )
      let model = get_opt_string(m, "model", "chat.model", defaults.chat.model)
      let timeout_ms = get_opt_int32(
        m,
        "timeout_ms",
        "chat.timeout_ms",
        defaults.chat.timeout_ms,
      )
      if timeout_ms <= 0 {
        raise CyreneConfigError::InvalidValue(
          field="chat.timeout_ms",
          detail="must be > 0",
        )
      }
      { enabled, base_url, api_key, model, timeout_ms, }
    }
  }
  { storage, daemon, mounts, embedding, rerank, chat, }
}
