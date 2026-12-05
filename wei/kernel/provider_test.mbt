///|
test "endpoint joining is lenient" {
  assert_eq(
    @kernel.join_endpoint("https://api.deepseek.com"),
    "https://api.deepseek.com/chat/completions",
  )
  assert_eq(
    @kernel.join_endpoint("https://api.deepseek.com/"),
    "https://api.deepseek.com/chat/completions",
  )
  // full endpoint pasted by user: never double-append
  assert_eq(
    @kernel.join_endpoint("https://api.deepseek.com/chat/completions"),
    "https://api.deepseek.com/chat/completions",
  )
  // whitespace tolerated
  assert_eq(
    @kernel.join_endpoint("  https://x.com  "),
    "https://x.com/chat/completions",
  )
}

///|
test "streaming request carries usage opt-in" {
  let c = @kernel.ProviderConfig::new(
    endpoint="https://api.deepseek.com",
    api_key="k",
    model="deepseek-chat",
  )
  let body = @kernel.encode_request(
    c,
    [{ role: "user", content: "hi", }],
    stream=true,
  )
  let s = body.stringify()
  assert_true(s.contains("\"stream\":true"))
  assert_true(s.contains("include_usage"))
  assert_true(s.contains("\"model\":\"deepseek-chat\""))
  // non-streaming omits stream keys
  let oneshot = @kernel.encode_request(c, [], stream=false).stringify()
  assert_false(oneshot.contains("stream"))
}

///|
test "parse content delta" {
  let d = @kernel.parse_chunk(
    "{\"choices\":[{\"delta\":{\"content\":\"你好\"},\"index\":0}]}",
  ).unwrap()
  assert_eq(d.text, "你好")
  assert_eq(d.reasoning, "")
}

///|
test "parse reasoning delta separately" {
  let d = @kernel.parse_chunk(
    "{\"choices\":[{\"delta\":{\"reasoning_content\":\"想想\"}}]}",
  ).unwrap()
  assert_eq(d.reasoning, "想想")
  assert_eq(d.text, "")
}

///|
test "parse usage from final chunk" {
  let d = @kernel.parse_chunk(
    "{\"choices\":[],\"usage\":{\"prompt_tokens\":42,\"completion_tokens\":7}}",
  ).unwrap()
  assert_eq(d.input_tokens, 42)
  assert_eq(d.output_tokens, 7)
}

///|
test "done sentinel and malformed input" {
  assert_true(@kernel.is_done_sentinel("[DONE]"))
  assert_true(@kernel.is_done_sentinel("  [DONE]\n"))
  assert_false(@kernel.is_done_sentinel("data"))
  assert_eq(@kernel.parse_chunk("[DONE]"), None)
  assert_eq(@kernel.parse_chunk("not json"), None)
}

///|
test "empty delta chunk parses to empty" {
  // role-only first chunk is common
  let d = @kernel.parse_chunk(
    "{\"choices\":[{\"delta\":{\"role\":\"assistant\"}}]}",
  ).unwrap()
  assert_eq(d.text, "")
  assert_eq(d.reasoning, "")
}

///|
test "parse streamed tool call fragments and finish reason" {
  let d = @kernel.parse_chunk(
    "{\"choices\":[{\"finish_reason\":\"tool_calls\",\"delta\":{\"tool_calls\":[{\"index\":0,\"id\":\"call_1\",\"function\":{\"name\":\"dispatch_task\",\"arguments\":\"{\\\"title\\\"\"}}]}}]}",
  ).unwrap()
  assert_eq(d.finish_reason, "tool_calls")
  assert_eq(d.tool_calls.length(), 1)
  assert_eq(d.tool_calls[0].id, "call_1")
  assert_eq(d.tool_calls[0].name, "dispatch_task")
  assert_eq(d.tool_calls[0].arguments, "{\"title\"")
}
