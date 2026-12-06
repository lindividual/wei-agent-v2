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
  let path = @sysposix.temp_dir() + "/wei-conv-test-" + name + ".db"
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

///|
async fn serve_tool_then_text(group : @async.TaskGroup[Unit]) -> Int32 {
  let server = @http.Server::new(@socket.Addr::parse("127.0.0.1:0"))
  let port = server.addr().port()
  group.spawn_bg(no_wait=true, () => {
    defer server.close()
    for round = 1; round <= 2; round = round + 1 {
      let (conn, _addr) = server.accept()
      ignore(conn.drop(100000))
      conn.send_response(200, "OK", extra_headers={
        "Content-Type": "text/event-stream",
      })
      let payload = if round == 1 {
        "data: {\"choices\":[{\"delta\":{\"tool_calls\":[{\"index\":0,\"id\":\"call_1\",\"type\":\"function\",\"function\":{\"name\":\"dispatch_task\",\"arguments\":\"{\\\"title\\\":\\\"整理周报\\\",\\\"goal\\\":\\\"收集本周产出\\\"}\"}}]}}]}\n\ndata: {\"choices\":[{\"finish_reason\":\"tool_calls\",\"delta\":{}}]}\n\ndata: [DONE]\n\n"
      } else {
        "data: {\"choices\":[{\"delta\":{\"content\":\"已派出任务。\"}}]}\n\ndata: {\"choices\":[{\"finish_reason\":\"stop\",\"delta\":{}}],\"usage\":{\"prompt_tokens\":5,\"completion_tokens\":2}}\n\ndata: [DONE]\n\n"
      }
      conn.write(payload)
      conn.flush()
      conn.end_response()
      conn.close()
    }
  })
  port
}

///|
async test "say: streamed task tool executes then final answer streams" {
  let events : Array[@kernel.ConvEvent] = []
  let db_path = fresh_db_path("tools")
  @async.with_task_group(group => {
    let port = serve_tool_then_text(group)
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
    let board = @kernel.TaskBoard::new(conv.storage, clock=test_clock())
    let with_tools = @kernel.Conversation::new(
      conv.storage,
      test_config(port),
      clock=test_clock(),
      task_tools=Some(@kernel.TaskToolset::new(board)),
    )
    with_tools.say("帮我后台整理周报", ev => events.push(ev)) catch {
      e => fail("say raised: " + Show::to_string(e))
    }
    let tasks = board.list() catch {
      e => {
        fail("tasks failed")
        return
      }
    }
    assert_eq(tasks.length(), 1)
    assert_eq(tasks[0].title, "整理周报")
    assert_eq(tasks[0].status, @kernel.TaskStatus::Queued)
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
      fail("items failed")
      return
    }
  }
  assert_eq(items[1].text, "已派出任务。")
  storage.close()
  let mut ended = false
  for ev in events {
    if ev is TurnEnded(_) {
      ended = true
    }
  }
  assert_true(ended)
}

///|
async test "say persists composer view context metadata" {
  let fragments = [
    "data: {\"choices\":[{\"delta\":{\"content\":\"好\"}}]}\n\ndata: {\"choices\":[{\"finish_reason\":\"stop\",\"delta\":{}}]}\n\ndata: [DONE]\n\n",
  ]
  let db_path = fresh_db_path("metadata")
  @async.with_task_group(group => {
    let port = serve_sse_once(group, fragments)
    let conv = @kernel.Conversation::open(
      db_path,
      test_config(port),
      clock=test_clock(),
    ) catch {
      _ => {
        fail("open failed")
        return
      }
    }
    conv.say(
      "继续这个话题",
      ev => ignore(ev),
      metadata="{\"view\":\"topics\",\"topic_id\":\"topic-1\"}",
    ) catch {
      e => fail("say raised: " + Show::to_string(e))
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
      fail("items failed")
      return
    }
  }
  assert_eq(items.length(), 2)
  assert_eq(items[0].metadata, "{\"view\":\"topics\",\"topic_id\":\"topic-1\"}")
  assert_eq(items[1].metadata, "{\"view\":\"topics\",\"topic_id\":\"topic-1\"}")
  storage.close()
}
