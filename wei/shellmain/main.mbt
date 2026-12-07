///|
/// The application entry — a library, not a program.
///
/// Process ownership is inverted on purpose: the Swift shell owns main()
/// because the macOS app bundle is its natural habitat, but once started,
/// control is handed here and never returns until quit. The async runtime
/// drives the main thread; AppKit's event loop is plugged in as the
/// external loop the runtime consults. Every piece of MoonBit code —
/// UI events, streaming deltas, timers — runs on this one thread.

///|
/// Shell-provided primitives (Swift side). poll pumps AppKit events;
/// wakeup must be callable from the async runtime's waiting thread —
/// it posts a dummy event, touches no MoonBit object, no exceptions.
extern "C" fn shell_init() -> Int32 = "wei_shell_init"

///|
extern "C" fn shell_poll(timeout : Int32) -> Int32 = "wei_shell_poll"

///|
extern "C" fn shell_wakeup() -> Unit = "wei_shell_wakeup"

///|
extern "C" fn shell_terminate() -> Unit = "wei_shell_terminate"

///|
struct AppKitLoop {
  mut dead : Bool
}

///|
pub impl @extloop.ExternalEventLoop for AppKitLoop with fn poll(self, timeout?) {
  if self.dead {
    return
  }
  let ms = match timeout {
    Some(t) => t
    None => -1
  }
  ignore(shell_poll(ms))
}

///|
pub impl @extloop.ExternalEventLoop for AppKitLoop with fn get_wakeup_callback_for_foreign_thread(
  _self,
) {
  // the callback runs on the async runtime's waiting thread: it must do
  // nothing but a bare FFI call — exactly what this is
  fn() { shell_wakeup() }
}

///|
pub impl @extloop.ExternalEventLoop for AppKitLoop with fn terminate(self) {
  self.dead = true
  shell_terminate()
}

///|
fn compose_and_register() -> Unit {
  let root = @kernel.runtime_root() catch {
    _ => {
      println("无法确定运行目录（HOME 未设置）")
      return
    }
  }
  let app = @app.compose(root) catch {
    e => {
      println("启动失败：" + Show::to_string(e))
      return
    }
  }
  @shell.register(@app.WeiShellApp::new(app))
  @app.register_semantic(app)
  // A semantic backend's first op pull can race registration (the shell
  // starts polling before this task runs) and consume the initial dirty
  // flag. Invalidate again so the tree is always pulled once afterwards.
  @shell.invalidate()
  @shell.register_state_provider(fn() {
    let m = app.get_model()
    let items = m.items.length()
    let draft_len = m.draft.length()
    let outputs = m.outputs.length()
    let tasks = m.tasks.length()
    let topics = m.topics.length()
    let selected_output = match m.selected_output {
      Some(id) => "\"" + id + "\""
      None => "null"
    }
    let selected_task = match m.selected_task {
      Some(id) => "\"" + id + "\""
      None => "null"
    }
    let selected_topic = match m.selected_topic {
      Some(id) => "\"" + id + "\""
      None => "null"
    }
    let output_len = m.output_detail.length()
    let view = match m.active_view {
      @app.AppView::Brief => "brief"
      @app.AppView::Topics => "topics"
      @app.AppView::Tasks => "tasks"
      @app.AppView::Outputs => "outputs"
    }
    "{\"version\":1,\"view\":\"\{view}\",\"dock_active\":\{m.dock_active},\"search_active\":\{m.search_active},\"sending\":\{m.sending},\"draft_len\":\{draft_len},\"items\":\{items},\"tasks\":\{tasks},\"topics\":\{topics},\"outputs\":\{outputs},\"selected_task\":\{selected_task},\"selected_topic\":\{selected_topic},\"selected_output\":\{selected_output},\"output_loading\":\{m.output_detail_loading},\"output_len\":\{output_len}}"
  })
}

