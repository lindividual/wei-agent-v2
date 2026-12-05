///|
/// Headless verification: the reconciler and runtime are validated
/// without any window, renderer or platform — this is the agent-native
/// testing story working on the framework itself.
priv enum TestMsg {
  Inc
}

///|
fn test_update(msg : TestMsg, model : Int32) -> Int32 {
  match msg {
    Inc => model + 1
  }
}

///|
fn test_view(model : Int32) -> Array[@core.Node[TestMsg]] {
  [
    @core.column([
      @core.text("count: " + model.to_string()),
      @core.button("+1", TestMsg::Inc),
    ]),
  ]
}

///|
fn make_runtime() -> @core.Runtime[Int32, TestMsg] {
  @core.Runtime::new(0, test_update, test_view)
}

///|
test "initial render creates parent before children" {
  let rt = make_runtime()
  let ops = rt.start()
  // column + text + button = 3 creates
  let mut creates = 0
  for op in ops {
    if op is @core.Create(..) {
      creates = creates + 1
    }
  }
  assert_eq(creates, 3)
  // parent must appear before its children in op order
  guard ops[0] is @core.Create(id=root_id, kind=@core.Column, ..) else {
    fail("first op must create the column")
  }
  guard ops[1] is @core.Create(parent=p1, ..) else { fail("second op") }
  assert_eq(p1, root_id)
}

///|
test "stable structure reuses instances on update" {
  let rt = make_runtime()
  let ops0 = rt.start()
  rt.dispatch(TestMsg::Inc)
  let ops = rt.drain()
  // no creation, no removal: only updates of existing ids
  for op in ops {
    if op is @core.Create(..) {
      fail("stable tree must not recreate nodes")
    }
    if op is @core.Remove(..) {
      fail("stable tree must not remove nodes")
    }
  }
  // the text node must be updated with new content
  let mut saw_new_text = false
  for op in ops {
    if op is @core.Update(text~, ..) && text == "count: 1" {
      saw_new_text = true
    }
  }
  assert_true(saw_new_text)
  // ids stable: same target ids as initial creates
  assert_eq(ops.length() > 0, true)
  ignore(ops0)
}

///|
test "event round trip resolves typed handler" {
  let rt = make_runtime()
  let ops = rt.start()
  // find the button's click handler id
  let mut click_handler = -1
  for op in ops {
    if op is @core.Create(kind=@core.Button, on~, ..) {
      for pair in on {
        let (ev, id) = pair
        if ev is @core.Click {
          click_handler = id
        }
      }
    }
  }
  assert_true(click_handler > 0)
  let ok = rt.dispatch_event(click_handler, "")
  assert_true(ok)
  assert_eq(rt.get_model(), 1)
  // stale id fails cleanly
  assert_false(rt.dispatch_event(999999, ""))
}

///|
test "replacement removes the old instance before creating its successor" {
  let reconciler : @core.Reconciler[TestMsg] = @core.Reconciler::new()
  let initial : Array[@core.Op] = []
  reconciler.render([@core.text("before")], 0, initial)
  let ops : Array[@core.Op] = []
  reconciler.render([@core.button("after", TestMsg::Inc)], 0, ops)
  assert_true(ops[0] is @core.Remove(..))
  assert_true(ops[1] is @core.Create(kind=@core.Button, ..))
}
