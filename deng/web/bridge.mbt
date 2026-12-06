///|
/// JSON serialization for the op protocol. This is the wire format
/// between the MoonBit runtime (compiled to js) and the hand-written
/// DOM interpreter — the visual debugger for framework development.
/// Serialization lives in deng/core so every backend consumes the same
/// protocol shape.
fn ops_json(ops : Array[@core.Op]) -> String {
  @core.ops_document_json(ops, 0L)
}

///|
let chat_runtime : @core.Runtime[@demo.ChatModel, @demo.ChatMsg] = @core.Runtime::new(
  @demo.ChatModel::new(),
  @demo.chat_update,
  @demo.chat_view,
)

///|
#export_name("start")
pub fn start() -> String {
  ops_json(chat_runtime.start())
}

///|
#export_name("dispatch_event")
pub fn dispatch_event(handler_id : Int32, payload : String) -> String {
  ignore(chat_runtime.dispatch_event(handler_id, payload))
  ops_json(chat_runtime.drain())
}
