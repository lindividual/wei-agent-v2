///|
/// The application model: pure data, pure transitions — the TEA discipline.
/// Effects (spawning a provider turn) never happen here; the runtime
/// wrapper observes messages and performs them. What the model DOES
/// carry is everything the user can see, because the view is a pure
/// function of it.

///|
/// One visible item — a projection of the kernel's stream item plus
/// the ephemeral presentation state (in-flight, failed) that the
/// stream itself records only when final.
#derive(Show, Debug)
pub(all) struct ItemView {
  id : String
  is_user : Bool
  text : String
  reasoning : String
  streaming : Bool
  error : String
}

///|
#derive(Eq, Show, Debug)
pub(all) enum AppView {
  Brief
  Topics
  Tasks
  Outputs
}

///|
#derive(Show, Debug)
pub(all) struct AppModel {
  items : Array[ItemView]
  tasks : Array[@kernel.Task]
  selected_task : String?
  task_steps : Array[@kernel.TaskStep]
  task_detail_loading : Bool
  selected_workspace_task : String?
  selected_workspace_path : String?
  workspace_detail : String
  workspace_detail_loading : Bool
  topics : Array[@kernel.Topic]
  selected_topic : String?
  topic_items : Array[@kernel.Item]
  topic_detail_loading : Bool
  renaming_topic : Bool
  topic_title_draft : String
  outputs : Array[@kernel.Output]
  selected_output : String?
  output_detail : String
  output_detail_loading : Bool
  brief : @kernel.BriefSurface?
  brief_a2ui : @kernel.A2uiSurface?
  search_active : Bool
  search_query : String
  search_results : @kernel.SearchResults?
  focus_item_id : String?
  steer_target : String?
  draft : String
  active_view : AppView
  dock_active : Bool
  /// a turn is in flight — the composer refuses concurrent sends
  sending : Bool
  /// transient operational notices (retry backoff etc.), "" when none
  notice : String
}

///|
pub fn AppModel::new() -> AppModel {
  {
    items: [],
    tasks: [],
    selected_task: None,
    task_steps: [],
    task_detail_loading: false,
    selected_workspace_task: None,
    selected_workspace_path: None,
    workspace_detail: "",
    workspace_detail_loading: false,
    topics: [],
    selected_topic: None,
    topic_items: [],
    topic_detail_loading: false,
    renaming_topic: false,
    topic_title_draft: "",
    outputs: [],
    selected_output: None,
    output_detail: "",
    output_detail_loading: false,
    brief: None,
    brief_a2ui: None,
    search_active: false,
    search_query: "",
    search_results: None,
    focus_item_id: None,
    steer_target: None,
    draft: "",
    active_view: Brief,
    dock_active: false,
    sending: false,
    notice: "",
  }
}

///|
/// Messages are the ONLY way the model changes — user intentions and
/// kernel observations travel the same channel, because to the state
/// machine they are the same kind of thing: events that happened.
#derive(Show, Debug)
pub(all) enum Msg {
  // view intentions
  SelectView(AppView)
  ItemsLoaded(Array[@kernel.Item])
  // composer intentions
  EditDraft(String)
  SubmitComposer
  SubmitTask
  TasksLoaded(Array[@kernel.Task])
  OpenTask(String)
  TaskDetailLoaded(id~ : String, steps~ : Array[@kernel.TaskStep])
  CloseTask
  OpenWorkspace(task_id~ : String, path~ : String)
  WorkspaceLoaded(task_id~ : String, path~ : String, text~ : String)
  CloseWorkspace
  TopicsLoaded(Array[@kernel.Topic])
  OpenTopic(String)
  ArchiveTopic(String)
  RefineTopic(String)
  BeginRenameTopic
  EditTopicTitle(String)
  SubmitTopicRename
  CancelTopicRename
  TopicDetailLoaded(id~ : String, items~ : Array[@kernel.Item])
  CloseTopic
  OutputsLoaded(Array[@kernel.Output])
  OpenOutput(String)
  OutputLoaded(id~ : String, text~ : String)
  CloseOutput
  CancelTask(String)
  BeginSteer(String)
  BriefLoaded(@kernel.BriefSurface)
  RefreshBrief
  A2uiEnvelope(String)
  ActivateSearch
  EditSearch(String)
  SearchLoaded(@kernel.SearchResults)
  OpenSearchHit(@kernel.SearchHit)
  FocusItemHandled
  CloseSearch
  ActivateDock
  /// escape key, the ✕ button and mask taps all mean the same thing —
  /// one message, because the state machine must not care which
  /// finger or key said it
  CloseDock
  // kernel observations, mirrored from ConvEvent
  ItemAppended(id~ : String, is_user~ : Bool, text~ : String)
  Delta(id~ : String, text~ : String)
  Reasoning(id~ : String, text~ : String)
  TurnEnded(id~ : String)
  TurnFailed(id~ : String, message~ : String)
  NoticeMsg(String)
}

