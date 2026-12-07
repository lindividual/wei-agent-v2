///|
async fn serve_runner_tools(group : @async.TaskGroup[Unit]) -> Int32 {
  let server = @http.Server::new(@socket.Addr::parse("127.0.0.1:0"))
  let port = server.addr().port()
  group.spawn_bg(no_wait=true, () => {
    defer server.close()
    for round = 1; round <= 3; round = round + 1 {
      let (conn, _addr) = server.accept()
      ignore(conn.drop(100000))
      conn.send_response(200, "OK", extra_headers={
        "Content-Type": "application/json",
      })
      let payload = if round == 1 {
        "{\"choices\":[{\"finish_reason\":\"tool_calls\",\"message\":{\"role\":\"assistant\",\"content\":\"\",\"tool_calls\":[{\"id\":\"call_1\",\"type\":\"function\",\"function\":{\"name\":\"workspace_write\",\"arguments\":\"{\\\"path\\\":\\\"notes.md\\\",\\\"content\\\":\\\"独特工件内容\\\"}\"}}]}}],\"usage\":{\"prompt_tokens\":1,\"completion_tokens\":1}}"
      } else if round == 2 {
        "{\"choices\":[{\"finish_reason\":\"tool_calls\",\"message\":{\"role\":\"assistant\",\"content\":\"\",\"tool_calls\":[{\"id\":\"call_promote\",\"type\":\"function\",\"function\":{\"name\":\"workspace_promote\",\"arguments\":\"{\\\"path\\\":\\\"notes.md\\\",\\\"title\\\":\\\"笔记\\\",\\\"kind\\\":\\\"markdown\\\"}\"}}]}}]}"
      } else {
        "{\"choices\":[{\"finish_reason\":\"tool_calls\",\"message\":{\"role\":\"assistant\",\"content\":\"\",\"tool_calls\":[{\"id\":\"call_2\",\"type\":\"function\",\"function\":{\"name\":\"finish\",\"arguments\":\"{\\\"result\\\":\\\"完成\\\"}\"}}]}}],\"usage\":{\"prompt_tokens\":1,\"completion_tokens\":1}}"
      }
      conn.write(payload)
      conn.end_response()
      conn.close()
    }
  })
  port
}

///|
async test "task runner executes one turn, writes workspace result, promotes output" {
  let root = @sysposix.temp_dir() + "/wei-task-runner-test"
  ignore(@fs.create_dir(root)) catch {
    _ => ()
  }
  let storage = @kernel.Storage::open(":memory:")
  let times : Array[Int64] = [1000L]
  let board = @kernel.TaskBoard::new(storage, clock=fn() { times[0] })
  let task = board.create(title="小任务", goal="写一句完成")
  times[0] = 2000L
  @async.with_task_group(group => {
    let port = serve_runner_tools(group)
    let config = @kernel.ProviderConfig::new(
      endpoint="http://127.0.0.1:" + port.to_string(),
      api_key="test-key",
      model="test-model",
    )
    let runner = @kernel.TaskRunner::new(board, config, root~, clock=fn() {
      times[0]
    })
    runner.run(task) catch {
      e => fail("runner failed: " + Show::to_string(e))
    }
  })
  let tasks = board.list()
  assert_eq(tasks[0].status, @kernel.TaskStatus::Completed)
  let outputs = storage.list_outputs()
  assert_eq(outputs.length(), 2)
  assert_true(outputs.iter().any(fn(o) { o.path.has_suffix("RESULT.md") }))
  assert_true(outputs.iter().any(fn(o) { o.path.has_suffix("notes.md") }))
  let result = @fs.read_file_to_string(
    root + "/" + task.workspace_path + "/RESULT.md",
    encoding="utf8",
  ) catch {
    e => fail("missing result")
  }
  assert_eq(result, "完成")
  let hits = storage.search("独特工件", 10)
  assert_true(hits.length() > 0)
  assert_true(hits.iter().any(fn(h) { h.type_ == "workspace" }))
}

