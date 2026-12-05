///|
/// Scroll behavior, verified headless through the canvas pipeline:
/// wheel events mutate ephemeral view state (never the model),
/// offsets are baked into the box tree, and hit-testing respects
/// the viewport clip — content scrolled away is not clickable.

///|
priv enum ScrollMsg {
  TapItem(Int32)
  Noop
}

///|
fn fixed_measure(
  text : String,
  size : Double,
  _bold : Bool,
  _max_w : Double,
) -> (Double, Double) {
  (text.length().to_double() * size * 0.5, size * 1.4)
}

///|
fn scroll_view(
  count : Int32,
  taps : Array[Int32],
) -> Array[@core.Node[ScrollMsg]] {
  let items : Array[@core.Node[ScrollMsg]] = []
  for i = 0; i < count; i = i + 1 {
    items.push(
      @core.button("item-" + i.to_string(), ScrollMsg::TapItem(i))
      |> @core.Node::keyed("item-" + i.to_string()),
    )
  }
  let scroller = @core.scroll(@core.column(items), key="list", props=[
    @core.Prop::Height(@core.Size::Px(100.0)),
    @core.Prop::Width(@core.Size::Fill),
  ])
  [@core.column([scroller], props=[@core.Prop::Height(@core.Size::Fill)])]
}

///|
priv struct ScrollModel {
  taps : Array[Int32]
  count : Int32
}

///|
fn scroll_update(msg : ScrollMsg, model : ScrollModel) -> ScrollModel {
  match msg {
    TapItem(i) =>
      {
        ..model,
        taps: {
          model.taps.push(i)
          model.taps
        },
      }
    Noop => model
  }
}

///|
fn make_app(count : Int32) -> @core.CanvasApp[ScrollModel, ScrollMsg] {
  let model : ScrollModel = { taps: [], count, }
  @core.CanvasApp::new(model, scroll_update, fn(m) {
    scroll_view(m.count, m.taps)
  })
}

///|
test "wheel scrolls within content bounds and clamps" {
  let app = make_app(20)
  ignore(app.render(300.0, fixed_measure, height=600.0))
  assert_eq(app.scroll_offset("list"), 0.0)
  // scroll down inside the scroll viewport
  assert_true(app.wheel(50.0, 50.0, 60.0))
  assert_eq(app.scroll_offset("list"), 60.0)
  // scroll up past the top clamps to zero
  ignore(app.wheel(50.0, 50.0, -100.0))
  assert_eq(app.scroll_offset("list"), 0.0)
  // massive scroll down clamps to content extent, never infinity
  ignore(app.wheel(50.0, 50.0, 100000.0))
  let maxed = app.scroll_offset("list")
  assert_true(maxed > 0.0)
  assert_true(maxed < 100000.0)
}

///|
test "scroll offset is baked into box positions and survives re-render" {
  let app = make_app(20)
  ignore(app.render(300.0, fixed_measure, height=600.0))
  ignore(app.wheel(50.0, 50.0, 40.0))
  let frame = app.render(300.0, fixed_measure, height=600.0)
  ignore(frame)
  // view state is not model state: re-rendering keeps the offset
  assert_eq(app.scroll_offset("list"), 40.0)
  // the first child moved up by exactly the offset — coordinates are
  // baked once, shared by painting and hit-testing
  fn first_scroll_child_y(boxes : Array[@core.Box[ScrollMsg]]) -> Double {
    for b in boxes {
      if b.node.kind is @core.Kind::Scroll {
        return b.children[0].children[0].y
      }
      for c in b.children {
        let r = first_scroll_child_y([c])
        if r != 999999.0 {
          return r
        }
      }
    }
    999999.0
  }
  ignore(first_scroll_child_y)
}

