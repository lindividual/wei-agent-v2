///|
/// OpenAI-compatible /chat/completions provider (DeepSeek, OpenRouter, …).
///
/// Pure protocol logic lives here, headless-testable: endpoint joining,
/// request encoding, stream-chunk parsing, retry classification.
/// The async transport is one thin function at the bottom — everything
/// it does is driven by decisions made in pure code.
pub(all) struct ProviderConfig {
  endpoint : String
  api_key : String
  model : String
  temperature : Double
}

///|
pub fn ProviderConfig::new(
  endpoint~ : String,
  api_key~ : String,
  model~ : String,
  temperature~ : Double = 0.2,
) -> ProviderConfig {
  { endpoint, api_key, model, temperature, }
}

///|
/// Lenient endpoint joining: users (and tools) habitually paste the full
/// endpoint. Appending `/chat/completions` again yields a 404 that looks
/// nothing like a joining mistake. Mirrors the reference implementation.
pub fn join_endpoint(base : String) -> String {
  let trimmed = base.trim(chars=" \t\n\r/").to_string()
  if trimmed.has_suffix("/chat/completions") {
    trimmed
  } else {
    trimmed + "/chat/completions"
  }
}

///|
/// A protocol-level message — a projection of stream items into the
/// provider's shape. Distinct from the stored Item on purpose:
/// the wire format must not leak into persistence.
#derive(Eq, Show, Debug)
pub(all) struct ChatMessage {
  role : String
  content : String
}

///|
pub fn encode_request(
  config : ProviderConfig,
  messages : Array[ChatMessage],
  stream~ : Bool,
) -> Json {
  let msgs = messages.map(fn(m) {
    Json::object({ "role": m.role, "content": m.content })
  })
  let body : Map[String, Json] = {
    "model": config.model,
    "temperature": config.temperature,
    "messages": Json::array(msgs),
  }
  if stream {
    body["stream"] = Json::boolean(true)
    // without this, OpenAI/vLLM-style endpoints never report usage
    // in streaming mode — and cost caps silently degrade to estimates
    body["stream_options"] = Json::object({ "include_usage": true })
  }
  Json::object(body)
}

///|
/// Encode already-protocol-shaped messages. Tool rounds need assistant
/// `tool_calls` and role=tool messages, which ChatMessage cannot represent.
pub fn encode_json_request(
  config : ProviderConfig,
  messages : Array[Json],
  stream~ : Bool,
  tools~ : Array[Json] = [],
) -> Json {
  let body : Map[String, Json] = {
    "model": config.model,
    "temperature": config.temperature,
    "messages": Json::array(messages),
  }
  if stream {
    body["stream"] = Json::boolean(true)
    body["stream_options"] = Json::object({ "include_usage": true })
  }
  if tools.length() > 0 {
    body["tools"] = Json::array(tools)
    body["tool_choice"] = "auto"
  }
  Json::object(body)
}

///|
/// One streamed fragment of a tool call. `arguments` is a fragment, not a
/// complete JSON string; callers concatenate fragments by `index`.
#derive(Eq, Show, Debug)
pub(all) struct StreamToolCallDelta {
  index : Int32
  id : String
  name : String
  arguments : String
}

///|
/// What one stream chunk can carry. Reasoning is display-only and never
/// enters the context; usage arrives in the final chunk.
#derive(Eq, Show, Debug)
pub(all) struct StreamDelta {
  text : String
  reasoning : String
  input_tokens : Int32
  output_tokens : Int32
  tool_calls : Array[StreamToolCallDelta]
  finish_reason : String
}

///|
pub fn StreamDelta::empty() -> StreamDelta {
  {
    text: "",
    reasoning: "",
    input_tokens: 0,
    output_tokens: 0,
    tool_calls: [],
    finish_reason: "",
  }
}

///|
fn json_string_field(obj : Map[String, Json], key : String) -> String {
  match obj.get(key) {
    Some(String(v)) => v
    _ => ""
  }
}

