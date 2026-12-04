///|
/// Turn-loop verification against the real stack: a local HTTP server
/// speaks canned SSE, persistence is a real SQLite file. The only thing
/// injected is the clock — because reproducibility is the point.

///|
fn test_clock() -> () -> Int64 {
  let t : Ref[Int64] = { val: 1000L, }
  fn() {
    t.val = t.val + 1L
    t.val
  }
}

///|
fn fresh_db_path(name : String) -> String {
  let path = "/tmp/wei-conv-test-" + name + ".db"
  ignore(@fs.remove_file(path)) catch {
    _ => ()
  }
  path
}

///|
async test "say: full round trip persists user + streamed assistant text" {
  let fragments = [
    "data: {\"choices\":[{\"delta\":{\"content\":\"你\"}}]}\n\n", "data: {\"choices\":[{\"delta\":{\"content\":\"好，\"}}]}\n\n",
    "data: {\"choices\":[{\"delta\":{\"content\":\"世界\"}}]}\n\n", "data: {\"choices\":[],\"usage\":{\"prompt_tokens\":12,\"completion_tokens\":3}}\n\n",
    "data: [DONE]\n\n",
  ]
  let events : Array[@kernel.ConvEvent] = []
  let db_path = fresh_db_path("roundtrip")
  @async.with_task_group(group => {
    let port = serve_sse_once(group, fragments)
    let config = test_config(port)
    let conv = @kernel.Conversation::open(
      db_path,
      config,
      clock=test_clock(),
      system_prompt="你是测试助手。",
    ) catch {
      e => {
        fail("open failed: " + Show::to_string(e))
        return
      }
    }
    conv.say("你好", ev => events.push(ev)) catch {
      e => fail("say raised: " + Show::to_string(e))
    }
    conv.close()
  })
  // stream state: user item + assistant item, in order
  let storage = @kernel.Storage::open(db_path) catch {
    e => {
      fail("reopen failed")
      return
    }
  }
  let items = storage.all_items() catch {
    e => {
      fail("load failed")
      return
    }
  }
  assert_eq(items.length(), 2)
  assert_eq(items[0].kind, @kernel.ItemKind::User)
  assert_eq(items[0].text, "你好")
  assert_eq(items[1].kind, @kernel.ItemKind::Assistant)
  assert_eq(items[1].text, "你好，世界")
  storage.close()
  // event sequence: the shape a TEA UI consumes
  let mut appended = 0
  let deltas : Array[String] = []
  let mut ended = false
  let mut usage : (Int32, Int32)? = None
  for ev in events {
    match ev {
      ItemAppended(_) => appended = appended + 1
      TextDelta(delta~, ..) => deltas.push(delta)
      TurnEnded(_) => ended = true
      Usage(input~, output~, ..) => usage = Some((input, output))
      _ => ()
    }
  }
  assert_eq(appended, 2)
  assert_eq(deltas, ["你", "好，", "世界"])
  assert_true(ended)
  assert_eq(usage, Some((12, 3)))
}

///|
async test "say: provider failure is recorded as data, conversation survives" {
  let events : Array[@kernel.ConvEvent] = []
  let db_path = fresh_db_path("failure")
  @async.with_task_group(group => {
    // 400 is non-retryable — fails immediately, no backoff wait
    let port = serve_sse_once(
      group,
      ["{\"error\":\"bad request\"}"],
      status=400,
    )
    let conv = @kernel.Conversation::open(
      db_path,
      test_config(port),
      clock=test_clock(),
    ) catch {
      e => {
        fail("open failed")
        return
      }
    }
    conv.say("会失败的一句", ev => events.push(ev)) catch {
      e => fail("say must not raise provider errors: " + Show::to_string(e))
    }
    conv.close()
  })
  let storage = @kernel.Storage::open(db_path) catch {
    _ => {
      fail("reopen failed")
      return
    }
  }
  let items = storage.all_items() catch {
    _ => {
      fail("load failed")
      return
    }
  }
  assert_eq(items.length(), 2)
  assert_eq(items[1].text, "") // nothing was ever emitted
  assert_true(items[1].metadata.contains("error"))
  storage.close()
  let mut failed = false
  let mut ended = false
  for ev in events {
    match ev {
      TurnFailed(..) => failed = true
      TurnEnded(_) => ended = true
      _ => ()
    }
  }
  assert_true(failed)
  assert_false(ended)
}
