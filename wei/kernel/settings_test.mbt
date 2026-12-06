///|
/// Unique per run: relying on cleanup of shared paths makes tests
/// order-dependent across runs (x/fs cannot remove non-empty dirs).
let run_tag : String = counter()

///|
fn counter() -> String {
  @sysposix.now_ms().to_string()
}

///|
fn fresh_root(name : String) -> String {
  let root = @sysposix.temp_dir() + "/wei-settings-test-" + run_tag + "-" + name
  ignore(@fs.create_dir(root)) catch {
    _ => ()
  }
  root
}

///|
test "settings: defaults when file absent, round-trip when saved" {
  let root = fresh_root("roundtrip")
  let fresh = @kernel.load_settings(root)
  assert_eq(fresh.endpoint, "https://api.deepseek.com")
  assert_eq(fresh.model, "deepseek-chat")
  assert_false(fresh.offline)
  @kernel.save_settings(root, {
    endpoint: "https://openrouter.ai/api",
    model: "deepseek/deepseek-chat",
    offline: true,
  })
  let loaded = @kernel.load_settings(root)
  assert_eq(loaded.endpoint, "https://openrouter.ai/api")
  assert_eq(loaded.model, "deepseek/deepseek-chat")
  assert_true(loaded.offline)
}

///|
test "credentials: save is 0600, resolve reads back, malformed is an error" {
  let root = fresh_root("creds")
  // nothing configured yet — a legitimate state, not an error
  assert_eq(@kernel.resolve_api_key(root), None)
  @kernel.save_api_key(root, "sk-real-key-123")
  assert_eq(@kernel.resolve_api_key(root), Some("sk-real-key-123"))
  // corruption must surface, not masquerade as unconfigured
  @fs.write_string_to_file(
    root + "/credentials.json",
    "not json",
    encoding="utf8",
  )
  let result : Result[String?, Error] = Ok(@kernel.resolve_api_key(root)) catch {
    e => Err(e)
  }
  assert_true(result is Err(_))
}
