///|
/// Brief composition agent. The model may propose only A2UI patches; the
/// kernel validates and preview-applies them before anything reaches UI.
pub(all) struct BriefAgent {
  config : ProviderConfig
}

///|
pub fn BriefAgent::new(config : ProviderConfig) -> BriefAgent {
  { config, }
}

///|
pub(all) struct BriefAgentPatch {
  envelopes : Array[Json]
  messages : Array[A2uiMessage]
  surface : A2uiSurface?
  errors : Array[String]
}

///|
fn strip_markdown_fence(text : String) -> String {
  let trimmed = text.trim(chars=" \t\r\n").to_string()
  if !trimmed.has_prefix("```") {
    return trimmed
  }
  let without_first = match trimmed.find("\n") {
    Some(index) => trimmed.substring(start=index + 1)
    None => trimmed
  }
  if without_first.has_suffix("```") {
    without_first
    .substring(start=0, end=without_first.length() - 3)
    .trim(chars=" \t\r\n")
    .to_string()
  } else {
    without_first.trim(chars=" \t\r\n").to_string()
  }
}

///|
fn semantic_json(surface : BriefSurface) -> Json {
  brief_surface_json(surface)
}

///|
/// Prompt construction is pure and testable. The schema is deliberately
/// narrower than the renderer: the first agent may patch data or replace the
/// complete component list, but may not create/delete surfaces.
pub fn brief_agent_request_messages(
  semantic : BriefSurface,
  base : A2uiSurface,
) -> Array[ChatMessage] {
  let base_text = a2ui_surface_create_json(base).stringify()
  let semantic_text = semantic_json(semantic).stringify()
  [
    {
      role: "system",
      content: "你是 Wei 的简报版面编辑。你只输出 JSON，不输出 Markdown、解释或代码。输入包含语义简报和当前 A2UI surface。请输出一个 JSON array，包含 0 到 4 个 A2UI v1.0 envelope。只允许 updateDataModel 或 updateComponents，不允许 createSurface/deleteSurface。updateComponents 必须提供完整 components array。组件类型只能是 Text、Row、Column、List、Card、Divider、Button；action 只能是 begin_steer 或 cancel_task；不要输出 URL、script、data:、外部资源或危险 key。目标是在不改变事实的前提下改进简报层级、标题和可读性；不确定时输出 []。",
    },
    {
      role: "user",
      content: "语义简报：\n" +
      semantic_text +
      "\n\n当前 A2UI surface：\n" +
      base_text,
    },
  ]
}

///|
/// Validate and preview-apply an agent response. `surface` is None exactly
/// when the response is rejected; callers then keep the deterministic base.
pub fn parse_brief_agent_response(
  text : String,
  base : A2uiSurface,
) -> BriefAgentPatch {
  let clean = strip_markdown_fence(text)
  if clean == "[]" {
    return { envelopes: [], messages: [], surface: Some(base), errors: [], }
  }
  let batch = parse_a2ui_batch_text(clean)
  let errors : Array[String] = []
  for error in batch.errors {
    errors.push(error)
  }
  if batch.messages.length() > 4 {
    errors.push("brief agent emitted too many operations")
  }
  if errors.length() == 0 {
    for message in batch.messages {
      match message {
        UpdateComponents(..) | UpdateDataModel(..) => ()
        _ => errors.push("brief agent may only emit update operations")
      }
    }
  }
  if errors.length() > 0 {
    return { envelopes: [], messages: [], surface: None, errors, }
  }
  let (preview, apply_errors) = apply_a2ui_batch(base, batch)
  for error in apply_errors {
    errors.push(error)
  }
  if errors.length() > 0 || preview is None {
    if preview is None && errors.length() == 0 {
      errors.push("brief agent removed the surface")
    }
    return { envelopes: [], messages: [], surface: None, errors, }
  }
  {
    envelopes: batch.envelopes,
    messages: batch.messages,
    surface: preview,
    errors: [],
  }
}

///|
/// Ask the configured provider for one patch batch. Provider/transport
/// failures are ordinary rejection reasons, not exceptions escaping into UI.
pub async fn BriefAgent::generate(
  self : BriefAgent,
  semantic : BriefSurface,
  base : A2uiSurface,
) -> BriefAgentPatch noraise {
  let messages = brief_agent_request_messages(semantic, base)
  let body = encode_request(self.config, messages, stream=false)
  let json = post_chat_json(self.config, body) catch {
    e =>
      return {
        envelopes: [],
        messages: [],
        surface: None,
        errors: [Show::to_string(e)],
      }
  }
  match parse_completion(json) {
    Some(completion) => parse_brief_agent_response(completion.content, base)
    None =>
      {
        envelopes: [],
        messages: [],
        surface: None,
        errors: ["provider response did not contain a completion"],
      }
  }
}
