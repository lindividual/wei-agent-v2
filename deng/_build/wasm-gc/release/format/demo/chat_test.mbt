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
