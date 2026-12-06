///|
async fn serve_runtime_brief_patch(
  group : @async.TaskGroup[Unit],
  requests : Array[String],
) -> Int32 {
  let server = @http.Server::new(@socket.Addr::parse("127.0.0.1:0"))
  let port = server.addr().port()
  group.spawn_bg(no_wait=true, () => {
    defer server.close()
    let (conn, _addr) = server.accept()
    requests.push("accepted")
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
    }).stringify()
    conn.write(payload)
    conn.end_response()
    conn.close()
  })
  port
}

///|
async test "runtime applies brief agent patch and persists final surface" {
  let storage = @kernel.Storage::open(":memory:")
  let projector = @kernel.BriefProjector::new(storage, clock=fn() { 1000L })
  @async.with_task_group(group => {
    let requests : Array[String] = []
    let port = serve_runtime_brief_patch(group, requests)
    let config = @kernel.ProviderConfig::new(
      endpoint="http://127.0.0.1:" + port.to_string(),
      api_key="test-key",
      model="test-model",
    )
    let app = WeiApp::new(
      None,
      briefs=Some(projector),
      brief_agent=Some(@kernel.BriefAgent::new(config)),
      task_group=Some(group),
    )
    refresh_brief_snapshot(app)
    let mut applied = false
    for _round = 1; _round <= 30; _round = _round + 1 {
      @async.sleep(20)
      match app.get_model().brief_a2ui {
        Some(surface) =>
          if @kernel.a2ui_path_value(surface.data_model, "/sections/0/title") ==
            Some(Json::string("本周重点")) {
            applied = true
            break
          }
        None => ()
      }
    }
    assert_eq(requests.length(), 1)
    assert_eq(app.get_model().notice, "")
    assert_true(applied)
    match storage.latest_brief_revision() {
      Some(revision) =>
        assert_true(revision.surface_json.contains("本周重点"))
      None => fail("missing brief revision")
    }
    let restarted = WeiApp::new(None, briefs=Some(projector))
    refresh_brief_snapshot(restarted)
    match restarted.get_model().brief_a2ui {
      Some(surface) =>
        assert_eq(
          @kernel.a2ui_path_value(surface.data_model, "/sections/0/title"),
          Some(Json::string("本周重点")),
        )
      None => fail("restart did not restore brief surface")
    }
  })
}
