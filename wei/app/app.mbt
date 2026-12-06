///|
/// The runtime wrapper: where effects live.
///
/// TEA purity ends at the model. This layer observes messages, performs
/// the effects they imply (spawning a provider turn), and mirrors kernel
/// observations back into the state machine. It is the honest version of
/// TEA "commands": explicit, in one place, and testable headless because
/// the kernel itself is injectable at construction.
pub(all) struct WeiApp {
  canvas : @core.CanvasApp[AppModel, Msg]
  conv : @kernel.Conversation?
  tasks : @kernel.TaskRunner?
  topics : @kernel.TopicBoard?
  briefs : @kernel.BriefProjector?
  brief_agent : @kernel.BriefAgent?
  brief_agent_running : Ref[Bool]
  brief_agent_pending : Ref[Bool]
  brief_generation : Ref[Int32]
  brief_latest_semantic : Ref[@kernel.BriefSurface?]
  search : @kernel.SearchService?
  provider_config : @kernel.ProviderConfig?
  task_group : @async.TaskGroup[Unit]?
}

///|
pub fn WeiApp::new(
  conv : @kernel.Conversation?,
  tasks~ : @kernel.TaskRunner? = None,
  topics~ : @kernel.TopicBoard? = None,
  briefs~ : @kernel.BriefProjector? = None,
  brief_agent~ : @kernel.BriefAgent? = None,
  search~ : @kernel.SearchService? = None,
  provider_config~ : @kernel.ProviderConfig? = None,
  task_group~ : @async.TaskGroup[Unit]? = None,
) -> WeiApp {
  {
    canvas: @core.CanvasApp::new(AppModel::new(), update, view),
    conv,
    tasks,
    topics,
    briefs,
    brief_agent,
    brief_agent_running: { val: false, },
    brief_agent_pending: { val: false, },
    brief_generation: { val: 0, },
    brief_latest_semantic: { val: None, },
    search,
    provider_config,
    task_group,
  }
}

///|
pub fn WeiApp::get_model(self : WeiApp) -> AppModel {
  self.canvas.get_model()
}

///|
/// App-owned semantic facts in the framework-owned repaint timeline.
/// The framework cannot know what an item means; it can only guarantee
/// that this marker is ordered exactly after the model transition.
fn mark_model_transition(msg : Msg) -> Unit {
  match msg {
    ItemAppended(is_user~, ..) =>
      if is_user {
        @shell.paint_mark("model_item_appended:user")
      } else {
        @shell.paint_mark("model_item_appended:assistant")
      }
    _ => ()
  }
}

///|
/// Mirror one kernel event into the state machine. Same thread,
/// synchronous — the single-threaded architecture makes the
/// streaming-into-UI path exactly as boring as it should be.
pub fn WeiApp::on_conv_event(self : WeiApp, ev : @kernel.ConvEvent) -> Unit {
  let msg = match ev {
    @kernel.ConvEvent::ItemAppended(item) =>
      Msg::ItemAppended(
        id=item.id,
        is_user=item.kind is @kernel.ItemKind::User,
        text=item.text,
      )
    @kernel.ConvEvent::TextDelta(id~, delta~) => Msg::Delta(id~, text=delta)
    @kernel.ConvEvent::ReasoningDelta(id~, delta~) =>
      Msg::Reasoning(id~, text=delta)
    @kernel.ConvEvent::TurnEnded(id~) => Msg::TurnEnded(id~)
    @kernel.ConvEvent::TurnFailed(id~, message~) =>
      Msg::TurnFailed(id~, message~)
    @kernel.ConvEvent::Notice(text) => Msg::NoticeMsg(text)
    @kernel.ConvEvent::Usage(..) => return // v1: cost lands in a later slice
  }
  self.canvas.dispatch(msg)
  mark_model_transition(msg)
  // this path has no shell-visible cause (it is async), so nothing
  // else will ever mark the frame stale — without this, streamed
  // content is invisible until the user happens to touch the window
  @shell.invalidate()
  // chat auto-stick: new content pins the view to the bottom edge
  match msg {
    Msg::ItemAppended(..) | Msg::Delta(..) =>
      self.canvas.scroll_to_bottom("chat")
    _ => ()
  }
}

