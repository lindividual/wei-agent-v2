///|
/// Context and cost arithmetic. One implementation, because these numbers
/// become reservations (Mado token pools) and spending limits (Wei).
/// Estimate: ceil(code points / 4) — conservative for CJK-mixed text.
pub fn estimate_tokens(text : String) -> Int32 {
  (text.char_length() + 3) / 4
}

///|
pub fn estimate_messages(messages : Array[Message]) -> Int32 {
  let mut total = 0
  for m in messages {
    total += 4 + estimate_tokens(m.content) + estimate_tokens(m.reasoning)
    for c in m.tool_calls {
      total += estimate_tokens(c.name) + estimate_tokens(c.arguments)
    }
  }
  total
}

///|
/// Visible window = max(1, min(cap, own)): an owner may narrow but never
/// widen what the platform grants, and the trigger is always visible.
pub fn history_window(cap : Int32, own : Int32) -> Int32 {
  let c = if cap < 1 { 1 } else { cap }
  let o = if own < 1 { 1 } else { own }
  if o < c {
    o
  } else {
    c
  }
}

///|
/// Keep the newest history that fits `budget` tokens, in chronological
/// order. Never starts on an orphan tool result (it would be rejected by
/// the provider without its assistant tool-call message).
pub fn fit_history(history : Array[Message], budget : Int32) -> Array[Message] {
  let mut used = 0
  let mut start = history.length()
  for i = history.length() - 1; i >= 0; i = i - 1 {
    let cost = estimate_messages([history[i]])
    if used + cost > budget {
      break
    }
    used += cost
    start = i
  }
  while start < history.length() && history[start].role == Tool {
    start += 1
  }
  history[start:].to_owned()
}
