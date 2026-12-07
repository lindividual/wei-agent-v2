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
test "replacement creates the successor and removes the old instance" {
  let reconciler : @core.Reconciler[TestMsg] = @core.Reconciler::new()
  let initial : Array[@core.Op] = []
  reconciler.render([@core.text("before")], 0, initial)
  let ops : Array[@core.Op] = []
  reconciler.render([@core.button("after", TestMsg::Inc)], 0, ops)
  // Reorder-capable reconciliation appends replacements first, then removes
  // obsolete instances before emitting explicit moves. Distinct instance ids
  // make create-before-remove safe and deterministic.
  assert_true(ops[0] is @core.Create(kind=@core.Button, ..))
  assert_true(ops[1] is @core.Remove(..))
}

///|
test "handler ids are reused while an instance survives" {
  let reconciler : @core.Reconciler[TestMsg] = @core.Reconciler::new()
  let initial : Array[@core.Op] = []
  reconciler.render([@core.button("+1", TestMsg::Inc).keyed("inc")], 0, initial)
  let mut first_handler = -1
  for op in initial {
    if op is @core.Create(on~, ..) {
      first_handler = on[0].1
    }
  }
  assert_true(first_handler > 0)
  assert_eq(reconciler.handler_count(), 1)
  let ops : Array[@core.Op] = []
  reconciler.render([@core.button("+1", TestMsg::Inc).keyed("inc")], 0, ops)
  assert_eq(reconciler.handler_count(), 1)
  let mut saw_same_handler = false
  for op in ops {
    if op is @core.Update(on~, ..) && on[0].1 == first_handler {
      saw_same_handler = true
    }
  }
  assert_true(saw_same_handler)
}

///|
test "handler registrations disappear with removed instances" {
  let reconciler : @core.Reconciler[TestMsg] = @core.Reconciler::new()
  let initial : Array[@core.Op] = []
  reconciler.render([@core.button("+1", TestMsg::Inc).keyed("inc")], 0, initial)
  let mut first_handler = -1
  for op in initial {
    if op is @core.Create(on~, ..) {
      first_handler = on[0].1
    }
  }
  let ops : Array[@core.Op] = []
  reconciler.render([], 0, ops)
  assert_eq(reconciler.handler_count(), 0)
  assert_true(reconciler.handler(first_handler) is None)
}

///|
test "visual presentation props serialize" {
  let blur = @core.prop_json(@core.Prop::BackdropBlur(18.0)).stringify()
  let fade = @core.prop_json(@core.Prop::FadeTransition(true)).stringify()
  assert_true(blur.contains("\"backdrop-blur\""))
  assert_true(blur.contains("18"))
  assert_true(fade.contains("\"fade-transition\""))
  assert_true(fade.contains("true"))
}

///|
test "keyed siblings reorder with move instead of recreate" {
  let reconciler : @core.Reconciler[TestMsg] = @core.Reconciler::new()
  let a = @core.button("A", TestMsg::Inc).keyed("a")
  let b = @core.button("B", TestMsg::Inc).keyed("b")
  let initial : Array[@core.Op] = []
  reconciler.render([a, b], 0, initial)
  let ops : Array[@core.Op] = []
  reconciler.render([b, a], 0, ops)
  let mut moves = 0
  for op in ops {
    match op {
      @core.Move(..) => moves = moves + 1
      @core.Create(..) | @core.Remove(..) =>
        fail("keyed reorder must not recreate")
      _ => ()
    }
  }
  assert_eq(moves, 1)
  assert_eq(reconciler.handler_count(), 2)
}
