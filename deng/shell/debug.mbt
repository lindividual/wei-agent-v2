///|
/// The debug bridge: agent-native introspection and control.
///
/// A desktop UI framework that agents cannot drive themselves is a
/// framework agents cannot iterate on. This server mirrors the FFI
/// surface over a loopback socket: the same dispatch functions the
/// shell's real events use, plus frame queries that return structured
/// visual state (every rect/text with coordinates — far more useful
/// to an agent than a screenshot).
///
/// Security: loopback only, and only started when the host process
/// explicitly asks (wei reads WEI_DEBUG_PORT). Anyone who can reach
/// the socket can drive the app — it is a development instrument,
/// not a production feature.

///|
/// Newline-delimited JSON in both directions. Every request is one
/// line; every response is one line. Commands:
///   {"cmd":"input","text":"…"}   {"cmd":"submit"}
///   {"cmd":"key","key":"escape"} {"cmd":"tap","x":1,"y":2}
///   {"cmd":"wheel","x":1,"y":2,"dy":-10}
///   {"cmd":"input_focused"}      {"cmd":"frame"}    {"cmd":"ping"}
///   {"cmd":"frame_pull","width":520,"height":680}
///   {"cmd":"dirty"}              {"cmd":"draw_ack","seq":1}
///   {"cmd":"paint"}              {"cmd":"paint_reset"}
///   {"cmd":"perf"}
///   {"cmd":"ui_tree"}
///   {"cmd":"ui_tap","test_id":"…"}
///   {"cmd":"ui_input","test_id":"…","text":"…"}
///   {"cmd":"ui_submit","test_id":"…"}
///   {"cmd":"settle"}             {"cmd":"wait_settle"}
///   {"cmd":"wait_for","test_id":"…","text":"…"}
///   {"cmd":"platform"}           shell diagnostics (safe area, keyboard, lifecycle)
extern "C" fn shell_perf_json() -> String = "wei_shell_perf_json"

///|
extern "C" fn debug_port_actual(port : Int32) -> Unit = "deng_debug_port_actual"

///|
async fn handle_debug_conn(conn : @socket.Tcp) -> Unit {
  for ;; {
    let line = match conn.read_until("\n") {
      Some(l) => l
      None => return
    }
    let response = if is_wait_request(line, "wait_settle") {
      wait_settle_response()
    } else if is_wait_request(line, "wait_for") {
      wait_for_response(line)
    } else {
      dispatch_debug(line)
    }
    conn.write(response + "\n")
  }
}

///|
fn json_num(obj : Map[String, Json], key : String) -> Double? {
  match obj.get(key) {
    Some(Number(n, ..)) => Some(n)
    _ => None
  }
}

///|
fn json_string(obj : Map[String, Json], key : String) -> String? {
  match obj.get(key) {
    Some(String(s)) => Some(s)
    _ => None
  }
}

///|
fn is_wait_request(line : String, expected : String) -> Bool {
  let json = @json.parse(line) catch { _ => return false }
  match json {
    Object(obj) =>
      match obj.get("cmd") {
        Some(String(cmd)) => cmd == expected
        _ => false
      }
    _ => false
  }
}

///|
fn json_string_field(obj : Map[String, Json], key : String) -> String {
  match obj.get(key) {
    Some(String(value)) => value
    _ => ""
  }
}

///|
fn wait_node_matches(
  obj : Map[String, Json],
  test_id : String,
  text : String,
  state : String,
  focused_filter : Int32,
) -> Bool {
  if json_string_field(obj, "test_id") != test_id {
    return false
  }
  if text != "" && !json_string_field(obj, "text").contains(text) {
    return false
  }
  if state != "" && json_string_field(obj, "state") != state {
    return false
  }
  if focused_filter >= 0 {
    let focused = match obj.get("focused") {
      Some(True) => true
      _ => false
    }
    if focused != (focused_filter == 1) {
      return false
    }
  }
  true
}

