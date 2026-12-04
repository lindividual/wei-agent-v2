///|
/// End-to-end transport verification: a local server emits canned SSE,
/// the real client stack reads it. No mocks — the point is exercising
/// the actual HTTP/TCP/chunking path the production code will take.

///|
/// Serve exactly one request with a canned SSE stream, written in
/// fragments to exercise the parser's chunk-boundary handling.
async fn serve_sse_once(
  group : @async.TaskGroup[Unit],
  fragments : Array[String],
  status~ : Int32 = 200,
) -> Int32 {
  let server = @http.Server::new(@socket.Addr::parse("127.0.0.1:0"))
  let port = server.addr().port()
  group.spawn_bg(no_wait=true, () => {
    defer server.close()
    let (conn, _addr) = server.accept()
    // read the request headers+body, then respond
    ignore(conn.drop(100000))
    conn.send_response(status, "OK", extra_headers={
      "Content-Type": "text/event-stream",
    })
    for frag in fragments {
      conn.write(frag)
      conn.flush()
      @async.sleep(5)
    }
    conn.end_response()
    conn.close()
  })
  port
}

///|
fn test_config(port : Int32) -> @kernel.ProviderConfig {
  @kernel.ProviderConfig::new(
    endpoint="http://127.0.0.1:" + port.to_string(),
    api_key="test-key",
    model="test-model",
  )
}

///|
async test "stream_chat end-to-end: deltas in order, usage captured" {
  let texts : Array[String] = []
  let usages : Array[(Int32, Int32)] = []
  let fragments = [
    "data: {\"choices\":[{\"delta\":{\"content\":\"你\"}}]}\n\n", "data: {\"choices\":[{\"delta\":{\"content\":\"好\"}}]}\n",
    "\n", "data: {\"choices\":[],\"usage\":{\"prompt_tokens\":10,\"completion_tokens\":2}}\n\n",
    "data: [DONE]\n\n",
  ]
  @async.with_task_group(group => {
    let port = serve_sse_once(group, fragments)
    let sink = @kernel.StreamSink::new(on_text=t => texts.push(t), on_usage=(
      i,
      o,
    ) => usages.push((i, o)))
    @kernel.stream_chat(
      test_config(port),
      [{ role: "user", content: "hi", }],
      sink,
    ) catch {
      e => fail("stream_chat raised: " + Show::to_string(e))
    }
  })
  assert_eq(texts, ["你", "好"])
  assert_eq(usages, [(10, 2)])
}