///|
async test "task runner respects cancellation before execution" {
  let root = @sysposix.temp_dir() + "/wei-task-cancel-test"
  ignore(@fs.create_dir(root)) catch {
    _ => ()
  }
  let storage = @kernel.Storage::open(":memory:")
  let board = @kernel.TaskBoard::new(storage, clock=fn() { 1000L })
  let task = board.create(title="取消任务", goal="不要执行")
  board.cancel(task.id)
  let config = @kernel.ProviderConfig::new(
    endpoint="http://127.0.0.1:1",
    api_key="test-key",
    model="test-model",
  )
  let runner = @kernel.TaskRunner::new(board, config, root~, clock=fn() {
    1000L
  })
  runner.run(task)
  let saved = storage.get_task(task.id)
  assert_true(saved is Some(_))
  assert_eq(saved.unwrap().status, @kernel.TaskStatus::Cancelled)
  let marker = @fs.read_file_to_string(
    root + "/" + task.workspace_path + "/CANCELLED.txt",
    encoding="utf8",
  ) catch {
    _ => fail("missing cancellation marker")
  }
  assert_true(marker.contains("取消"))
}

///|
test "task steps persist in order" {
  let storage = @kernel.Storage::open(":memory:")
  let board = @kernel.TaskBoard::new(storage, clock=fn() { 1000L })
  let task = board.create(title="步骤", goal="记录")
  storage.insert_task_step({
    id: "s1",
    task_id: task.id,
    kind: "steer",
    text: "补充要求",
    created_at_ms: 1001L,
  })
  storage.insert_task_step({
    id: "s2",
    task_id: task.id,
    kind: "tool",
    text: "workspace_list {} → ok",
    created_at_ms: 1002L,
  })
  let steps = storage.list_task_steps(task.id)
  assert_eq(steps.length(), 2)
  assert_eq(steps[0].kind, "steer")
  assert_eq(steps[1].kind, "tool")
}

///|
fn runner_tool_payload(
  name : String,
  arguments : String,
  id : String,
) -> String {
  "{\"choices\":[{\"finish_reason\":\"tool_calls\",\"message\":{\"role\":\"assistant\",\"content\":\"\",\"tool_calls\":[{\"id\":\"" +
  id +
  "\",\"type\":\"function\",\"function\":{\"name\":\"" +
  name +
  "\",\"arguments\":\"" +
  arguments +
  "\"}}]}}],\"usage\":{\"prompt_tokens\":1,\"completion_tokens\":1}}"
}

///|
async fn wait_flag(flag : Ref[Bool], label : String) -> Unit {
  for round = 1; round <= 200; round = round + 1 {
    if flag.val {
      return
    }
    @async.sleep(10)
  }
  fail("timeout waiting for " + label)
}