///|
fn find_wait_node(
  json : Json,
  test_id : String,
  text : String,
  state : String,
  focused_filter : Int32,
) -> Json? {
  if json is Object(obj) {
    if wait_node_matches(obj, test_id, text, state, focused_filter) {
      return Some(json)
    }
    match obj.get("children") {
      Some(Array(children)) =>
        for child in children {
          match find_wait_node(child, test_id, text, state, focused_filter) {
            Some(found) => return Some(found)
            None => ()
          }
        }
      _ => ()
    }
  } else if json is Array(items) {
    for item in items {
      match find_wait_node(item, test_id, text, state, focused_filter) {
        Some(found) => return Some(found)
        None => ()
      }
    }
  }
  None
}

///|
fn current_wait_node(
  test_id : String,
  text : String,
  state : String,
  focused_filter : Int32,
) -> Json? {
  match ui_tree_provider.val {
    Some(f) => {
      let tree = @json.parse(f()) catch { _ => return None }
      if tree is Object(obj) {
        match obj.get("tree") {
          Some(Array(roots)) => {
            for root in roots {
              match find_wait_node(root, test_id, text, state, focused_filter) {
                Some(found) => return Some(found)
                None => ()
              }
            }
            None
          }
          _ => None
        }
      } else {
        None
      }
    }
    None => None
  }
}

///|
/// Wait for a semantic node condition. `text` is a substring filter because
/// agents usually care about visible content, while `state` and `focused` are
/// exact semantic facts. Timing is bounded by the caller-supplied timeout.
async fn wait_for_response(line : String) -> String {
  let request = @json.parse(line) catch {
    _ => return "{\"ok\":false,\"error\":\"invalid json\"}"
  }
  guard request is Object(obj) else {
    return "{\"ok\":false,\"error\":\"invalid json\"}"
  }
  let test_id = json_string_field(obj, "test_id")
  if test_id == "" {
    return "{\"ok\":false,\"error\":\"missing test_id\"}"
  }
  let text = json_string_field(obj, "text")
  let state = json_string_field(obj, "state")
  let focused_filter = match obj.get("focused") {
    Some(True) => 1
    Some(False) => 0
    _ => -1
  }
  let timeout_ms = match obj.get("timeout_ms") {
    Some(Number(value, ..)) => value.to_int()
    _ => 5000
  }
  let bounded_timeout = if timeout_ms < 0 {
    0
  } else if timeout_ms > 30000 {
    30000
  } else {
    timeout_ms
  }
  let mut waited = 0
  for ;; {
    match current_wait_node(test_id, text, state, focused_filter) {
      Some(node) =>
        return "{\"ok\":true,\"matched\":true,\"node\":" +
          node.stringify() +
          "}"
      None => ()
    }
    if waited >= bounded_timeout {
      return "{\"ok\":true,\"matched\":false}"
    }
    @async.sleep(20)
    waited = waited + 20
  }
  "{\"ok\":true,\"matched\":false}"
}

///|
fn settle_ready() -> Bool {
  if is_dirty() != 0 {
    return false
  }
  match settle_provider.val {
    Some(f) => f()
    None => true
  }
}

///|
fn settle_json(settled : Bool) -> String {
  "{\"ok\":true,\"settled\":" +
  settled.to_string() +
  ",\"dirty\":" +
  (is_dirty() != 0).to_string() +
  "}"
}

///|
async fn wait_settle_response() -> String {
  let mut waited = 0
  while waited < 5000 {
    if settle_ready() {
      return settle_json(true)
    }
    @async.sleep(20)
    waited = waited + 20
  }
  settle_json(false)
}

