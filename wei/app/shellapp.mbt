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
  if self.app.canvas.tap(x, y) {
    @shell.invalidate()
  }
}

///|
pub impl @shell.ShellApp for WeiShellApp with fn wheel(self, x, y, delta_y) {
  if self.app.canvas.wheel(x, y, delta_y) {
    @shell.invalidate()
  }
}

///|
pub impl @shell.ShellApp for WeiShellApp with fn input(self, text) {
  self.app.dispatch(Msg::EditDraft(text))
  @shell.invalidate()
}

///|
pub impl @shell.ShellApp for WeiShellApp with fn submit(self) {
  self.app.dispatch(Msg::SubmitComposer)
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
  self.app.dispatch(Msg::ActivateDock)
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
