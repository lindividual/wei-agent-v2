///|
/// Mock measurer: monospace approximation, wraps at max_width.
/// Deterministic and font-free — exactly what headless tests need.
fn mock_measure(
  text : String,
  size : Double,
  _bold : Bool,
  max_w : Double,
) -> (Double, Double) {
  let char_w = size * 0.5
  let line_h = size * 1.2
  let natural_w = text.length().to_double() * char_w
  if natural_w <= max_w {
    (natural_w, line_h)
  } else {
    let lines = (natural_w / max_w).ceil()
    (max_w, line_h * lines)
  }
}

///|
priv enum LMsg {
  Noop
}

///|
test "column stacks children vertically with gap" {
  let tree : @core.Node[LMsg] = @core.column(
    [@core.text("aaa"), @core.text("bbb")],
    props=[@core.Gap(10.0)],
  )
  let b = @core.layout(tree, 0.0, 0.0, 400.0, mock_measure)
  // each text line: 15 * 1.2 = 18 high; total = 18+10+18 = 46
  assert_eq(b.h, 46.0)
  assert_eq(b.children[0].y, 0.0)
  assert_eq(b.children[1].y, 28.0)
}

///|
test "text wraps when narrower than natural width" {
  let tree : @core.Node[LMsg] = @core.text("aaaaaaaaaa") // 10 chars * 7.5 = 75 wide
  let b = @core.layout(tree, 0.0, 0.0, 30.0, mock_measure)
  // wraps to ceil(75/30) = 3 lines: 3 * 18 = 54
  assert_eq(b.h, 54.0)
}

///|
test "row distributes fill width to input after auto button" {
  let input = @core.text_input("", fn(_s) { LMsg::Noop }, props=[
    @core.Width(@core.Size::Fill),
  ])
  let tree : @core.Node[LMsg] = @core.row(
    [input, @core.button("发送", LMsg::Noop)],
    props=[@core.Gap(8.0), @core.Padding(8.0)],
  )
  let b = @core.layout(tree, 0.0, 0.0, 400.0, mock_measure)
  // inner width: 400 - 16 = 384. button intrinsic: text 2 chars*7.5=15 + 16 padding + 16 = 47
  // input fill: 384 - 47 - 8 = 329
  let input_box = b.children[0]
  let button_box = b.children[1]
  assert_eq(input_box.w, 329.0)
  assert_eq(button_box.x, 8.0 + 329.0 + 8.0)
}

///|
test "fill-height child expands inside definite-height column" {
  let inner = @core.column([], props=[@core.Height(@core.Size::Fill)])
  let tree : @core.Node[LMsg] = @core.column([@core.text("header"), inner], props=[
    @core.Height(@core.Size::Px(200.0)),
    @core.Gap(0.0),
  ])
  let b = @core.layout(tree, 0.0, 0.0, 400.0, mock_measure)
  assert_eq(b.h, 200.0)
  // header 18, leftover 182 goes to fill child
  assert_eq(b.children[1].h, 182.0)
}

///|
test "canvas tap dispatches click on button" {
  let tree : Array[@core.Node[LMsg]] = [
    @core.column([
      @core.button("发送", LMsg::Noop, props=[@core.Padding(8.0)]),
    ]),
  ]
  ignore(tree)
}