///|
fn ui_action_response(
  obj : Map[String, Json],
  event : String,
  payload~ : String = "",
) -> String {
  match (json_string(obj, "test_id"), ui_action_handler.val) {
    (Some(test_id), Some(action)) =>
      if action(test_id, event, payload) {
        "{\"ok\":true}"
      } else {
        "{\"ok\":false,\"error\":\"semantic action not found\"}"
      }
    (None, _) => "{\"ok\":false,\"error\":\"missing test_id\"}"
    (_, None) => "{\"ok\":false,\"error\":\"no ui action provider\"}"
  }
}

///|
fn is_trace_recorded_command(cmd : String) -> Bool {
  match cmd {
    "input"
    | "submit"
    | "key"
    | "tap"
    | "wheel"
    | "input_focused"
    | "ui_tap"
    | "ui_input"
    | "ui_submit" => true
    _ => false
  }
}

///|
fn record_trace(json : Json, cmd : String) -> Unit {
  if trace_active.val && is_trace_recorded_command(cmd) {
    trace_events.val.push(json)
  }
}

///|
fn dispatch_debug(line : String) -> String {
  let json = @json.parse(line) catch {
    _ => return "{\"ok\":false,\"error\":\"bad json\"}"
  }
  guard json is Object(obj) else {
    return "{\"ok\":false,\"error\":\"not an object\"}"
  }
  let cmd = match obj.get("cmd") {
    Some(String(s)) => s
    _ => return "{\"ok\":false,\"error\":\"missing cmd\"}"
  }
  record_trace(json, cmd)
  match cmd {
    "ping" => "{\"ok\":true,\"pong\":1}"
    "input" =>
      match obj.get("text") {
        Some(String(text)) => {
          handle_input(text)
          "{\"ok\":true}"
        }
        _ => "{\"ok\":false,\"error\":\"missing text\"}"
      }
    "submit" => {
      handle_submit()
      "{\"ok\":true}"
    }
    "key" =>
      match obj.get("key") {
        Some(String(name)) => {
          handle_key(name)
          "{\"ok\":true}"
        }
        _ => "{\"ok\":false,\"error\":\"missing key\"}"
      }
    "tap" =>
      match (json_num(obj, "x"), json_num(obj, "y")) {
        (Some(x), Some(y)) => {
          handle_tap(x, y)
          "{\"ok\":true}"
        }
        _ => "{\"ok\":false,\"error\":\"missing x/y\"}"
      }
    "wheel" =>
      match (json_num(obj, "x"), json_num(obj, "y"), json_num(obj, "dy")) {
        (Some(x), Some(y), Some(dy)) => {
          handle_wheel(x, y, dy)
          "{\"ok\":true}"
        }
        _ => "{\"ok\":false,\"error\":\"missing x/y/dy\"}"
      }
    "input_focused" => {
      handle_input_focused()
      "{\"ok\":true}"
    }
    "state" =>
      match state_provider.val {
        Some(f) => "{\"ok\":true,\"state\":" + f() + "}"
        None => "{\"ok\":false,\"error\":\"no state provider\"}"
      }
    "platform" => "{\"ok\":true,\"platform\":" + platform_info.val + "}"
    "frame" =>
      // splice the frame in as a nested object: it is already JSON,
      // re-encoding it as a string would double-escape a large payload
      "{\"ok\":true,\"frame\":" + render_frame_cached() + "}"
    "frame_pull" =>
      match (json_num(obj, "width"), json_num(obj, "height")) {
        (Some(width), Some(height)) =>
          "{\"ok\":true,\"frame\":" + handle_frame(width, height) + "}"
        _ => "{\"ok\":false,\"error\":\"missing width/height\"}"
      }
    "dirty" => "{\"ok\":true,\"dirty\":" + is_dirty().to_string() + "}"
    "draw_ack" =>
      match json_num(obj, "seq") {
        Some(seq) => {
          draw_ack(seq.to_int64())
          "{\"ok\":true}"
        }
        None => "{\"ok\":false,\"error\":\"missing seq\"}"
      }
    "paint" => "{\"ok\":true,\"paint\":" + paint_report() + "}"
    "perf" => "{\"ok\":true,\"perf\":" + shell_perf_json() + "}"
    "paint_reset" => {
      reset_paint_probe()
      "{\"ok\":true}"
    }
    "ui_tree" =>
      match ui_tree_provider.val {
        Some(f) => "{\"ok\":true,\"ui_tree\":" + f() + "}"
        None => "{\"ok\":false,\"error\":\"no ui tree provider\"}"
      }
    "ui_tap" => ui_action_response(obj, "click")
    "ui_input" =>
      match json_string(obj, "text") {
        Some(text) => ui_action_response(obj, "input", payload=text)
        None => "{\"ok\":false,\"error\":\"missing text\"}"
      }
    "ui_submit" => ui_action_response(obj, "submit")
    "trace_start" => {
      trace_events.val = []
      trace_active.val = true
      "{\"ok\":true}"
    }
    "trace_stop" => {
      trace_active.val = false
      let events = Json::array(trace_events.val)
      "{\"ok\":true,\"events\":" + events.stringify() + "}"
    }
    "trace_replay" => {
      trace_active.val = false
      let events = trace_events.val.copy()
      for event in events {
        ignore(dispatch_debug(event.stringify()))
      }
      "{\"ok\":true,\"replayed\":" + events.length().to_string() + "}"
    }
    "settle" => settle_json(settle_ready())
    _ => "{\"ok\":false,\"error\":\"unknown cmd\"}"
  }
}