///|
async test "task runner includes steering in the next model round" {
  let root = @sysposix.temp_dir() + "/wei-task-steer-runtime-test"
  ignore(@fs.create_dir(root)) catch {
    _ => ()
  }
  let storage = @kernel.Storage::open(":memory:")
  let board = @kernel.TaskBoard::new(storage, clock=fn() { 1000L })
  let task = board.create(title="周报", goal="整理周报")
  let first_seen : Ref[Bool] = { val: false, }
  let allow_first : Ref[Bool] = { val: false, }
  let second_body : Ref[String] = { val: "", }
  let done : Ref[Bool] = { val: false, }
  @async.with_task_group(group => {
    let server = @http.Server::new(@socket.Addr::parse("127.0.0.1:0"))
    let port = server.addr().port()
    group.spawn_bg(no_wait=true, () => {
      defer server.close()
      let (conn1, _addr1) = server.accept()
      ignore(conn1.read_request())
      ignore(conn1.read_all().text())
      first_seen.val = true
      while !allow_first.val {
        @async.sleep(5)
      }
      conn1.send_response(200, "OK", extra_headers={
        "Content-Type": "application/json",
      })
      conn1.write(runner_tool_payload("workspace_list", "{}", "call_list"))
      conn1.end_response()
      conn1.close()
      let (conn2, _addr2) = server.accept()
      ignore(conn2.read_request())
      second_body.val = conn2.read_all().text()
      conn2.send_response(200, "OK", extra_headers={
        "Content-Type": "application/json",
      })
      conn2.write(
        runner_tool_payload(
          "finish", "{\\\"result\\\":\\\"完成\\\"}", "call_finish",
        ),
      )
      conn2.end_response()
      conn2.close()
    })
    let config = @kernel.ProviderConfig::new(
      endpoint="http://127.0.0.1:" + port.to_string(),
      api_key="test-key",
      model="test-model",
    )
    let runner = @kernel.TaskRunner::new(board, config, root~, clock=fn() {
      1000L
    })
    group.spawn_bg(no_wait=true, () => {
      runner.run(task) catch {
        _ => ()
      }
      done.val = true
    })
    wait_flag(first_seen, "first model request")
    board.steer(task.id, "补充数据来源") catch {
      e => fail("steer failed")
    }
    allow_first.val = true
    wait_flag(done, "runner completion")
  })
  assert_true(second_body.val.contains("执行中插话"))
  assert_true(second_body.val.contains("补充数据来源"))
  assert_eq(board.list()[0].status, @kernel.TaskStatus::Completed)
}

///|
async test "task runner cancellation during in-flight round prevents completion" {
  let root = @sysposix.temp_dir() + "/wei-task-cancel-runtime-test"
  ignore(@fs.create_dir(root)) catch {
    _ => ()
  }
  let storage = @kernel.Storage::open(":memory:")
  let board = @kernel.TaskBoard::new(storage, clock=fn() { 1000L })
  let task = board.create(title="长任务", goal="慢慢执行")
  let second_seen : Ref[Bool] = { val: false, }
  let cancelled_gate : Ref[Bool] = { val: false, }
  let done : Ref[Bool] = { val: false, }
  @async.with_task_group(group => {
    let server = @http.Server::new(@socket.Addr::parse("127.0.0.1:0"))
    let port = server.addr().port()
    group.spawn_bg(no_wait=true, () => {
      defer server.close()
      let (conn1, _addr1) = server.accept()
      ignore(conn1.read_request())
      ignore(conn1.read_all().text())
      conn1.send_response(200, "OK", extra_headers={
        "Content-Type": "application/json",
      })
      conn1.write(runner_tool_payload("workspace_list", "{}", "call_list"))
      conn1.end_response()
      conn1.close()
      let (conn2, _addr2) = server.accept()
      ignore(conn2.read_request())
      ignore(conn2.read_all().text())
      second_seen.val = true
      while !cancelled_gate.val {
        @async.sleep(5)
      }
      conn2.send_response(200, "OK", extra_headers={
        "Content-Type": "application/json",
      })
      conn2.write(
        runner_tool_payload(
          "finish", "{\\\"result\\\":\\\"完成\\\"}", "call_finish",
        ),
      )
      conn2.end_response()
      conn2.close()
    })
    let config = @kernel.ProviderConfig::new(
      endpoint="http://127.0.0.1:" + port.to_string(),
      api_key="test-key",
      model="test-model",
    )
    let runner = @kernel.TaskRunner::new(board, config, root~, clock=fn() {
      1000L
    })
    group.spawn_bg(no_wait=true, () => {
      runner.run(task) catch {
        _ => ()
      }
      done.val = true
    })
    wait_flag(second_seen, "second in-flight model request")
    board.cancel(task.id) catch {
      _ => fail("cancel failed")
    }
    cancelled_gate.val = true
    wait_flag(done, "runner cancellation")
  })
  assert_eq(board.list()[0].status, @kernel.TaskStatus::Cancelled)
  assert_eq(storage.list_outputs().length(), 0)
  let marker = @fs.read_file_to_string(
    root + "/" + task.workspace_path + "/CANCELLED.txt",
    encoding="utf8",
  ) catch {
    _ => fail("missing cancellation marker")
  }
  assert_true(marker.contains("取消"))
}

