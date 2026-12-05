///|
/// The turn loop: user says something, the assistant's reply streams back,
/// everything persists as it happens.
///
/// Design rules:
/// - the stream is the state. A crash mid-reply loses nothing already
///   written — the partial assistant text is in SQLite because every
///   delta is written through, not buffered for a final commit;
/// - failure is data, not control flow: a failed turn is recorded on
///   the item's metadata and reported as an event. The conversation
///   itself never becomes unusable because one reply failed;
/// - context assembly is a pure projection of the stream — the same
///   items the user sees are what the model sees, no hidden state;
/// - the clock is injected: replaying a journal must be able to
///   reproduce timestamps exactly (see docs/agent-design.md).
pub(all) struct Conversation {
  storage : Storage
  config : ProviderConfig
  clock : () -> Int64
  system_prompt : String
}

///|
/// What the UI observes. One enum, because the UI is a state machine:
/// these are its input messages, not a tangle of parallel callbacks.
#derive(Show, Debug)
pub(all) enum ConvEvent {
  /// A new item joined the stream (user message, or the assistant
  /// placeholder that streaming will grow).
  ItemAppended(Item)
  /// Streaming text for the item — append to what you show.
  TextDelta(id~ : String, delta~ : String)
  /// Reasoning is display-only; it never enters the model context.
  ReasoningDelta(id~ : String, delta~ : String)
  /// The reply finished cleanly.
  TurnEnded(id~ : String)
  /// Provider usage for the completed turn: (input, output) tokens.
  Usage(id~ : String, input~ : Int32, output~ : Int32)
  /// User-facing progress, e.g. retry backoff notices.
  Notice(String)
  /// The turn failed. Partial text (if any) stays on the item;
  /// the error is also recorded in the item's metadata.
  TurnFailed(id~ : String, message~ : String)
}

///|
pub fn Conversation::new(
  storage : Storage,
  config : ProviderConfig,
  clock~ : () -> Int64,
  system_prompt~ : String = "",
) -> Conversation {
  { storage, config, clock, system_prompt, }
}

///|
/// Convenience for the real wiring: open the database and wire defaults.
pub fn Conversation::open(
  path : String,
  config : ProviderConfig,
  clock~ : () -> Int64,
  system_prompt~ : String = "",
) -> Conversation raise {
  { storage: Storage::open(path), config, clock, system_prompt, }
}

///|
pub fn Conversation::items(self : Conversation) -> Array[Item] raise {
  self.storage.all_items()
}

///|
pub fn Conversation::close(self : Conversation) -> Unit {
  self.storage.close()
}

///|
fn index_item_text(storage : Storage, item : Item, text : String) -> Unit {
  if text.trim(chars=" \t\r\n") == "" {
    return
  }
  storage.index_search_document({
    type_: "message",
    ref_id: item.id,
    title: if item.kind is User {
      "用户消息"
    } else {
      "助手回复"
    },
    body: text,
    topic_id: None,
    task_id: None,
    created_at_ms: item.created_at_ms,
  }) catch {
    _ => ()
  }
}

///|
/// A fresh id. sqlite's randomblob is a CSPRNG and sqlite is already
/// our hardest dependency — pulling no new crypto FFI for this.
pub fn Conversation::gen_id(self : Conversation) -> String raise {
  self.storage.gen_id()
}

///|
/// Project the stream into provider messages. Deliberately simple:
/// everything in order, no silent truncation. Context-window policy
/// (summarization, task-scoped filtering) is a product decision that
/// belongs to the task/topic slices — faking it early would hide
/// exactly the information those decisions need.
fn assemble_messages(
  items : Array[Item],
  system_prompt : String,
) -> Array[ChatMessage] {
  let msgs : Array[ChatMessage] = []
  if system_prompt != "" {
    msgs.push({ role: "system", content: system_prompt, })
  }
  for item in items {
    let role = match item.kind {
      User => "user"
      Assistant => "assistant"
    }
    // a failed or empty assistant turn contributes nothing but noise
    if item.text.trim(chars=" \t\r\n") == "" {
      continue
    }
    msgs.push({ role, content: item.text, })
  }
  msgs
}

///|
fn error_metadata(message : String) -> String {
  Json::object({ "error": message }).stringify()
}

///|
/// Say something. Appends the user item, opens an assistant placeholder,
/// streams the reply into it — persisting every delta — and reports
/// everything through `emit`.
///
/// This function returns normally even if the provider fails; the
/// failure is in the stream and in the events. It raises only for
/// storage failures, which mean the journal itself is broken and
/// nothing the user sees can be trusted anyway.
pub async fn Conversation::say(
  self : Conversation,
  text : String,
  emit : (ConvEvent) -> Unit,
) -> Unit {
  let now = (self.clock)()
  let user_item = Item::new(
    id=self.gen_id(),
    kind=User,
    text~,
    created_at_ms=now,
  )
  self.storage.insert(user_item)
  index_item_text(self.storage, user_item, user_item.text)
  emit(ItemAppended(user_item))
  let reply_id = self.gen_id()
  let reply_item = Item::new(
    id=reply_id,
    kind=Assistant,
    text="",
    created_at_ms=(self.clock)(),
  )
  self.storage.insert(reply_item)
  emit(ItemAppended(reply_item))
  let messages = assemble_messages(self.storage.all_items(), self.system_prompt)
  let mut accumulated = ""
  let sink = StreamSink::new(
    on_text=delta => {
      accumulated = accumulated + delta
      self.storage.update_text(reply_id, accumulated) catch {
        _ => ()
      }
      emit(TextDelta(id=reply_id, delta~))
    },
    on_reasoning=delta => emit(ReasoningDelta(id=reply_id, delta~)),
    on_usage=(input, output) => emit(Usage(id=reply_id, input~, output~)),
    on_notice=n => emit(Notice(n)),
  )
  stream_chat(self.config, messages, sink) catch {
    e => {
      let message = Show::to_string(e)
      self.storage.set_metadata(reply_id, error_metadata(message)) catch {
        _ => ()
      }
      index_item_text(self.storage, reply_item, accumulated)
      emit(TurnFailed(id=reply_id, message~))
      return
    }
  }
  index_item_text(self.storage, reply_item, accumulated)
  emit(TurnEnded(id=reply_id))
}
