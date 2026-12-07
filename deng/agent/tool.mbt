///|
/// Capability tiers shared by all Deng agents.
///
/// - `Read`: observe only (quotes, search, file reads).
/// - `Draft`: produce something the user must confirm (cards, order drafts,
///   UI surfaces, workspace files promoted later).
/// - `Effect`: reversible side effects inside the agent's own scope
///   (task board, topic edits, workspace writes).
/// - `Fund`: money, keys, signatures, irreversible external actions.
///   Never model-callable: these only run behind user confirmation.
#derive(Eq, Debug)
pub(all) enum Risk {
  Read
  Draft
  Effect
  Fund
}

///|
pub fn Risk::rank(self : Risk) -> Int32 {
  match self {
    Read => 0
    Draft => 1
    Effect => 2
    Fund => 3
  }
}

///|
/// How a host may treat retries of a tool after a crash.
#derive(Eq, Debug)
pub(all) enum Idempotency {
  /// No side effect; rerun freely.
  Pure
  /// Side effect keyed by content; replaying returns the same record.
  ContentAddressed
  /// Side effect that must not be blindly retried when the result is unknown.
  Once
}

///|
/// One row of the capability table. The table is the single source of
/// truth: provider schemas, argument validation and the prompt manual are
/// all derived from it so they cannot drift.
pub(all) struct ToolSpec {
  name : String
  description : String
  params : Json
  risk : Risk
  idempotency : Idempotency
}

///|
pub(all) struct Toolset {
  specs : Array[ToolSpec]
}

///|
pub fn Toolset::new(specs : Array[ToolSpec]) -> Toolset {
  { specs, }
}

///|
pub fn Toolset::empty() -> Toolset {
  { specs: [], }
}

///|
pub fn Toolset::find(self : Toolset, name : String) -> ToolSpec? {
  for spec in self.specs {
    if spec.name == name {
      return Some(spec)
    }
  }
  None
}

///|
/// Tools visible to the model at `max_risk`, minus host-disabled names.
/// `Fund` tools are never exposed regardless of `max_risk`.
pub fn Toolset::visible(
  self : Toolset,
  max_risk~ : Risk = Effect,
  disabled~ : Array[String] = [],
) -> Toolset {
  let specs = []
  for spec in self.specs {
    if spec.risk != Fund &&
      spec.risk.rank() <= max_risk.rank() &&
      !disabled.contains(spec.name) {
      specs.push(spec)
    }
  }
  { specs, }
}

///|
/// OpenAI-compatible `tools` array.
pub fn Toolset::schemas(self : Toolset) -> Array[Json] {
  self.specs.map(spec => {
    "type": "function",
    "function": {
      "name": spec.name,
      "description": spec.description,
      "parameters": spec.params,
    },
  })
}

///|
/// Prompt manual: one line per tool, generated from the same table.
pub fn Toolset::manual(self : Toolset) -> String {
  let lines = self.specs.map(spec => "- " + spec.name + "：" + spec.description)
  lines.join("\n")
}

///|
fn json_type_matches(v : Json, ty : String) -> Bool {
  match v {
    String(_) => ty == "string"
    Number(n, ..) =>
      ty == "number" || (ty == "integer" && n == n.to_int64().to_double())
    Array(_) => ty == "array"
    Object(_) => ty == "object"
    True | False => ty == "boolean"
    Null => ty == "null"
  }
}

///|
/// Shape-only validation against the spec's JSON Schema subset
/// (`required`, property `type`). Returns `None` when the call is valid,
/// otherwise a model-readable error that is fed back as the tool result.
/// Semantic checks (policy, existence of ids) stay in the host tool.
pub fn Toolset::validate(self : Toolset, call : ToolCall) -> String? {
  let spec = match self.find(call.name) {
    Some(s) => s
    None => return Some("unknown tool: " + call.name)
  }
  if spec.risk == Fund {
    return Some(
      "tool " +
      call.name +
      " moves funds and requires user confirmation; agents cannot call it",
    )
  }
  let args = match parse_json_object(call.arguments) {
    Some(m) => m
    None => return Some("arguments must be a JSON object")
  }
  guard spec.params is Object(schema) else { return None }
  if schema.get("required") is Some(Array(required)) {
    for r in required {
      if r is String(key) {
        match args.get(key) {
          None | Some(Null) => return Some("missing required argument: " + key)
          Some(String(s)) if s.trim(chars=" \t\r\n") == "" =>
            return Some("required argument is empty: " + key)
          _ => ()
        }
      }
    }
  }
  if schema.get("properties") is Some(Object(props)) {
    for key, value in args {
      if props.get(key) is Some(Object(prop)) &&
        prop.get("type") is Some(String(ty)) &&
        !(value is Null) &&
        !json_type_matches(value, ty) {
        return Some("argument " + key + " must be " + ty)
      }
    }
  }
  None
}

///|
/// Read one string argument from a call that already passed validation.
pub fn ToolCall::arg_string(self : ToolCall, key : String) -> String {
  match parse_json_object(self.arguments) {
    Some(m) =>
      match m.get(key) {
        Some(String(s)) => s
        _ => ""
      }
    None => ""
  }
}

///|
fn parse_json_object(text : String) -> Map[String, Json]? {
  let j = @json.parse(text) catch { _ => return None }
  match j {
    Object(m) => Some(m)
    _ => None
  }
}