///|
async test "task runner injects meter with cumulative usage" {
  let root = "/tmp/wei-task-meter-test-" + @sysposix.now_ms().to_string()
  ignore(@fs.create_dir(root)) catch {
    _ => ()
  }
  let storage = @kernel.Storage::open(":memory:")
  let board = @kernel.TaskBoard::new(storage, clock=fn() { 1000L })
  let task = board.create(title="计量", goal="检查 runtime meter")
  let second_body : Ref[String] = { val: "", }
  @async.with_task_group(group => {
    let server = @http.Server::new(@socket.Addr::parse("127.0.0.1:0"))
    let port = server.addr().port()
    group.spawn_bg(no_wait=true, () => {
      defer server.close()
      let (conn1, _addr1) = server.accept()
      ignore(conn1.read_request())
      ignore(conn1.read_all().text())
      conn1.send_response(200, "OK", extra_headers={
        "Content-Type": "application/json",
      })
      conn1.write(runner_tool_payload("workspace_list", "{}", "call_list"))
      conn1.end_response()
      conn1.close()
      let (conn2, _addr2) = server.accept()
      ignore(conn2.read_request())
      second_body.val = conn2.read_all().text()
      conn2.send_response(200, "OK", extra_headers={
        "Content-Type": "application/json",
      })
      conn2.write(
        runner_tool_payload(
          "finish", "{\\\"result\\\":\\\"完成\\\"}", "call_finish",
        ),
      )
      conn2.end_response()
      conn2.close()
    })
    let config = @kernel.ProviderConfig::new(
      endpoint="http://127.0.0.1:" + port.to_string(),
      api_key="test-key",
      model="test-model",
    )
    let runner = @kernel.TaskRunner::new(board, config, root~, clock=fn() {
      1000L
    })
    runner.run(task) catch {
      e => fail("runner failed: " + Show::to_string(e))
    }
  })
  assert_true(second_body.val.contains("[runtime] round 2"))
  assert_true(second_body.val.contains("context 1 tokens"))
  assert_true(second_body.val.contains("total input 1 output 1"))
  assert_true(
    second_body.val.contains("remaining budget input 99999 output 15999"),
  )
  assert_eq(board.list()[0].status, @kernel.TaskStatus::Completed)
}

///|
async test "context reset keeps goal and memory but drops old tool details" {
  let root = "/tmp/wei-task-reset-test-" + @sysposix.now_ms().to_string()
  ignore(@fs.create_dir(root)) catch {
    _ => ()
  }
  let storage = @kernel.Storage::open(":memory:")
  let board = @kernel.TaskBoard::new(storage, clock=fn() { 1000L })
  let task = board.create(title="重置", goal="GOAL_KEEP_ME")
  let third_body : Ref[String] = { val: "", }
  @async.with_task_group(group => {
    let server = @http.Server::new(@socket.Addr::parse("127.0.0.1:0"))
    let port = server.addr().port()
    group.spawn_bg(no_wait=true, () => {
      defer server.close()
      let (conn1, _addr1) = server.accept()
      ignore(conn1.read_request())
      ignore(conn1.read_all().text())
      conn1.send_response(200, "OK", extra_headers={
        "Content-Type": "application/json",
      })
      conn1.write(
        runner_tool_payload(
          "workspace_write", "{\\\"path\\\":\\\"notes.md\\\",\\\"content\\\":\\\"SHOULD_DROP\\\"}",
          "call_write",
        ),
      )
      conn1.end_response()
      conn1.close()
      let (conn2, _addr2) = server.accept()
      ignore(conn2.read_request())
      ignore(conn2.read_all().text())
      conn2.send_response(200, "OK", extra_headers={
        "Content-Type": "application/json",
      })
      conn2.write(
        runner_tool_payload(
          "context_reset", "{\\\"memory\\\":\\\"KEEP_MEMORY\\\"}", "call_reset",
        ),
      )
      conn2.end_response()
      conn2.close()
      let (conn3, _addr3) = server.accept()
      ignore(conn3.read_request())
      third_body.val = conn3.read_all().text()
      conn3.send_response(200, "OK", extra_headers={
        "Content-Type": "application/json",
      })
      conn3.write(
        runner_tool_payload(
          "finish", "{\\\"result\\\":\\\"完成\\\"}", "call_finish",
        ),
      )
      conn3.end_response()
      conn3.close()
    })
    let config = @kernel.ProviderConfig::new(
      endpoint="http://127.0.0.1:" + port.to_string(),
      api_key="test-key",
      model="test-model",
    )
    let runner = @kernel.TaskRunner::new(board, config, root~, clock=fn() {
      1000L
    })
    runner.run(task) catch {
      e => fail("runner failed: " + Show::to_string(e))
    }
  })
  assert_true(third_body.val.contains("GOAL_KEEP_ME"))
  assert_true(third_body.val.contains("KEEP_MEMORY"))
  assert_false(third_body.val.contains("SHOULD_DROP"))
  assert_false(third_body.val.contains("call_write"))
  assert_false(third_body.val.contains("call_reset"))
  assert_eq(board.list()[0].status, @kernel.TaskStatus::Completed)
}

