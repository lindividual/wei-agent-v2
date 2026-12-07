///|
fn sample_tools() -> Toolset {
  Toolset::new([
    {
      name: "quote",
      description: "读行情",
      params: {
        "type": "object",
        "properties": { "id": { "type": "string" } },
        "required": ["id"],
      },
      risk: Read,
      idempotency: Pure,
    },
    {
      name: "reply",
      description: "发言",
      params: {
        "type": "object",
        "properties": { "text": { "type": "string" } },
        "required": ["text"],
      },
      risk: Draft,
      idempotency: Once,
    },
    {
      name: "transfer",
      description: "转账",
      params: { "type": "object" },
      risk: Fund,
      idempotency: Once,
    },
  ])
}

///|
fn call(id : String, name : String, args : String) -> ToolCall {
  { id, name, arguments: args, }
}

///|
fn turn_with(calls : Array[ToolCall]) -> ModelTurn {
  {
    text: "",
    reasoning: "",
    calls,
    usage: { input: 10L, output: 2L, },
    finish_reason: "tool_calls",
  }
}

///|
test "fund tools are never visible or callable" {
  let tools = sample_tools()
  let names = tools.visible(max_risk=Fund).specs.map(s => s.name)
  assert_eq(names, ["quote", "reply"])
  assert_true(tools.validate(call("1", "transfer", "{}")) is Some(_))
}

///|
test "validation reports shape errors" {
  let tools = sample_tools()
  assert_eq(tools.validate(call("1", "quote", "{\"id\":\"BTC\"}")), None)
  assert_eq(
    tools.validate(call("1", "quote", "{}")),
    Some("missing required argument: id"),
  )
  assert_eq(
    tools.validate(call("1", "quote", "{\"id\":1}")),
    Some("argument id must be string"),
  )
  assert_eq(
    tools.validate(call("1", "quote", "[")),
    Some("arguments must be a JSON object"),
  )
  assert_eq(tools.validate(call("1", "nope", "{}")), Some("unknown tool: nope"))
}

///|
test "text is final: tools then answer" {
  let tools = sample_tools()
  let (e, first) = Engine::begin(Policy::new(), system="sys", input="hi")
  assert_eq(first, [CallModel])
  let acts = e.on_model(
    turn_with([call("a", "quote", "{\"id\":\"BTC\"}"), call("b", "quote", "{}")]),
    tools,
  )
  // invalid call is answered in-core, only the valid one reaches the host
  assert_eq(acts, [RunTool(call("a", "quote", "{\"id\":\"BTC\"}"))])
  assert_eq(e.on_tool_result("a", true, "{\"mid\":1}"), [CallModel])
  let roles = e.messages.map(m => m.role.wire())
  assert_eq(roles, ["system", "user", "assistant", "tool", "tool"])
  match e.on_model(ModelTurn::text_only("done"), tools) {
    [End(o)] => {
      assert_eq(o.reason, Answered)
      assert_eq(o.text, "done")
      assert_eq(o.usage.input, 10L)
      assert_eq(o.executed, ["quote"])
    }
    _ => fail("expected end")
  }
}

///|
test "reply tool: text is a draft, nudge once then silent" {
  let tools = sample_tools()
  let (e, _) = Engine::begin(
    Policy::new(completion=ReplyTool("reply")),
    system="sys",
    input="hi",
  )
  assert_eq(e.on_model(ModelTurn::text_only("draft"), tools), [CallModel])
  match e.on_model(ModelTurn::text_only("draft again"), tools) {
    [End(o)] => assert_eq(o.reason, Silent)
    _ => fail("expected silent end")
  }
}

///|
test "reply tool success ends with reply text" {
  let tools = sample_tools()
  let (e, _) = Engine::begin(
    Policy::new(completion=ReplyTool("reply")),
    system="sys",
  )
  let c = call("r", "reply", "{\"text\":\"你好\"}")
  assert_eq(e.on_model(turn_with([c]), tools), [RunTool(c)])
  match e.on_tool_result("r", true, "{\"ok\":true}") {
    [End(o)] => {
      assert_eq(o.reason, Answered)
      assert_eq(o.text, "你好")
    }
    _ => fail("expected answered")
  }
}