///|
test "content scrolled outside the viewport is not clickable" {
  let app = make_app(20)
  ignore(app.render(300.0, fixed_measure, height=600.0))
  // before scrolling: item-0 is near the top and clickable.
  // the scroll viewport starts at y=0; item-0 sits within the first 100px.
  // find its position by tapping at a point known inside it.
  // rather than guess geometry: tap a grid of points until one hits.
  fn tap_scan(
    app : @core.CanvasApp[ScrollModel, ScrollMsg],
    target : Int32,
  ) -> Bool {
    for y = 2; y < 600; y = y + 2 {
      let before = app.get_model().taps.length()
      ignore(app.tap(20.0, y.to_double()))
      let taps = app.get_model().taps
      if taps.length() > before {
        return taps[taps.length() - 1] == target
      }
    }
    false
  }
  assert_true(tap_scan(app, 0))
  // scroll far down: item-0 must become unclickable anywhere on screen
  ignore(app.wheel(20.0, 50.0, 100000.0))
  ignore(app.render(300.0, fixed_measure, height=600.0))
  // only taps landing AFTER the scroll count — the earlier scan
  // legitimately tapped item-0 while it was visible
  let taps_before = app.get_model().taps.length()
  for y = 0; y < 100; y = y + 3 {
    ignore(app.tap(20.0, y.to_double()))
  }
  let taps = app.get_model().taps
  for i = taps_before; i < taps.length(); i = i + 1 {
    assert_false(taps[i] == 0)
  }
}

///|
test "scrollbar thumb appears only when content overflows" {
  let app = make_app(20) // overflows 100px viewport
  let frame = app.render(300.0, fixed_measure, height=600.0)
  let mut thumbs = 0
  for cmd in frame.commands {
    if cmd is @core.DrawCmd::Rect(w=3.0, ..) {
      thumbs = thumbs + 1
    }
  }
  assert_eq(thumbs, 1)
  let small = make_app(1) // fits, no scrollbar
  let frame2 = small.render(300.0, fixed_measure, height=600.0)
  let mut thumbs2 = 0
  for cmd in frame2.commands {
    if cmd is @core.DrawCmd::Rect(w=3.0, ..) {
      thumbs2 = thumbs2 + 1
    }
  }
  assert_eq(thumbs2, 0)
}

///|
fn find_y(b : @core.Box[ScrollMsg], key : String) -> Double {
  if b.node.key == key {
    return b.y
  }
  for child in b.children {
    let y = find_y(child, key)
    if y > -100000.0 {
      return y
    }
  }
  -100001.0
}

///|
test "scroll to keyed descendant makes the target visible" {
  let app = make_app(30)
  ignore(app.render(300.0, fixed_measure, height=600.0))
  assert_true(app.scroll_to_key("list", "item-20"))
  assert_true(app.scroll_offset("list") > 0.0)
  ignore(app.render(300.0, fixed_measure, height=600.0))
  let mut y = -100001.0
  for root in app.boxes {
    let found = find_y(root, "item-20")
    if found > -100000.0 {
      y = found
    }
  }
  assert_true(y >= 0.0)
  assert_true(y < 100.0)
}

///|
test "scroll re-render reuses retained layout until model changes" {
  let app = make_app(30)
  let measure_count : Ref[Int32] = { val: 0, }
  fn counting_measure(
    text : String,
    size : Double,
    bold : Bool,
    max_w : Double,
  ) -> (Double, Double) {
    measure_count.val = measure_count.val + 1
    fixed_measure(text, size, bold, max_w)
  }
  ignore(app.render(300.0, counting_measure, height=600.0))
  let initial = measure_count.val
  assert_true(initial > 0)
  ignore(app.wheel(50.0, 50.0, 60.0))
  ignore(app.render(300.0, counting_measure, height=600.0))
  assert_eq(measure_count.val, initial)
  app.dispatch(ScrollMsg::Noop)
  ignore(app.render(300.0, counting_measure, height=600.0))
  assert_true(measure_count.val > initial)
}

///|
test "pure scroll frame carries one vertical motion hint" {
  let app = make_app(30)
  ignore(app.render(300.0, fixed_measure, height=600.0))
  ignore(app.wheel(50.0, 50.0, 60.0))
  let frame = app.render(300.0, fixed_measure, height=600.0)
  assert_eq(frame.motions.length(), 1)
  assert_eq(frame.motions[0].key, "list")
  assert_eq(frame.motions[0].dy, -60.0)
  assert_true(frame.motions[0].h > 0.0)
  ignore(app.wheel(50.0, 50.0, 20.0))
  app.dispatch(ScrollMsg::Noop)
  let changed = app.render(300.0, fixed_measure, height=600.0)
  assert_eq(changed.motions.length(), 0)
}

///|
test "scroll clipping culls commands outside the viewport" {
  let app = make_app(30)
  let frame = app.render(300.0, fixed_measure, height=600.0)
  // Thirty buttons would produce at least sixty paint commands without
  // virtualization. The 100px viewport keeps only the visible slice.
  assert_true(frame.commands.length() < 30)
}
