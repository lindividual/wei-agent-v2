///|
/// Foreground task tools. Schemas and execution are kernel-owned so the
/// provider streaming loop remains a transport detail and task lifecycle
/// writes stay in the authoritative board.
pub(all) struct TaskToolset {
  board : TaskBoard
}

///|
pub fn TaskToolset::new(board : TaskBoard) -> TaskToolset {
  { board, }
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
  status~ : String = "",
  message~ : String,
) -> String {
  Json::object({
    "ok": Json::boolean(ok),
    "action": action,
    "task_id": task_id,
    "status": status,
    "message": message,
  }).stringify()
}

///|
fn active_status(status : TaskStatus) -> Bool {
  status is Queued || status is Running || status is WaitingUser
}

///|
/// Execute one model-requested tool. Every failure is a structured tool
/// result, never an exception crossing the provider loop.
pub fn TaskToolset::execute(
  self : TaskToolset,
  call : ToolCall,
) -> String noraise {
  let args = parse_args(call.arguments)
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
      try {
        let task = self.board.create(title~, goal~)
        tool_result(
          ok=true,
          action="dispatch_task",
          task_id=task.id,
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
pub fn TaskToolset::context(self : TaskToolset) -> String noraise {
  let tasks = self.board.list() catch {
    _ => return "任务板暂时不可读。"
  }
  let rows : Array[String] = []
  for task in tasks {
    if active_status(task.status) && rows.length() < 10 {
      rows.push(
        "- " + task.id + " | " + task.status.to_text() + " | " + task.title,
      )
    }
  }
  if rows.length() == 0 {
    "当前任务板为空。"
  } else {
    "当前任务板（id | status | title）：\n" + rows.join("\n")
  }
}
