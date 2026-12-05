///|
async fn serve_topic_refine_once(group : @async.TaskGroup[Unit]) -> Int32 {
  let server = @http.Server::new(@socket.Addr::parse("127.0.0.1:0"))
  let port = server.addr().port()
  group.spawn_bg(no_wait=true, () => {
    defer server.close()
    let (conn, _addr) = server.accept()
    ignore(conn.drop(100000))
    conn.send_response(200, "OK", extra_headers={
      "Content-Type": "application/json",
    })
    let refinement = Json::object({
      "title": "合同付款风险",
      "summary": "已确认付款节点、违约责任和交付口径三处风险；待补具体金额。",
    }).stringify()
    let payload = Json::object({
      "choices": Json::array([
        Json::object({
          "finish_reason": "stop",
          "message": Json::object({ "role": "assistant", "content": refinement }),
        }),
      ]),
      "usage": Json::object({ "prompt_tokens": 1, "completion_tokens": 1 }),
    }).stringify()
    conn.write(payload)
    conn.end_response()
    conn.close()
  })
  port
}

///|
async test "refine topic uses provider response and replaces durable summary" {
  let storage = @kernel.Storage::open(":memory:")
  let tasks = @kernel.TaskBoard::new(storage, clock=fn() { 1000L })
  let topics = @kernel.TopicBoard::new(storage, clock=fn() { 1000L })
  let first = @kernel.Item::new(
    id="t1",
    kind=@kernel.ItemKind::User,
    text="合同付款节点有哪些风险？",
    created_at_ms=1L,
  )
  let second = @kernel.Item::new(
    id="t2",
    kind=@kernel.ItemKind::Assistant,
    text="付款节点和违约责任需要重点看。",
    created_at_ms=2L,
  )
  storage.insert(first)
  storage.insert(second)
  let topic = topics.create(title="合同", summary="旧摘要")
  ignore(topics.add_range(topic.id, start_item_id="t1", end_item_id="t2"))
  @async.with_task_group(group => {
    let port = serve_topic_refine_once(group)
    let config = @kernel.ProviderConfig::new(
      endpoint="http://127.0.0.1:" + port.to_string(),
      api_key="test-key",
      model="test-model",
    )
    let toolset = @kernel.TaskToolset::new(
      tasks,
      topics=Some(topics),
      config=Some(config),
    )
    let result = toolset.execute_async({
      id: "call-1",
      name: "refine_topic",
      arguments: "{\"topic_id\":\"" + topic.id + "\"}",
    })
    assert_true(result.contains("topic refined"))
  })
  let refined = topics.get(topic.id).unwrap()
  assert_eq(refined.title, "合同付款风险")
  assert_true(refined.summary.contains("三处风险"))
}

///|
async test "refine topic without provider preserves existing summary" {
  let storage = @kernel.Storage::open(":memory:")
  let tasks = @kernel.TaskBoard::new(storage, clock=fn() { 1000L })
  let topics = @kernel.TopicBoard::new(storage, clock=fn() { 1000L })
  let topic = topics.create(title="合同", summary="旧摘要")
  let toolset = @kernel.TaskToolset::new(tasks, topics=Some(topics))
  let result = toolset.execute_async({
    id: "call-1",
    name: "refine_topic",
    arguments: "{\"topic_id\":\"" + topic.id + "\"}",
  })
  assert_true(
    result.contains("not configured") || result.contains("no annotated"),
  )
  assert_eq(topics.get(topic.id).unwrap().summary, "旧摘要")
}
