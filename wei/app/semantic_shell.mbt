///|
/// Semantic shell bridge: the native-backend counterpart to the
/// canvas/display-list path.
///
/// The canvas remains the effect-aware owner of the application model.
/// This bridge reconciles the same pure `view(model)` tree into the
/// framework's op protocol so a native backend can mirror it as real
/// widgets. Backend events are resolved to messages here and then routed
/// through `WeiApp.dispatch`; they never mutate the TEA model directly.
/// The same pure tree is also the agent/automation surface.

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
  @shell.register_ui_tree_provider(fn() { semantic_automation_tree_json() })
  @shell.register_ui_action_handler(fn(test_id, event, payload) {
    semantic_action(test_id, event, payload)
  })
  @shell.register_settle_provider(fn() { !app.get_model().sending })
  // Registration can happen after the shell's first event-loop turn consumed
  // the initial global dirty bit. A newly registered semantic tree has never
  // been mirrored by the backend, so it is always dirty at this point.
  @shell.invalidate()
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
  @core.ops_document_json(ops, self.seq)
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
/// Versioned, agent-facing semantic tree. Unlike the canvas frame query,
/// this is independent of pixels, layout and backend rasterization.
pub fn SemanticShell::automation_tree_json(self : SemanticShell) -> String {
  @core.automation_tree_json(view(self.app.get_model()))
}

///|
pub fn semantic_automation_tree_json() -> String {
  match semantic_current.val {
    Some(shell) => shell.automation_tree_json()
    None => "{\"version\":1,\"backend\":\"semantic\",\"tree\":[]}"
  }
}

///|
fn event_from_name(name : String) -> @core.Event? {
  match name {
    "click" => Some(@core.Event::Click)
    "input" => Some(@core.Event::Input)
    "submit" => Some(@core.Event::Submit)
    _ => None
  }
}

///|
/// Resolve and perform one semantic action against the current pure tree.
/// Agents address stable intent (`test_id` + event), never coordinates.
pub fn SemanticShell::action(
  self : SemanticShell,
  test_id : String,
  event_name : String,
  payload : String,
) -> Bool {
  let event = match event_from_name(event_name) {
    Some(event) => event
    None => return false
  }
  let nodes = view(self.app.get_model())
  let handler = @core.handler_for_test_id(nodes, test_id, event)
  let msg = match handler {
    Some(@core.Handler::Simple(msg)) => Some(msg)
    Some(@core.Handler::Text(f)) => Some(f(payload))
    None => None
  }
  match msg {
    Some(m) => {
      self.app.dispatch(m)
      @shell.invalidate()
      true
    }
    None => false
  }
}

///|
pub fn semantic_action(
  test_id : String,
  event_name : String,
  payload : String,
) -> Bool {
  match semantic_current.val {
    Some(shell) => shell.action(test_id, event_name, payload)
    None => false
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
/// Semantic-backend key routing. Canvas hit testing owns pointer input,
/// but semantic shells deliver high-level keys directly to application
/// messages rather than to canvas-only overlay state.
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