///|
async fn app_main() -> Unit {
  @async.with_task_group(group => {
    @app.install_root_group(group)
    compose_and_register()
    // agent-native introspection: only when explicitly enabled.
    // The debug bridge can drive every interaction an agent can —
    // see deng/shell/debug.mbt for the protocol and its threat model.
    match @sys.get_env_var("WEI_DEBUG_PORT") {
      Some(port_text) =>
        try {
          let port = @string.parse_int(port_text)
          group.spawn_bg(() => @shell.serve_debug(port))
        } catch {
          _ => println("WEI_DEBUG_PORT is not a number: " + port_text)
        }
      None => ()
    }
    // the loop's life is the shell's life: poll returns events until
    // the window closes, and the shell's terminate hook ends us
    for ;; {
      @async.sleep(3600_000)
    }
  })
}

///|
/// The shell calls this once, after its own initialization, and it does
/// not return until the application quits.
/// Composition without the loop: harnesses and in-process tests drive
/// the FFI surface directly without surrendering the thread.
#export_name("wei_init")
pub fn wei_init() -> Int32 {
  compose_and_register()
  0
}

///|
#export_name("wei_run")
pub fn wei_run() -> Int32 {
  if shell_init() != 0 {
    return 1
  }
  // registration happens inside the async main so the task group
  // and the app share one lifetime
  @async.set_external_event_loop(AppKitLoop::{ dead: false, })
  @async.run_async_main(app_main)
  0
}

///|
/// The binary's FFI surface. Exports only survive whole-program
/// compilation when they live in the final foreign-library target —
/// which is exactly where they belong architecturally: the composition
/// root owns what the binary exposes, the framework provides mechanism.

///|
#export_name("deng_frame")
pub fn exp_frame(width : Double, height : Double) -> String {
  @shell.handle_frame(width, height)
}

///|
#export_name("deng_dirty")
pub fn exp_dirty() -> Int32 {
  @shell.is_dirty()
}

///|
#export_name("deng_resize")
pub fn exp_resize(width : Double, height : Double) -> Unit {
  // Size is supplied again by the next frame pull; resize only invalidates.
  ignore(width)
  ignore(height)
  @shell.invalidate()
}

///|
#export_name("deng_draw_ack")
pub fn exp_draw_ack(frame_seq : Int64) -> Unit {
  @shell.draw_ack(frame_seq)
}

///|
#export_name("deng_tap")
pub fn exp_tap(x : Double, y : Double) -> Unit {
  @shell.handle_tap(x, y)
}

///|
#export_name("deng_wheel")
pub fn exp_wheel(x : Double, y : Double, delta_y : Double) -> Unit {
  @shell.handle_wheel(x, y, delta_y)
}

///|
#export_name("deng_input")
pub fn exp_input(text : String) -> Unit {
  @shell.handle_input(text)
}

///|
#export_name("deng_submit")
pub fn exp_submit() -> Unit {
  @shell.handle_submit()
}

///|
#export_name("deng_key")
pub fn exp_key(name : String) -> Unit {
  @app.semantic_key(name)
}

///|
#export_name("deng_input_focused")
pub fn exp_input_focused() -> Unit {
  @app.semantic_input_focused()
}

///|
/// Semantic-backend op pull. This shares the dirty/invalidation contract
/// with canvas frames but returns widget-tree mutations instead of a
/// display list. Experimental macOS SwiftUI backends consume this surface.
#export_name("deng_ops")
pub fn exp_ops() -> String {
  let json = @app.semantic_ops_json()
  @shell.consume_dirty()
  json
}

///|
#export_name("deng_ui_event")
pub fn exp_ui_event(handler_id : Int32, payload : String) -> Unit {
  @app.semantic_event(handler_id, payload)
}

///|
/// Native shells publish platform-only diagnostics for the debug bridge.
/// Ownership stays in the shell: safe area, keyboard and lifecycle are not
/// semantic-tree state and must not be inferred by MoonBit layout.
#export_name("deng_platform_info")
pub fn exp_platform_info(json : String) -> Unit {
  @shell.set_platform_info(json)
}
