///|
/// The view: a pure function of the model.
///
/// Interaction shape, per the product decision (AskDock, not a popup):
///   collapsed — page content fills the window, composer rests at bottom;
///   active — a translucent mask dims the page IN PLACE and the
///   conversation floats above it, bottom-anchored over the composer.
///   Nothing appears or disappears as a panel; the same column of
///   content is simply revealed. Escape, the ✕, and taps on empty
///   mask all close — one message, three hands.
///
/// Color discipline: alpha compositing does the dimming. The mask is
/// translucent black painted OVER the page — the page itself is never
/// recolored, because it must look identical the instant the dock closes.

///|
/// Design tokens. One place, borrowed from the design rules in AGENTS.md:
/// quiet neutrals, one accent, text never lower than AA contrast.
let page_bg : UInt32 = @core.rgb(255, 255, 255)

///|
let ink : UInt32 = @core.rgb(28, 28, 30)

///|
let ink_dim : UInt32 = @core.rgb(110, 110, 118)

///|
let bubble_user : UInt32 = @core.rgb(10, 132, 255)

///|
let bubble_assistant : UInt32 = @core.rgb(238, 238, 240)

///|
let mask_color : UInt32 = @core.argb(90, 0, 0, 0)

///|
fn bubble(item : ItemView) -> @core.Node[Msg] {
  let lines : Array[@core.Node[Msg]] = []
  if item.reasoning != "" {
    lines.push(
      @core.text(item.reasoning, props=[
        @core.Prop::FontSize(12.0),
        @core.Prop::Color(ink_dim),
      ]),
    )
  }
  let display_text = if item.text == "" && item.streaming {
    "…"
  } else {
    item.text
  }
  let text_color = if item.is_user { @core.rgb(255, 255, 255) } else { ink }
  lines.push(
    @core.text(display_text, props=[
      @core.Prop::FontSize(15.0),
      @core.Prop::Color(text_color),
    ]),
  )
  if item.error != "" {
    lines.push(
      @core.text(item.error, props=[
        @core.Prop::FontSize(12.0),
        @core.Prop::Color(@core.rgb(200, 60, 50)),
      ]),
    )
  }
  let bg = if item.is_user { bubble_user } else { bubble_assistant }
  @core.column(lines, props=[
    @core.Prop::Background(bg),
    @core.Prop::CornerRadius(12.0),
    @core.Prop::Padding(10.0),
    @core.Prop::Gap(4.0),
  ])
}

///|
fn chat_list(model : AppModel) -> @core.Node[Msg] {
  let rows : Array[@core.Node[Msg]] = []
  for item in model.items {
    rows.push(bubble(item) |> @core.Node::keyed(item.id))
  }
  @core.scroll(
    @core.column(rows, props=[@core.Prop::Gap(8.0), @core.Prop::Padding(8.0)]),
    key="chat",
    props=[
      @core.Prop::Width(@core.Size::Fill),
      @core.Prop::Height(@core.Size::Fill),
      @core.Prop::AnchorBottom(true),
    ],
  )
}

///|
/// The floating layer: a full-zone mask whose tap closes the dock,
/// with the conversation bottom-anchored inside it. The mask carries
/// the close gesture because empty areas ARE the mask; bubbles sit
/// deeper in the hit-test order and never trigger it.
fn dock_layer(model : AppModel) -> @core.Node[Msg] {
  @core.column(
    [
      @core.row(
        [
          @core.text("", props=[@core.Prop::Width(@core.Size::Fill)]),
          @core.button("✕", Msg::CloseDock, props=[
            @core.Prop::Background(@core.argb(0, 0, 0, 0)),
          ]),
        ],
        props=[
          @core.Prop::Width(@core.Size::Fill),
          @core.Prop::Height(@core.Size::Px(56.0)),
        ],
      ),
      chat_list(model),
    ],
    props=[
      @core.Prop::Width(@core.Size::Fill),
      @core.Prop::Height(@core.Size::Fill),
      @core.Prop::Background(mask_color),
      @core.Prop::BackdropBlur(18.0),
      @core.Prop::FadeTransition(true),
    ],
  )
  |> with_mask_tap
}

///|
// the whole mask layer is the close target; bubbles are deeper and win
fn with_mask_tap(node : @core.Node[Msg]) -> @core.Node[Msg] {
  { ..node, on: [(@core.Event::Click, @core.Handler::Simple(Msg::CloseDock))], }
}

