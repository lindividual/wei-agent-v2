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
extern "C" fn shell_perf_json() -> String = "wei_shell_perf_json"

///|
async fn handle_debug_conn(conn : @socket.Tcp) -> Unit {
  for ;; {
    let line = match conn.read_until("\n") {
      Some(l) => l
      None => return
    }
    let response = dispatch_debug(line)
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
    _ => "{\"ok\":false,\"error\":\"unknown cmd\"}"
  }
}

///|
/// Serve the debug protocol until the process exits. Spawned by the
/// host app only when explicitly enabled; never on by default.
pub async fn serve_debug(port : Int32) -> Unit {
  let addr = @socket.Addr::parse("127.0.0.1:\{port}")
  let server = @socket.TcpServer::TcpServer(addr, reuse_addr=true)
  server.run_forever((conn, _addr) => handle_debug_conn(conn))
}

///|
/// Apps register a state introspection hook: the TEA model is a plain
/// value, so dumping it is the framework's cheapest truthful answer
/// to "what does the app think is happening right now".
let state_provider : Ref[(() -> String)?] = { val: None, }

///|
pub fn register_state_provider(f : () -> String) -> Unit {
  state_provider.val = Some(f)
}
