///|
/// OpenAI-compatible wire codec (OpenAI, DeepSeek, Workers AI compat,
/// most gateways). Transport stays in the host; encoding and decoding are
/// here so every Deng agent parses providers the same way.
pub fn message_json(m : Message) -> Json {
  let obj : Map[String, Json] = { "role": Json::string(m.role.wire()) }
  if m.tool_calls.length() > 0 {
    obj["content"] = if m.content == "" {
      Json::null()
    } else {
      Json::string(m.content)
    }
    obj["tool_calls"] = Json::array(
      m.tool_calls.map(c => {
        "id": c.id,
        "type": "function",
        "function": { "name": c.name, "arguments": c.arguments },
      }),
    )
    if m.reasoning != "" {
      obj["reasoning_content"] = Json::string(m.reasoning)
    }
  } else {
    obj["content"] = Json::string(m.content)
  }
  if m.role == Tool {
    obj["tool_call_id"] = Json::string(m.tool_call_id)
  }
  Json::object(obj)
}

///|
pub fn encode_request(
  model~ : String,
  messages : Array[Message],
  tools~ : Array[Json] = [],
  stream~ : Bool = false,
  max_tokens~ : Int32 = 0,
  temperature~ : Double? = None,
) -> Json {
  let body : Map[String, Json] = {
    "model": Json::string(model),
    "messages": Json::array(messages.map(message_json)),
  }
  if tools.length() > 0 {
    body["tools"] = Json::array(tools)
    body["tool_choice"] = "auto"
  }
  if stream {
    body["stream"] = true
    body["stream_options"] = { "include_usage": true }
  }
  if max_tokens > 0 {
    body["max_tokens"] = Json::number(max_tokens.to_double())
  }
  if temperature is Some(t) {
    body["temperature"] = Json::number(t)
  }
  Json::object(body)
}

///|
fn str_field(m : Map[String, Json], key : String) -> String {
  match m.get(key) {
    Some(String(s)) => s
    _ => ""
  }
}

///|
fn int_field(m : Map[String, Json], key : String) -> Int64 {
  match m.get(key) {
    Some(Number(n, ..)) => n.to_int64()
    _ => 0L
  }
}

///|
fn usage_of(root : Map[String, Json]) -> Usage {
  match root.get("usage") {
    Some(Object(u)) =>
      {
        input: int_field(u, "prompt_tokens"),
        output: int_field(u, "completion_tokens"),
      }
    _ => Usage::zero()
  }
}

///|
fn arguments_text(f : Map[String, Json]) -> String {
  match f.get("arguments") {
    Some(String(s)) => if s == "" { "{}" } else { s }
    Some(Object(_) as o) => o.stringify()
    _ => "{}"
  }
}

///|
/// Decode a non-streaming completion body. Error bodies (`{"error":...}`)
/// and empty `choices` are failures, never empty successes.
pub fn parse_completion(body : Json) -> Result[ModelTurn, String] {
  guard body is Object(root) else { return Err("completion is not an object") }
  if root.get("error") is Some(err) {
    let message = match err {
      Object(e) => str_field(e, "message")
      String(s) => s
      _ => ""
    }
    return Err(if message == "" { "provider error" } else { message })
  }
  guard root.get("choices") is Some(Array(choices)) && choices.length() > 0 else {
    return Err("completion has no choices")
  }
  guard choices[0] is Object(c0) && c0.get("message") is Some(Object(msg)) else {
    return Err("completion choice has no message")
  }
  let calls = []
  if msg.get("tool_calls") is Some(Array(tcs)) {
    for i, tc in tcs {
      if tc is Object(t) && t.get("function") is Some(Object(f)) {
        let name = str_field(f, "name")
        if name != "" {
          let id = str_field(t, "id")
          calls.push({
            id: if id == "" {
              "call_" + i.to_string()
            } else {
              id
            },
            name,
            arguments: arguments_text(f),
          })
        }
      }
    }
  }
  Ok({
    text: str_field(msg, "content"),
    reasoning: str_field(msg, "reasoning_content"),
    calls,
    usage: usage_of(root),
    finish_reason: str_field(c0, "finish_reason"),
  })
}

///|
/// Streaming accumulator: feed decoded SSE `data:` JSON chunks, then
/// `finish()`. Tool-call fragments merge by `index`.
pub struct StreamAccumulator {
  mut text : String
  mut reasoning : String
  ids : Array[String]
  names : Array[String]
  args : Array[String]
  mut usage : Usage
  mut finish_reason : String
  mut error : String
}

///|
pub fn StreamAccumulator::new() -> StreamAccumulator {
  {
    text: "",
    reasoning: "",
    ids: [],
    names: [],
    args: [],
    usage: Usage::zero(),
    finish_reason: "",
    error: "",
  }
}

///|
/// Returns the text delta of this chunk (for live UI), if any.
pub fn StreamAccumulator::feed(
  self : StreamAccumulator,
  chunk : Json,
) -> String {
  guard chunk is Object(root) else { return "" }
  if root.get("error") is Some(err) {
    self.error = match err {
      Object(e) => str_field(e, "message")
      String(s) => s
      _ => "provider stream error"
    }
    return ""
  }
  let u = usage_of(root)
  if u != Usage::zero() {
    self.usage = u
  }
  guard root.get("choices") is Some(Array(choices)) && choices.length() > 0 else {
    return ""
  }
  guard choices[0] is Object(c0) else { return "" }
  let fr = str_field(c0, "finish_reason")
  if fr != "" {
    self.finish_reason = fr
  }
  guard c0.get("delta") is Some(Object(delta)) else { return "" }
  let text = str_field(delta, "content")
  self.text = self.text + text
  self.reasoning = self.reasoning + str_field(delta, "reasoning_content")
  if delta.get("tool_calls") is Some(Array(tcs)) {
    for tc in tcs {
      guard tc is Object(t) else { continue }
      let index = int_field(t, "index").to_int()
      while self.ids.length() <= index {
        self.ids.push("")
        self.names.push("")
        self.args.push("")
      }
      let id = str_field(t, "id")
      if id != "" {
        self.ids[index] = id
      }
      if t.get("function") is Some(Object(f)) {
        self.names[index] = self.names[index] + str_field(f, "name")
        self.args[index] = self.args[index] + str_field(f, "arguments")
      }
    }
  }
  text
}

///|
pub fn StreamAccumulator::finish(
  self : StreamAccumulator,
) -> Result[ModelTurn, String] {
  if self.error != "" {
    return Err(self.error)
  }
  let calls = []
  for i in 0..<self.names.length() {
    if self.names[i] != "" {
      calls.push({
        id: if self.ids[i] == "" {
          "call_" + i.to_string()
        } else {
          self.ids[i]
        },
        name: self.names[i],
        arguments: if self.args[i] == "" {
          "{}"
        } else {
          self.args[i]
        },
      })
    }
  }
  if self.text == "" && calls.length() == 0 && self.finish_reason == "" {
    return Err("stream ended without content")
  }
  Ok({
    text: self.text,
    reasoning: self.reasoning,
    calls,
    usage: self.usage,
    finish_reason: self.finish_reason,
  })
}
