///|
/// The ShellApp implementation: how generic shell events become
/// application intentions. Deliberately thin — every decision here is
/// a mapping, not a policy. Policy lives in the state machine.
pub(all) struct WeiShellApp {
  app : WeiApp
}

///|
pub fn WeiShellApp::new(app : WeiApp) -> WeiShellApp {
  { app, }
}

///|
pub impl @shell.ShellApp for WeiShellApp with fn tap(self, x, y) {
  match self.app.canvas.tap_hit(x, y) {
    Some(msg) => {
      self.app.dispatch(msg)
      @shell.invalidate()
    }
    None => ()
  }
}

///|
pub impl @shell.ShellApp for WeiShellApp with fn wheel(self, x, y, delta_y) {
  if self.app.canvas.wheel(x, y, delta_y) {
    @shell.invalidate()
  }
}

///|

///|
fn active_input_key(app : WeiApp) -> String {
  // Model intent wins over the last pulled frame: key events can arrive in
  // the same event-loop batch as the click that opened search/rename.
  let model = app.get_model()
  if model.search_active {
    return "global-search"
  }
  if model.renaming_topic {
    return "rename-topic"
  }
  match app.canvas.frame.input {
    Some(input) => input.key
    None => ""
  }
}

///|
pub impl @shell.ShellApp for WeiShellApp with fn input(self, text) {
  match active_input_key(self.app) {
    "global-search" => self.app.dispatch(Msg::EditSearch(text))
    "rename-topic" => self.app.dispatch(Msg::EditTopicTitle(text))
    _ => self.app.dispatch(Msg::EditDraft(text))
  }
  @shell.invalidate()
}

///|
pub impl @shell.ShellApp for WeiShellApp with fn submit(self) {
  match active_input_key(self.app) {
    "global-search" => self.app.dispatch(Msg::ActivateSearch)
    "rename-topic" => self.app.dispatch(Msg::SubmitTopicRename)
    _ => self.app.dispatch(Msg::SubmitComposer)
  }
  @shell.invalidate()
}

///|
pub impl @shell.ShellApp for WeiShellApp with fn key(self, name) {
  match name {
    "escape" => {
      self.app.dispatch(Msg::CloseDock)
      @shell.invalidate()
    }
    "enter" => {
      self.app.dispatch(Msg::SubmitComposer)
      @shell.invalidate()
    }
    "cmd+k" => {
      self.app.dispatch(Msg::ActivateSearch)
      @shell.invalidate()
    }
    _ => ()
  }
}

///|
pub impl @shell.ShellApp for WeiShellApp with fn input_focused(self) {
  match active_input_key(self.app) {
    "global-search" | "rename-topic" => ()
    _ => self.app.dispatch(Msg::ActivateDock)
  }
  @shell.invalidate()
}

///|
pub impl @shell.ShellApp for WeiShellApp with fn render(
  self,
  width,
  height,
  measure,
) {
  match self.app.get_model().focus_item_id {
    Some(id) => {
      // First pass lays out the newly opened chat drawer; only then can the
      // canvas know where the keyed bubble is. The second pass is the frame
      // actually returned to the shell.
      ignore(self.app.canvas.render(width, measure, height~))
      ignore(self.app.canvas.scroll_to_key("chat", id))
      self.app.canvas.dispatch(Msg::FocusItemHandled)
    }
    None => ()
  }
  self.app.canvas.render(width, measure, height~)
}
