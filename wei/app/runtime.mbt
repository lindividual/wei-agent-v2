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
fn task_title(text : String) -> String {
  let clean = text.trim(chars=" \t\r\n").to_string()
  if clean.length() <= 32 {
    clean
  } else {
    clean.substring(start=0, end=32)
  }
}

///|
fn refresh_task_snapshot(app : WeiApp, runner : @kernel.TaskRunner) -> Unit {
  match (Some(runner.board.list()) catch { _ => None }) {
    Some(tasks) => app.canvas.dispatch(Msg::TasksLoaded(tasks))
    None => app.canvas.dispatch(Msg::NoticeMsg("任务列表读取失败。"))
  }
  match (Some(runner.board.storage.list_outputs()) catch { _ => None }) {
    Some(outputs) => app.canvas.dispatch(Msg::OutputsLoaded(outputs))
    None => app.canvas.dispatch(Msg::NoticeMsg("产出列表读取失败。"))
  }
  refresh_brief_snapshot(app)
}

///|
fn refresh_brief_snapshot(app : WeiApp) -> Unit {
  match app.briefs {
    Some(projector) =>
      match (Some(projector.refresh()) catch { _ => None }) {
        Some((surface, _changed)) =>
          app.canvas.dispatch(Msg::BriefLoaded(surface))
        None => app.canvas.dispatch(Msg::NoticeMsg("简报刷新失败。"))
      }
    None => ()
  }
}

///|
fn run_search_effect(app : WeiApp, query : String) -> Unit {
  match app.search {
    Some(service) =>
      match (Some(service.query(query)) catch { _ => None }) {
        Some(results) => app.canvas.dispatch(Msg::SearchLoaded(results))
        None => app.canvas.dispatch(Msg::NoticeMsg("搜索失败。"))
      }
    None => ()
  }
}

///|
/// Fill available execution slots. The board is authoritative for capacity:
/// it counts persisted Running rows, so a crashed/restarted app cannot
/// exceed the max merely because an in-memory counter was lost.
pub fn pump_tasks(runner : @kernel.TaskRunner, app : WeiApp) -> Bool {
  match root_group.val {
    Some(group) => {
      group.spawn_bg(no_wait=true, () => {
        for ;; {
          let next = match
            (Some(runner.board.start_ready()) catch { _ => None }) {
            Some(task) => task
            None => {
              app.canvas.dispatch(Msg::NoticeMsg("任务调度读取失败。"))
              break
            }
          }
          match next {
            Some(task) =>
              group.spawn_bg(no_wait=true, () => {
                let failed = try {
                  runner.run(task)
                  false
                } catch {
                  _ => true
                }
                refresh_task_snapshot(app, runner)
                if failed {
                  app.canvas.dispatch(
                    Msg::NoticeMsg("任务执行失败：" + task.title),
                  )
                } else {
                  app.canvas.dispatch(
                    Msg::NoticeMsg("任务完成：" + task.title),
                  )
                }
                ignore(pump_tasks(runner, app))
              })
            None => break
          }
        }
      })
      true
    }
    None => false
  }
}

///|
/// Create and execute one durable task. Creation happens inside the async
/// task so a slow disk never blocks input; the row exists before execution
/// begins, which is what makes the task recoverable and inspectable.
pub fn spawn_task(
  runner : @kernel.TaskRunner,
  text : String,
  app : WeiApp,
) -> Bool {
  match root_group.val {
    Some(group) => {
      group.spawn_bg(() => {
        try {
          let task = runner.board.create(
            title=task_title(text),
            goal=text.trim(chars=" \t\r\n").to_string(),
          )
          app.canvas.dispatch(Msg::NoticeMsg("任务已排队。"))
          refresh_task_snapshot(app, runner)
          ignore(pump_tasks(runner, app))
        } catch {
          e =>
            app.canvas.dispatch(
              Msg::NoticeMsg("任务执行失败：" + Show::to_string(e)),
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
  match @kernel.resolve_api_key(root) {
    Some(key) => {
      let config = @kernel.provider_config(settings, key)
      let clock = fn() { @sysposix.now_ms() }
      let conv = @kernel.Conversation::open(root + "/stream.db", config, clock~)
      let board = @kernel.TaskBoard::new(conv.storage, clock~)
      let runner = @kernel.TaskRunner::new(board, config, root~, clock~)
      let briefs = @kernel.BriefProjector::new(conv.storage, clock~)
      let search = @kernel.SearchService::new(conv.storage)
      let app = WeiApp::new(
        Some(conv),
        tasks=Some(runner),
        briefs=Some(briefs),
        search=Some(search),
      )
      refresh_task_snapshot(app, runner)
      app
    }
    None => WeiApp::new(None) // unconfigured: the setup flow is a later slice
  }
}
