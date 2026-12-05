///|
async fn serve_runner_tools(group : @async.TaskGroup[Unit]) -> Int32 {
  let server = @http.Server::new(@socket.Addr::parse("127.0.0.1:0"))
  let port = server.addr().port()
  group.spawn_bg(no_wait=true, () => {
    defer server.close()
    for round = 1; round <= 2; round = round + 1 {
      let (conn, _addr) = server.accept()
      ignore(conn.drop(100000))
      conn.send_response(200, "OK", extra_headers={
        "Content-Type": "application/json",
      })
      let payload = if round == 1 {
        "{\"choices\":[{\"finish_reason\":\"tool_calls\",\"message\":{\"role\":\"assistant\",\"content\":\"\",\"tool_calls\":[{\"id\":\"call_1\",\"type\":\"function\",\"function\":{\"name\":\"workspace_list\",\"arguments\":\"{}\"}}]}}],\"usage\":{\"prompt_tokens\":1,\"completion_tokens\":1}}"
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
  let root = "/tmp/wei-task-runner-test"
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
  assert_eq(outputs.length(), 1)
  assert_true(outputs[0].path.has_suffix("RESULT.md"))
  let result = @fs.read_file_to_string(
    root + "/" + task.workspace_path + "/RESULT.md",
    encoding="utf8",
  ) catch {
    e => fail("missing result")
  }
  assert_eq(result, "完成")
}
