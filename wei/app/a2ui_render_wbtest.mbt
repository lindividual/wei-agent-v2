///|
test "native renderer accepts validated deterministic brief surface" {
  let brief : @kernel.BriefSurface = {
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
  let validation = @kernel.parse_a2ui_message(
    @kernel.brief_a2ui_create_surface_json(brief),
  )
  assert_eq(validation.errors, [])
  match validation.message {
    Some(@kernel.A2uiMessage::CreateSurface(surface)) => {
      let node = render_a2ui_surface(surface)
      ignore(node)
    }
    _ => fail("expected createSurface")
  }
}

///|
test "a2ui open actions map to projection navigation messages" {
  let data = Json::object({})
  fn action(name : String, key : String, value : String) -> Json {
    let context : Map[String, Json] = {}
    context[key] = Json::string(value)
    Json::object({
      "event": Json::object({ "name": name, "context": Json::object(context) }),
    })
  }
  match action_message(Some(action("open_task", "task_id", "t1")), data, None) {
    Msg::OpenTask(id) => assert_eq(id, "t1")
    _ => fail("expected OpenTask")
  }
  match
    action_message(Some(action("open_topic", "topic_id", "topic1")), data, None) {
    Msg::OpenTopic(id) => assert_eq(id, "topic1")
    _ => fail("expected OpenTopic")
  }
  match
    action_message(Some(action("open_output", "output_id", "out1")), data, None) {
    Msg::OpenOutput(id) => assert_eq(id, "out1")
    _ => fail("expected OpenOutput")
  }
}
