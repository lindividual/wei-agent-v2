///|
/// Chat slice through the real pipeline: view → reconcile → ops.
/// This is what window-out UI testing looks like for apps.
fn make_chat() -> @core.Runtime[@demo.ChatModel, @demo.ChatMsg] {
  @core.Runtime::new(@demo.ChatModel::new(), @demo.chat_update, @demo.chat_view)
}

///|
test "chat initial render builds list and composer" {
  let rt = make_chat()
  let ops = rt.start()
  let mut creates = 0
  for op in ops {
    if op is @core.Op::Create(..) {
      creates = creates + 1
    }
  }
  // column + scroll + column + 2 bubbles*(column+2 texts) + row + input + button
  assert_eq(creates >= 10, true)
}

///|
test "sending a message appends without rebuilding the list" {
  let rt = make_chat()
  ignore(rt.start())
  // type into the composer: find the input handler
  rt.dispatch(@demo.ChatMsg::EditDraft("你好"))
  ignore(rt.drain())
  rt.dispatch(@demo.ChatMsg::Send)
  let ops = rt.drain()
  let mut creates = 0
  let mut removes = 0
  for op in ops {
    if op is @core.Op::Create(..) {
      creates = creates + 1
    }
    if op is @core.Op::Remove(..) {
      removes = removes + 1
    }
  }
  // one new bubble = its column + two texts = 3 creates, no removals
  assert_eq(creates, 3)
  assert_eq(removes, 0)
  assert_eq(rt.get_model().messages.length(), 3)
  assert_eq(rt.get_model().draft, "")
}

///|
test "composer round trip through event ids" {
  let rt = make_chat()
  let ops = rt.start()
  let mut input_handler = -1
  let mut click_handler = -1
  for op in ops {
    if op is @core.Op::Create(kind=TextInput, on~, ..) {
      for pair in on {
        if pair.0 is @core.Event::Input {
          input_handler = pair.1
        }
      }
    }
    if op is @core.Op::Create(kind=Button, on~, ..) {
      for pair in on {
        if pair.0 is @core.Event::Click {
          click_handler = pair.1
        }
      }
    }
  }
  assert_true(input_handler > 0 && click_handler > 0)
  assert_true(rt.dispatch_event(input_handler, "在吗"))
  assert_eq(rt.get_model().draft, "在吗")
  ignore(rt.drain())
  assert_true(rt.dispatch_event(click_handler, ""))
  assert_eq(rt.get_model().messages.length(), 3)
  assert_eq(rt.get_model().messages[2].body, "在吗")
}

///|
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
test "canvas pipeline: render then tap the send button" {
  let app = @core.CanvasApp::new(
    @demo.ChatModel::new(),
    @demo.chat_update,
    @demo.chat_view,
  )
  app.dispatch(@demo.ChatMsg::EditDraft("hello"))
  let frame = app.render(400.0, mock_measure)
  // frame has draw commands and the composer overlay
  assert_true(frame.commands.length() > 4)
  guard frame.input is Some(overlay) else { fail("expect input overlay") }
  assert_eq(overlay.value, "hello")
  // the send button is right of the input; tap inside its rect.
  // button sits at the row's tail: tap near the right edge of the window
  // at the composer's vertical center.
  let tapped = app.tap(
    overlay.x + overlay.w + 20.0,
    overlay.y + overlay.h / 2.0,
  )
  assert_true(tapped)
  assert_eq(app.model.messages.length(), 3)
  assert_eq(app.model.messages[2].body, "hello")
}

///|
test "canvas tap misses empty area" {
  let app = @core.CanvasApp::new(
    @demo.ChatModel::new(),
    @demo.chat_update,
    @demo.chat_view,
  )
  ignore(app.render(400.0, mock_measure))
  assert_false(app.tap(-50.0, -50.0))
}

///|
/// Regression: composer must be pinned to the bottom of the window.
/// The scroll area fills leftover height; without Height(Fill) on the
/// scroll the whole layout hugs the top (bug found via native shell).
test "composer pinned to bottom in real chat_view" {
  let model = @demo.ChatModel::new()
  let app = @core.CanvasApp::new(model, @demo.chat_update, @demo.chat_view)
  let frame = app.render(400.0, mock_measure, height=640.0)
  match frame.input {
    Some(o) => {
      // window 640 high, input 36 tall inside composer padding 8: y == 596
      assert_eq(o.y, 596.0)
      assert_eq(o.x, 8.0)
    }
    None => fail("expected input overlay")
  }
}
