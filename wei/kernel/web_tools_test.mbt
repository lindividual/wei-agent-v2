///|
test "fetch url validation rejects local and credentialed urls" {
  assert_true(
    @kernel.fetch_url_validation_error("http://127.0.0.1:8000/").contains(
      "ip literal",
    ),
  )
  assert_true(
    @kernel.fetch_url_validation_error("https://localhost/").contains(
      "local hostnames",
    ),
  )
  assert_true(
    @kernel.fetch_url_validation_error("https://user@example.com/").contains(
      "credentials",
    ),
  )
  assert_true(
    @kernel.fetch_url_validation_error("ftp://example.com/").contains(
      "http and https",
    ),
  )
  assert_eq(@kernel.fetch_url_validation_error("https://example.com/a?q=1"), "")
}

///|
test "html extraction skips script and keeps readable text" {
  let text = @kernel.html_to_text(
    "<html><style>bad-style</style><body><h1>标题</h1><p>你好 <b>世界</b></p><script>bad()</script><p>第二段</p></body></html>",
  )
  assert_true(text.contains("标题"))
  assert_true(text.contains("你好 世界"))
  assert_true(text.contains("第二段"))
  assert_false(text.contains("bad()"))
  assert_false(text.contains("bad-style"))
}

///|
async test "fetch url tool reads a capped text response" {
  @async.with_task_group(group => {
    let server = @http.Server::new(@socket.Addr::parse("127.0.0.1:0"))
    let port = server.addr().port()
    group.spawn_bg(no_wait=true, () => {
      defer server.close()
      let (conn, _addr) = server.accept()
      ignore(conn.read_request())
      ignore(conn.read_all().text())
      conn.send_response(200, "OK", extra_headers={
        "Content-Type": "text/html; charset=utf-8",
      })
      conn.write(
        "<html><body><h1>获取成功</h1><p>正文内容</p><script>ignore()</script></body></html>",
      )
      conn.end_response()
      conn.close()
    })
    let result = @kernel.fetch_url_tool_result(
      "http://127.0.0.1:" + port.to_string() + "/",
      allow_private=true,
    )
    assert_true(result.contains("\"ok\":true"))
    assert_true(result.contains("获取成功"))
    assert_true(result.contains("正文内容"))
    assert_false(result.contains("ignore()"))
  })
}
