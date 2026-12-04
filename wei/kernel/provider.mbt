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
/// What one stream chunk can carry. Reasoning is display-only and never
/// enters the context; usage arrives in the final chunk.
#derive(Eq, Show, Debug)
pub(all) struct StreamDelta {
  text : String
  reasoning : String
  input_tokens : Int32
  output_tokens : Int32
}

///|
pub fn StreamDelta::empty() -> StreamDelta {
  { text: "", reasoning: "", input_tokens: 0, output_tokens: 0, }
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
  if json is { "choices": Array(choices), .. } {
    for choice in choices {
      if choice is { "delta": Object(delta), .. } {
        text = text + json_string_field(delta, "content")
        reasoning = reasoning + json_string_field(delta, "reasoning_content")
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
  Some({ text, reasoning, input_tokens, output_tokens, })
}

///|
pub fn is_done_sentinel(payload : String) -> Bool {
  payload.trim(chars=" \t\r\n") == "[DONE]"
}
