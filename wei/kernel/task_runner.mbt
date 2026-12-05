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
fn index_output(storage : Storage, output : Output) -> Unit {
  storage.index_search_document({
    type_: "output",
    ref_id: output.id,
    title: output.title,
    body: output.path,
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
fn execute_workspace_tool(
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
async fn run_workspace_agent(
  config : ProviderConfig,
  workspace : String,
  goal : String,
) -> String raise ProviderError {
  let messages : Array[Json] = [
    Json::object({
      "role": "system",
      "content": "你是一个任务执行代理。只能使用提供的 workspace 工具读写任务目录。先检查 BRIEF.md；需要中间文件时写入 workspace；完成后必须调用 finish，result 是最终 Markdown。不要声称已写入未实际写入的文件。",
    }),
    Json::object({ "role": "user", "content": goal }),
  ]
  let tools = tool_schema()
  let mut final_result = ""
  for round = 1; round <= 8 && final_result == ""; round = round + 1 {
    let completion = chat_completion(config, messages, tools)
    if completion.tool_calls.length() == 0 {
      final_result = completion.content
      break
    }
    messages.push(assistant_tool_message(completion))
    for call in completion.tool_calls {
      let (tool_result, finished, final) = execute_workspace_tool(
        workspace, call,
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
    raise Transport("task agent did not finish within 8 rounds")
  }
  final_result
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
  storage.update_task_status(task.id, Running, Some((self.clock)()), None)
  let mut result = ""
  let mut failed = ""
  result = run_workspace_agent(self.config, workspace, task.goal) catch {
    e => {
      failed = Show::to_string(e)
      ""
    }
  }
  if failed != "" {
    write_text(workspace + "/ERROR.txt", failed + "\n")
    self.board.fail(task.id)
    return
  }
  write_text(workspace + "/RESULT.md", result)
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
  index_output(storage, output)
}
