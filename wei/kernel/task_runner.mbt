///|
/// Durable task execution runtime. A task owns a bounded workspace; the
/// model may inspect and edit only that workspace through explicit tools.
/// RESULT.md is written by the runtime, not merely claimed by the model,
/// and then promoted into the outputs projection.
pub(all) struct TaskRunner {
  board : TaskBoard
  config : ProviderConfig
  root : String
  clock : () -> Int64
}

///|
pub fn TaskRunner::new(
  board : TaskBoard,
  config : ProviderConfig,
  root~ : String,
  clock~ : () -> Int64,
) -> TaskRunner {
  { board, config, root, clock, }
}

///|
fn mkdirs(root : String, path : String) -> Unit {
  ignore(@fs.create_dir(root)) catch {
    _ => ()
  }
  ignore(@fs.create_dir(root + "/desk")) catch {
    _ => ()
  }
  ignore(@fs.create_dir(root + "/desk/tasks")) catch {
    _ => ()
  }
  ignore(@fs.create_dir(path)) catch {
    _ => ()
  }
}

///|
fn write_text(path : String, text : String) -> Unit raise StorageError {
  @fs.write_string_to_file(path, text, encoding="utf8") catch {
    _ => raise ExecFailed("write " + path)
  }
}

///|
fn index_output(storage : Storage, output : Output, body : String) -> Unit {
  storage.index_search_document({
    type_: "output",
    ref_id: output.id,
    title: output.title,
    body,
    topic_id: output.topic_id,
    task_id: Some(output.task_id),
    created_at_ms: output.created_at_ms,
  }) catch {
    _ => ()
  }
}

///|
fn safe_workspace_path(path : String) -> Bool {
  let trimmed = path.trim(chars=" \t\r\n").to_string()
  trimmed != "" &&
  !trimmed.has_prefix("/") &&
  !trimmed.contains("..") &&
  !trimmed.contains("\\")
}

///|
fn ensure_parent_dirs(workspace : String, rel : String) -> Unit {
  match rel.rev_find("/") {
    Some(index) => {
      let parent = rel.substring(start=0, end=index)
      ensure_parent_dirs(workspace, parent)
      ignore(@fs.create_dir(workspace + "/" + parent)) catch {
        _ => ()
      }
    }
    None => ()
  }
}