///|
fn nav_button(
  label : String,
  view : AppView,
  active : AppView,
) -> @core.Node[Msg] {
  let bg = if view == active {
    @core.rgb(225, 240, 255)
  } else {
    @core.argb(0, 0, 0, 0)
  }
  let id = match view {
    Brief => "nav.brief"
    Topics => "nav.topics"
    Tasks => "nav.tasks"
    Outputs => "nav.outputs"
  }
  @core.button(label, Msg::SelectView(view), props=[
    @core.Prop::Background(bg),
    @core.Prop::CornerRadius(8.0),
  ]).test_id(id)
}

///|
fn view_title(view : AppView) -> String {
  match view {
    Brief => "简报"
    Topics => "话题"
    Tasks => "任务"
    Outputs => "产出"
  }
}

///|
fn empty_copy(view : AppView) -> String {
  match view {
    Brief =>
      "还没有简报。开始一段对话后，Wei 会整理需要你决定和正在推进的事。"
    Topics =>
      "还没有话题。Wei 会在对话中整理话题，你也可以之后手动调整。"
    Tasks => "还没有任务。派给 Wei 的长期工作会出现在这里。"
    Outputs =>
      "还没有产出。任务交付的文档、表格和草稿会收在这里。"
  }
}

///|
fn task_status_text(status : @kernel.TaskStatus) -> String {
  match status {
    Queued => "排队中"
    Running => "执行中"
    WaitingUser => "等待你"
    Completed => "已完成"
    Failed => "失败"
    Cancelled => "已取消"
  }
}

///|
fn task_row(task : @kernel.Task) -> @core.Node[Msg] {
  let controls : Array[@core.Node[Msg]] = []
  if task.status is @kernel.TaskStatus::Queued ||
    task.status is @kernel.TaskStatus::Running {
    controls.push(@core.button("插话", Msg::BeginSteer(task.id)))
    controls.push(@core.button("取消", Msg::CancelTask(task.id)))
  }
  @core.column(
    [
      @core.row(
        [
          @core.text(task.title, props=[
            @core.Prop::Width(@core.Size::Fill),
            @core.Prop::FontSize(15.0),
            @core.Prop::Bold(true),
            @core.Prop::Color(ink),
          ]),
          @core.row(
            {
              let row_controls = [
                @core.button("打开", Msg::OpenTask(task.id)),
              ]
              for control in controls {
                row_controls.push(control)
              }
              row_controls
            },
            props=[@core.Prop::Gap(4.0)],
          ),
        ],
        props=[@core.Prop::Width(@core.Size::Fill)],
      ),
      @core.text(task.goal, props=[
        @core.Prop::FontSize(13.0),
        @core.Prop::Color(ink),
      ]),
      @core.text(task_status_text(task.status) + " · " + task.workspace_path, props=[
        @core.Prop::FontSize(12.0),
        @core.Prop::Color(ink_dim),
      ]),
    ],
    props=[
      @core.Prop::Width(@core.Size::Fill),
      @core.Prop::Background(@core.rgb(246, 246, 248)),
      @core.Prop::CornerRadius(10.0),
      @core.Prop::Padding(10.0),
      @core.Prop::Gap(4.0),
    ],
  )
  |> @core.Node::keyed(task.id)
}

///|
fn topic_status_text(status : @kernel.TopicStatus) -> String {
  match status {
    Active => "进行中"
    Waiting => "等待"
    Archived => "已归档"
  }
}

///|
fn topic_row(topic : @kernel.Topic) -> @core.Node[Msg] {
  @core.column(
    [
      @core.row(
        [
          @core.text(topic.title, props=[
            @core.Prop::Width(@core.Size::Fill),
            @core.Prop::FontSize(15.0),
            @core.Prop::Bold(true),
            @core.Prop::Color(ink),
          ]),
          @core.button("打开", Msg::OpenTopic(topic.id)),
        ],
        props=[@core.Prop::Width(@core.Size::Fill), @core.Prop::Gap(8.0)],
      ),
      @core.text(topic.summary, props=[
        @core.Prop::FontSize(13.0),
        @core.Prop::Color(ink),
      ]),
      @core.text(topic_status_text(topic.status), props=[
        @core.Prop::FontSize(12.0),
        @core.Prop::Color(ink_dim),
      ]),
    ],
    props=[
      @core.Prop::Width(@core.Size::Fill),
      @core.Prop::Background(@core.rgb(246, 246, 248)),
      @core.Prop::CornerRadius(10.0),
      @core.Prop::Padding(10.0),
      @core.Prop::Gap(4.0),
    ],
  )
  |> @core.Node::keyed(topic.id)
}

