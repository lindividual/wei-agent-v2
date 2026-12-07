///|
/// Reference async driver for hosts whose transport is `async fn`
/// (Wei native via moonbitlang/async, Workers via promise bridges).
/// Hosts that persist state between steps (Durable Objects) drive the
/// engine manually instead; both paths share the same decisions.
pub async fn run(
  engine : Engine,
  first : Array[Action],
  toolset : Toolset,
  call_model : async (Array[Message], Array[Json]) -> ModelTurn,
  run_tool : async (ToolCall) -> (Bool, String),
) -> Outcome {
  let schemas = toolset.visible(max_risk=engine.policy.max_risk).schemas()
  let queue = first.copy()
  while queue.length() > 0 {
    let action = queue.remove(0)
    match action {
      End(outcome) => return outcome
      CallModel => {
        let turn = call_model(engine.messages, schemas) catch {
          e => {
            queue.append(engine.fail(e.to_string()))
            continue
          }
        }
        queue.append(engine.on_model(turn, toolset))
      }
      RunTool(call) => {
        let (ok, content) = run_tool(call) catch {
          e => (false, ({ "error": e.to_string() } : Json).stringify())
        }
        queue.append(engine.on_tool_result(call.id, ok, content))
      }
    }
  }
  engine.outcome(Failed("engine stopped without an end action"))
}
