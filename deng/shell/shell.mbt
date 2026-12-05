///|
/// The generic macOS shell bridge: framework-owned mechanism, app-owned policy.
///
/// The demo-era bridge hardwired one concrete app into the FFI exports.
/// That does not scale — exported symbols are process-global, but which
/// app they serve is a registration decision. This package owns:
///   - the FFI boundary (measure, frame protocol, exported entry points)
///   - dirty tracking (when the shell needs to pull a fresh frame)
/// The app owns: everything semantic — what a tap means, what a key does.
///
/// One app per process is not a limitation but a fact of the platform:
/// a desktop binary hosts one UI. The registry exists exactly once.

///|
/// Implemented by the concrete application. Every method mutates state
/// and nothing more — frame production is pull-based, so the shell's
/// event loop stays trivially correct no matter which entry mutated
/// the model (including async callbacks with no shell-visible entry).
pub(open) trait ShellApp {
  fn tap(Self, Double, Double) -> Unit
  fn wheel(Self, Double, Double, Double) -> Unit
  fn input(Self, String) -> Unit
  fn submit(Self) -> Unit
  /// Semantic key events: "enter", "shift+enter", "cmd+enter", "cmd+k", "escape".
  /// The shell decides what is intercepted; the app decides what it means.
  fn key(Self, String) -> Unit
  /// The native input overlay became first responder. Apps use this
  /// to activate composer-centered interactions (AskDock expansion).
  fn input_focused(Self) -> Unit
  /// Produce the frame. Measure is injected per-call because it is an
  /// FFI import of this package — apps must not need to know it exists.
  fn render(
    Self,
    Double,
    Double,
    (String, Double, Bool, Double) -> (Double, Double),
  ) -> @core.Frame
}

///|
let current : Ref[&ShellApp?] = { val: None, }

///|
let dirty : Ref[Bool] = { val: true, }

///|
/// Registration happens once at startup, before the shell loop runs.
pub fn register(app : &ShellApp) -> Unit {
  current.val = Some(app)
}

///|
/// Mark the frame stale. Public because async event sources (streaming
/// replies, timers) mutate the model without any shell-visible entry —
/// the shell's only correct design is pulling when dirty.
pub fn invalidate() -> Unit {
  let was_dirty = dirty.val
  dirty.val = true
  note_invalidate(was_dirty)
}

///|
// The shell measures text through CoreText. Fixed-point packing:
// width×64 in the high 32 bits, height×64 in the low 32 bits.
#borrow(text)
extern "C" fn measure_raw(
  text : String,
  size : Double,
  bold : Int32,
  max_w : Double,
) -> Int64 = "deng_measure_text"

///|
fn measure(
  text : String,
  size : Double,
  bold : Bool,
  max_w : Double,
) -> (Double, Double) {
  let b = if bold { 1 } else { 0 }
  let packed = measure_raw(text, size, b, max_w)
  let w64 = (packed >> 32).to_int()
  let h64 = (packed & 0xffffffffL).to_int()
  (w64.to_double() / 64.0, h64.to_double() / 64.0)
}

///|
fn cmd_json(cmd : @core.DrawCmd) -> Json {
  match cmd {
    Rect(x~, y~, w~, h~, color~, radius~) =>
      {
        "cmd": "rect",
        "x": x,
        "y": y,
        "w": w,
        "h": h,
        "color": color.reinterpret_as_int(),
        "radius": radius,
      }
    TextCmd(x~, y~, text~, size~, bold~, color~, max_w~) =>
      {
        "cmd": "text",
        "x": x,
        "y": y,
        "text": text,
        "size": size,
        "bold": bold,
        "color": color.reinterpret_as_int(),
        "maxW": max_w,
      }
    ClipPush(x~, y~, w~, h~) =>
      { "cmd": "clipPush", "x": x, "y": y, "w": w, "h": h }
    ClipPop => { "cmd": "clipPop" }
  }
}

///|
fn frame_json(frame : @core.Frame, seq~ : Int64) -> String {
  let input_json : Json = match frame.input {
    Some(o) =>
      {
        "key": o.key,
        "x": o.x,
        "y": o.y,
        "w": o.w,
        "h": o.h,
        "value": o.value,
        "placeholder": o.placeholder,
        "focused": o.focused,
      }
    None => Json::null()
  }
  let motion_json = fn(m : @core.ScrollMotion) -> Json {
    { "key": m.key, "x": m.x, "y": m.y, "w": m.w, "h": m.h, "dy": m.dy }
  }
  Json::object({
    "seq": seq.to_double(),
    "commands": Json::array(frame.commands.map(cmd_json)),
    "input": input_json,
    "motions": Json::array(frame.motions.map(motion_json)),
  }).stringify()
}

///|
fn with_app(name : String, f : (&ShellApp) -> Unit) -> Unit {
  note_shell_enter(name)
  match current.val {
    Some(app) => {
      f(app)
      // Every shell-visible event is a potential mutation. Route through
      // invalidate rather than assigning the flag directly so the probe
      // sees the same dirty-transition contract as async invalidations.
      invalidate()
    }
    None => ()
  }
  note_shell_exit(name)
}

///|
/// The shell knows the window size; the debug bridge does not. Cache
/// the most recent frame size so frame queries render what the window
/// actually shows.
let last_size : Ref[(Double, Double)] = { val: (520.0, 680.0), }

///|
pub fn handle_frame(width : Double, height : Double) -> String {
  match current.val {
    Some(app) => {
      let seq = note_frame_pull_begin()
      dirty.val = false
      last_size.val = (width, height)
      let json = frame_json(app.render(width, height, measure), seq~)
      note_frame_pull_end(seq)
      json
    }
    None => "{\"seq\":0,\"commands\":[],\"input\":null}"
  }
}

///|
/// Render at the cached size WITHOUT clearing the dirty flag: a debug
/// frame query is observation, not consumption — the shell must still
/// repaint real changes on its own schedule.
pub fn render_frame_cached() -> String {
  let (w, h) = last_size.val
  match current.val {
    Some(app) => frame_json(app.render(w, h, measure), seq=0L)
    None => "{\"seq\":0,\"commands\":[],\"input\":null}"
  }
}

///|
/// Whether the model changed since the last frame pull. The shell
/// checks this after every event-loop wake — cheap, and correct for
/// updates that arrive with no shell-visible cause (async streaming).
pub fn is_dirty() -> Int32 {
  if dirty.val {
    1
  } else {
    0
  }
}

///|
/// Consume the dirty bit for a non-display-list backend. Canvas backends
/// consume it inside `handle_frame`; semantic backends pull ops instead.
pub fn consume_dirty() -> Unit {
  dirty.val = false
}

///|
pub fn handle_tap(x : Double, y : Double) -> Unit {
  with_app("tap", fn(app) { app.tap(x, y) })
}

///|
pub fn handle_wheel(x : Double, y : Double, delta_y : Double) -> Unit {
  with_app("wheel", fn(app) { app.wheel(x, y, delta_y) })
}

///|
pub fn handle_input(text : String) -> Unit {
  with_app("input", fn(app) { app.input(text) })
}

///|
pub fn handle_submit() -> Unit {
  with_app("submit", fn(app) { app.submit() })
}

///|
pub fn handle_key(name : String) -> Unit {
  with_app("key", fn(app) { app.key(name) })
}

///|
pub fn handle_input_focused() -> Unit {
  with_app("input_focused", fn(app) { app.input_focused() })
}