///|
fn task_step_kind_text(kind : String) -> String {
  match kind {
    "steer" => "插话"
    "tool" => "工具"
    _ => kind
  }
}

///|
fn task_step_row(step : @kernel.TaskStep) -> @core.Node[Msg] {
  @core.column(
    [
      @core.text(task_step_kind_text(step.kind), props=[
        @core.Prop::FontSize(12.0),
        @core.Prop::Bold(true),
        @core.Prop::Color(ink_dim),
      ]),
      @core.text(step.text, props=[
        @core.Prop::Width(@core.Size::Fill),
        @core.Prop::FontSize(13.0),
        @core.Prop::Color(ink),
      ]),
    ],
    props=[
      @core.Prop::Width(@core.Size::Fill),
      @core.Prop::Background(@core.rgb(246, 246, 248)),
      @core.Prop::CornerRadius(10.0),
      @core.Prop::Padding(10.0),
      @core.Prop::Gap(4.0),
    ],
  )
  |> @core.Node::keyed("task-step-" + step.id)
}

///|
/// Small structural Markdown subset for durable output previews. This is a
/// renderer, not a parser for arbitrary CommonMark: headings, bullets,
/// fenced code, blank lines, and paragraphs are enough for task deliverables.
fn markdown_nodes(markdown : String) -> Array[@core.Node[Msg]] {
  let out : Array[@core.Node[Msg]] = []
  let paragraph : Array[String] = []
  let code_lines : Array[String] = []
  let mut in_code = false
  fn flush_paragraph() -> Unit {
    if paragraph.length() > 0 {
      out.push(
        @core.text(paragraph.join("\n"), props=[
          @core.Prop::Width(@core.Size::Fill),
          @core.Prop::FontSize(14.0),
          @core.Prop::Color(ink),
        ]),
      )
      paragraph.clear()
    }
  }
  fn flush_code() -> Unit {
    if code_lines.length() > 0 {
      out.push(
        @core.text(code_lines.join("\n"), props=[
          @core.Prop::Width(@core.Size::Fill),
          @core.Prop::FontSize(13.0),
          @core.Prop::Color(ink),
          @core.Prop::Background(@core.rgb(238, 238, 242)),
          @core.Prop::CornerRadius(8.0),
          @core.Prop::Padding(10.0),
        ]),
      )
      code_lines.clear()
    }
  }
  for line_view in markdown.split("\n") {
    let line = line_view.to_string()
    let trimmed = line.trim(chars=" \t\r").to_string()
    if trimmed.has_prefix("```") {
      if in_code {
        flush_code()
        in_code = false
      } else {
        flush_paragraph()
        in_code = true
      }
      continue
    }
    if in_code {
      code_lines.push(line)
      continue
    }
    if trimmed == "" {
      flush_paragraph()
      continue
    }
    let mut heading_level = 0
    if trimmed.has_prefix("### ") {
      heading_level = 3
    } else if trimmed.has_prefix("## ") {
      heading_level = 2
    } else if trimmed.has_prefix("# ") {
      heading_level = 1
    }
    if heading_level > 0 {
      flush_paragraph()
      let start = heading_level + 1
      let size = if heading_level == 1 {
        20.0
      } else if heading_level == 2 {
        17.0
      } else {
        15.0
      }
      out.push(
        @core.text(trimmed.substring(start~, end=trimmed.length()), props=[
          @core.Prop::Width(@core.Size::Fill),
          @core.Prop::FontSize(size),
          @core.Prop::Bold(true),
          @core.Prop::Color(ink),
        ]),
      )
      continue
    }
    if trimmed.has_prefix("- ") || trimmed.has_prefix("* ") {
      flush_paragraph()
      out.push(
        @core.row(
          [
            @core.text("•", props=[
              @core.Prop::FontSize(14.0),
              @core.Prop::Color(ink_dim),
            ]),
            @core.text(trimmed.substring(start=2, end=trimmed.length()), props=[
              @core.Prop::Width(@core.Size::Fill),
              @core.Prop::FontSize(14.0),
              @core.Prop::Color(ink),
            ]),
          ],
          props=[@core.Prop::Width(@core.Size::Fill), @core.Prop::Gap(6.0)],
        ),
      )
      continue
    }
    paragraph.push(line)
  }
  if in_code {
    flush_code()
  }
  flush_paragraph()
  out
}

