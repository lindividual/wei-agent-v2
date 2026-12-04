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
async fn app_main() -> Unit {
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
  let shell_app = @app.WeiShellApp::new(app)
  @shell.register(shell_app)
  @async.with_task_group(group => {
    @app.install_root_group(group)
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
#export_name("wei_run")
pub fn wei_run() -> Int32 {
  if shell_init() != 0 {
    return 1
  }
  @async.set_external_event_loop(AppKitLoop::{ dead: false, })
  @async.run_async_main(app_main)
  0
}
