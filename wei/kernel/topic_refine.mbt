///|
/// Model-assisted topic refinement. The model sees only the annotated topic
/// transcript plus the previous summary, returns constrained JSON, and the
/// board write happens only after parsing and validation succeed.

///|
fn topic_transcript(items : Array[Item], max_chars~ : Int32 = 12000) -> String {
  let mut out = ""
  for item in items {
    let role = if item.kind is User { "用户" } else { "助手" }
    let one_line = item.text.replace(old="\n", new=" ")
    let line = role + "：" + one_line + "\n"
    if out.length() + line.length() > max_chars {
      out = out +
        "[后续内容因上下文预算省略；可结合先前摘要理解。]\n"
      break
    }
    out = out + line
  }
  out
}

///|
fn refine_error(message : String) -> String {
  Json::object({
    "ok": Json::boolean(false),
    "action": "refine_topic",
    "message": message,
  }).stringify()
}

///|
/// Execute refinement asynchronously because it requires one non-streaming
/// model call. The original messages stay immutable; only title/summary are
/// replaced after the response parses as the required JSON shape.
pub async fn refine_topic_tool_result(
  topics : TopicBoard?,
  config : ProviderConfig?,
  topic_id : String,
) -> String noraise {
  let id = topic_id.trim(chars=" \t\r\n").to_string()
  if id == "" {
    return refine_error("topic id is required")
  }
  guard topics is Some(board) else {
    return refine_error("topic tools are not configured")
  }
  guard config is Some(provider) else {
    return refine_error("topic refinement provider is not configured")
  }
  let topic = board.get(id) catch { _ => None }
  guard topic is Some(existing) else { return refine_error("topic not found") }
  let items = board.items(id) catch {
    e => return refine_error(Show::to_string(e))
  }
  if items.length() == 0 {
    return refine_error("topic has no annotated messages")
  }
  let transcript = topic_transcript(items)
  let prior = if existing.summary == "" {
    "（无）"
  } else {
    existing.summary
  }
  let messages = [
    Json::object({
      "role": "system",
      "content": "你是 Wei 的话题精炼器。只输出 JSON 对象，不输出 Markdown 或解释。格式必须是 {\"title\":\"...\",\"summary\":\"...\"}。title 是不超过 24 个字符的清晰主题名；summary 用中文压缩长期事实、已做决定、未决问题和重要约束，不超过 500 个字符。不要编造原文没有的信息；不确定就写入未决问题。",
    }),
    Json::object({
      "role": "user",
      "content": "先前标题：" +
      existing.title +
      "\n先前摘要：" +
      prior +
      "\n\n话题原文：\n" +
      transcript,
    }),
  ]
  try {
    let completion = chat_completion(provider, messages, [])
    let clean = strip_markdown_fence(completion.content)
    let json = @json.parse(clean) catch {
      _ => return refine_error("refinement response was not valid JSON")
    }
    let next_title = tool_json_string(json, "title")
      .trim(chars=" \t\r\n")
      .to_string()
    let next_summary = tool_json_string(json, "summary")
      .trim(chars=" \t\r\n")
      .to_string()
    if next_title == "" || next_summary == "" {
      return refine_error("refinement response missing title or summary")
    }
    let capped_summary = if next_summary.length() > 2000 {
      next_summary.substring(start=0, end=2000)
    } else {
      next_summary
    }
    let refined = board.refine(id, title=next_title, summary=capped_summary)
    Json::object({
      "ok": Json::boolean(true),
      "action": "refine_topic",
      "topic_id": refined.id,
      "title": refined.title,
      "summary": refined.summary,
      "message": "topic refined",
    }).stringify()
  } catch {
    e => refine_error(Show::to_string(e))
  }
}