///|
fn json_field(json : Json, key : String) -> String {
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
fn parse_tool_arguments(arguments : String) -> Json {
  @json.parse(arguments) catch {
    _ => Json::object({})
  }
}

///|
fn tool_schema() -> Array[Json] {
  let string_schema = Json::object({ "type": "string" })
  [
    Json::object({
      "type": "function",
      "function": Json::object({
        "name": "workspace_read",
        "description": "Read a UTF-8 text file inside this task workspace.",
        "parameters": Json::object({
          "type": "object",
          "properties": Json::object({ "path": string_schema }),
          "required": Json::array(["path"]),
        }),
      }),
    }),
    Json::object({
      "type": "function",
      "function": Json::object({
        "name": "workspace_write",
        "description": "Write a UTF-8 text file inside this task workspace.",
        "parameters": Json::object({
          "type": "object",
          "properties": Json::object({
            "path": string_schema,
            "content": string_schema,
          }),
          "required": Json::array(["path", "content"]),
        }),
      }),
    }),
    Json::object({
      "type": "function",
      "function": Json::object({
        "name": "workspace_list",
        "description": "List files directly inside this task workspace.",
        "parameters": Json::object({
          "type": "object",
          "properties": Json::object({}),
        }),
      }),
    }),
    Json::object({
      "type": "function",
      "function": Json::object({
        "name": "workspace_promote",
        "description": "Promote an existing workspace text file into the durable outputs projection. Do not use for RESULT.md; the runtime promotes the final result itself.",
        "parameters": Json::object({
          "type": "object",
          "properties": Json::object({
            "path": string_schema,
            "title": string_schema,
            "kind": string_schema,
          }),
          "required": Json::array(["path", "title"]),
        }),
      }),
    }),
    Json::object({
      "type": "function",
      "function": Json::object({
        "name": "finish",
        "description": "Finish the task and provide the final result markdown.",
        "parameters": Json::object({
          "type": "object",
          "properties": Json::object({ "result": string_schema }),
          "required": Json::array(["result"]),
        }),
      }),
    }),
  ]
}

///|
fn output_kind_for_path(path : String, explicit : String) -> String {
  if explicit.trim(chars=" \t\r\n") != "" {
    return explicit.trim(chars=" \t\r\n").to_string()
  }
  if path.has_suffix(".md") {
    "markdown"
  } else if path.has_suffix(".csv") {
    "csv"
  } else if path.has_suffix(".json") {
    "json"
  } else {
    "text"
  }
}

///|
fn execute_workspace_tool(
  storage : Storage,
  task : Task,
  clock : () -> Int64,
  workspace : String,
  call : ToolCall,
) -> (String, Bool, String) {
  let args = parse_tool_arguments(call.arguments)
  match call.name {
    "workspace_read" => {
      let rel = json_field(args, "path")
      if !safe_workspace_path(rel) {
        return ("error: path must be a relative workspace path", false, "")
      }
      let text = @fs.read_file_to_string(workspace + "/" + rel, encoding="utf8") catch {
        _ => return ("error: file not found or not UTF-8", false, "")
      }
      if text.length() > 20000 {
        (text.substring(start=0, end=20000) + "\n[truncated]", false, "")
      } else {
        (text, false, "")
      }
    }
    "workspace_write" => {
      let rel = json_field(args, "path")
      let content = json_field(args, "content")
      if !safe_workspace_path(rel) {
        return ("error: path must be a relative workspace path", false, "")
      }
      if content.length() > 100000 {
        return ("error: content exceeds 100000 characters", false, "")
      }
      ensure_parent_dirs(workspace, rel)
      @fs.write_string_to_file(workspace + "/" + rel, content, encoding="utf8") catch {
        _ => return ("error: write failed", false, "")
      }
      storage.index_search_document({
        type_: "workspace",
        ref_id: task.id + ":" + rel,
        title: rel,
        body: content,
        topic_id: task.topic_id,
        task_id: Some(task.id),
        created_at_ms: clock(),
      }) catch {
        _ => ()
      }
      ("ok", false, "")
    }
    "workspace_list" => {
      let entries = @fs.read_dir(workspace) catch {
        _ => return ("error: workspace unavailable", false, "")
      }
      let mut out = ""
      for entry in entries {
        out = out + entry + "\n"
      }
      (out, false, "")
    }
    "workspace_promote" => {
      let rel = json_field(args, "path")
      let title = json_field(args, "title").trim(chars=" \t\r\n").to_string()
      if !safe_workspace_path(rel) || title == "" {
        return ("error: path and title are required", false, "")
      }
      if rel == "RESULT.md" {
        return ("error: RESULT.md is promoted by the runtime", false, "")
      }
      let body = @fs.read_file_to_string(workspace + "/" + rel, encoding="utf8") catch {
        _ => return ("error: file not found or not UTF-8", false, "")
      }
      let output_id = storage.gen_id() catch {
        _ => return ("error: output id generation failed", false, "")
      }
      let output = {
        id: output_id,
        task_id: task.id,
        topic_id: task.topic_id,
        title,
        path: task.workspace_path + "/" + rel,
        kind: output_kind_for_path(rel, json_field(args, "kind")),
        created_at_ms: clock(),
      }
      let ok = try {
        storage.create_output(output)
        true
      } catch {
        _ => false
      }
      if !ok {
        return ("error: output promotion failed", false, "")
      }
      index_output(storage, output, body)
      ("ok output_id=" + output.id, false, "")
    }
    "finish" => {
      let result = json_field(args, "result")
      if result.trim(chars=" \t\r\n") == "" {
        ("error: result must not be empty", false, "")
      } else {
        ("finished", true, result)
      }
    }
    _ => ("error: unknown tool " + call.name, false, "")
  }
}

///|
fn assistant_tool_message(completion : ChatCompletion) -> Json {
  let calls = completion.tool_calls.map(fn(call) {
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
    "content": completion.content,
    "tool_calls": Json::array(calls),
  })
}

///|
struct AgentOutcome {
  result : String
  error : String
  cancelled : Bool
}

///|
fn record_step(
  storage : Storage,
  clock : () -> Int64,
  task_id : String,
  kind : String,
  text : String,
) -> Unit noraise {
  try {
    let step = {
      id: storage.gen_id(),
      task_id,
      kind,
      text,
      created_at_ms: clock(),
    }
    storage.insert_task_step(step)
  } catch {
    _ => ()
  }
}

///|
fn task_is_cancelled(storage : Storage, task_id : String) -> Bool noraise {
  try {
    match storage.get_task(task_id) {
      Some(task) => task.status is Cancelled
      None => false
    }
  } catch {
    _ => false
  }
}

///|
fn steer_steps(storage : Storage, task_id : String) -> Array[TaskStep] noraise {
  let all = storage.list_task_steps(task_id) catch { _ => [] }
  let out : Array[TaskStep] = []
  for step in all {
    if step.kind == "steer" {
      out.push(step)
    }
  }
  out
}

///|
async fn run_workspace_agent(
  config : ProviderConfig,
  storage : Storage,
  clock : () -> Int64,
  task : Task,
  workspace : String,
) -> AgentOutcome noraise {
  let messages : Array[Json] = [
    Json::object({
      "role": "system",
      "content": "你是一个任务执行代理。只能使用提供的 workspace 工具读写任务目录。先检查 BRIEF.md；需要中间文件时写入 workspace；交付给用户的重要附属文件必须用 workspace_promote 显式提升；完成后必须调用 finish，result 是最终 Markdown。不要声称已写入未实际写入的文件。用户可能在执行中插话；新的用户插话必须纳入后续工作。",
    }),
    Json::object({ "role": "user", "content": task.goal }),
  ]
  let tools = tool_schema()
  let mut final_result = ""
  let mut seen_steers = 0
  for round = 1; round <= 8 && final_result == ""; round = round + 1 {
    if task_is_cancelled(storage, task.id) {
      return { result: "", error: "", cancelled: true, }
    }
    let steers = steer_steps(storage, task.id)
    if steers.length() > seen_steers {
      for i = seen_steers; i < steers.length(); i = i + 1 {
        messages.push(
          Json::object({
            "role": "user",
            "content": "执行中插话：" + steers[i].text,
          }),
        )
      }
      seen_steers = steers.length()
    }
    let completion = chat_completion(config, messages, tools) catch {
      e => return { result: "", error: Show::to_string(e), cancelled: false, }
    }
    if completion.tool_calls.length() == 0 {
      final_result = completion.content
      break
    }
    messages.push(assistant_tool_message(completion))
    for call in completion.tool_calls {
      let (tool_result, finished, final) = execute_workspace_tool(
        storage, task, clock, workspace, call,
      )
      record_step(
        storage,
        clock,
        task.id,
        "tool",
        call.name + " " + call.arguments + " → " + tool_result,
      )
      messages.push(
        Json::object({
          "role": "tool",
          "tool_call_id": call.id,
          "content": tool_result,
        }),
      )
      if finished {
        final_result = final
      }
    }
  }
  if final_result.trim(chars=" \t\r\n") == "" {
    return {
      result: "",
      error: "task agent did not finish within 8 rounds",
      cancelled: false,
    }
  }
  { result: final_result, error: "", cancelled: false, }
}

///|
/// Run one already-created task to completion or failure. The model gets a
/// small explicit workspace toolset; the runtime verifies completion by
/// writing RESULT.md itself and only then promoting the output projection.
pub async fn TaskRunner::run(
  self : TaskRunner,
  task : Task,
) -> Unit raise StorageError {
  let storage = self.board.storage
  let workspace = self.root + "/" + task.workspace_path
  mkdirs(self.root, workspace)
  write_text(
    workspace + "/BRIEF.md",
    "# " + task.title + "\n\n" + task.goal + "\n",
  )
  if task_is_cancelled(storage, task.id) {
    write_text(workspace + "/CANCELLED.txt", "任务已取消。\n")
    return
  }
  storage.update_task_status(task.id, Running, Some((self.clock)()), None)
  let outcome = run_workspace_agent(
    self.config,
    storage,
    self.clock,
    task,
    workspace,
  )
  if outcome.cancelled {
    write_text(workspace + "/CANCELLED.txt", "任务已取消。\n")
    return
  }
  if outcome.error != "" {
    write_text(workspace + "/ERROR.txt", outcome.error + "\n")
    self.board.fail(task.id)
    return
  }
  write_text(workspace + "/RESULT.md", outcome.result)
  if task_is_cancelled(storage, task.id) {
    write_text(workspace + "/CANCELLED.txt", "任务已取消。\n")
    return
  }
  self.board.finish(task.id)
  let output = {
    id: storage.gen_id(),
    task_id: task.id,
    topic_id: task.topic_id,
    title: task.title + " — RESULT.md",
    path: task.workspace_path + "/RESULT.md",
    kind: "markdown",
    created_at_ms: (self.clock)(),
  }
  storage.create_output(output)
  index_output(storage, output, outcome.result)
}
