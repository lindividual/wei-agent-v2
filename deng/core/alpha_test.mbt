///|
/// Regression: when colors became ARGB, several framework literals kept
/// their 0xRRGGBB shape — alpha zero, invisible. The invariant is simple:
/// nothing the framework emits may be fully transparent.

///|
fn alpha_test_measure(
  text : String,
  size : Double,
  _b : Bool,
  _w : Double,
) -> (Double, Double) {
  (text.length().to_double() * size * 0.5, size * 1.4)
}

///|
priv enum AlphaMsg {
  Go
}

///|
test "no emitted command carries a zero-alpha color" {
  let view = fn(_m : Int32) -> Array[@core.Node[AlphaMsg]] {
    [
      @core.column([
        @core.text("plain text, default color"),
        @core.button("发送", AlphaMsg::Go),
      ]),
    ]
  }
  let app = @core.CanvasApp::new(0, fn(_m, x) { x }, view)
  let frame = app.render(400.0, alpha_test_measure, height=600.0)
  let mut checked = 0
  for cmd in frame.commands {
    match cmd {
      @core.DrawCmd::Rect(color~, ..) | @core.DrawCmd::TextCmd(color~, ..) => {
        checked = checked + 1
        let alpha = (color >> 24) & 0xffU
        assert_false(alpha == 0U)
      }
      _ => ()
    }
  }
  assert_true(checked >= 3) // button chrome + button label + text
}