///|
fn workspace_detail_node(model : AppModel) -> @core.Node[Msg]? {
  match model.selected_workspace_path {
    Some(path) => {
      let rows : Array[@core.Node[Msg]] = [
        @core.row(
          [
            @core.button("返回", Msg::CloseWorkspace),
            @core.text(path, props=[
              @core.Prop::Width(@core.Size::Fill),
              @core.Prop::FontSize(18.0),
              @core.Prop::Bold(true),
              @core.Prop::Color(ink),
            ]),
          ],
          props=[@core.Prop::Width(@core.Size::Fill), @core.Prop::Gap(8.0)],
        ),
      ]
      if model.workspace_detail_loading {
        rows.push(
          @core.text("正在读取…", props=[
            @core.Prop::FontSize(14.0),
            @core.Prop::Color(ink_dim),
          ]),
        )
      } else {
        for node in markdown_nodes(model.workspace_detail) {
          rows.push(node)
        }
      }
      Some(
        @core.column(rows, props=[
          @core.Prop::Width(@core.Size::Fill),
          @core.Prop::Gap(8.0),
        ])
        |> @core.Node::keyed("workspace-detail-" + path),
      )
    }
    None => None
  }
}

///|
fn tasks_detail_node(model : AppModel) -> @core.Node[Msg]? {
  match workspace_detail_node(model) {
    Some(node) => Some(node)
    None => task_detail_node(model)
  }
}

///|
fn task_detail_node(model : AppModel) -> @core.Node[Msg]? {
  match model.selected_task {
    Some(id) => {
      let task = model.tasks.iter().find_first(fn(t) { t.id == id })
      match task {
        Some(task) => {
          let rows : Array[@core.Node[Msg]] = [
            @core.row(
              [
                @core.button("返回", Msg::CloseTask),
                @core.text(task.title, props=[
                  @core.Prop::Width(@core.Size::Fill),
                  @core.Prop::FontSize(18.0),
                  @core.Prop::Bold(true),
                  @core.Prop::Color(ink),
                ]),
              ],
              props=[@core.Prop::Width(@core.Size::Fill), @core.Prop::Gap(8.0)],
            ),
            @core.text(
              task_status_text(task.status) + " · " + task.workspace_path,
              props=[@core.Prop::FontSize(12.0), @core.Prop::Color(ink_dim)],
            ),
            @core.text(task.goal, props=[
              @core.Prop::Width(@core.Size::Fill),
              @core.Prop::FontSize(14.0),
              @core.Prop::Color(ink),
              @core.Prop::Background(@core.rgb(246, 246, 248)),
              @core.Prop::CornerRadius(10.0),
              @core.Prop::Padding(10.0),
            ]),
          ]
          if task.status is @kernel.TaskStatus::Queued ||
            task.status is @kernel.TaskStatus::Running {
            rows.push(
              @core.row(
                [
                  @core.button("插话", Msg::BeginSteer(task.id)),
                  @core.button("取消", Msg::CancelTask(task.id)),
                ],
                props=[@core.Prop::Gap(6.0)],
              ),
            )
          }
          let task_outputs : Array[@kernel.Output] = []
          for output in model.outputs {
            if output.task_id == task.id {
              task_outputs.push(output)
            }
          }
          if task_outputs.length() > 0 {
            rows.push(
              @core.text("产出", props=[
                @core.Prop::FontSize(15.0),
                @core.Prop::Bold(true),
                @core.Prop::Color(ink),
              ]),
            )
            for output in task_outputs {
              rows.push(output_row(output))
            }
          }
          rows.push(
            @core.text("执行记录", props=[
              @core.Prop::FontSize(15.0),
              @core.Prop::Bold(true),
              @core.Prop::Color(ink),
            ]),
          )
          if model.task_detail_loading {
            rows.push(
              @core.text("正在读取…", props=[
                @core.Prop::FontSize(14.0),
                @core.Prop::Color(ink_dim),
              ]),
            )
          } else if model.task_steps.length() == 0 {
            rows.push(
              @core.text("还没有执行记录。", props=[
                @core.Prop::FontSize(14.0),
                @core.Prop::Color(ink_dim),
              ]),
            )
          } else {
            for step in model.task_steps {
              rows.push(task_step_row(step))
            }
          }
          Some(
            @core.column(rows, props=[
              @core.Prop::Width(@core.Size::Fill),
              @core.Prop::Gap(8.0),
            ])
            |> @core.Node::keyed("task-detail-" + id),
          )
        }
        None => None
      }
    }
    None => None
  }
}