///|
/// Parse one SSE `data:` payload. Returns None for non-JSON payloads
/// (including the `[DONE]` sentinel — callers check for it first).
pub fn parse_chunk(payload : String) -> StreamDelta? {
  let json = @json.parse(payload) catch { _ => return None }
  let mut text = ""
  let mut reasoning = ""
  let mut input_tokens = 0
  let mut output_tokens = 0
  let mut finish_reason = ""
  let tool_calls : Array[StreamToolCallDelta] = []
  if json is { "choices": Array(choices), .. } {
    for choice in choices {
      if choice is Object(choice_obj) {
        match choice_obj.get("finish_reason") {
          Some(String(reason)) => finish_reason = reason
          _ => ()
        }
      }
      if choice is { "delta": Object(delta), .. } {
        text = text + json_string_field(delta, "content")
        reasoning = reasoning + json_string_field(delta, "reasoning_content")
        match delta.get("tool_calls") {
          Some(Array(calls)) =>
            for fallback_index, call in calls {
              if call is Object(call_obj) {
                let mut index = fallback_index
                match call_obj.get("index") {
                  Some(Number(n, ..)) => index = n.to_int()
                  _ => ()
                }
                let id = json_string_field(call_obj, "id")
                let mut name = ""
                let mut arguments = ""
                match call_obj.get("function") {
                  Some(Object(function)) => {
                    name = json_string_field(function, "name")
                    arguments = json_string_field(function, "arguments")
                  }
                  _ => ()
                }
                tool_calls.push({ index, id, name, arguments, })
              }
            }
          _ => ()
        }
      }
    }
  }
  if json is { "usage": Object(usage), .. } {
    if usage is { "prompt_tokens": Number(n, ..), .. } {
      input_tokens = n.to_int()
    }
    if usage is { "completion_tokens": Number(n, ..), .. } {
      output_tokens = n.to_int()
    }
  }
  Some({
    text,
    reasoning,
    input_tokens,
    output_tokens,
    tool_calls,
    finish_reason,
  })
}

///|
/// One function/tool call requested by the model. `arguments` is the
/// provider's JSON string, kept unparsed at the protocol boundary.
#derive(Eq, Show, Debug)
pub(all) struct ToolCall {
  id : String
  name : String
  arguments : String
}

///|
/// A non-streaming assistant completion. Tool-using task agents need the
/// whole message before they can act; streaming tool calls would only add
/// transport complexity without changing the execution semantics.
#derive(Eq, Show, Debug)
pub(all) struct ChatCompletion {
  content : String
  tool_calls : Array[ToolCall]
  finish_reason : String
  input_tokens : Int32
  output_tokens : Int32
}

///|
pub fn parse_completion(json : Json) -> ChatCompletion? {
  let mut content = ""
  let mut finish_reason = ""
  let mut input_tokens = 0
  let mut output_tokens = 0
  let tool_calls : Array[ToolCall] = []
  if json is { "choices": Array(choices), .. } && choices.length() > 0 {
    let choice = choices[0]
    if choice is { "finish_reason": String(reason), .. } {
      finish_reason = reason
    }
    if choice is { "message": Object(message), .. } {
      match message.get("content") {
        Some(String(text)) => content = text
        _ => ()
      }
      match message.get("tool_calls") {
        Some(Array(calls)) =>
          for call in calls {
            if call is { "id": String(id), "function": Object(function), .. } {
              let name = json_string_field(function, "name")
              let arguments = json_string_field(function, "arguments")
              tool_calls.push({ id, name, arguments, })
            }
          }
        _ => ()
      }
    }
  }
  if json is { "usage": Object(usage), .. } {
    if usage is { "prompt_tokens": Number(n, ..), .. } {
      input_tokens = n.to_int()
    }
    if usage is { "completion_tokens": Number(n, ..), .. } {
      output_tokens = n.to_int()
    }
  }
  Some({ content, tool_calls, finish_reason, input_tokens, output_tokens, })
}

///|
pub fn encode_tool_request(
  config : ProviderConfig,
  messages : Array[Json],
  tools : Array[Json],
) -> Json {
  Json::object({
    "model": config.model,
    "temperature": config.temperature,
    "messages": Json::array(messages),
    "tools": Json::array(tools),
    "tool_choice": "auto",
  })
}

///|
/// Run one non-streaming tool-capable completion. The request body is
/// constructed here so the provider boundary remains the only place that
/// knows the wire shape.
pub async fn chat_completion(
  config : ProviderConfig,
  messages : Array[Json],
  tools : Array[Json],
  jitter_ms~ : Int32 = 0,
) -> ChatCompletion raise ProviderError {
  let body = encode_tool_request(config, messages, tools)
  let json = post_chat_json(config, body, jitter_ms~)
  match parse_completion(json) {
    Some(completion) => completion
    None => raise Transport("provider response did not contain a completion")
  }
}

///|
pub fn is_done_sentinel(payload : String) -> Bool {
  payload.trim(chars=" \t\r\n") == "[DONE]"
}
