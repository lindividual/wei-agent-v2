///|
/// The TEA runtime. Owns the model, the reconciler, and the pending
/// op queue. Platform backends drain ops after each render pass and
/// feed events back through `dispatch_event`.
///
/// Everything here is pure MoonBit: no platform API is ever touched,
/// so the same runtime runs in the browser (js target), on desktop
/// and mobile (native target), and in headless tests.
pub(all) struct Runtime[Model, Msg] {
  mut model : Model
  update : (Msg, Model) -> Model
  view : (Model) -> Array[Node[Msg]]
  reconciler : Reconciler[Msg]
  mut pending : Array[Op]
  mount : Int32
}

///|
pub fn[Model, Msg] Runtime::new(
  model : Model,
  update : (Msg, Model) -> Model,
  view : (Model) -> Array[Node[Msg]],
  mount~ : Int32 = 0,
) -> Runtime[Model, Msg] {
  { model, update, view, reconciler: Reconciler::new(), pending: [], mount, }
}

///|
fn[Model, Msg] Runtime::render(self : Runtime[Model, Msg]) -> Unit {
  let nodes = (self.view)(self.model)
  self.reconciler.render(nodes, self.mount, self.pending)
}

///|
/// Render the initial frame. Returns the ops a backend needs to
/// build the first tree.
pub fn[Model, Msg] Runtime::start(self : Runtime[Model, Msg]) -> Array[Op] {
  self.render()
  self.drain()
}

///|
/// Dispatch a typed message. This is the only way the model changes.
pub fn[Model, Msg] Runtime::dispatch(
  self : Runtime[Model, Msg],
  msg : Msg,
) -> Unit {
  self.model = (self.update)(msg, self.model)
  self.render()
}

///|
/// The event round trip: backends report `(handler_id, payload)` and
/// the runtime resolves the typed handler and dispatches the message.
/// Returns false when the handler id is unknown (stale event).
pub fn[Model, Msg] Runtime::dispatch_event(
  self : Runtime[Model, Msg],
  handler_id : Int32,
  payload : String,
) -> Bool {
  match self.reconciler.handler(handler_id) {
    Some(Handler::Simple(msg)) => {
      self.dispatch(msg)
      true
    }
    Some(Handler::Text(f)) => {
      self.dispatch(f(payload))
      true
    }
    None => false
  }
}

///|
/// Drain the ops accumulated since the last drain. Backends call this
/// after dispatching events or starting the runtime.
pub fn[Model, Msg] Runtime::drain(self : Runtime[Model, Msg]) -> Array[Op] {
  let ops = self.pending
  self.pending = []
  ops
}

///|
pub fn[Model, Msg] Runtime::get_model(self : Runtime[Model, Msg]) -> Model {
  self.model
}