///|
fn topic_item_row(item : @kernel.Item) -> @core.Node[Msg] {
  let role = if item.kind is @kernel.ItemKind::User { "你" } else { "Wei" }
  @core.column(
    [
      @core.text(role, props=[
        @core.Prop::FontSize(12.0),
        @core.Prop::Bold(true),
        @core.Prop::Color(ink_dim),
      ]),
      @core.text(item.text, props=[
        @core.Prop::Width(@core.Size::Fill),
        @core.Prop::FontSize(14.0),
        @core.Prop::Color(ink),
      ]),
    ],
    props=[
      @core.Prop::Width(@core.Size::Fill),
      @core.Prop::Background(@core.rgb(246, 246, 248)),
      @core.Prop::CornerRadius(10.0),
      @core.Prop::Padding(10.0),
      @core.Prop::Gap(4.0),
    ],
  )
  |> @core.Node::keyed("topic-item-" + item.id)
}

///|
fn topic_detail_node(model : AppModel) -> @core.Node[Msg]? {
  match model.selected_topic {
    Some(id) => {
      let topic = model.topics.iter().find_first(fn(t) { t.id == id })
      match topic {
        Some(topic) => {
          let rows : Array[@core.Node[Msg]] = [
            @core.row(
              [
                @core.button("返回", Msg::CloseTopic),
                @core.button("重命名", Msg::BeginRenameTopic),
                @core.button("精炼", Msg::RefineTopic(topic.id)),
                @core.button("归档", Msg::ArchiveTopic(topic.id)),
                @core.text(topic.title, props=[
                  @core.Prop::Width(@core.Size::Fill),
                  @core.Prop::FontSize(18.0),
                  @core.Prop::Bold(true),
                  @core.Prop::Color(ink),
                ]),
              ],
              props=[@core.Prop::Width(@core.Size::Fill), @core.Prop::Gap(8.0)],
            ),
            @core.text(
              topic_status_text(topic.status) + " · " + topic.summary,
              props=[@core.Prop::FontSize(12.0), @core.Prop::Color(ink_dim)],
            ),
          ]
          if model.renaming_topic {
            rows.push(
              @core.row(
                [
                  @core.text_input(
                    model.topic_title_draft,
                    fn(text) { Msg::EditTopicTitle(text) },
                    on_submit=Some(Msg::SubmitTopicRename),
                    key="rename-topic",
                    props=[
                      @core.Prop::Width(@core.Size::Fill),
                      @core.Prop::Placeholder("话题名称"),
                      @core.Prop::Focused(true),
                    ],
                  ),
                  @core.button("保存", Msg::SubmitTopicRename),
                  @core.button("取消", Msg::CancelTopicRename),
                ],
                props=[
                  @core.Prop::Width(@core.Size::Fill),
                  @core.Prop::Gap(8.0),
                ],
              ),
            )
          }
          if model.topic_detail_loading {
            rows.push(
              @core.text("正在读取…", props=[
                @core.Prop::FontSize(14.0),
                @core.Prop::Color(ink_dim),
              ]),
            )
          } else if model.topic_items.length() == 0 {
            rows.push(
              @core.text("这个话题还没有关联消息。", props=[
                @core.Prop::FontSize(14.0),
                @core.Prop::Color(ink_dim),
              ]),
            )
          } else {
            for item in model.topic_items {
              rows.push(topic_item_row(item))
            }
          }
          Some(
            @core.column(rows, props=[
              @core.Prop::Width(@core.Size::Fill),
              @core.Prop::Gap(8.0),
            ])
            |> @core.Node::keyed("topic-detail-" + id),
          )
        }
        None => None
      }
    }
    None => None
  }
}

///|
fn output_row(output : @kernel.Output) -> @core.Node[Msg] {
  @core.row(
    [
      @core.column(
        [
          @core.text(output.title, props=[
            @core.Prop::FontSize(15.0),
            @core.Prop::Bold(true),
            @core.Prop::Color(ink),
          ]),
          @core.text(output.kind + " · " + output.path, props=[
            @core.Prop::FontSize(12.0),
            @core.Prop::Color(ink_dim),
          ]),
        ],
        props=[@core.Prop::Width(@core.Size::Fill), @core.Prop::Gap(4.0)],
      ),
      @core.button("打开", Msg::OpenOutput(output.id)),
    ],
    props=[
      @core.Prop::Width(@core.Size::Fill),
      @core.Prop::Background(@core.rgb(246, 246, 248)),
      @core.Prop::CornerRadius(10.0),
      @core.Prop::Padding(10.0),
      @core.Prop::Gap(8.0),
    ],
  )
  |> @core.Node::keyed(output.id)
}