///|
/// Dispatch with effect execution. This is the ONLY entry the shell
/// bridge and tests need: intentions go in, effects come out correctly.
pub fn WeiApp::dispatch(self : WeiApp, msg : Msg) -> Unit {
  // Effects observe intent before the pure update consumes the draft.
  let steer_text = match msg {
    SubmitComposer => {
      let model = self.canvas.get_model()
      match model.steer_target {
        Some(id) =>
          if model.draft.trim(chars=" \t\r\n") != "" {
            Some((id, model.draft))
          } else {
            None
          }
        None => None
      }
    }
    _ => None
  }
  let send_text = match msg {
    SubmitComposer => {
      let model = self.canvas.get_model()
      if model.steer_target is None &&
        model.draft.trim(chars=" \t\r\n") != "" &&
        !model.sending {
        Some(model.draft)
      } else {
        None
      }
    }
    SubmitTask => {
      let model = self.canvas.get_model()
      if model.draft.trim(chars=" \t\r\n") != "" {
        Some(model.draft)
      } else {
        None
      }
    }
    _ => None
  }
  let send_metadata = match msg {
    SubmitComposer => {
      let model = self.canvas.get_model()
      if model.steer_target is None &&
        model.draft.trim(chars=" \t\r\n") != "" &&
        !model.sending {
        Some(composer_context_metadata(model))
      } else {
        None
      }
    }
    _ => None
  }
  self.canvas.dispatch(msg)
  mark_model_transition(msg)
  match msg {
    SubmitComposer => {
      match (steer_text, self.tasks) {
        (Some((id, text)), Some(runner)) => {
          let ok = try {
            runner.board.steer(id, text.trim(chars=" \t\r\n").to_string())
            true
          } catch {
            _ => false
          }
          self.canvas.dispatch(
            Msg::NoticeMsg(
              if ok {
                "插话已记录。"
              } else {
                "插话写入失败。"
              },
            ),
          )
          refresh_task_snapshot(self, runner)
        }
        _ => ()
      }
      match (send_text, self.conv) {
        (Some(text), Some(conv)) =>
          match
            spawn_turn(conv, text, self, metadata=send_metadata.unwrap_or("{}")) {
            true => ()
            false => {
              self.canvas.dispatch(
                Msg::NoticeMsg(
                  "内部错误：运行时未就绪，消息未发送。",
                ),
              )
              self.canvas.dispatch(
                Msg::TurnFailed(id="", message="运行时未就绪"),
              )
              self.canvas.dispatch(Msg::EditDraft(text))
            }
          }
        (Some(text), None) => {
          self.canvas.dispatch(
            Msg::NoticeMsg("对话运行时未配置，消息未发送。"),
          )
          self.canvas.dispatch(
            Msg::TurnFailed(id="", message="对话运行时未配置"),
          )
          self.canvas.dispatch(Msg::EditDraft(text))
        }
        _ => ()
      }
    }
    SubmitTask =>
      match (send_text, self.tasks) {
        (Some(text), Some(runner)) =>
          match spawn_task(runner, text, self) {
            true => ()
            false =>
              self.canvas.dispatch(
                Msg::NoticeMsg(
                  "内部错误：运行时未就绪，任务未创建。",
                ),
              )
          }
        (Some(_), None) =>
          self.canvas.dispatch(
            Msg::NoticeMsg("任务运行时未配置，任务未创建。"),
          )
        _ => ()
      }
    RefreshBrief => refresh_brief_snapshot(self)
    CancelTask(id) =>
      match self.tasks {
        Some(runner) => {
          runner.board.cancel(id) catch {
            _ => self.canvas.dispatch(Msg::NoticeMsg("任务取消失败。"))
          }
          refresh_task_snapshot(self, runner)
        }
        None => ()
      }
    OpenTask(id) =>
      match self.tasks {
        Some(runner) =>
          if !spawn_task_detail_load(runner, id, self) {
            self.canvas.dispatch(
              Msg::NoticeMsg("运行时未就绪，无法读取任务。"),
            )
          }
        None => ()
      }
    OpenWorkspace(task_id~, path~) =>
      match self.tasks {
        Some(runner) => {
          if !spawn_workspace_load(runner, task_id, path, self) {
            self.canvas.dispatch(
              Msg::NoticeMsg("运行时未就绪，无法读取任务文件。"),
            )
          }
          ignore(spawn_task_detail_load(runner, task_id, self))
        }
        None => ()
      }
    SubmitTopicRename =>
      match (self.topics, self.canvas.get_model().selected_topic) {
        (Some(board), Some(id)) => {
          let title = self.canvas.get_model().topic_title_draft
          let ok = try {
            ignore(board.rename(id, title.trim(chars=" \t\r\n").to_string()))
            true
          } catch {
            _ => false
          }
          if ok {
            match (Some(board.list()) catch { _ => None }) {
              Some(list) => self.canvas.dispatch(Msg::TopicsLoaded(list))
              None => ()
            }
            refresh_brief_snapshot(self)
          } else {
            self.canvas.dispatch(Msg::NoticeMsg("话题重命名失败。"))
          }
        }
        _ => ()
      }
    RefineTopic(id) =>
      match (self.topics, self.provider_config) {
        (Some(board), Some(config)) => {
          self.canvas.dispatch(Msg::NoticeMsg("正在精炼话题…"))
          if !spawn_topic_refine(board, config, id, self) {
            self.canvas.dispatch(
              Msg::NoticeMsg("运行时未就绪，无法精炼话题。"),
            )
          }
        }
        _ =>
          self.canvas.dispatch(
            Msg::NoticeMsg("话题精炼运行时尚未配置。"),
          )
      }
    ArchiveTopic(id) =>
      match self.topics {
        Some(board) => {
          let ok = try {
            ignore(board.set_status(id, @kernel.TopicStatus::Archived))
            true
          } catch {
            _ => false
          }
          if ok {
            match (Some(board.list()) catch { _ => None }) {
              Some(topics) => self.canvas.dispatch(Msg::TopicsLoaded(topics))
              None => ()
            }
            self.canvas.dispatch(Msg::CloseTopic)
            refresh_brief_snapshot(self)
          } else {
            self.canvas.dispatch(Msg::NoticeMsg("话题归档失败。"))
          }
        }
        None => ()
      }
    OpenTopic(id) =>
      match self.topics {
        Some(topics) =>
          if !spawn_topic_load(topics, id, self) {
            self.canvas.dispatch(
              Msg::NoticeMsg("运行时未就绪，无法读取话题。"),
            )
          }
        None => ()
      }
    OpenOutput(id) =>
      match self.tasks {
        Some(runner) => {
          let output = self.canvas.get_model().outputs
            .iter()
            .find_first(fn(o) { o.id == id })
          match output {
            Some(output) =>
              if !spawn_output_load(runner, output, self) {
                self.canvas.dispatch(
                  Msg::OutputLoaded(
                    id~,
                    text="运行时未就绪，无法读取产出。",
                  ),
                )
              }
            None => ()
          }
        }
        None => ()
      }
    OpenSearchHit(hit) =>
      match hit.type_ {
        "topic" => self.dispatch(Msg::OpenTopic(hit.ref_id))
        "output" => self.dispatch(Msg::OpenOutput(hit.ref_id))
        "task" => self.dispatch(Msg::OpenTask(hit.ref_id))
        "workspace" =>
          match hit.ref_id.rev_find(":") {
            Some(index) =>
              match hit.task_id {
                Some(task_id) =>
                  self.dispatch(
                    Msg::OpenWorkspace(
                      task_id~,
                      path=hit.ref_id.substring(
                        start=index + 1,
                        end=hit.ref_id.length(),
                      ),
                    ),
                  )
                None => ()
              }
            None => ()
          }
        _ => ()
      }
    EditSearch(query) => run_search_effect(self, query)
    ActivateSearch =>
      if self.canvas.get_model().search_query != "" {
        run_search_effect(self, self.canvas.get_model().search_query)
      }
    _ => ()
  }
}