///|
test "max turns and steering" {
  let tools = sample_tools()
  let (e, _) = Engine::begin(Policy::new(max_turns=1), system="sys", input="go")
  let c = call("a", "quote", "{\"id\":\"ETH\"}")
  let _ = e.on_model(turn_with([c]), tools)
  e.steer("改成 SOL")
  match e.on_tool_result("a", true, "{}") {
    [End(o)] => assert_eq(o.reason, MaxTurns)
    _ => fail("expected max turns")
  }
  let (e2, _) = Engine::begin(Policy::new(), system="sys", input="go")
  let _ = e2.on_model(turn_with([c]), tools)
  e2.steer("改成 SOL")
  assert_eq(e2.on_tool_result("a", true, "{}"), [CallModel])
  assert_eq(
    e2.messages[e2.messages.length() - 1].content,
    "执行中插话：改成 SOL",
  )
  assert_eq(e2.messages[e2.messages.length() - 2].role, Tool)
}

///|
test "openai codec roundtrip" {
  let body : Json = {
    "choices": [
      {
        "message": {
          "content": "",
          "tool_calls": [
            {
              "id": "x",
              "function": { "name": "quote", "arguments": "{\"id\":\"BTC\"}" },
            },
          ],
        },
        "finish_reason": "tool_calls",
      },
    ],
    "usage": { "prompt_tokens": 7, "completion_tokens": 3 },
  }
  let turn = parse_completion(body).unwrap()
  assert_eq(turn.calls, [call("x", "quote", "{\"id\":\"BTC\"}")])
  assert_eq(turn.usage, { input: 7L, output: 3L, })
  assert_true(
    parse_completion({ "error": { "message": "bad key" } }) is Err("bad key"),
  )
  let req = encode_request(model="m", [Message::text(User, "hi")], stream=true)
  assert_eq(
    req.stringify(),
    "{\"model\":\"m\",\"messages\":[{\"role\":\"user\",\"content\":\"hi\"}],\"stream\":true,\"stream_options\":{\"include_usage\":true}}",
  )
}

///|
test "stream accumulator merges tool call fragments" {
  let acc = StreamAccumulator::new()
  let _ = acc.feed({ "choices": [{ "delta": { "content": "看" } }] })
  let _ = acc.feed({
    "choices": [
      {
        "delta": {
          "tool_calls": [
            {
              "index": 0,
              "id": "c",
              "function": { "name": "quote", "arguments": "{\"id\"" },
            },
          ],
        },
      },
    ],
  })
  let _ = acc.feed({
    "choices": [
      {
        "delta": {
          "tool_calls": [
            { "index": 0, "function": { "arguments": ":\"BTC\"}" } },
          ],
        },
        "finish_reason": "tool_calls",
      },
    ],
  })
  let turn = acc.finish().unwrap()
  assert_eq(turn.text, "看")
  assert_eq(turn.calls, [call("c", "quote", "{\"id\":\"BTC\"}")])
}

///|
test "prompt sections split by stability" {
  let a = assemble([
    Section::stable("身份", "你是 Deng"),
    Section::dynamic("今天", "2026-12-07"),
    Section::stable("记忆", "  "),
    Section::stable("规则", "abcdef", max_chars=3),
  ])
  assert_eq(a.system, "## 身份\n你是 Deng\n\n## 规则\nabc…")
  assert_eq(a.context, "## 今天\n2026-12-07")
}

///|
test "budget helpers" {
  assert_eq(estimate_tokens("abcde"), 2)
  assert_eq(history_window(20, 0), 1)
  assert_eq(history_window(20, 50), 20)
  let h = [
    Message::text(User, "a".repeat(40)),
    Message::tool_result("x", "b".repeat(40)),
    Message::text(Assistant, "c".repeat(8)),
  ]
  // budget fits last two, but must not start on an orphan tool result
  assert_eq(fit_history(h, 30).map(m => m.role), [Assistant])
}