///|
fn output_detail_node(model : AppModel) -> @core.Node[Msg]? {
  match model.selected_output {
    Some(id) => {
      let output = model.outputs.iter().find_first(fn(o) { o.id == id })
      match output {
        Some(output) => {
          let body = if model.output_detail_loading {
            "正在读取…"
          } else if model.output_detail.trim(chars=" \t\r\n") == "" {
            "没有可显示的内容。"
          } else {
            model.output_detail
          }
          let rows : Array[@core.Node[Msg]] = [
            @core.row(
              [
                @core.button("返回", Msg::CloseOutput),
                @core.text(output.title, props=[
                  @core.Prop::Width(@core.Size::Fill),
                  @core.Prop::FontSize(18.0),
                  @core.Prop::Bold(true),
                  @core.Prop::Color(ink),
                ]),
              ],
              props=[@core.Prop::Width(@core.Size::Fill), @core.Prop::Gap(8.0)],
            ),
            @core.text(output.kind + " · " + output.path, props=[
              @core.Prop::FontSize(12.0),
              @core.Prop::Color(ink_dim),
            ]),
          ]
          if model.output_detail_loading ||
            model.output_detail.trim(chars=" \t\r\n") == "" {
            rows.push(
              @core.text(body, props=[
                @core.Prop::Width(@core.Size::Fill),
                @core.Prop::FontSize(14.0),
                @core.Prop::Color(ink_dim),
              ]),
            )
          } else {
            for node in markdown_nodes(model.output_detail) {
              rows.push(node)
            }
          }
          Some(
            @core.column(rows, props=[
              @core.Prop::Width(@core.Size::Fill),
              @core.Prop::Gap(8.0),
            ])
            |> @core.Node::keyed("output-detail-" + id),
          )
        }
        None => None
      }
    }
    None => None
  }
}

///|
fn validated_brief_node(surface : @kernel.A2uiSurface) -> @core.Node[Msg] {
  render_a2ui_surface(surface) |> @core.Node::keyed("brief-a2ui")
}

///|
fn search_hit_row(hit : @kernel.SearchHit) -> @core.Node[Msg] {
  @core.column(
    [
      @core.row(
        [
          @core.text(hit.title, props=[
            @core.Prop::Width(@core.Size::Fill),
            @core.Prop::FontSize(14.0),
            @core.Prop::Bold(true),
            @core.Prop::Color(ink),
          ]),
          @core.button("打开", Msg::OpenSearchHit(hit)),
        ],
        props=[@core.Prop::Width(@core.Size::Fill), @core.Prop::Gap(8.0)],
      ),
      @core.text(hit.body, props=[
        @core.Prop::FontSize(12.0),
        @core.Prop::Color(ink_dim),
      ]),
    ],
    props=[
      @core.Prop::Width(@core.Size::Fill),
      @core.Prop::Background(@core.rgb(246, 246, 248)),
      @core.Prop::CornerRadius(10.0),
      @core.Prop::Padding(10.0),
      @core.Prop::Gap(4.0),
    ],
  )
  |> @core.Node::keyed(hit.type_ + ":" + hit.ref_id)
}

///|

///|
/// Scroll position is ephemeral per page identity, not global. Search may keep
/// its position while a detail opens, but the detail itself must start at top.
fn page_scroll_key(model : AppModel) -> String {
  if model.search_active {
    return "search"
  }
  match (model.selected_workspace_task, model.selected_workspace_path) {
    (Some(task_id), Some(path)) => return "workspace:" + task_id + ":" + path
    _ => ()
  }
  if model.active_view is Tasks {
    match model.selected_task {
      Some(id) => return "task:" + id
      None => return "tasks"
    }
  }
  if model.active_view is Topics {
    match model.selected_topic {
      Some(id) => return "topic:" + id
      None => return "topics"
    }
  }
  if model.active_view is Outputs {
    match model.selected_output {
      Some(id) => return "output:" + id
      None => return "outputs"
    }
  }
  "brief"
}

