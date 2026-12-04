///|
test "single event in one chunk" {
  let p = @kernel.SseParser::new()
  let evs = p.feed("data: hello\n\n")
  assert_eq(evs.length(), 1)
  assert_eq(evs[0].data, "hello")
  assert_eq(evs[0].event, "")
}

///|
test "event split across chunks" {
  let p = @kernel.SseParser::new()
  assert_eq(p.feed("data: hel"), [])
  assert_eq(p.feed("lo\n"), [])
  // the blank line completes and dispatches the event
  let evs = p.feed("\n")
  assert_eq(evs.length(), 1)
  assert_eq(evs[0].data, "hello")
  // nothing left to flush
  assert_eq(p.finish(), [])
}

///|
test "split mid-blank-line dispatches on completion" {
  let p = @kernel.SseParser::new()
  assert_eq(p.feed("data: x\n"), [])
  let evs = p.feed("\n")
  assert_eq(evs.length(), 1)
  assert_eq(evs[0].data, "x")
}

///|
test "multi-line data joined with newline" {
  let p = @kernel.SseParser::new()
  let evs = p.feed("data: line1\ndata: line2\n\n")
  assert_eq(evs.length(), 1)
  assert_eq(evs[0].data, "line1\nline2")
}

///|
test "event type and id captured" {
  let p = @kernel.SseParser::new()
  let evs = p.feed("event: message\ndata: x\nid: 42\n\n")
  assert_eq(evs[0].event, "message")
  assert_eq(evs[0].id, "42")
}

///|
test "comments and keep-alives ignored" {
  let p = @kernel.SseParser::new()
  assert_eq(p.feed(": keep-alive\n\n"), [])
  assert_eq(p.feed(":comment\ndata: real\n\n").length(), 1)
}

///|
test "crlf line endings" {
  let p = @kernel.SseParser::new()
  let evs = p.feed("data: a\r\n\r\n")
  assert_eq(evs.length(), 1)
  assert_eq(evs[0].data, "a")
}

///|
test "multiple events in one chunk" {
  let p = @kernel.SseParser::new()
  let evs = p.feed("data: 1\n\ndata: 2\n\ndata: 3\n\n")
  assert_eq(evs.map(fn(e) { e.data }), ["1", "2", "3"])
}

///|
test "finish flushes trailing event without blank line" {
  let p = @kernel.SseParser::new()
  ignore(p.feed("data: last\n"))
  let evs = p.finish()
  assert_eq(evs.length(), 1)
  assert_eq(evs[0].data, "last")
}

///|
test "no space after colon is valid" {
  let p = @kernel.SseParser::new()
  let evs = p.feed("data:tight\n\n")
  assert_eq(evs[0].data, "tight")
}