///|
fn find_item(items : Array[ItemView], id : String) -> Int32? {
  for i, item in items {
    if item.id == id {
      return Some(i)
    }
  }
  None
}

///|
pub fn update(msg : Msg, model : AppModel) -> AppModel {
  match msg {
    SelectView(view) => { ..model, active_view: view, dock_active: false, }
    ItemsLoaded(items) => {
      let views = items.map(fn(item) {
        {
          id: item.id,
          is_user: item.kind is @kernel.ItemKind::User,
          text: item.text,
          reasoning: "",
          streaming: false,
          error: "",
        }
      })
      { ..model, items: views, }
    }
    EditDraft(text) => { ..model, draft: text, }
    ActivateDock => { ..model, dock_active: true, }
    CloseDock => { ..model, dock_active: false, }
    SubmitComposer =>
      // the composer refuses empty and concurrent sends — the message
      // is still meaningful (it is HOW sending is attempted), the model
      // simply does not transition for attempts that cannot send
      if model.draft.trim(chars=" \t\r\n") == "" || model.sending {
        model
      } else if model.steer_target is Some(_) {
        { ..model, draft: "", steer_target: None, }
      } else {
        {
          ..model,
          draft: "",
          sending: true,
          dock_active: true,
          steer_target: None,
        }
      }
    SubmitTask =>
      if model.draft.trim(chars=" \t\r\n") == "" {
        model
      } else {
        { ..model, draft: "", }
      }
    TasksLoaded(tasks) => { ..model, tasks, }
    OpenTask(id) =>
      {
        ..model,
        selected_task: Some(id),
        task_steps: [],
        task_detail_loading: true,
      }
    TaskDetailLoaded(id~, steps~) =>
      if model.selected_task == Some(id) {
        { ..model, task_steps: steps, task_detail_loading: false, }
      } else {
        model
      }
    CloseTask =>
      {
        ..model,
        selected_task: None,
        task_steps: [],
        task_detail_loading: false,
        selected_workspace_task: None,
        selected_workspace_path: None,
        workspace_detail: "",
        workspace_detail_loading: false,
      }
    OpenWorkspace(task_id~, path~) =>
      {
        ..model,
        active_view: Tasks,
        selected_task: Some(task_id),
        selected_workspace_task: Some(task_id),
        selected_workspace_path: Some(path),
        workspace_detail: "",
        workspace_detail_loading: true,
      }
    WorkspaceLoaded(task_id~, path~, text~) =>
      if model.selected_workspace_task == Some(task_id) &&
        model.selected_workspace_path == Some(path) {
        { ..model, workspace_detail: text, workspace_detail_loading: false, }
      } else {
        model
      }
    CloseWorkspace =>
      {
        ..model,
        selected_workspace_task: None,
        selected_workspace_path: None,
        workspace_detail: "",
        workspace_detail_loading: false,
      }
    TopicsLoaded(topics) => { ..model, topics, }
    OpenTopic(id) =>
      {
        ..model,
        selected_topic: Some(id),
        topic_items: [],
        topic_detail_loading: true,
      }
    TopicDetailLoaded(id~, items~) =>
      if model.selected_topic == Some(id) {
        { ..model, topic_items: items, topic_detail_loading: false, }
      } else {
        model
      }
    ArchiveTopic(_id) | RefineTopic(_id) => model
    BeginRenameTopic =>
      match model.selected_topic {
        Some(id) =>
          match model.topics.iter().find_first(fn(t) { t.id == id }) {
            Some(topic) =>
              {
                ..model,
                renaming_topic: true,
                topic_title_draft: topic.title,
                dock_active: false,
              }
            None => model
          }
        None => model
      }
    EditTopicTitle(text) => { ..model, topic_title_draft: text, }
    CancelTopicRename =>
      { ..model, renaming_topic: false, topic_title_draft: "", }
    SubmitTopicRename =>
      if model.topic_title_draft.trim(chars=" \t\r\n") == "" {
        model
      } else {
        { ..model, renaming_topic: false, }
      }
    CloseTopic =>
      {
        ..model,
        selected_topic: None,
        topic_items: [],
        topic_detail_loading: false,
      }
    OutputsLoaded(outputs) => { ..model, outputs, }
    OpenOutput(id) =>
      {
        ..model,
        selected_output: Some(id),
        output_detail: "",
        output_detail_loading: true,
      }
    OutputLoaded(id~, text~) =>
      if model.selected_output == Some(id) {
        { ..model, output_detail: text, output_detail_loading: false, }
      } else {
        model
      }
    CloseOutput =>
      {
        ..model,
        selected_output: None,
        output_detail: "",
        output_detail_loading: false,
      }
    CancelTask(_) => model
    BeginSteer(id) => { ..model, steer_target: Some(id), dock_active: true, }
    BriefLoaded(brief) => {
      let base = { ..model, brief: Some(brief), }
      let validation = @kernel.parse_a2ui_message(
        @kernel.brief_a2ui_create_surface_json(brief),
      )
      match validation.message {
        Some(@kernel.A2uiMessage::CreateSurface(surface)) =>
          { ..base, brief_a2ui: Some(surface), }
        _ =>
          { ..base, brief_a2ui: None, notice: "简报界面校验失败。", }
      }
    }
    A2uiEnvelope(text) => {
      let validation = @kernel.parse_a2ui_message_text(text)
      if validation.errors.length() > 0 {
        { ..model, notice: "界面更新校验失败。", }
      } else {
        match validation.message {
          Some(message) =>
            match model.brief_a2ui {
              Some(surface) => {
                let (next, errors) = @kernel.apply_a2ui_message(
                  surface, message,
                )
                if errors.length() > 0 {
                  { ..model, notice: "界面更新被拒绝。", }
                } else {
                  { ..model, brief_a2ui: next, }
                }
              }
              None =>
                match message {
                  @kernel.A2uiMessage::CreateSurface(surface) =>
                    { ..model, brief_a2ui: Some(surface), }
                  _ => { ..model, notice: "界面尚未创建。", }
                }
            }
          None => { ..model, notice: "界面更新校验失败。", }
        }
      }
    }
    ActivateSearch => { ..model, search_active: true, dock_active: false, }
    EditSearch(text) => { ..model, search_query: text, search_active: true, }
    SearchLoaded(results) => { ..model, search_results: Some(results), }
    OpenSearchHit(hit) => {
      let base = {
        ..model,
        search_active: false,
        search_query: "",
        search_results: None,
      }
      match hit.type_ {
        "message" =>
          { ..base, dock_active: true, focus_item_id: Some(hit.ref_id), }
        "topic" =>
          {
            ..base,
            active_view: Topics,
            selected_topic: Some(hit.ref_id),
            topic_items: [],
            topic_detail_loading: true,
          }
        "output" =>
          {
            ..base,
            active_view: Outputs,
            selected_output: Some(hit.ref_id),
            output_detail: "",
            output_detail_loading: true,
          }
        "task" =>
          {
            ..base,
            active_view: Tasks,
            selected_task: Some(hit.ref_id),
            task_steps: [],
            task_detail_loading: true,
          }
        "workspace" =>
          match hit.ref_id.rev_find(":") {
            Some(index) =>
              {
                ..base,
                active_view: Tasks,
                selected_task: hit.task_id,
                selected_workspace_task: hit.task_id,
                selected_workspace_path: Some(
                  hit.ref_id.substring(start=index + 1, end=hit.ref_id.length()),
                ),
                workspace_detail: "",
                workspace_detail_loading: true,
              }
            None =>
              {
                ..base,
                active_view: Tasks,
                notice: "任务文件定位失败。",
              }
          }
        _ => base
      }
    }
    FocusItemHandled => { ..model, focus_item_id: None, }
    CloseSearch =>
      { ..model, search_active: false, search_query: "", search_results: None, }
    ItemAppended(id~, is_user~, text~) => {
      let items = model.items.copy()
      items.push({
        id,
        is_user,
        text,
        reasoning: "",
        streaming: !is_user,
        error: "",
      })
      { ..model, items, }
    }
    Delta(id~, text~) =>
      match find_item(model.items, id) {
        Some(i) => {
          let items = model.items.copy()
          items[i] = { ..items[i], text: items[i].text + text, }
          { ..model, items, }
        }
        None => model
      }
    Reasoning(id~, text~) =>
      match find_item(model.items, id) {
        Some(i) => {
          let items = model.items.copy()
          items[i] = { ..items[i], reasoning: items[i].reasoning + text, }
          { ..model, items, }
        }
        None => model
      }
    TurnEnded(id~) =>
      match find_item(model.items, id) {
        Some(i) => {
          let items = model.items.copy()
          items[i] = { ..items[i], streaming: false, }
          { ..model, items, sending: false, }
        }
        None => { ..model, sending: false, }
      }
    TurnFailed(id~, message~) =>
      match find_item(model.items, id) {
        Some(i) => {
          let items = model.items.copy()
          items[i] = { ..items[i], streaming: false, error: message, }
          { ..model, items, sending: false, }
        }
        None => { ..model, sending: false, }
      }
    RefreshBrief => model
    NoticeMsg(text) => { ..model, notice: text, }
  }
}
