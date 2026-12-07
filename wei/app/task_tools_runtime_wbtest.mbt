///|
/// End-to-end foreground-tool loop: streamed tool call → durable task row →
/// final user-facing answer → runtime pumps the queued workspace agent.

///|
async fn serve_foreground_task_flow(group : @async.TaskGroup[Unit]) -> Int32 {
  let server = @http.Server::new(@socket.Addr::parse("127.0.0.1:0"))
  let port = server.addr().port()
  group.spawn_bg(no_wait=true, () => {
    defer server.close()
    for ;; {
      let accepted = Some(server.accept()) catch { _ => None }
      match accepted {
        Some((conn, _addr)) =>
          try {
            ignore(conn.read_request())
            let body = conn.read_all().text()
            if body.contains("workspace_read") {
              conn.send_response(200, "OK", extra_headers={
                "Content-Type": "application/json",
              })
              conn.write(
                Json::object({
                  "choices": Json::array([
                    Json::object({
                      "finish_reason": "tool_calls",
                      "message": Json::object({
                        "role": "assistant",
                        "content": "",
                        "tool_calls": Json::array([
                          Json::object({
                            "id": "finish_1",
                            "type": "function",
                            "function": Json::object({
                              "name": "finish",
                              "arguments": "{\"result\":\"# 周报\\n完成\"}",
                            }),
                          }),
                        ]),
                      }),
                    }),
                  ]),
                }).stringify(),
              )
            } else if body.contains("call_dispatch") {
              conn.send_response(200, "OK", extra_headers={
                "Content-Type": "text/event-stream",
              })
              conn.write(
                "data: {\"choices\":[{\"delta\":{\"content\":\"已派出任务。\"}}]}\n\ndata: {\"choices\":[{\"finish_reason\":\"stop\",\"delta\":{}}]}\n\ndata: [DONE]\n\n",
              )
            } else {
              conn.send_response(200, "OK", extra_headers={
                "Content-Type": "text/event-stream",
              })
              conn.write(
                "data: {\"choices\":[{\"delta\":{\"tool_calls\":[{\"index\":0,\"id\":\"call_dispatch\",\"type\":\"function\",\"function\":{\"name\":\"dispatch_task\",\"arguments\":\"{\\\"title\\\":\\\"整理周报\\\",\\\"goal\\\":\\\"收集本周产出\\\"}\"}}]}}]}\n\ndata: {\"choices\":[{\"finish_reason\":\"tool_calls\",\"delta\":{}}]}\n\ndata: [DONE]\n\n",
              )
            }
            conn.end_response()
            conn.close()
          } catch {
            _ => ()
          }
        None => break
      }
    }
  })
  port
}

///|
async test "runtime foreground dispatch tool queues and pumps task" {
  let root = @sysposix.temp_dir() +
    "/wei-runtime-task-tools-" +
    @sysposix.now_ms().to_string()
  for suffix in ["", "-wal", "-shm"] {
    ignore(@fs.remove_file(root + "/stream.db" + suffix)) catch {
      _ => ()
    }
  }
  ignore(@fs.create_dir(root)) catch {
    _ => ()
  }
  @async.with_task_group(group => {
    let port = serve_foreground_task_flow(group)
    let config = @kernel.ProviderConfig::new(
      endpoint="http://127.0.0.1:" + port.to_string(),
      api_key="test-key",
      model="test-model",
    )
    let clock = fn() { 1000L }
    let storage = @kernel.Storage::open(root + "/stream.db")
    let board = @kernel.TaskBoard::new(storage, clock~)
    let conv = @kernel.Conversation::new(
      storage,
      config,
      clock~,
      system_prompt="test",
      task_tools=Some(@kernel.TaskToolset::new(board)),
    )
    let runner = @kernel.TaskRunner::new(board, config, root~, clock~)
    let app = WeiApp::new(
      Some(conv),
      tasks=Some(runner),
      task_group=Some(group),
    )
    assert_true(spawn_turn(conv, "帮我后台整理周报", app))
    let mut completed = false
    for _round = 1; _round <= 1000; _round = _round + 1 {
      @async.sleep(20)
      install_root_group(group)
      ignore(pump_tasks(runner, app))
      let tasks = board.list() catch { _ => [] }
      if tasks.length() == 1 && tasks[0].status is @kernel.TaskStatus::Completed {
        completed = true
        break
      }
    }
    assert_true(completed)
    let tasks = board.list() catch { _ => [] }
    assert_eq(tasks.length(), 1)
    assert_eq(tasks[0].title, "整理周报")
    let result = @fs.read_file_to_string(
      root + "/" + tasks[0].workspace_path + "/RESULT.md",
      encoding="utf8",
    ) catch {
      _ => ""
    }
    assert_true(result.contains("完成"))
    let outputs = storage.list_outputs() catch { _ => [] }
    assert_eq(outputs.length(), 1)
    assert_true(app.get_model().items.length() >= 2)
    let last = app.get_model().items[app.get_model().items.length() - 1]
    assert_eq(last.text, "已派出任务。")
    app.dispatch(Msg::OpenOutput(outputs[0].id))
    let mut loaded = false
    for _round = 1; _round <= 100; _round = _round + 1 {
      @async.sleep(20)
      if !app.get_model().output_detail_loading {
        loaded = true
        break
      }
    }
    assert_true(loaded)
    assert_true(app.get_model().output_detail.contains("完成"))
  })
}
