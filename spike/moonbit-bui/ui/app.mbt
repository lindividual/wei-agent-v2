///|
fn parse_json_object(text : String) -> Json {
  @json.parse(text) catch {
    _ => Json::empty_object()
  }
}

///|
fn json_number(json : Json, key : String, default : Double) -> Double {
  if json is Object(obj) {
    match obj.get(key) {
      Some(Number(n, ..)) => n
      _ => default
    }
  } else {
    default
  }
}

///|
fn json_bool(json : Json, key : String, default : Bool) -> Bool {
  if json is Object(obj) {
    match obj.get(key) {
      Some(True) => true
      Some(False) => false
      _ => default
    }
  } else {
    default
  }
}

///|
fn json_string(json : Json, key : String, default : String) -> String {
  if json is Object(obj) {
    match obj.get(key) {
      Some(String(s)) => s
      _ => default
    }
  } else {
    default
  }
}

///|
fn make_state(
  count : Double,
  opacity : Double,
  mode : String,
  enabled : Bool,
) -> String {
  Json::object({
    "count": Json::number(count),
    "opacity": Json::number(opacity),
    "mode": Json::string(mode),
    "enabled": Json::boolean(enabled),
  }).stringify()
}

///|
fn read_state(state_json : String) -> (Double, Double, String, Bool) {
  let json = parse_json_object(state_json)
  (
    json_number(json, "count", 0.0),
    json_number(json, "opacity", 0.65),
    json_string(json, "mode", "Object"),
    json_bool(json, "enabled", true),
  )
}

///|
pub fn initial_state_json() -> String {
  make_state(0.0, 0.65, "Object", true)
}

///|
pub fn reduce_state_json(
  state_json : String,
  action : String,
  number_value : Double,
  string_value : String,
) -> String {
  let (count, opacity, mode, enabled) = read_state(state_json)
  match action {
    "increment" => make_state(count + 1.0, opacity, mode, enabled)
    "decrement" => make_state(count - 1.0, opacity, mode, enabled)
    "set-opacity" => make_state(count, number_value, mode, enabled)
    "set-enabled" => make_state(count, opacity, mode, !enabled)
    "set-mode" => make_state(count, opacity, string_value, enabled)
    _ => make_state(count, opacity, mode, enabled)
  }
}

///|
fn app_tree(
  count : Double,
  opacity : Double,
  mode : String,
  enabled : Bool,
) -> UiNode {
  let mode_items = ["Object", "Edit", "Sculpt"]
  let mode_index = match mode {
    "Edit" => 1.0
    "Sculpt" => 2.0
    _ => 0.0
  }
  let enabled_text = if enabled { "Enabled" } else { "Disabled" }
  column([
    label("BUI-first semantic UI → DOM"),
    panel("Render", [
      number_slider("opacity", "Opacity", 0.0, 1.0, 0.01, opacity, look=Blender),
      dropdown("mode", mode_items, mode_index, look=Browser),
      checkbox("enabled", enabled_text, enabled, look=Browser),
      row([
        button("decrement", "−1"),
        label("Count: " + count.to_string()),
        button("increment", "+1"),
      ]),
      progress_bar(opacity, look=Browser),
    ]),
    panel("Platform escape hatch", [
      custom("node-editor", "Node editor: native BUI or lazy canvas island"),
      label("Mode: " + mode),
    ]),
  ])
}

///|
pub fn app_tree_json(state_json : String) -> UiNode {
  let (count, opacity, mode, enabled) = read_state(state_json)
  app_tree(count, opacity, mode, enabled)
}

///|
pub fn view_json(state_json : String) -> String {
  app_tree_json(state_json).to_json_string()
}
