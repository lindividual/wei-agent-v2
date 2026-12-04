///|
/// Async wiring. The architecture in one comment: every piece of
/// MoonBit code runs on the main thread cooperatively — UI events,
/// streaming deltas, timers — because moonbitlang/async integrates
/// the external (AppKit) event loop with its own waiting threaded
/// off to the side. A task group scoped to the app's lifetime is
/// installed at startup; effects spawn into it. There is no cross-thread
/// marshalling anywhere in this design because there is no second
/// MoonBit thread.

///|
let root_group : Ref[@async.TaskGroup[Unit]?] = { val: None, }

///|
/// Called once from the app entry, inside the lifetime task group.
pub fn install_root_group(group : @async.TaskGroup[Unit]) -> Unit {
  root_group.val = Some(group)
}

///|
/// Spawn a provider turn. Returns false when no async context has been
/// installed — a startup-order bug, surfaced loudly rather than dropped.
pub fn spawn_turn(
  conv : @kernel.Conversation,
  text : String,
  app : WeiApp,
) -> Bool {
  match root_group.val {
    Some(group) => {
      group.spawn_bg(() => {
        conv.say(text, ev => app.on_conv_event(ev)) catch {
          e =>
            // storage-level failure: the journal itself is broken.
            // Not user-recoverable inline — but the UI must hear it.
            app.on_conv_event(
              @kernel.ConvEvent::Notice("存储错误：" + Show::to_string(e)),
            )
        }
      })
      true
    }
    None => false
  }
}

///|
/// The composition root: settings + credentials + storage + clock →
/// a fully wired application. This is the only place production
/// wiring exists; tests construct the pieces they need directly.
pub fn compose(root : String) -> WeiApp raise {
  let settings = @kernel.load_settings(root)
  let conv = match @kernel.resolve_api_key(root) {
    Some(key) => {
      let config = @kernel.provider_config(settings, key)
      Some(
        @kernel.Conversation::open(root + "/stream.db", config, clock=fn() {
          @sysposix.now_ms()
        }),
      )
    }
    None => None // unconfigured: the setup flow is a later slice
  }
  WeiApp::new(conv)
}
