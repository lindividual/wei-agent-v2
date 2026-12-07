///|
/// Durable task execution runtime. A task owns a bounded workspace; the
/// model may inspect and edit only that workspace through explicit tools.
/// RESULT.md is written by the runtime, not merely claimed by the model,
/// and then promoted into the outputs projection.

///|
/// Host-enforced outer bounds for one task execution. They are resource
/// budgets, not a prescribed workflow: the model sees what remains and
/// decides how to allocate it. A non-positive limit means unlimited.
#derive(Eq, Debug)
pub(all) struct TaskBudget {
  max_rounds : Int32
  max_input_tokens : Int64
  max_output_tokens : Int64
  max_elapsed_ms : Int64
}

///|
pub fn TaskBudget::new(
  max_rounds~ : Int32 = 100,
  max_input_tokens~ : Int64 = 100000L,
  max_output_tokens~ : Int64 = 16000L,
  max_elapsed_ms~ : Int64 = 1200000L,
) -> TaskBudget {
  { max_rounds, max_input_tokens, max_output_tokens, max_elapsed_ms, }
}

///|
pub fn TaskBudget::default() -> TaskBudget {
  TaskBudget::new()
}

///|
pub(all) struct TaskRunner {
  board : TaskBoard
  config : ProviderConfig
  root : String
  clock : () -> Int64
  budget : TaskBudget
}

