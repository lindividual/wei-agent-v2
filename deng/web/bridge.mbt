///|
/// JSON serialization for the op protocol. This is the wire format
/// between the MoonBit runtime (compiled to js) and the hand-written
/// DOM interpreter — the visual debugger for framework development.
/// The production web backend will skip JSON and mutate the DOM
/// through FFI directly; the debugger favors inspectability.
fn size_json(s : @core.Size) -> Json {
  match s {
    Auto => { "type": "auto" }
    Px(n) => { "type": "px", "value": n }
    Fill => { "type": "fill" }
  }
}

///|
fn prop_json(p : @core.Prop) -> Json {
  match p {
    Width(s) => { "type": "width", "size": size_json(s) }
    Height(s) => { "type": "height", "size": size_json(s) }
    Gap(n) => { "type": "gap", "value": n }
    Padding(n) => { "type": "padding", "value": n }
    FontSize(n) => { "type": "font-size", "value": n }
    Bold(b) => { "type": "bold", "value": b }
    Color(c) => { "type": "color", "value": c.reinterpret_as_int() }
    Background(c) => { "type": "background", "value": c.reinterpret_as_int() }
    Placeholder(s) => { "type": "placeholder", "value": s }
    Value(s) => { "type": "value", "value": s }
    CornerRadius(n) => { "type": "corner-radius", "value": n }
    Focused(b) => { "type": "focused", "value": b }
    AnchorBottom(b) => { "type": "anchor-bottom", "value": b }
  }
}

///|
fn kind_name(k : @core.Kind) -> String {
  match k {
    Column => "column"
    Overlay => "overlay"
    Row => "row"
    Scroll => "scroll"
    Text => "text"
    Button => "button"
    TextInput => "text-input"
    Image => "image"
    Spacer => "spacer"
    Custom(name) => "custom:" + name
  }
}

///|
fn event_name(e : @core.Event) -> String {
  match e {
    Click => "click"
    Input => "input"
    Submit => "submit"
  }
}

///|
fn on_json(on : Array[(@core.Event, Int32)]) -> Json {
  Json::array(
    on.map(pair => {
      Json::array([
        Json::string(event_name(pair.0)),
        Json::number(pair.1.to_double()),
      ])
    }),
  )
}

///|
fn props_json(props : Array[@core.Prop]) -> Json {
  Json::array(props.map(prop_json))
}

///|
fn op_json(op : @core.Op) -> Json {
  match op {
    Create(id~, parent~, index~, kind~, key~, props~, text~, on~) =>
      {
        "op": "create",
        "id": id,
        "parent": parent,
        "index": index,
        "kind": kind_name(kind),
        "key": key,
        "props": props_json(props),
        "text": text,
        "on": on_json(on),
      }
    Update(id~, props~, text~, on~) =>
      {
        "op": "update",
        "id": id,
        "props": props_json(props),
        "text": text,
        "on": on_json(on),
      }
    Remove(id~) => { "op": "remove", "id": id }
  }
}

///|
fn ops_json(ops : Array[@core.Op]) -> String {
  Json::object({ "ops": Json::array(ops.map(op_json)) }).stringify()
}

///|
let chat_runtime : @core.Runtime[@demo.ChatModel, @demo.ChatMsg] = @core.Runtime::new(
  @demo.ChatModel::new(),
  @demo.chat_update,
  @demo.chat_view,
)

///|
#export_name("start")
pub fn start() -> String {
  ops_json(chat_runtime.start())
}

///|
#export_name("dispatch_event")
pub fn dispatch_event(handler_id : Int32, payload : String) -> String {
  ignore(chat_runtime.dispatch_event(handler_id, payload))
  ops_json(chat_runtime.drain())
}
