///|
/// Semantic shell bridge: an experimental native-backend counterpart to
/// the canvas/display-list path.
///
/// The canvas remains the effect-aware owner of the application model.
/// This bridge reconciles the same pure `view(model)` tree into the
/// framework's op protocol so a native backend can mirror it as real
/// widgets. Backend events are resolved to messages here and then routed
/// through `WeiApp.dispatch`; they never mutate the TEA model directly.

///|
pub(all) struct SemanticShell {
  app : WeiApp
  reconciler : @core.Reconciler[Msg]
  mut seq : Int64
}

///|
let semantic_current : Ref[SemanticShell?] = { val: None, }

///|
pub fn SemanticShell::new(app : WeiApp) -> SemanticShell {
  { app, reconciler: @core.Reconciler::new(), seq: 0L, }
}

///|
pub fn register_semantic(app : WeiApp) -> Unit {
  semantic_current.val = Some(SemanticShell::new(app))
  // Registration can happen after the shell's first event-loop turn consumed
  // the initial global dirty bit. A newly registered semantic tree has never
  // been mirrored by the backend, so it is always dirty at this point.
  @shell.invalidate()
}

///|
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
fn ops_document(ops : Array[@core.Op], seq : Int64) -> String {
  Json::object({ "seq": seq.to_double(), "ops": Json::array(ops.map(op_json)) }).stringify()
}

///|
pub fn SemanticShell::ops(self : SemanticShell) -> Array[@core.Op] {
  let ops : Array[@core.Op] = []
  self.reconciler.render(view(self.app.get_model()), 0, ops)
  ops
}

///|
pub fn SemanticShell::ops_json(self : SemanticShell) -> String {
  let ops = self.ops()
  self.seq = self.seq + 1L
  ops_document(ops, self.seq)
}

///|
/// Pull the current semantic op batch. The shell owns when this happens:
/// after dirty invalidations in the event loop, just like the canvas frame
/// pull. Re-rendering here is deliberate; handler ids must always describe
/// the tree the backend is about to see.
pub fn semantic_ops_json() -> String {
  match semantic_current.val {
    Some(shell) => shell.ops_json()
    None => "{\"seq\":0,\"ops\":[]}"
  }
}

///|
/// Resolve one backend event without committing it to the runtime. This is
/// the semantic-backend analogue of CanvasApp::tap_hit: resolution belongs
/// to the reconciler, effects belong to WeiApp.dispatch.
pub fn SemanticShell::event(
  self : SemanticShell,
  handler_id : Int32,
  payload : String,
) -> Unit {
  let msg = match self.reconciler.handler(handler_id) {
    Some(@core.Handler::Simple(msg)) => Some(msg)
    Some(@core.Handler::Text(f)) => Some(f(payload))
    None => None
  }
  match msg {
    Some(m) => {
      self.app.dispatch(m)
      @shell.invalidate()
    }
    None => ()
  }
}

///|
pub fn semantic_event(handler_id : Int32, payload : String) -> Unit {
  match semantic_current.val {
    Some(shell) => shell.event(handler_id, payload)
    None => ()
  }
}

///|
pub fn SemanticShell::key(self : SemanticShell, name : String) -> Unit {
  match name {
    "escape" => self.app.dispatch(Msg::CloseDock)
    "enter" => self.app.dispatch(Msg::SubmitComposer)
    "cmd+k" => self.app.dispatch(Msg::ActivateSearch)
    _ => ()
  }
  @shell.invalidate()
}

///|
pub fn SemanticShell::input_focused(self : SemanticShell) -> Unit {
  let model = self.app.get_model()
  if !model.search_active && !model.renaming_topic {
    self.app.dispatch(Msg::ActivateDock)
    @shell.invalidate()
  }
}

///|
pub fn semantic_key(name : String) -> Unit {
  match semantic_current.val {
    Some(shell) => shell.key(name)
    None => ()
  }
}

///|
pub fn semantic_input_focused() -> Unit {
  match semantic_current.val {
    Some(shell) => shell.input_focused()
    None => ()
  }
}
