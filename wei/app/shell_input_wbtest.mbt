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