///|
pub fn TaskRunner::new(
  board : TaskBoard,
  config : ProviderConfig,
  root~ : String,
  clock~ : () -> Int64,
  budget~ : TaskBudget = TaskBudget::default(),
) -> TaskRunner {
  { board, config, root, clock, budget, }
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
        "name": "context_reset",
        "description": "Replace the task's working context with the memory you provide. Use only as the sole tool call in a round; the original goal and future runtime meter/budget lines are kept, but all prior tool results and conversation details are dropped, so preserve every still-relevant fact in memory.",
        "parameters": Json::object({
          "type": "object",
          "properties": Json::object({ "memory": string_schema }),
          "required": Json::array(["memory"]),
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
    "context_reset" => {
      let memory = json_field(args, "memory")
      if memory.trim(chars=" \t\r\n") == "" {
        ("error: memory must not be empty", false, "")
      } else {
        ("ok", false, "")
      }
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
fn positive_remaining(limit : Int64, used : Int64) -> String {
  if limit <= 0L {
    return "unlimited"
  }
  let left = limit - used
  if left <= 0L {
    "0"
  } else {
    left.to_string()
  }
}

///|
fn positive_remaining_rounds(limit : Int32, round : Int32) -> String {
  if limit <= 0 {
    return "unlimited"
  }
  let left = limit - round + 1
  if left <= 0 {
    "0"
  } else {
    left.to_string()
  }
}

///|
/// Model-visible meter. It reports facts only; what to do about them is
/// deliberately left to the model, while the runtime enforces the hard cap.
fn runtime_meter_line(
  round : Int32,
  last_context_tokens : Int64,
  total_input_tokens : Int64,
  total_output_tokens : Int64,
  started_at_ms : Int64,
  now_ms : Int64,
  budget : TaskBudget,
) -> String {
  let elapsed_ms = if now_ms > started_at_ms {
    now_ms - started_at_ms
  } else {
    0L
  }
  let elapsed_s = elapsed_ms / 1000L
  let remaining_time = if budget.max_elapsed_ms <= 0L {
    "unlimited"
  } else {
    positive_remaining(budget.max_elapsed_ms / 1000L, elapsed_s) + "s"
  }
  "[runtime] round " +
  round.to_string() +
  " | context " +
  last_context_tokens.to_string() +
  " tokens | total input " +
  total_input_tokens.to_string() +
  " output " +
  total_output_tokens.to_string() +
  " | elapsed " +
  elapsed_s.to_string() +
  "s | remaining budget input " +
  positive_remaining(budget.max_input_tokens, total_input_tokens) +
  " output " +
  positive_remaining(budget.max_output_tokens, total_output_tokens) +
  " time " +
  remaining_time +
  " rounds " +
  positive_remaining_rounds(budget.max_rounds, round)
}

///|
fn budget_stop_reason(
  round : Int32,
  total_input_tokens : Int64,
  total_output_tokens : Int64,
  started_at_ms : Int64,
  now_ms : Int64,
  budget : TaskBudget,
) -> String {
  if budget.max_rounds > 0 && round > budget.max_rounds {
    return "task budget exhausted: rounds"
  }
  if budget.max_input_tokens > 0L &&
    total_input_tokens >= budget.max_input_tokens {
    return "task budget exhausted: input tokens"
  }
  if budget.max_output_tokens > 0L &&
    total_output_tokens >= budget.max_output_tokens {
    return "task budget exhausted: output tokens"
  }
  if budget.max_elapsed_ms > 0L &&
    now_ms - started_at_ms >= budget.max_elapsed_ms {
    return "task budget exhausted: elapsed time"
  }
  ""
}

///|
fn initial_workspace_messages(goal : String) -> Array[Json] {
  [
    Json::object({
      "role": "system",
      "content": "你是一个任务执行代理。只能使用提供的 workspace 工具读写任务目录。先检查 BRIEF.md；需要中间文件时写入 workspace；交付给用户的重要附属文件必须用 workspace_promote 显式提升；完成后必须调用 finish，result 是最终 Markdown。不要声称已写入未实际写入的文件。用户可能在执行中插话；新的用户插话必须纳入后续工作。执行中每轮会出现 [runtime] 行：它只报告上下文、token、耗时和剩余预算，不规定工作方式；如何分配这些预算由你决定。context_reset 可以把旧执行上下文替换为你选择保留的工作记忆；是否以及何时使用由你决定。",
    }),
    Json::object({ "role": "user", "content": goal }),
  ]
}

///|
async fn run_workspace_agent(
  config : ProviderConfig,
  storage : Storage,
  clock : () -> Int64,
  budget : TaskBudget,
  task : Task,
  workspace : String,
) -> AgentOutcome noraise {
  let mut messages = initial_workspace_messages(task.goal)
  let tools = tool_schema()
  let started_at_ms = clock()
  let mut final_result = ""
  let mut seen_steers = 0
  let mut round = 0
  let mut last_context_tokens = 0L
  let mut total_input_tokens = 0L
  let mut total_output_tokens = 0L
  let mut stopped_reason = ""
  while final_result == "" && stopped_reason == "" {
    round = round + 1
    if task_is_cancelled(storage, task.id) {
      return { result: "", error: "", cancelled: true, }
    }
    stopped_reason = budget_stop_reason(
      round,
      total_input_tokens,
      total_output_tokens,
      started_at_ms,
      clock(),
      budget,
    )
    if stopped_reason != "" {
      break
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
    messages.push(
      Json::object({
        "role": "user",
        "content": runtime_meter_line(
          round,
          last_context_tokens,
          total_input_tokens,
          total_output_tokens,
          started_at_ms,
          clock(),
          budget,
        ),
      }),
    )
    let completion = chat_completion(config, messages, tools) catch {
      e => return { result: "", error: Show::to_string(e), cancelled: false, }
    }
    last_context_tokens = completion.input_tokens.to_int64()
    total_input_tokens = total_input_tokens + completion.input_tokens.to_int64()
    total_output_tokens = total_output_tokens +
      completion.output_tokens.to_int64()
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
      let reset_context = completion.tool_calls.length() == 1 &&
        call.name == "context_reset" &&
        tool_result == "ok"
      if reset_context {
        let memory = json_field(parse_tool_arguments(call.arguments), "memory")
        messages = initial_workspace_messages(task.goal)
        messages.push(
          Json::object({
            "role": "user",
            "content": "你已选择重置执行上下文。以下是你保留的工作记忆；原始任务目标仍在上方。\n" +
            memory,
          }),
        )
      } else {
        messages.push(
          Json::object({
            "role": "tool",
            "tool_call_id": call.id,
            "content": tool_result,
          }),
        )
      }
      if finished {
        final_result = final
      }
    }
  }
  if stopped_reason != "" {
    return { result: "", error: stopped_reason, cancelled: false, }
  }
  if final_result.trim(chars=" \t\r\n") == "" {
    return {
      result: "",
      error: "task agent did not finish before its budget was exhausted",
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
    self.budget,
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
