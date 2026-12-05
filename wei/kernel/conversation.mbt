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
  task_tools : TaskToolset?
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
  task_tools~ : TaskToolset? = None,
) -> Conversation {
  { storage, config, clock, system_prompt, task_tools, }
}

///|
/// Convenience for the real wiring: open the database and wire defaults.
pub fn Conversation::open(
  path : String,
  config : ProviderConfig,
  clock~ : () -> Int64,
  system_prompt~ : String = "",
  task_tools~ : TaskToolset? = None,
) -> Conversation raise {
  { storage: Storage::open(path), config, clock, system_prompt, task_tools, }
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
fn item_topic_scope(item : Item) -> String {
  if item.metadata == "" {
    return ""
  }
  let json = @json.parse(item.metadata) catch { _ => return "" }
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
fn latest_topic_scope(items : Array[Item]) -> String {
  for index = items.length() - 1; index >= 0; index = index - 1 {
    let id = item_topic_scope(items[index])
    if id != "" {
      return id
    }
  }
  ""
}

///|
/// Project the stream into provider messages. This is deliberately a
/// projection, not a rewrite: the append-only stream stays complete, while
/// topic-scoped turns keep current-topic detail, compressed summaries, and
/// only a small recent suffix of untopiced global context.
fn assemble_messages(
  items : Array[Item],
  system_prompt : String,
  task_tools : TaskToolset?,
) -> Array[Json] {
  let msgs : Array[Json] = []
  if system_prompt != "" {
    msgs.push(Json::object({ "role": "system", "content": system_prompt }))
  }
  let mut compression = { item_ids: [], lines: [], }
  let mut scope : TopicScopeProjection? = None
  let scope_topic_id = latest_topic_scope(items)
  match task_tools {
    Some(tools) => {
      match tools.topics {
        Some(board) => {
          compression = board.compression_projection(items)
          if scope_topic_id != "" {
            scope = board.scope_projection(scope_topic_id, items)
          }
        }
        None => ()
      }
      let excluded = match scope {
        Some(projection) => projection.other_item_ids
        None => []
      }
      msgs.push(
        Json::object({
          "role": "system",
          "content": tools.context(exclude_item_ids=excluded),
        }),
      )
    }
    None => ()
  }
  match scope {
    Some(projection) => {
      let summary = projection.current_summary.trim(chars=" \t\r\n").to_string()
      let summary_text = if summary == "" { "无" } else { summary }
      msgs.push(
        Json::object({
          "role": "system",
          "content": "当前话题：" +
          projection.current_title +
          "\n当前话题摘要：" +
          summary_text +
          "\n其他话题只保留索引；需要细节时调用 search。\n" +
          projection.other_lines.join("\n"),
        }),
      )
    }
    None => ()
  }
  if compression.lines.length() > 0 {
    msgs.push(
      Json::object({
        "role": "system",
        "content": "早期话题已按精炼摘要压缩；原文仍在 SQLite 与 search 工具中，不要假装记得未列出的细节。\n" +
        compression.lines.join("\n"),
      }),
    )
  }
  for index, item in items {
    let role = match item.kind {
      User => "user"
      Assistant => "assistant"
    }
    // a failed or empty assistant turn contributes nothing but noise
    if item.text.trim(chars=" \t\r\n") == "" {
      continue
    }
    if compression.item_ids.iter().any(fn(id) { id == item.id }) {
      continue
    }
    match scope {
      Some(projection) => {
        let in_current = projection.current_item_ids
          .iter()
          .any(fn(id) { id == item.id }) ||
          item_topic_scope(item) == scope_topic_id
        let in_other = projection.other_item_ids
          .iter()
          .any(fn(id) { id == item.id })
        if !in_current {
          if in_other {
            continue
          }
          // Untopiced traffic is only recent global context, not permanent
          // foreground memory. The exact stream remains searchable.
          if index < items.length() - 6 {
            continue
          }
        }
      }
      None => ()
    }
    msgs.push(
      Json::object({
        "role": role,
        "content": item.text + composer_context_suffix(item.metadata),
      }),
    )
  }
  msgs
}

///|
fn metadata_text(json : Json, key : String) -> String {
  if json is Object(obj) {
    match obj.get(key) {
      Some(String(value)) => value
      _ => ""
    }
  } else {
    ""
  }
}

///|
/// Explain durable composer context to the model without forking history.
/// The metadata remains machine-readable in SQLite; this suffix is only the
/// prompt projection of that same fact.
fn composer_context_suffix(metadata : String) -> String {
  if metadata == "" || metadata == "{}" {
    return ""
  }
  let parsed = @json.parse(metadata) catch { _ => Json::object({}) }
  let view = metadata_text(parsed, "view")
  if view == "" {
    return ""
  }
  let mut out = "\n\n[composer_context view=" + view
  let topic_id = metadata_text(parsed, "topic_id")
  if topic_id != "" {
    out = out + " topic_id=" + topic_id
  }
  let output_id = metadata_text(parsed, "output_id")
  if output_id != "" {
    out = out + " output_id=" + output_id
  }
  let task_id = metadata_text(parsed, "task_id")
  if task_id != "" {
    out = out + " task_id=" + task_id
  }
  out + "]"
}

///|
fn error_metadata(message : String) -> String {
  Json::object({ "error": message }).stringify()
}

///|
fn merge_tool_delta(
  calls : Array[ToolCall],
  delta : StreamToolCallDelta,
) -> Unit {
  while calls.length() <= delta.index {
    calls.push({ id: "", name: "", arguments: "", })
  }
  let old = calls[delta.index]
  calls[delta.index] = {
    id: old.id + delta.id,
    name: old.name + delta.name,
    arguments: old.arguments + delta.arguments,
  }
}

///|
fn assistant_tool_calls_message(
  content : String,
  calls : Array[ToolCall],
) -> Json {
  let encoded = calls.map(fn(call) {
    Json::object({
      "id": call.id,
      "type": "function",
      "function": Json::object({
        "name": call.name,
        "arguments": call.arguments,
      }),
    })
  })
  Json::object({
    "role": "assistant",
    "content": content,
    "tool_calls": Json::array(encoded),
  })
}

///|
fn tool_result_message(call : ToolCall, result : String) -> Json {
  Json::object({ "role": "tool", "tool_call_id": call.id, "content": result })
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
  metadata~ : String = "{}",
) -> Unit {
  let now = (self.clock)()
  let user_item = Item::new(
    id=self.gen_id(),
    kind=User,
    text~,
    created_at_ms=now,
    metadata~,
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
    metadata~,
  )
  self.storage.insert(reply_item)
  emit(ItemAppended(reply_item))
  let messages = assemble_messages(
    self.storage.all_items(),
    self.system_prompt,
    self.task_tools,
  )
  let tools = match self.task_tools {
    Some(_) => task_tool_schemas()
    None => []
  }
  let mut accumulated = ""
  for round = 1; round <= 3; round = round + 1 {
    let round_calls : Array[ToolCall] = []
    let finish_reason : Ref[String] = { val: "", }
    let mut round_text = ""
    let sink = StreamSink::new(
      on_text=delta => {
        accumulated = accumulated + delta
        round_text = round_text + delta
        self.storage.update_text(reply_id, accumulated) catch {
          _ => ()
        }
        emit(TextDelta(id=reply_id, delta~))
      },
      on_reasoning=delta => emit(ReasoningDelta(id=reply_id, delta~)),
      on_usage=(input, output) => emit(Usage(id=reply_id, input~, output~)),
      on_notice=n => emit(Notice(n)),
      on_tool_call=delta => merge_tool_delta(round_calls, delta),
      on_finish=reason => finish_reason.val = reason,
    )
    stream_chat_json(self.config, messages, sink, tools~) catch {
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
    if finish_reason.val == "tool_calls" && round_calls.length() > 0 {
      match self.task_tools {
        Some(task_tools) => {
          messages.push(assistant_tool_calls_message(round_text, round_calls))
          for call in round_calls {
            let result = task_tools.execute_async(call)
            messages.push(tool_result_message(call, result))
          }
        }
        None => break
      }
    } else {
      break
    }
  }
  index_item_text(self.storage, reply_item, accumulated)
  emit(TurnEnded(id=reply_id))
}
