///|
fn agent_base() -> (@kernel.BriefSurface, @kernel.A2uiSurface) raise {
  let semantic : @kernel.BriefSurface = {
    sections: [
      {
        id: "active",
        title: "正在推进",
        entries: [
          {
            id: "task:t1",
            kind: "task",
            ref_id: "t1",
            title: "整理周报",
            body: "收集本周产出",
            status: "执行中",
          },
        ],
      },
    ],
  }
  let parsed = @kernel.parse_a2ui_message(
    @kernel.brief_a2ui_create_surface_json(semantic),
  )
  guard parsed.message is Some(@kernel.A2uiMessage::CreateSurface(base)) else {
    fail("base surface")
  }
  (semantic, base)
}

///|
test "brief agent accepts markdown-fenced update batch and previews it" {
  let (_semantic, base) = agent_base()
  let response = "```json\n[{\"version\":\"1.0\",\"updateDataModel\":{\"surfaceId\":\"brief\",\"path\":\"/sections/0/title\",\"value\":\"优先处理\"}}]\n```"
  let patch = @kernel.parse_brief_agent_response(response, base)
  assert_eq(patch.errors, [])
  assert_eq(patch.envelopes.length(), 1)
  let title = @kernel.a2ui_path_value(
    patch.surface.unwrap().data_model,
    "/sections/0/title",
  )
  assert_eq(title, Some(Json::string("优先处理")))
  assert_eq(
    @kernel.a2ui_path_value(base.data_model, "/sections/0/title"),
    Some(Json::string("正在推进")),
  )
}

///|
test "brief agent rejects create delete and nonexistent paths" {
  let (_semantic, base) = agent_base()
  let create = "[{\"version\":\"1.0\",\"createSurface\":{\"surfaceId\":\"brief\",\"catalogId\":\"https://wei.agent/a2ui/catalogs/native/v1.json\",\"components\":[{\"id\":\"root\",\"component\":\"Column\",\"children\":[]}]}}]"
  assert_true(
    @kernel.parse_brief_agent_response(create, base).errors.length() > 0,
  )
  let missing = "[{\"version\":\"1.0\",\"updateDataModel\":{\"surfaceId\":\"brief\",\"path\":\"/sections/9/title\",\"value\":\"坏\"}}]"
  let patch = @kernel.parse_brief_agent_response(missing, base)
  assert_true(patch.errors.length() > 0)
  assert_true(patch.surface is None)
}

///|
test "surface snapshots round-trip through validation" {
  let (_semantic, base) = agent_base()
  let snapshot = @kernel.a2ui_surface_create_json(base)
  let parsed = @kernel.parse_a2ui_message(snapshot)
  assert_eq(parsed.errors, [])
  assert_true(parsed.message is Some(@kernel.A2uiMessage::CreateSurface(_)))
}

///|
test "brief agent prompt states the patch-only contract" {
  let (semantic, base) = agent_base()
  let messages = @kernel.brief_agent_request_messages(semantic, base)
  assert_eq(messages.length(), 2)
  assert_true(
    messages[0].content.contains(
      "只允许 updateDataModel 或 updateComponents",
    ),
  )
  assert_true(messages[1].content.contains("当前 A2UI surface"))
}

///|
async fn serve_brief_patch_once(group : @async.TaskGroup[Unit]) -> Int32 {
  let server = @http.Server::new(@socket.Addr::parse("127.0.0.1:0"))
  let port = server.addr().port()
  group.spawn_bg(no_wait=true, () => {
    defer server.close()
    let (conn, _addr) = server.accept()
    ignore(conn.drop(100000))
    conn.send_response(200, "OK", extra_headers={
      "Content-Type": "application/json",
    })
    let patch_text = "[{\"version\":\"1.0\",\"updateDataModel\":{\"surfaceId\":\"brief\",\"path\":\"/sections/0/title\",\"value\":\"本周重点\"}}]"
    let payload = Json::object({
      "choices": Json::array([
        Json::object({
          "finish_reason": "stop",
          "message": Json::object({ "role": "assistant", "content": patch_text }),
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
async test "brief agent generates validated patch through provider transport" {
  let (semantic, base) = agent_base()
  @async.with_task_group(group => {
    let port = serve_brief_patch_once(group)
    let config = @kernel.ProviderConfig::new(
      endpoint="http://127.0.0.1:" + port.to_string(),
      api_key="test-key",
      model="test-model",
    )
    let patch = @kernel.BriefAgent::new(config).generate(semantic, base)
    assert_eq(patch.errors, [])
    assert_eq(patch.envelopes.length(), 1)
    assert_eq(
      @kernel.a2ui_path_value(
        patch.surface.unwrap().data_model,
        "/sections/0/title",
      ),
      Some(Json::string("本周重点")),
    )
  })
}

///|
test "brief agent patch to missing empty-brief data is rejected" {
  let semantic : @kernel.BriefSurface = { sections: [], }
  let parsed = @kernel.parse_a2ui_message(
    @kernel.brief_a2ui_create_surface_json(semantic),
  )
  assert_eq(parsed.errors, [])
  guard parsed.message is Some(@kernel.A2uiMessage::CreateSurface(base)) else {
    fail("base")
  }
  let patch = @kernel.parse_brief_agent_response(
    "[{\"version\":\"1.0\",\"updateDataModel\":{\"surfaceId\":\"brief\",\"path\":\"/sections/0/title\",\"value\":\"本周重点\"}}]",
    base,
  )
  assert_true(patch.errors.length() > 0)
  assert_true(patch.surface is None)
}

///|
async test "live brief agent smoke obeys patch contract when key is provided" {
  match @sys.get_env_var("WEI_LIVE_API_KEY") {
    None => ()
    Some(key) => {
      let semantic : @kernel.BriefSurface = {
        sections: [
          {
            id: "active",
            title: "x",
            entries: [
              {
                id: "task:t1",
                kind: "task",
                ref_id: "t1",
                title: "整理周报",
                body: "收集本周产出",
                status: "执行中",
              },
            ],
          },
        ],
      }
      let parsed = @kernel.parse_a2ui_message(
        @kernel.brief_a2ui_create_surface_json(semantic),
      )
      guard parsed.message is Some(@kernel.A2uiMessage::CreateSurface(base)) else {
        fail("base surface")
      }
      let config = @kernel.ProviderConfig::new(
        endpoint="https://api.deepseek.com",
        api_key=key,
        model="deepseek-chat",
      )
      let patch = @kernel.BriefAgent::new(config).generate(semantic, base)
      assert_eq(patch.errors, [])
    }
  }
}
