///|
/// When does an agent run count as having answered?
///
/// - `TextIsFinal`: plain assistant text ends the run (wallet DM, Wei chat).
/// - `ReplyTool(name)`: speaking is a tool; plain text is only a draft
///   (Mado group/map agents that may stay silent).
/// - `FinishTool(name)`: the run ends only when the model calls the finish
///   tool; its `result` argument is the deliverable (Wei background tasks).
#derive(Eq, Debug)
pub(all) enum Completion {
  TextIsFinal
  ReplyTool(String)
  FinishTool(String)
}

///|
pub(all) struct Policy {
  completion : Completion
  /// Model rounds per run, including nudges.
  max_turns : Int32
  /// Appended once when the model writes text instead of the required tool.
  nudge_text : String
  /// Highest risk tier the model may see. `Fund` is always excluded.
  max_risk : Risk
  /// Prefix for user messages injected mid-run (steering).
  steer_prefix : String
}

///|
pub fn Policy::new(
  completion~ : Completion = TextIsFinal,
  max_turns~ : Int32 = 6,
  nudge_text~ : String = "",
  max_risk~ : Risk = Effect,
  steer_prefix~ : String = "执行中插话：",
) -> Policy {
  let nudge_text = if nudge_text != "" {
    nudge_text
  } else {
    match completion {
      TextIsFinal => ""
      ReplyTool(name) =>
        "如果要发言，调用 " +
        name +
        "；不需要发言就直接结束。"
      FinishTool(name) =>
        "工作完成后必须调用 " +
        name +
        "，把最终结果放进 result。"
    }
  }
  {
    completion,
    max_turns: if max_turns < 1 {
      1
    } else {
      max_turns
    },
    nudge_text,
    max_risk,
    steer_prefix,
  }
}
