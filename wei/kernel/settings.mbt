///|
/// Settings and credentials, ported from the reference implementation's
/// hard-won operational decisions:
///
/// - the API key lives in a 0600 file, NOT the macOS keychain: ad-hoc
///   signed binaries change identity on every rebuild, the keychain ACL
///   stops recognizing them, and every launch becomes a password prompt.
///   0600 files are what gh / aws / npm / gcloud all do;
/// - environment variables override the file (CI and temporary overrides),
///   never the other way round;
/// - a present-but-unparseable credential file is an ERROR, not silent
///   "unconfigured" — silently discarding a real key sends the user
///   down a setup flow they already completed, and the corruption
///   stays invisible;
/// - permissions are repaired on every load, not just at creation.
#derive(Eq, Show, Debug)
pub(all) struct Settings {
  endpoint : String
  model : String
  offline : Bool
}

///|
pub fn Settings::default() -> Settings {
  {
    endpoint: "https://api.deepseek.com",
    model: "deepseek-chat",
    offline: false,
  }
}

///|
#derive(Show)
pub(all) suberror SettingsError {
  Malformed(path~ : String)
  IoFailed(String)
}

///|
/// Where v2 keeps its state. WEI_HOME wins (tests, parallel instances),
/// then $HOME/.wei.
pub fn runtime_root() -> String raise SettingsError {
  match @sys.get_env_var("WEI_HOME") {
    Some(dir) =>
      if dir.trim(chars=" \t\r\n") != "" {
        return dir.trim(chars=" \t\r\n").to_string()
      } else {
        home_root()
      }
    None => home_root()
  }
}

///|
fn home_root() -> String raise SettingsError {
  match @sys.get_env_var("HOME") {
    Some(home) => home + "/.wei"
    None =>
      // Windows processes normally have USERPROFILE, not HOME.
      match @sys.get_env_var("USERPROFILE") {
        Some(home) => home + "/.wei"
        None => raise IoFailed("HOME is not set")
      }
  }
}

///|
fn settings_path(root : String) -> String {
  root + "/settings.json"
}

///|
fn credentials_path(root : String) -> String {
  root + "/credentials.json"
}

///|
fn read_json_file(path : String) -> Json? raise SettingsError {
  if !@fs.path_exists(path) {
    return None
  }
  let text = @fs.read_file_to_string(path, encoding="utf8") catch {
    _ => raise IoFailed("read " + path)
  }
  let json = @json.parse(text) catch { _ => raise Malformed(path~) }
  Some(json)
}

///|
fn json_string(obj : Map[String, Json], key : String) -> String? {
  match obj.get(key) {
    Some(String(v)) => Some(v)
    _ => None
  }
}

///|
/// Load settings; a missing file means a fresh install, which is not
/// an error — defaults apply. A corrupt file IS an error.
pub fn load_settings(root : String) -> Settings raise SettingsError {
  match read_json_file(settings_path(root)) {
    None => Settings::default()
    Some(Object(obj)) => {
      let d = Settings::default()
      {
        endpoint: json_string(obj, "endpoint").unwrap_or(d.endpoint),
        model: json_string(obj, "model").unwrap_or(d.model),
        offline: match obj.get("offline") {
          Some(True) => true
          _ => false
        },
      }
    }
    Some(_) => raise Malformed(path=settings_path(root))
  }
}

///|
pub fn save_settings(
  root : String,
  settings : Settings,
) -> Unit raise SettingsError {
  @fs.create_dir(root) catch {
    _ => ()
  }
  let json = Json::object({
    "endpoint": settings.endpoint,
    "model": settings.model,
    "offline": Json::boolean(settings.offline),
  })
  @fs.write_string_to_file(
    settings_path(root),
    json.stringify(),
    encoding="utf8",
  ) catch {
    _ => raise IoFailed("write " + settings_path(root))
  }
}

///|
/// Resolve the API key: environment first, then the file.
/// Absent everywhere means "not configured yet" (None) — a legitimate
/// state with its own UI flow. A corrupt file raises instead.
pub fn resolve_api_key(root : String) -> String? raise SettingsError {
  for name in ["WEI_API_KEY", "DEEPSEEK_API_KEY"] {
    match @sys.get_env_var(name) {
      Some(key) =>
        if key.trim(chars=" \t\r\n") != "" {
          return Some(key.trim(chars=" \t\r\n").to_string())
        }
      None => ()
    }
  }
  let path = credentials_path(root)
  match read_json_file(path) {
    None => None
    Some(Object(obj)) => {
      // hygiene is enforced continuously: repair permissions on every read
      enforce_private(path)
      match json_string(obj, "apiKey") {
        Some(key) =>
          if key.trim(chars=" \t\r\n") == "" {
            None
          } else {
            Some(key)
          }
        None => raise Malformed(path~)
      }
    }
    Some(_) => raise Malformed(path~)
  }
}

///|
fn enforce_private(path : String) -> Unit {
  let mode = @sysposix.stat_mode(path) catch { _ => return }
  if mode != 0o600 {
    @sysposix.chmod_private(path) catch {
      _ => ()
    }
  }
}

///|
/// Save the API key, 0600 from the moment the file exists.
pub fn save_api_key(root : String, key : String) -> Unit raise SettingsError {
  let trimmed = key.trim(chars=" \t\r\n").to_string()
  @fs.create_dir(root) catch {
    _ => ()
  }
  let json = Json::object({ "apiKey": trimmed }).stringify()
  @sysposix.write_file_private(
    credentials_path(root),
    @encoding.encode(UTF8, json),
  ) catch {
    e => raise IoFailed(Show::to_string(e))
  }
}

///|
/// Wire settings + key into a provider config, or explain what's missing.
pub fn provider_config(settings : Settings, api_key : String) -> ProviderConfig {
  ProviderConfig::new(
    endpoint=settings.endpoint,
    api_key~,
    model=settings.model,
  )
}
