///|
priv enum RowProbeMsg {
  Go
}

///|
fn probe_measure(
  text : String,
  size : Double,
  _b : Bool,
  _w : Double,
) -> (Double, Double) {
  (text.length().to_double() * size * 0.5, size * 1.4)
}

///|
test "row: fill input leaves room for the auto-sized button" {
  let view = fn(_m : Int32) -> Array[@core.Node[RowProbeMsg]] {
    [
      @core.row(
        [
          @core.text_input("", fn(_t) { RowProbeMsg::Go }, key="in", props=[
            @core.Prop::Width(@core.Size::Fill),
          ]),
          @core.button("发送", RowProbeMsg::Go),
        ],
        props=[@core.Prop::Width(@core.Size::Fill), @core.Prop::Gap(8.0)],
      ),
    ]
  }
  let app = @core.CanvasApp::new(0, fn(_m, x) { x }, view)
  let frame = app.render(400.0, probe_measure, height=600.0)
  // the input overlay must NOT span the full width
  guard frame.input is Some(overlay) else { fail("no overlay") }
  assert_true(overlay.w < 400.0 - 30.0)
  // the button chrome rect must exist at the right edge with width > 0
  let mut found_button = false
  for cmd in frame.commands {
    if cmd is @core.DrawCmd::Rect(x~, w~, ..) && x > 200.0 && w > 20.0 {
      found_button = true
    }
  }
  assert_true(found_button)
}

///|
test "render: focused text input wins overlay selection over later composer" {
  let view = fn(_m : Int32) -> Array[@core.Node[RowProbeMsg]] {
    [
      @core.column(
        [
          @core.text_input("", fn(_t) { RowProbeMsg::Go }, key="search", props=[
            @core.Prop::Focused(true),
          ]),
          @core.text_input("", fn(_t) { RowProbeMsg::Go }, key="composer"),
        ],
        props=[@core.Prop::Width(@core.Size::Fill)],
      ),
    ]
  }
  let app = @core.CanvasApp::new(0, fn(_m, x) { x }, view)
  let frame = app.render(400.0, probe_measure, height=600.0)
  guard frame.input is Some(overlay) else { fail("no overlay") }
  assert_eq(overlay.key, "search")
}
