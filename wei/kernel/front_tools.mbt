///|
/// Foreground task tools. Schemas and execution are kernel-owned so the
/// provider streaming loop remains a transport detail and task lifecycle
/// writes stay in the authoritative board.
pub(all) struct TaskToolset {
  board : TaskBoard
  topics : TopicBoard?
  search : SearchService?
  config : ProviderConfig?
}

///|
pub fn TaskToolset::new(
  board : TaskBoard,
  topics~ : TopicBoard? = None,
  search~ : SearchService? = None,
  config~ : ProviderConfig? = None,
) -> TaskToolset {
  { board, topics, search, config, }
}

///|
fn string_schema(description : String) -> Json {
  Json::object({ "type": "string", "description": description })
}

///|
/// OpenAI-compatible tool schemas exposed to the foreground model.
pub fn task_tool_schemas() -> Array[Json] {
  [
    Json::object({
      "type": "function",
      "function": Json::object({
        "name": "dispatch_task",
        "description": "Create a durable long-running task when the user asks for work that should continue outside the immediate chat turn.",
        "parameters": Json::object({
          "type": "object",
          "properties": Json::object({
            "title": string_schema("Short task title"),
            "goal": string_schema("Complete task instruction"),
            "topic_id": string_schema(
              "Optional exact topic id this task belongs to",
            ),
          }),
          "required": Json::array(["title", "goal"]),
        }),
      }),
    }),
    Json::object({
      "type": "function",
      "function": Json::object({
        "name": "cancel_task",
        "description": "Cancel a queued or running task by exact task id.",
        "parameters": Json::object({
          "type": "object",
          "properties": Json::object({
            "task_id": string_schema("Exact task id from the task board"),
          }),
          "required": Json::array(["task_id"]),
        }),
      }),
    }),
    Json::object({
      "type": "function",
      "function": Json::object({
        "name": "steer_task",
        "description": "Add a user steering instruction to a running task by exact task id.",
        "parameters": Json::object({
          "type": "object",
          "properties": Json::object({
            "task_id": string_schema("Exact task id from the task board"),
            "text": string_schema("Steering instruction"),
          }),
          "required": Json::array(["task_id", "text"]),
        }),
      }),
    }),
    Json::object({
      "type": "function",
      "function": Json::object({
        "name": "create_topic",
        "description": "Create a semantic topic. Optionally annotate one contiguous range using exact stream item ids from the context.",
        "parameters": Json::object({
          "type": "object",
          "properties": Json::object({
            "title": string_schema("Topic title"),
            "summary": string_schema("Short topic summary"),
            "start_item_id": string_schema(
              "Optional exact first stream item id",
            ),
            "end_item_id": string_schema("Optional exact last stream item id"),
          }),
          "required": Json::array(["title"]),
        }),
      }),
    }),
    Json::object({
      "type": "function",
      "function": Json::object({
        "name": "rename_topic",
        "description": "Rename an existing topic by exact topic id.",
        "parameters": Json::object({
          "type": "object",
          "properties": Json::object({
            "topic_id": string_schema("Exact topic id"),
            "title": string_schema("New topic title"),
          }),
          "required": Json::array(["topic_id", "title"]),
        }),
      }),
    }),
    Json::object({
      "type": "function",
      "function": Json::object({
        "name": "archive_topic",
        "description": "Archive an existing topic by exact topic id without deleting messages or tasks.",
        "parameters": Json::object({
          "type": "object",
          "properties": Json::object({
            "topic_id": string_schema("Exact topic id"),
          }),
          "required": Json::array(["topic_id"]),
        }),
      }),
    }),
    Json::object({
      "type": "function",
      "function": Json::object({
        "name": "add_messages_to_topic",
        "description": "Annotate one contiguous stream range with an existing topic. Overlapping ranges are rejected.",
        "parameters": Json::object({
          "type": "object",
          "properties": Json::object({
            "topic_id": string_schema("Exact topic id"),
            "start_item_id": string_schema("Exact first stream item id"),
            "end_item_id": string_schema("Exact last stream item id"),
          }),
          "required": Json::array(["topic_id", "start_item_id", "end_item_id"]),
        }),
      }),
    }),
    Json::object({
      "type": "function",
      "function": Json::object({
        "name": "merge_topic",
        "description": "Merge one source topic into a surviving target topic using exact topic ids. Ranges, tasks, and outputs move; the source topic is removed.",
        "parameters": Json::object({
          "type": "object",
          "properties": Json::object({
            "source_topic_id": string_schema("Exact topic id to merge away"),
            "target_topic_id": string_schema("Exact surviving topic id"),
          }),
          "required": Json::array(["source_topic_id", "target_topic_id"]),
        }),
      }),
    }),
    Json::object({
      "type": "function",
      "function": Json::object({
        "name": "refine_topic",
        "description": "Compress one annotated topic into a durable refined title and summary using its exact topic id. Use when a topic has enough conversation detail that future turns should rely on a compressed summary.",
        "parameters": Json::object({
          "type": "object",
          "properties": Json::object({
            "topic_id": string_schema("Exact topic id"),
          }),
          "required": Json::array(["topic_id"]),
        }),
      }),
    }),
    Json::object({
      "type": "function",
      "function": Json::object({
        "name": "web_search",
        "description": "Search the public web for one current fact. Use sparingly; for broad research or batch crawling, dispatch a task instead.",
        "parameters": Json::object({
          "type": "object",
          "properties": Json::object({
            "query": string_schema("Web search query"),
          }),
          "required": Json::array(["query"]),
        }),
      }),
    }),
    Json::object({
      "type": "function",
      "function": Json::object({
        "name": "fetch_url",
        "description": "Fetch one public HTTP or HTTPS URL and extract capped plain text for verification. Do not use for batch crawling.",
        "parameters": Json::object({
          "type": "object",
          "properties": Json::object({
            "url": string_schema("Public HTTP or HTTPS URL"),
          }),
          "required": Json::array(["url"]),
        }),
      }),
    }),
    Json::object({
      "type": "function",
      "function": Json::object({
        "name": "search",
        "description": "Search durable messages, topics, tasks, outputs, and task workspace files. Use this to recall exact ids or prior facts before answering.",
        "parameters": Json::object({
          "type": "object",
          "properties": Json::object({ "query": string_schema("Search query") }),
          "required": Json::array(["query"]),
        }),
      }),
    }),
  ]
}

