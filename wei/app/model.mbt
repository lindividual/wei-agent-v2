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
  outputs : Array[@kernel.Output]
  brief : @kernel.BriefSurface?
  search_active : Bool
  search_query : String
  search_results : @kernel.SearchResults?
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
    outputs: [],
    brief: None,
    search_active: false,
    search_query: "",
    search_results: None,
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
  // composer intentions
  EditDraft(String)
  SubmitComposer
  SubmitTask
  TasksLoaded(Array[@kernel.Task])
  OutputsLoaded(Array[@kernel.Output])
  CancelTask(String)
  BeginSteer(String)
  BriefLoaded(@kernel.BriefSurface)
  ActivateSearch
  EditSearch(String)
  SearchLoaded(@kernel.SearchResults)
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
    OutputsLoaded(outputs) => { ..model, outputs, }
    CancelTask(_) => model
    BeginSteer(id) => { ..model, steer_target: Some(id), dock_active: true, }
    BriefLoaded(brief) => { ..model, brief: Some(brief), }
    ActivateSearch => { ..model, search_active: true, dock_active: false, }
    EditSearch(text) => { ..model, search_query: text, search_active: true, }
    SearchLoaded(results) => { ..model, search_results: Some(results), }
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
    NoticeMsg(text) => { ..model, notice: text, }
  }
}
