///|
/// macOS bridge: FFI boundary between the shell and the framework.
///
/// Import direction: measure_text is implemented shell-side (CoreText).
/// Returns two fixed-point values packed in one Int64:
/// width×64 in the high bits, height×64 in the low bits.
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
/// JSON frame protocol. Debuggable by construction — the shell and the
/// framework can be inspected independently, and the format is the
/// documentation of what the shell must implement.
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
fn frame_json(frame : @core.Frame) -> String {
  let input_json : Json = match frame.input {
    Some(o) =>
      {
        "x": o.x,
        "y": o.y,
        "w": o.w,
        "h": o.h,
        "value": o.value,
        "placeholder": o.placeholder,
      }
    None => Json::null()
  }
  Json::object({
    "commands": Json::array(frame.commands.map(cmd_json)),
    "input": input_json,
  }).stringify()
}

///|
let app : @core.CanvasApp[@demo.ChatModel, @demo.ChatMsg] = @core.CanvasApp::new(
  @demo.ChatModel::new(),
  @demo.chat_update,
  @demo.chat_view,
)

///|
fn current_frame(width : Double, height : Double) -> String {
  frame_json(app.render(width, measure, height~))
}

///|
/// Shell lifecycle: initialize and return the first frame.
#export_name("deng_frame")
pub fn deng_frame(width : Double, height : Double) -> String {
  current_frame(width, height)
}

///|
/// Pointer event: hit test, dispatch, return the fresh frame.
#export_name("deng_tap")
pub fn deng_tap(
  x : Double,
  y : Double,
  width : Double,
  height : Double,
) -> String {
  ignore(app.tap(x, y))
  current_frame(width, height)
}

///|
/// Overlay input text changed.
#export_name("deng_input")
pub fn deng_input(text : String, width : Double, height : Double) -> String {
  app.dispatch(@demo.ChatMsg::EditDraft(text))
  current_frame(width, height)
}

///|
/// Overlay submit (Enter key).
#export_name("deng_submit")
pub fn deng_submit(width : Double, height : Double) -> String {
  app.dispatch(@demo.ChatMsg::Send)
  current_frame(width, height)
}