///|
/// Serve the debug protocol until the process exits. Spawned by the
/// host app only when explicitly enabled; never on by default.
pub async fn serve_debug(port : Int32) -> Unit {
  let addr = @socket.Addr::parse("127.0.0.1:\{port}")
  let server = @socket.TcpServer::TcpServer(addr, reuse_addr=true)
  debug_port_actual(server.addr.port())
  server.run_forever((conn, _addr) => handle_debug_conn(conn))
}

///|
/// Shell-supplied platform diagnostics. Unlike `state`, this is owned by the
/// native shell and therefore can report facts MoonBit cannot know directly:
/// safe area, software keyboard, scene phase and content size category.
let platform_info : Ref[String] = { val: "{}", }

///|
/// Apps register a state introspection hook: the TEA model is a plain
/// value, so dumping it is the framework's cheapest truthful answer
/// to "what does the app think is happening right now".
let state_provider : Ref[(() -> String)?] = { val: None, }

///|
/// In-memory automation trace. v1 records semantic/input intentions only;
/// timing is intentionally not part of the deterministic replay contract.
let trace_active : Ref[Bool] = { val: false, }

///|
let trace_events : Ref[Array[Json]] = { val: [], }

///|
pub fn register_state_provider(f : () -> String) -> Unit {
  state_provider.val = Some(f)
}

///|
pub fn set_platform_info(json : String) -> Unit {
  platform_info.val = json
}

///|
/// Semantic-tree introspection provider. Registered by the composition
/// layer because deng/shell must stay independent of any product app.
let ui_tree_provider : Ref[(() -> String)?] = { val: None, }

///|
/// Semantic action provider: `(test_id, event, payload) -> handled`.
let ui_action_handler : Ref[((String, String, String) -> Bool)?] = {
  val: None,
}

///|
/// Product-specific quiescence predicate. Dirty/frame state is always
/// checked by the bridge; this hook adds foreground model/effect state.
let settle_provider : Ref[(() -> Bool)?] = { val: None, }

///|
pub fn register_ui_tree_provider(f : () -> String) -> Unit {
  ui_tree_provider.val = Some(f)
}

///|
pub fn register_ui_action_handler(f : (String, String, String) -> Bool) -> Unit {
  ui_action_handler.val = Some(f)
}

///|
pub fn register_settle_provider(f : () -> Bool) -> Unit {
  settle_provider.val = Some(f)
}