///|
async test "task runner stops at input token budget" {
  let root = "/tmp/wei-task-budget-test-" + @sysposix.now_ms().to_string()
  ignore(@fs.create_dir(root)) catch {
    _ => ()
  }
  let storage = @kernel.Storage::open(":memory:")
  let board = @kernel.TaskBoard::new(storage, clock=fn() { 1000L })
  let task = board.create(title="预算", goal="触发预算上限")
  @async.with_task_group(group => {
    let server = @http.Server::new(@socket.Addr::parse("127.0.0.1:0"))
    let port = server.addr().port()
    group.spawn_bg(no_wait=true, () => {
      defer server.close()
      let (conn1, _addr1) = server.accept()
      ignore(conn1.read_request())
      ignore(conn1.read_all().text())
      conn1.send_response(200, "OK", extra_headers={
        "Content-Type": "application/json",
      })
      conn1.write(runner_tool_payload("workspace_list", "{}", "call_list"))
      conn1.end_response()
      conn1.close()
    })
    let config = @kernel.ProviderConfig::new(
      endpoint="http://127.0.0.1:" + port.to_string(),
      api_key="test-key",
      model="test-model",
    )
    let budget = @kernel.TaskBudget::new(
      max_rounds=0,
      max_input_tokens=1L,
      max_output_tokens=0L,
      max_elapsed_ms=0L,
    )
    let runner = @kernel.TaskRunner::new(
      board,
      config,
      root~,
      clock=fn() { 1000L },
      budget~,
    )
    runner.run(task) catch {
      e => fail("runner failed: " + Show::to_string(e))
    }
  })
  assert_eq(board.list()[0].status, @kernel.TaskStatus::Failed)
  let error = @fs.read_file_to_string(
    root + "/" + task.workspace_path + "/ERROR.txt",
    encoding="utf8",
  ) catch {
    _ => fail("missing budget error")
  }
  assert_true(error.contains("input tokens"))
}

///|
test "interrupted running tasks requeue for restart recovery" {
  let storage = @kernel.Storage::open(":memory:")
  let board = @kernel.TaskBoard::new(storage, clock=fn() { 1000L })
  let task = board.create(title="恢复", goal="重启后继续")
  storage.update_task_status(
    task.id,
    @kernel.TaskStatus::Running,
    Some(1001L),
    None,
  )
  assert_eq(board.requeue_interrupted(), 1)
  let saved = storage.get_task(task.id).unwrap()
  assert_eq(saved.status, @kernel.TaskStatus::Queued)
  assert_eq(saved.started_at_ms, None)
}
