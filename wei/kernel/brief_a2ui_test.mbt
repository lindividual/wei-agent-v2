///|
test "deterministic brief maps to a valid a2ui createSurface envelope" {
  let surface : @kernel.BriefSurface = {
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
  let envelope = @kernel.brief_a2ui_create_surface_json(surface)
  let validation = @kernel.parse_a2ui_message(envelope)
  assert_eq(validation.errors, [])
  match validation.message {
    Some(@kernel.A2uiMessage::CreateSurface(a2ui)) => {
      assert_eq(a2ui.id, "brief")
      assert_true(a2ui.components.length() > 5)
      let title = @kernel.a2ui_path_value(
        a2ui.data_model,
        "/sections/0/entries/0/title",
      )
      assert_eq(title, Some(Json::string("整理周报")))
    }
    _ => fail("expected createSurface")
  }
}

///|
test "deterministic brief a2ui generation preserves empty sections in data only" {
  let surface : @kernel.BriefSurface = { sections: [], }
  let validation = @kernel.parse_a2ui_message(
    @kernel.brief_a2ui_create_surface_json(surface),
  )
  assert_eq(validation.errors, [])
}