///|
fn page_layer(model : AppModel) -> @core.Node[Msg] {
  let active = model.active_view
  let fixed_content : Array[@core.Node[Msg]] = []
  let content : Array[@core.Node[Msg]] = []
  if model.search_active {
    fixed_content.push(
      @core.row(
        [
          @core.text_input(
            model.search_query,
            fn(text) { Msg::EditSearch(text) },
            on_submit=Some(Msg::ActivateSearch),
            key="global-search",
            props=[
              @core.Prop::Width(@core.Size::Fill),
              @core.Prop::Placeholder(
                "搜索消息、话题、任务、产出…",
              ),
              @core.Prop::Focused(true),
            ],
          ).test_id("search.input"),
          @core.button("关闭", Msg::CloseSearch).test_id("search.close"),
        ],
        props=[@core.Prop::Width(@core.Size::Fill), @core.Prop::Gap(8.0)],
      ),
    )
    match model.search_results {
      Some(results) => {
        if results.groups.length() == 0 && results.query != "" {
          content.push(
            @core.text("没有找到「" + results.query + "」。", props=[
              @core.Prop::FontSize(14.0),
              @core.Prop::Color(ink_dim),
            ]),
          )
        }
        for group in results.groups {
          content.push(
            @core.text(group.title, props=[
              @core.Prop::FontSize(16.0),
              @core.Prop::Bold(true),
              @core.Prop::Color(ink),
            ]),
          )
          for hit in group.hits {
            content.push(search_hit_row(hit))
          }
        }
      }
      None =>
        if model.search_query != "" {
          content.push(
            @core.text("搜索中…", props=[
              @core.Prop::FontSize(14.0),
              @core.Prop::Color(ink_dim),
            ]),
          )
        }
    }
  } else if active == Topics && model.selected_topic is Some(_) {
    match topic_detail_node(model) {
      Some(node) => content.push(node)
      None => ()
    }
  } else if active == Topics && model.topics.length() > 0 {
    for topic in model.topics {
      content.push(topic_row(topic))
    }
  } else if active == Tasks && model.selected_task is Some(_) {
    match tasks_detail_node(model) {
      Some(node) => content.push(node)
      None => ()
    }
  } else if active == Tasks && model.tasks.length() > 0 {
    for task in model.tasks {
      content.push(task_row(task))
    }
  } else if active == Outputs && model.selected_output is Some(_) {
    match output_detail_node(model) {
      Some(node) => content.push(node)
      None => ()
    }
  } else if active == Outputs && model.outputs.length() > 0 {
    for output in model.outputs {
      content.push(output_row(output))
    }
  } else if active == Brief && model.brief_a2ui is Some(_) {
    let surface = model.brief_a2ui.unwrap()
    let brief = model.brief.unwrap()
    let mut any_entries = false
    for section in brief.sections {
      if section.entries.length() > 0 {
        any_entries = true
      }
    }
    if any_entries {
      content.push(validated_brief_node(surface))
    } else {
      content.push(
        @core.text(empty_copy(active), props=[
          @core.Prop::FontSize(14.0),
          @core.Prop::Color(ink_dim),
          @core.Prop::Padding(8.0),
        ]),
      )
    }
  } else {
    content.push(
      @core.text(empty_copy(active), props=[
        @core.Prop::FontSize(14.0),
        @core.Prop::Color(ink_dim),
        @core.Prop::Padding(8.0),
      ]),
    )
  }
  @core.column(
    [
      @core.row(
        {
          let nav_children = [
            nav_button("简报", Brief, active),
            nav_button("话题", Topics, active),
            nav_button("任务", Tasks, active),
            nav_button("产出", Outputs, active),
          ]
          if active is Brief {
            nav_children.push(
              @core.button("刷新", Msg::RefreshBrief, props=[
                @core.Prop::Background(@core.argb(0, 0, 0, 0)),
              ]).test_id("brief.refresh"),
            )
          }
          nav_children.push(
            @core.button("搜索", Msg::ActivateSearch, props=[
              @core.Prop::Background(@core.argb(0, 0, 0, 0)),
            ]).test_id("search.open"),
          )
          nav_children
        },
        props=[
          @core.Prop::Width(@core.Size::Fill),
          @core.Prop::Gap(6.0),
          @core.Prop::Padding(8.0),
        ],
      ),
      @core.text(
        if model.search_active {
          "搜索"
        } else {
          view_title(active)
        },
        props=[
          @core.Prop::FontSize(24.0),
          @core.Prop::Bold(true),
          @core.Prop::Color(ink),
          @core.Prop::Padding(8.0),
        ],
      ),
      @core.column(fixed_content, props=[
        @core.Prop::Width(@core.Size::Fill),
        @core.Prop::Padding(8.0),
      ]),
      @core.scroll(
        @core.column(content, props=[
          @core.Prop::Width(@core.Size::Fill),
          @core.Prop::Gap(8.0),
          @core.Prop::Padding(8.0),
        ]),
        key=page_scroll_key(model),
        props=[
          @core.Prop::Width(@core.Size::Fill),
          @core.Prop::Height(@core.Size::Fill),
        ],
      ),
    ],
    props=[
      @core.Prop::Width(@core.Size::Fill),
      @core.Prop::Height(@core.Size::Fill),
    ],
  )
}

