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
