///|
/// Linux/headless verification of the platform-independent repaint
/// contract. This does not claim pixels appeared; it proves the ordering
/// and consumption semantics every backend must preserve before pixels
/// can be honestly validated platform-side.
priv struct FakeApp {
  mut submitted : Bool
}

///|
fn fake_text(submitted : Bool) -> String {
  if submitted {
    "BURST12345"
  } else {
    "idle"
  }
}

///|
fn fake_frame(submitted : Bool) -> @core.Frame {
  {
    commands: [
      @core.DrawCmd::TextCmd(
        x=0.0,
        y=0.0,
        text=fake_text(submitted),
        size=15.0,
        bold=false,
        color=0xff000000U,
        max_w=300.0,
      ),
    ],
    input: None,
    motions: [],
  }
}

///|
impl @shell.ShellApp for FakeApp with fn tap(_self, _x, _y) {

}

///|
impl @shell.ShellApp for FakeApp with fn wheel(_self, _x, _y, _dy) {

}

///|
impl @shell.ShellApp for FakeApp with fn input(_self, _text) {

}

///|
impl @shell.ShellApp for FakeApp with fn submit(self) {
  self.submitted = true
}

///|
impl @shell.ShellApp for FakeApp with fn key(_self, _name) {

}

///|
impl @shell.ShellApp for FakeApp with fn input_focused(_self) {

}

///|
impl @shell.ShellApp for FakeApp with fn render(self, _w, _h, _measure) {
  fake_frame(self.submitted)
}

///|
fn must_pos(haystack : String, needle : String) -> Int32 raise {
  guard haystack.find(needle) is Some(i) else {
    fail("missing " + needle + " in " + haystack)
  }
  i
}

///|
test "paint probe records submit-to-frame ordering and dirty consumption" {
  @shell.reset_paint_probe()
  let app = FakeApp::{ submitted: false, }
  @shell.register(app)

  // Initial consumption establishes the clean baseline: dirty false,
  // frame sequence allocated only by real pulls.
  let initial = @shell.handle_frame(520.0, 680.0)
  assert_true(initial.contains("\"seq\":1"))
  assert_eq(@shell.is_dirty(), 0)
  // Measurement starts after the clean baseline. Resetting the probe does
  // not reset dirty state; it only resets observability counters/history.
  @shell.reset_paint_probe()

  // Submit is acknowledged synchronously; the model mutation marks dirty.
  @shell.handle_submit()
  assert_eq(@shell.is_dirty(), 1)

  // A debug frame query may observe the would-be display list, but it is
  // not consumption: dirty remains set and its frame sequence is zero.
  let observed = @shell.render_frame_cached()
  assert_true(observed.contains("BURST12345"))
  assert_true(observed.contains("\"seq\":0"))
  assert_eq(@shell.is_dirty(), 1)

  // The backend's real pull consumes dirty exactly once and produces the
  // next sequenced display list containing the submitted text.
  let pulled = @shell.handle_frame(520.0, 680.0)
  assert_true(pulled.contains("BURST12345"))
  assert_true(pulled.contains("\"seq\":1"))
  assert_eq(@shell.is_dirty(), 0)
  @shell.draw_ack(1L)

  let report = @shell.paint_report()
  let enter = must_pos(report, "shell_enter:submit")
  let dirty = must_pos(report, "\"kind\":\"dirty\"")
  let exit = must_pos(report, "shell_exit:submit")
  let pull_begin = must_pos(report, "frame_pull_begin")
  let pull_end = must_pos(report, "frame_pull_end")
  let ack = must_pos(report, "draw_ack")
  assert_true(enter < dirty)
  assert_true(dirty < exit)
  assert_true(exit < pull_begin)
  assert_true(pull_begin < pull_end)
  assert_true(pull_end < ack)

  // Repeated invalidations while already dirty are requests, not extra
  // required frames: exactly one new Dirty transition and one later pull.
  @shell.invalidate()
  @shell.invalidate()
  assert_eq(@shell.is_dirty(), 1)
  ignore(@shell.handle_frame(520.0, 680.0))
  assert_eq(@shell.is_dirty(), 0)
  let final_report = @shell.paint_report()
  assert_true(final_report.contains("\"invalidationRequests\":3"))
  assert_true(final_report.contains("\"dirtyMarks\":2"))
  assert_true(final_report.contains("\"framePulls\":2"))
  assert_true(final_report.contains("\"drawAcks\":1"))
}