///|
fn composer_context_label(model : AppModel) -> String {
  match model.steer_target {
    Some(id) => {
      let task = model.tasks.iter().find_first(fn(t) { t.id == id })
      match task {
        Some(task) => return "插话任务：" + task.title
        None => return "插话任务"
      }
    }
    None => ()
  }
  if model.active_view is Topics {
    match model.selected_topic {
      Some(id) => {
        let topic = model.topics.iter().find_first(fn(t) { t.id == id })
        match topic {
          Some(topic) => return "在话题：" + topic.title
          None => return "在话题中"
        }
      }
      None => ()
    }
  }
  if model.active_view is Tasks {
    match model.selected_task {
      Some(id) => {
        let task = model.tasks.iter().find_first(fn(t) { t.id == id })
        match task {
          Some(task) => return "在任务：" + task.title
          None => return "在任务中"
        }
      }
      None => ()
    }
  }
  if model.active_view is Outputs {
    match model.selected_output {
      Some(id) => {
        let output = model.outputs.iter().find_first(fn(o) { o.id == id })
        match output {
          Some(output) => return "在产出：" + output.title
          None => return "在产出中"
        }
      }
      None => ()
    }
  }
  ""
}

///|
fn composer(model : AppModel) -> @core.Node[Msg] {
  let input_row = @core.row(
    [
      @core.text_input(
        model.draft,
        fn(text) { Msg::EditDraft(text) },
        on_submit=Some(Msg::SubmitComposer),
        key="composer",
        props=[
          @core.Prop::Width(@core.Size::Fill),
          @core.Prop::Placeholder(
            if model.steer_target is Some(_) {
              "插话给这个任务…"
            } else {
              "说一句…"
            },
          ),
          @core.Prop::Focused(model.dock_active),
        ],
      ).test_id("composer.input"),
      @core.button("派任务", Msg::SubmitTask).test_id("composer.submit_task"),
      @core.button("发送", Msg::SubmitComposer).test_id("composer.send"),
    ],
    props=[@core.Prop::Width(@core.Size::Fill), @core.Prop::Gap(8.0)],
  )
  let children : Array[@core.Node[Msg]] = []
  if model.notice != "" {
    children.push(
      @core.text(model.notice, props=[
        @core.Prop::FontSize(12.0),
        @core.Prop::Color(ink_dim),
        @core.Prop::Background(@core.rgb(238, 238, 242)),
        @core.Prop::CornerRadius(8.0),
        @core.Prop::Padding(5.0),
      ]),
    )
  }
  let label = composer_context_label(model)
  if label != "" {
    children.push(
      @core.text(label, props=[
        @core.Prop::FontSize(12.0),
        @core.Prop::Color(ink_dim),
        @core.Prop::Background(@core.rgb(238, 238, 242)),
        @core.Prop::CornerRadius(8.0),
        @core.Prop::Padding(5.0),
      ]),
    )
  }
  children.push(input_row)
  @core.column(children, props=[
    @core.Prop::Width(@core.Size::Fill),
    @core.Prop::Gap(5.0),
    @core.Prop::Padding(8.0),
  ])
}

///|
pub fn view(model : AppModel) -> Array[@core.Node[Msg]] {
  let zone_children : Array[@core.Node[Msg]] = [page_layer(model)]
  if model.dock_active {
    zone_children.push(dock_layer(model))
  }
  [
    @core.column(
      [
        @core.overlay(zone_children, key="zone", props=[
          @core.Prop::Width(@core.Size::Fill),
          @core.Prop::Height(@core.Size::Fill),
        ]),
        composer(model),
      ],
      props=[
        @core.Prop::Width(@core.Size::Fill),
        @core.Prop::Height(@core.Size::Fill),
        @core.Prop::Background(page_bg),
      ],
    ),
  ]
}
