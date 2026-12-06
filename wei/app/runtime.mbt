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
/// Prefer the app-owned group in tests and embedded harnesses. The process-wide
/// fallback remains for the production shell, whose composition root predates
/// the app value but whose lifetime is the process itself.
fn app_task_group(app : WeiApp) -> @async.TaskGroup[Unit]? {
  match app.task_group {
    Some(group) => Some(group)
    None => root_group.val
  }
}

///|
/// The foreground assistant may create/cancel/steer durable tasks, but only
/// through the validated tool surface. The prompt intentionally keeps ordinary
/// questions out of the task board.
let foreground_system_prompt = "你是 Wei 的前台助手。普通问答直接回答。用户明确要求后台、长期、多步骤、派任务或并行执行工作时，必须立即调用 dispatch_task；如果 composer_context 里有精确 topic_id 且工作属于该话题，把它传给 dispatch_task，不要先追问确认；素材不足不是拒绝理由，任务执行者应如实标注未知或待补充。只有连工作目标和交付物都无法从用户的话中判断时，才可以先问一个最关键的问题。调用后说明任务已排队，不要假装任务已经完成。用户要求取消或插话时，必须使用任务板中精确的 task_id 调用 cancel_task 或 steer_task；不能确定 id 时说明无法确定。用户明确要求整理、创建、重命名、合并、归档话题，或把某段对话归入话题时，必须使用精确 item/topic id 调用对应 topic 工具；普通问答不要创建话题。需要回忆先前对话、任务、话题或产出时，先调用 search；search 返回的 ref_id 是后续工具的精确 id。工具返回是唯一事实来源。"

///|
/// Stable machine-readable context for one composer submission. This is not
/// a routing fork: every message still enters the same append-only stream,
/// but downstream projections can explain which surface the user was looking
/// at when they wrote it.
pub fn composer_context_metadata(model : AppModel) -> String {
  let view = match model.active_view {
    Brief => "brief"
    Topics => "topics"
    Tasks => "tasks"
    Outputs => "outputs"
  }
  let fields : Map[String, Json] = { "view": view }
  match model.selected_topic {
    Some(id) => fields["topic_id"] = Json::string(id)
    None => ()
  }
  match model.selected_task {
    Some(id) => fields["task_id"] = Json::string(id)
    None => ()
  }
  match model.selected_output {
    Some(id) => fields["output_id"] = Json::string(id)
    None => ()
  }
  Json::object(fields).stringify()
}

///|
fn metadata_topic_id(metadata : String) -> String {
  let json = @json.parse(metadata) catch { _ => return "" }
  if json is Object(obj) {
    match obj.get("topic_id") {
      Some(String(id)) => id
      _ => ""
    }
  } else {
    ""
  }
}

///|
/// Composer topic context is an annotation intent, not a fork of the stream.
/// After a turn finishes, its contiguous new items become one topic range.
/// Overlap failure is reported as a notice and never edits existing ranges.
fn annotate_turn_topic(
  app : WeiApp,
  metadata : String,
  item_ids : Array[String],
) -> Unit {
  let topic_id = metadata_topic_id(metadata)
  if topic_id == "" || item_ids.length() == 0 {
    return
  }
  match app.topics {
    Some(board) => {
      let ok = try {
        ignore(
          board.add_range(
            topic_id,
            start_item_id=item_ids[0],
            end_item_id=item_ids[item_ids.length() - 1],
          ),
        )
        true
      } catch {
        _ => false
      }
      if ok {
        if app.canvas.get_model().selected_topic == Some(topic_id) {
          ignore(spawn_topic_load(board, topic_id, app))
        }
      } else {
        app.canvas.dispatch(
          Msg::NoticeMsg("话题归属失败：消息仍在主对话中。"),
        )
      }
    }
    None => ()
  }
}

