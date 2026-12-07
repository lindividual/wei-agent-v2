///|
/// The run engine: a pure, serializable ReAct state machine.
///
/// Hosts drive it with three calls and execute the actions it returns:
///
///   1. `Engine::begin(...)` → `[CallModel]`
///   2. call the model with `engine.messages` + `toolset.schemas()`,
///      then `engine.on_model(turn, toolset)` → actions
///   3. run every `RunTool(call)` and report it with
///      `engine.on_tool_result(call.id, ok, content)`; an empty action list
///      means "keep executing the remaining tools"
///   4. `CallModel` asks again; `End(outcome)` finishes the run
///
/// `messages` *is* the next provider request; hosts never rebuild it.
/// The engine holds only plain data so stateless hosts (Durable Objects,
/// crash recovery) can persist it between steps; a JSON codec is next.
#derive(Eq, Debug)
pub(all) enum Action {
  CallModel
  RunTool(ToolCall)
  End(Outcome)
}

///|
#derive(Eq, Debug)
pub(all) enum EndReason {
  /// Text (TextIsFinal), a successful reply, or a successful finish.
  Answered
  /// The policy required a tool and the model never called it successfully.
  Silent
  MaxTurns
  /// Host reported a transport/provider failure.
  Failed(String)
  /// Protocol misuse by the host (e.g. calling the model with tools pending).
  Rejected(String)
}

///|
#derive(Eq, Debug)
pub(all) struct Outcome {
  reason : EndReason
  /// Final text: assistant text, reply `text`, or finish `result`.
  text : String
  usage : Usage
  /// Tool names executed by the host, in order (telemetry/audit).
  executed : Array[String]
  turns : Int32
}

///|
pub(all) struct Engine {
  policy : Policy
  messages : Array[Message]
  pending : Array[ToolCall]
  mut turn : Int32
  mut nudged : Bool
  mut final_text : String
  mut answered : Bool
  mut usage : Usage
  executed : Array[String]
  mut ended : Bool
  mut round_ok : Int32
  /// Steering text queued while tools are pending; flushed before the next
  /// model call so tool results stay adjacent to their assistant message.
  inbox : Array[String]
}

///|
/// Start a run. Order is cache-friendly: stable system first, then history,
/// then the volatile context block, then the triggering input.
pub fn Engine::begin(
  policy : Policy,
  system~ : String,
  history~ : Array[Message] = [],
  context~ : String = "",
  input~ : String = "",
) -> (Engine, Array[Action]) {
  let messages = [Message::text(System, system)]
  for h in history {
    messages.push(h)
  }
  if context != "" {
    messages.push(Message::text(User, context))
  }
  if input != "" {
    messages.push(Message::text(User, input))
  }
  let engine = {
    policy,
    messages,
    pending: [],
    turn: 0,
    nudged: false,
    final_text: "",
    answered: false,
    usage: Usage::zero(),
    executed: [],
    ended: false,
    round_ok: 0,
    inbox: [],
  }
  (engine, [CallModel])
}

///|
pub fn Engine::outcome(self : Engine, reason : EndReason) -> Outcome {
  {
    reason,
    text: self.final_text,
    usage: self.usage,
    executed: self.executed.copy(),
    turns: self.turn,
  }
}

///|
fn Engine::end(self : Engine, reason : EndReason) -> Array[Action] {
  self.ended = true
  [End(self.outcome(reason))]
}

///|
fn Engine::call_model(self : Engine) -> Array[Action] {
  for text in self.inbox {
    self.messages.push(Message::text(User, self.policy.steer_prefix + text))
  }
  self.inbox.clear()
  [CallModel]
}

///|
/// Inject a user message into a running run (Wei steer, Mado new frame
/// context). Delivered before the next model call.
pub fn Engine::steer(self : Engine, text : String) -> Unit {
  if !self.ended && text != "" {
    self.inbox.push(text)
  }
}

///|
/// The host could not get a model turn (transport error, budget exhausted,
/// cancellation). Failure is data: the outcome keeps the partial text.
pub fn Engine::fail(self : Engine, message : String) -> Array[Action] {
  if self.ended {
    return []
  }
  self.end(Failed(message))
}

///|
pub fn Engine::on_model(
  self : Engine,
  turn : ModelTurn,
  toolset : Toolset,
) -> Array[Action] {
  if self.ended {
    return []
  }
  if self.pending.length() > 0 {
    return self.end(Rejected("model called while tools are pending"))
  }
  self.turn += 1
  self.usage = self.usage.add(turn.usage)
  if turn.calls.length() == 0 {
    return self.on_text(turn)
  }
  let visible = toolset.visible(max_risk=self.policy.max_risk)
  let calls = []
  for i, c in turn.calls {
    let id = if c.id == "" {
      "call_" + self.turn.to_string() + "_" + i.to_string()
    } else {
      c.id
    }
    calls.push({ ..c, id, })
  }
  self.messages.push({
    role: Assistant,
    content: turn.text,
    tool_calls: calls,
    tool_call_id: "",
    reasoning: turn.reasoning,
  })
  self.round_ok = 0
  let actions = []
  for call in calls {
    match visible.validate(call) {
      Some(err) => {
        let payload : Json = { "error": err, "tool": call.name }
        self.messages.push(Message::tool_result(call.id, payload.stringify()))
      }
      None => {
        self.pending.push(call)
        actions.push(RunTool(call))
      }
    }
  }
  if actions.length() == 0 {
    return self.after_round()
  }
  actions
}

///|
fn Engine::on_text(self : Engine, turn : ModelTurn) -> Array[Action] {
  self.messages.push({
    role: Assistant,
    content: turn.text,
    tool_calls: [],
    tool_call_id: "",
    reasoning: "",
  })
  match self.policy.completion {
    TextIsFinal => {
      self.final_text = turn.text
      self.answered = true
      self.end(Answered)
    }
    ReplyTool(_) | FinishTool(_) =>
      if !self.nudged &&
        self.turn < self.policy.max_turns &&
        self.policy.nudge_text != "" {
        self.nudged = true
        self.messages.push(Message::text(User, self.policy.nudge_text))
        self.call_model()
      } else {
        self.end(Silent)
      }
  }
}

///|
pub fn Engine::on_tool_result(
  self : Engine,
  call_id : String,
  ok : Bool,
  content : String,
) -> Array[Action] {
  if self.ended {
    return []
  }
  let idx = match self.pending.search_by(c => c.id == call_id) {
    Some(i) => i
    None => if self.pending.length() == 1 { 0 } else { return [] }
  }
  let call = self.pending.remove(idx)
  self.messages.push(Message::tool_result(call.id, content))
  self.executed.push(call.name)
  if ok {
    self.round_ok += 1
    match self.policy.completion {
      ReplyTool(name) if name == call.name => {
        self.answered = true
        self.final_text = call.arg_string("text")
      }
      FinishTool(name) if name == call.name => {
        self.answered = true
        let result = call.arg_string("result")
        self.final_text = if result != "" { result } else { content }
      }
      _ => ()
    }
  }
  if self.pending.length() > 0 {
    return []
  }
  self.after_round()
}

///|
fn Engine::after_round(self : Engine) -> Array[Action] {
  if self.answered {
    return self.end(Answered)
  }
  if self.turn >= self.policy.max_turns {
    return self.end(MaxTurns)
  }
  if self.round_ok == 0 && self.policy.completion != TextIsFinal {
    if self.nudged {
      return self.end(Silent)
    }
    self.nudged = true
  }
  self.call_model()
}
