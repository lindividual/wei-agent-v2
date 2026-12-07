///|
/// Deng's agent framework: the shared, host-neutral agent core.
///
/// Everything in this package is pure: no clock, no network, no storage,
/// no platform FFI. Hosts (Wei on native, Dengs Wallet and Mado on
/// Cloudflare Workers) own transport, persistence and tool side effects;
/// the core owns every decision about the loop, so the same rules are
/// pinned by `moon test` on every target.

///|
#derive(Eq, Debug)
pub(all) enum Role {
  System
  User
  Assistant
  Tool
}

///|
pub fn Role::wire(self : Role) -> String {
  match self {
    System => "system"
    User => "user"
    Assistant => "assistant"
    Tool => "tool"
  }
}

///|
pub fn Role::of_wire(s : String) -> Role? {
  match s {
    "system" => Some(System)
    "user" => Some(User)
    "assistant" => Some(Assistant)
    "tool" => Some(Tool)
    _ => None
  }
}

///|
/// `arguments` is the model's original JSON text. It is echoed back
/// verbatim; re-serializing it makes provider transcripts harder to audit.
#derive(Eq, Debug)
pub(all) struct ToolCall {
  id : String
  name : String
  arguments : String
}

///|
/// One chat message in OpenAI-compatible shape. `reasoning` must be echoed
/// back on assistant tool-call messages for thinking models.
#derive(Eq, Debug)
pub(all) struct Message {
  role : Role
  content : String
  tool_calls : Array[ToolCall]
  tool_call_id : String
  reasoning : String
}

///|
pub fn Message::text(role : Role, content : String) -> Message {
  { role, content, tool_calls: [], tool_call_id: "", reasoning: "", }
}

///|
pub fn Message::tool_result(call_id : String, content : String) -> Message {
  { role: Tool, content, tool_calls: [], tool_call_id: call_id, reasoning: "", }
}

///|
#derive(Eq, Debug)
pub(all) struct Usage {
  input : Int64
  output : Int64
}

///|
pub fn Usage::zero() -> Usage {
  { input: 0L, output: 0L, }
}

///|
pub fn Usage::add(self : Usage, other : Usage) -> Usage {
  { input: self.input + other.input, output: self.output + other.output, }
}

///|
/// One model round, already decoded from the provider wire format.
#derive(Eq, Debug)
pub(all) struct ModelTurn {
  text : String
  reasoning : String
  calls : Array[ToolCall]
  usage : Usage
  finish_reason : String
}

///|
pub fn ModelTurn::text_only(text : String) -> ModelTurn {
  {
    text,
    reasoning: "",
    calls: [],
    usage: Usage::zero(),
    finish_reason: "stop",
  }
}