///|
/// Spawn a provider turn. Returns false when no async context has been
/// installed — a startup-order bug, surfaced loudly rather than dropped.
pub fn spawn_turn(
  conv : @kernel.Conversation,
  text : String,
  app : WeiApp,
  metadata~ : String = "{}",
) -> Bool {
  match app_task_group(app) {
    Some(group) => {
      group.spawn_bg(() => {
        let turn_item_ids : Array[String] = []
        conv.say(
          text,
          ev => {
            if ev is @kernel.ConvEvent::ItemAppended(item) {
              turn_item_ids.push(item.id)
            }
            app.on_conv_event(ev)
          },
          metadata~,
        ) catch {
          e =>
            // storage-level failure: the journal itself is broken.
            // Not user-recoverable inline — but the UI must hear it.
            app.on_conv_event(
              @kernel.ConvEvent::Notice("存储错误：" + Show::to_string(e)),
            )
        }
        annotate_turn_topic(app, metadata, turn_item_ids)
        match app.tasks {
          Some(runner) => {
            refresh_task_snapshot(app, runner)
            ignore(pump_tasks(runner, app))
          }
          None => ()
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
  match (Some(runner.board.storage.list_topics()) catch { _ => None }) {
    Some(topics) => app.canvas.dispatch(Msg::TopicsLoaded(topics))
    None => app.canvas.dispatch(Msg::NoticeMsg("话题列表读取失败。"))
  }
  match (Some(runner.board.storage.list_outputs()) catch { _ => None }) {
    Some(outputs) => app.canvas.dispatch(Msg::OutputsLoaded(outputs))
    None => app.canvas.dispatch(Msg::NoticeMsg("产出列表读取失败。"))
  }
  match app.canvas.get_model().selected_task {
    Some(id) => ignore(spawn_task_detail_load(runner, id, app))
    None => ()
  }
  refresh_brief_snapshot(app)
}

///|
fn brief_error_detail(text : String) -> String {
  if text.length() > 120 {
    text.substring(start=0, end=120) + "…"
  } else {
    text
  }
}

///|
/// Ask the brief composer for a validated patch batch. The deterministic
/// surface is already on screen; this effect can only improve it or be
/// ignored. A generation counter drops stale completions after a newer
/// semantic brief has replaced the base surface.
fn spawn_brief_agent_patch(
  app : WeiApp,
  semantic : @kernel.BriefSurface,
) -> Unit {
  match app.brief_agent {
    Some(agent) => {
      let validation = @kernel.parse_a2ui_message(
        @kernel.brief_a2ui_create_surface_json(semantic),
      )
      match validation.message {
        Some(@kernel.A2uiMessage::CreateSurface(base)) =>
          match app_task_group(app) {
            Some(group) => {
              if app.brief_agent_running.val {
                app.brief_agent_pending.val = true
                return
              }
              app.brief_agent_running.val = true
              let generation = app.brief_generation.val
              group.spawn_bg(no_wait=true, () => {
                let patch = agent.generate(semantic, base)
                app.brief_agent_running.val = false
                if patch.errors.length() > 0 {
                  app.canvas.dispatch(
                    Msg::NoticeMsg(
                      "简报版面生成失败：" +
                      brief_error_detail(patch.errors[0]),
                    ),
                  )
                }
                if patch.errors.length() == 0 &&
                  generation == app.brief_generation.val {
                  for envelope in patch.envelopes {
                    app.canvas.dispatch(Msg::A2uiEnvelope(envelope.stringify()))
                  }
                  match patch.surface {
                    Some(surface) =>
                      match app.briefs {
                        Some(projector) => {
                          let persisted = try {
                            ignore(
                              projector.persist_a2ui_surface(surface, semantic~),
                            )
                            true
                          } catch {
                            _ => false
                          }
                          if !persisted {
                            app.canvas.dispatch(
                              Msg::NoticeMsg("简报版面保存失败。"),
                            )
                          }
                        }
                        None => ()
                      }
                    None => ()
                  }
                }
                if app.brief_agent_pending.val {
                  app.brief_agent_pending.val = false
                  match app.brief_latest_semantic.val {
                    Some(latest) => spawn_brief_agent_patch(app, latest)
                    None => ()
                  }
                }
              })
            }
            None => ()
          }
        _ => ()
      }
    }
    None => ()
  }
}

///|
fn dispatch_latest_brief_revision(
  app : WeiApp,
  projector : @kernel.BriefProjector,
) -> Unit {
  match (Some(projector.storage.latest_brief_revision()) catch { _ => None }) {
    Some(Some(revision)) =>
      app.canvas.dispatch(Msg::A2uiEnvelope(revision.surface_json))
    _ => ()
  }
}

///|
fn refresh_brief_snapshot(app : WeiApp) -> Unit {
  match app.briefs {
    Some(projector) =>
      match (Some(projector.refresh()) catch { _ => None }) {
        Some((surface, changed)) => {
          let already_loaded = app.canvas.get_model().brief is Some(_)
          if changed || !already_loaded {
            app.brief_latest_semantic.val = Some(surface)
            app.brief_generation.val = app.brief_generation.val + 1
            app.canvas.dispatch(Msg::BriefLoaded(surface))
          }
          if changed {
            spawn_brief_agent_patch(app, surface)
          } else {
            // Semantic state is unchanged: the newest durable revision may
            // already be an agent-composed surface. Restore it instead of
            // paying for another generation or regressing to the fallback.
            dispatch_latest_brief_revision(app, projector)
          }
        }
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
/// Load one promoted output for the detail view. Workspace files are display
/// artifacts; SQLite remains authoritative for which output exists.
fn spawn_output_load(
  runner : @kernel.TaskRunner,
  output : @kernel.Output,
  app : WeiApp,
) -> Bool {
  match app_task_group(app) {
    Some(group) => {
      group.spawn_bg(no_wait=true, () => {
        let path = runner.root + "/" + output.path
        let text = @fs.read_file_to_string(path, encoding="utf8") catch {
          _ => ""
        }
        let shown = if text == "" {
          "产出文件不可读：" + output.path
        } else if text.length() > 50000 {
          text.substring(start=0, end=50000) + "\n\n[内容过长，已截断]"
        } else {
          text
        }
        app.canvas.dispatch(Msg::OutputLoaded(id=output.id, text=shown))
        @shell.invalidate()
      })
      true
    }
    None => false
  }
}

///|
/// Load one indexed workspace artifact. The workspace file is a display
/// artifact; the search index and task row in SQLite decide that it exists.
fn spawn_workspace_load(
  runner : @kernel.TaskRunner,
  task_id : String,
  rel_path : String,
  app : WeiApp,
) -> Bool {
  match app_task_group(app) {
    Some(group) => {
      group.spawn_bg(no_wait=true, () => {
        let task = runner.board.storage.get_task(task_id) catch { _ => None }
        match task {
          Some(task) => {
            let full = runner.root + "/" + task.workspace_path + "/" + rel_path
            let text = @fs.read_file_to_string(full, encoding="utf8") catch {
              _ => ""
            }
            let shown = if text == "" {
              "任务文件不可读：" + rel_path
            } else if text.length() > 50000 {
              text.substring(start=0, end=50000) +
              "\n\n[内容过长，已截断]"
            } else {
              text
            }
            app.canvas.dispatch(
              Msg::WorkspaceLoaded(task_id~, path=rel_path, text=shown),
            )
          }
          None =>
            app.canvas.dispatch(
              Msg::NoticeMsg("任务文件所属任务不存在。"),
            )
        }
        @shell.invalidate()
      })
      true
    }
    None => false
  }
}

///|
/// Load the durable execution journal for one task. Steps are semantic
/// checkpoints (steering/tool use), not a second conversation history.
fn spawn_task_detail_load(
  runner : @kernel.TaskRunner,
  task_id : String,
  app : WeiApp,
) -> Bool {
  match app_task_group(app) {
    Some(group) => {
      group.spawn_bg(no_wait=true, () => {
        match
          (Some(runner.board.storage.list_task_steps(task_id)) catch {
            _ => None
          }) {
          Some(steps) =>
            app.canvas.dispatch(Msg::TaskDetailLoaded(id=task_id, steps~))
          None =>
            app.canvas.dispatch(Msg::NoticeMsg("任务详情读取失败。"))
        }
        @shell.invalidate()
      })
      true
    }
    None => false
  }
}

///|
/// Load one topic's annotated stream slice. SQLite is authoritative; this
/// effect only projects already-durable rows for display.
fn spawn_topic_load(
  topics : @kernel.TopicBoard,
  topic_id : String,
  app : WeiApp,
) -> Bool {
  match app_task_group(app) {
    Some(group) => {
      group.spawn_bg(no_wait=true, () => {
        match (Some(topics.items(topic_id)) catch { _ => None }) {
          Some(items) =>
            app.canvas.dispatch(Msg::TopicDetailLoaded(id=topic_id, items~))
          None =>
            app.canvas.dispatch(Msg::NoticeMsg("话题内容读取失败。"))
        }
        @shell.invalidate()
      })
      true
    }
    None => false
  }
}

///|
/// Run the same validated refinement path exposed to the foreground agent,
/// then refresh the topic projection. The exact original messages remain
/// untouched; only the durable title/summary projection changes.
fn spawn_topic_refine(
  topics : @kernel.TopicBoard,
  config : @kernel.ProviderConfig,
  topic_id : String,
  app : WeiApp,
) -> Bool {
  match app_task_group(app) {
    Some(group) => {
      group.spawn_bg(no_wait=true, () => {
        let result = @kernel.refine_topic_tool_result(
          Some(topics),
          Some(config),
          topic_id,
        )
        if result.contains("\"ok\":true") {
          match (Some(topics.list()) catch { _ => None }) {
            Some(list) => app.canvas.dispatch(Msg::TopicsLoaded(list))
            None => ()
          }
          ignore(spawn_topic_load(topics, topic_id, app))
          app.canvas.dispatch(Msg::NoticeMsg("话题已精炼。"))
          refresh_brief_snapshot(app)
        } else {
          app.canvas.dispatch(
            Msg::NoticeMsg("话题精炼失败，原有摘要未变。"),
          )
        }
        @shell.invalidate()
      })
      true
    }
    None => false
  }
}

///|
/// Fill available execution slots. The board is authoritative for capacity:
/// it counts persisted Running rows, so a crashed/restarted app cannot
/// exceed the max merely because an in-memory counter was lost.
pub fn pump_tasks(runner : @kernel.TaskRunner, app : WeiApp) -> Bool {
  match app_task_group(app) {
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
            Some(task) => {
              // `start_ready` has already persisted Running; refresh before
              // the first model round so the board does not look queued while
              // SQLite and the runner already disagree with that state.
              refresh_task_snapshot(app, runner)
              group.spawn_bg(no_wait=true, () => {
                let failed = try {
                  runner.run(task)
                  false
                } catch {
                  _ => true
                }
                refresh_task_snapshot(app, runner)
                let final_task = runner.board.storage.get_task(task.id) catch {
                  _ => None
                }
                let cancelled = match final_task {
                  Some(final_task) =>
                    final_task.status is @kernel.TaskStatus::Cancelled
                  None => false
                }
                if failed {
                  app.canvas.dispatch(
                    Msg::NoticeMsg("任务执行失败：" + task.title),
                  )
                } else if cancelled {
                  app.canvas.dispatch(
                    Msg::NoticeMsg("任务已取消：" + task.title),
                  )
                } else {
                  app.canvas.dispatch(
                    Msg::NoticeMsg("任务完成：" + task.title),
                  )
                }
                ignore(pump_tasks(runner, app))
              })
            }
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
  match app_task_group(app) {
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
      // Environment-only credentials can be present before the runtime
      // directory exists; SQLite cannot create a database below a missing
      // parent.
      ignore(@fs.create_dir(root)) catch {
        _ => ()
      }
      let storage = @kernel.Storage::open(root + "/stream.db")
      let board = @kernel.TaskBoard::new(storage, clock~)
      ignore(board.requeue_interrupted())
      let topics = @kernel.TopicBoard::new(storage, clock~)
      let search = @kernel.SearchService::new(storage)
      let conv = @kernel.Conversation::new(
        storage,
        config,
        clock~,
        system_prompt=foreground_system_prompt,
        task_tools=Some(
          @kernel.TaskToolset::new(
            board,
            topics=Some(topics),
            search=Some(search),
            config=Some(config),
          ),
        ),
      )
      let runner = @kernel.TaskRunner::new(board, config, root~, clock~)
      let briefs = @kernel.BriefProjector::new(conv.storage, clock~)
      let brief_agent = @kernel.BriefAgent::new(config)
      let app = WeiApp::new(
        Some(conv),
        tasks=Some(runner),
        briefs=Some(briefs),
        brief_agent=Some(brief_agent),
        search=Some(search),
        topics=Some(topics),
        provider_config=Some(config),
      )
      match (Some(storage.all_items()) catch { _ => None }) {
        Some(items) => app.canvas.dispatch(Msg::ItemsLoaded(items))
        None =>
          app.canvas.dispatch(Msg::NoticeMsg("对话历史读取失败。"))
      }
      refresh_task_snapshot(app, runner)
      ignore(pump_tasks(runner, app))
      // Initial history/task snapshots are loaded synchronously before the
      // shell's first poll. Mark dirty explicitly: semantic backends may
      // otherwise consume the initial dirty bit before registration.
      @shell.invalidate()
      app
    }
    None => WeiApp::new(None) // unconfigured: the setup flow is a later slice
  }
}
