///|
test "active input key follows search and rename intent before frame pull" {
  let app = WeiApp::new(None)
  assert_eq(active_input_key(app), "")
  app.canvas.dispatch(Msg::ActivateSearch)
  assert_eq(active_input_key(app), "global-search")
  app.canvas.dispatch(Msg::CloseSearch)
  let topics = [
    @kernel.Topic::{
      id: "t1",
      title: "合同",
      summary: "",
      status: @kernel.TopicStatus::Active,
      created_at_ms: 1L,
      updated_at_ms: 1L,
    },
  ]
  app.canvas.dispatch(Msg::TopicsLoaded(topics))
  app.canvas.dispatch(Msg::OpenTopic("t1"))
  app.canvas.dispatch(Msg::BeginRenameTopic)
  assert_eq(active_input_key(app), "rename-topic")
}

///|
test "shell tap routes click messages through effect-aware dispatch" {
  let app = WeiApp::new(None)
  let topic : @kernel.Topic = {
    id: "t1",
    title: "合同",
    summary: "",
    status: @kernel.TopicStatus::Active,
    created_at_ms: 1L,
    updated_at_ms: 1L,
  }
  app.canvas.dispatch(Msg::TopicsLoaded([topic]))
  app.canvas.dispatch(Msg::SelectView(AppView::Topics))
  app.canvas.dispatch(Msg::OpenTopic("t1"))
  fn measure(
    text : String,
    size : Double,
    _b : Bool,
    _w : Double,
  ) -> (Double, Double) {
    (text.length().to_double() * size * 0.5, size * 1.4)
  }
  let frame = app.canvas.render(520.0, measure, height=680.0)
  let mut hit : (Double, Double)? = None
  for cmd in frame.commands {
    if cmd is @core.DrawCmd::TextCmd(text="精炼", x~, y~, ..) {
      hit = Some((x, y))
    }
  }
  guard hit is Some((x, y)) else { fail("missing refine button") }
  let shell = WeiShellApp::new(app)
  @shell.ShellApp::tap(shell, x + 1.0, y + 1.0)
  assert_eq(app.get_model().notice, "话题精炼运行时尚未配置。")
}

///|
test "page scroll key isolates search from detail pages" {
  let base = AppModel::new()
  assert_eq(page_scroll_key(base), "brief")
  let searching = { ..base, search_active: true, }
  assert_eq(page_scroll_key(searching), "search")
  let detail = {
    ..searching,
    search_active: false,
    active_view: AppView::Tasks,
    selected_task: Some("t1"),
    selected_workspace_task: Some("t1"),
    selected_workspace_path: Some("RESULT.md"),
  }
  assert_eq(page_scroll_key(detail), "workspace:t1:RESULT.md")
}