///|
fn tool_json_string(json : Json, key : String) -> String {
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
fn parse_args(text : String) -> Json {
  @json.parse(text) catch {
    _ => Json::object({})
  }
}

///|
fn tool_result(
  ok~ : Bool,
  action~ : String,
  task_id~ : String = "",
  topic_id~ : String = "",
  status~ : String = "",
  message~ : String,
) -> String {
  Json::object({
    "ok": Json::boolean(ok),
    "action": action,
    "task_id": task_id,
    "topic_id": topic_id,
    "status": status,
    "message": message,
  }).stringify()
}

///|
fn topic_missing(action : String) -> String {
  tool_result(ok=false, action~, message="topic tools are not configured")
}

///|
fn execute_topic_tool(
  topics : TopicBoard?,
  name : String,
  args : Json,
) -> String? {
  let is_topic_tool = name == "create_topic" ||
    name == "rename_topic" ||
    name == "archive_topic" ||
    name == "add_messages_to_topic" ||
    name == "merge_topic"
  if !is_topic_tool {
    return None
  }
  guard topics is Some(board) else {
    return Some(
      tool_result(
        ok=false,
        action=name,
        message="topic tools are not configured",
      ),
    )
  }
  let result = try {
    match name {
      "create_topic" => {
        let title = tool_json_string(args, "title")
        let summary = tool_json_string(args, "summary")
        let start_id = tool_json_string(args, "start_item_id")
        let end_id = tool_json_string(args, "end_item_id")
        let topic = board.create(
          title~,
          summary~,
          start_item_id=start_id,
          end_item_id=end_id,
        )
        tool_result(
          ok=true,
          action=name,
          topic_id=topic.id,
          status="active",
          message="topic created",
        )
      }
      "rename_topic" => {
        let id = tool_json_string(args, "topic_id")
        let topic = board.rename(id, tool_json_string(args, "title"))
        tool_result(
          ok=true,
          action=name,
          topic_id=topic.id,
          status=topic.status.to_text(),
          message="topic renamed",
        )
      }
      "archive_topic" => {
        let id = tool_json_string(args, "topic_id")
        let topic = board.set_status(id, TopicStatus::Archived)
        tool_result(
          ok=true,
          action=name,
          topic_id=topic.id,
          status="archived",
          message="topic archived",
        )
      }
      "merge_topic" => {
        let source_id = tool_json_string(args, "source_topic_id")
        let target_id = tool_json_string(args, "target_topic_id")
        let topic = board.merge(source_id, target_id)
        tool_result(
          ok=true,
          action=name,
          topic_id=topic.id,
          status=topic.status.to_text(),
          message="topic merged",
        )
      }
      "add_messages_to_topic" => {
        let id = tool_json_string(args, "topic_id")
        ignore(
          board.add_range(
            id,
            start_item_id=tool_json_string(args, "start_item_id"),
            end_item_id=tool_json_string(args, "end_item_id"),
          ),
        )
        tool_result(
          ok=true,
          action=name,
          topic_id=id,
          message="messages added to topic",
        )
      }
      _ => tool_result(ok=false, action=name, message="unknown topic tool")
    }
  } catch {
    e => tool_result(ok=false, action=name, message=Show::to_string(e))
  }
  Some(result)
}

///|
fn active_status(status : TaskStatus) -> Bool {
  status is Queued || status is Running || status is WaitingUser
}

///|
fn search_tool_result(service : SearchService?, query : String) -> String {
  let trimmed = query.trim(chars=" \t\r\n").to_string()
  if trimmed == "" {
    return Json::object({
      "ok": Json::boolean(false),
      "action": "search",
      "message": "query is required",
    }).stringify()
  }
  guard service is Some(search) else {
    return Json::object({
      "ok": Json::boolean(false),
      "action": "search",
      "message": "search is not configured",
    }).stringify()
  }
  try {
    let results = search.query(trimmed, per_group=3)
    let groups : Array[Json] = []
    for group in results.groups {
      let hits : Array[Json] = []
      for hit in group.hits {
        let clean = hit.body.replace(old="\n", new=" ")
        let body = if clean.length() > 240 {
          clean.substring(start=0, end=240) + "…"
        } else {
          clean
        }
        hits.push(
          Json::object({
            "type": hit.type_,
            "ref_id": hit.ref_id,
            "title": hit.title,
            "body": body,
            "topic_id": hit.topic_id.unwrap_or(""),
            "task_id": hit.task_id.unwrap_or(""),
          }),
        )
      }
      groups.push(
        Json::object({
          "type": group.type_,
          "title": group.title,
          "hits": Json::array(hits),
        }),
      )
    }
    Json::object({
      "ok": Json::boolean(true),
      "action": "search",
      "query": results.query,
      "total": Json::number(results.total.to_double()),
      "groups": Json::array(groups),
    }).stringify()
  } catch {
    e =>
      Json::object({
        "ok": Json::boolean(false),
        "action": "search",
        "message": Show::to_string(e),
      }).stringify()
  }
}

///|
/// Execute one model-requested tool. Every failure is a structured tool
/// result, never an exception crossing the provider loop.
pub fn TaskToolset::execute(
  self : TaskToolset,
  call : ToolCall,
) -> String noraise {
  let args = parse_args(call.arguments)
  if call.name == "search" {
    return search_tool_result(self.search, tool_json_string(args, "query"))
  }
  match execute_topic_tool(self.topics, call.name, args) {
    Some(result) => return result
    None => ()
  }
  match call.name {
    "dispatch_task" => {
      let title = tool_json_string(args, "title")
        .trim(chars=" \t\r\n")
        .to_string()
      let goal = tool_json_string(args, "goal")
        .trim(chars=" \t\r\n")
        .to_string()
      if title == "" || goal == "" {
        return tool_result(
          ok=false,
          action="dispatch_task",
          message="title and goal are required",
        )
      }
      let topic_text = tool_json_string(args, "topic_id")
        .trim(chars=" \t\r\n")
        .to_string()
      let topic_id = if topic_text == "" { None } else { Some(topic_text) }
      match (topic_id, self.topics) {
        (Some(id), Some(topics)) =>
          match (Some(topics.get(id)) catch { _ => None }) {
            Some(Some(_)) => ()
            _ =>
              return tool_result(
                ok=false,
                action="dispatch_task",
                topic_id=id,
                message="topic not found",
              )
          }
        (Some(id), None) =>
          return tool_result(
            ok=false,
            action="dispatch_task",
            topic_id=id,
            message="topic tools are not configured",
          )
        (None, _) => ()
      }
      try {
        let task = self.board.create(title~, goal~, topic_id~)
        tool_result(
          ok=true,
          action="dispatch_task",
          task_id=task.id,
          topic_id=task.topic_id.unwrap_or(""),
          status=task.status.to_text(),
          message="task queued",
        )
      } catch {
        e =>
          tool_result(
            ok=false,
            action="dispatch_task",
            message=Show::to_string(e),
          )
      }
    }
    "cancel_task" => {
      let id = tool_json_string(args, "task_id")
      try {
        match self.board.storage.get_task(id) {
          Some(task) =>
            if active_status(task.status) {
              self.board.cancel(id)
              tool_result(
                ok=true,
                action="cancel_task",
                task_id=id,
                status="cancelled",
                message="task cancelled",
              )
            } else {
              tool_result(
                ok=false,
                action="cancel_task",
                task_id=id,
                status=task.status.to_text(),
                message="task is not active",
              )
            }
          None =>
            tool_result(
              ok=false,
              action="cancel_task",
              task_id=id,
              message="task not found",
            )
        }
      } catch {
        e =>
          tool_result(
            ok=false,
            action="cancel_task",
            task_id=id,
            message=Show::to_string(e),
          )
      }
    }
    "steer_task" => {
      let id = tool_json_string(args, "task_id")
      let text = tool_json_string(args, "text")
        .trim(chars=" \t\r\n")
        .to_string()
      if text == "" {
        return tool_result(
          ok=false,
          action="steer_task",
          task_id=id,
          message="steering text is required",
        )
      }
      try {
        match self.board.storage.get_task(id) {
          Some(task) =>
            if task.status is Running {
              self.board.steer(id, text)
              tool_result(
                ok=true,
                action="steer_task",
                task_id=id,
                status=task.status.to_text(),
                message="steering recorded",
              )
            } else {
              tool_result(
                ok=false,
                action="steer_task",
                task_id=id,
                status=task.status.to_text(),
                message="only running tasks can be steered",
              )
            }
          None =>
            tool_result(
              ok=false,
              action="steer_task",
              task_id=id,
              message="task not found",
            )
        }
      } catch {
        e =>
          tool_result(
            ok=false,
            action="steer_task",
            task_id=id,
            message=Show::to_string(e),
          )
      }
    }
    _ => "unknown tool"
  }
}

///|
/// Compact task-board context injected into the foreground model. Exact ids
/// are intentional: cancel/steer tools must not depend on fuzzy references.
pub fn TaskToolset::context(
  self : TaskToolset,
  exclude_item_ids~ : Array[String] = [],
) -> String noraise {
  let sections : Array[String] = []
  let tasks = self.board.list() catch { _ => [] }
  let task_rows : Array[String] = []
  for task in tasks {
    if active_status(task.status) && task_rows.length() < 10 {
      task_rows.push(
        "- " + task.id + " | " + task.status.to_text() + " | " + task.title,
      )
    }
  }
  sections.push(
    if task_rows.length() == 0 {
      "当前任务板为空。"
    } else {
      "当前任务板（id | status | title）：\n" + task_rows.join("\n")
    },
  )
  match self.topics {
    Some(board) => {
      let topics = board.list() catch { _ => [] }
      let topic_rows : Array[String] = []
      for topic in topics {
        if topic_rows.length() < 10 {
          topic_rows.push(
            "- " +
            topic.id +
            " | " +
            topic.status.to_text() +
            " | " +
            topic.title,
          )
        }
      }
      sections.push(
        if topic_rows.length() == 0 {
          "当前没有话题。"
        } else {
          "当前话题（id | status | title）：\n" + topic_rows.join("\n")
        },
      )
    }
    None => ()
  }
  let items = self.board.storage.all_items() catch { _ => [] }
  let item_rows : Array[String] = []
  let start = if items.length() > 8 { items.length() - 8 } else { 0 }
  for idx, item in items {
    if idx >= start && !exclude_item_ids.iter().any(fn(id) { id == item.id }) {
      let role = if item.kind is User { "user" } else { "assistant" }
      let clean = item.text.replace(old="\n", new=" ")
      let preview = if clean.length() > 48 {
        clean.substring(start=0, end=48) + "…"
      } else {
        clean
      }
      item_rows.push("- " + item.id + " | " + role + " | " + preview)
    }
  }
  if item_rows.length() > 0 {
    sections.push(
      "最近消息精确 id（id | role | preview）：\n" +
      item_rows.join("\n"),
    )
  }
  sections.join("\n\n")
}
