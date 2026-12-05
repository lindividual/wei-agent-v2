///|
/// Native A2UI subset renderer: validated protocol components become deng
/// Nodes. The renderer never executes code; it only interprets the small
/// catalog validated by wei/kernel/a2ui.mbt.
fn resolve_binding(json : Json, data : Json, scope : Json?) -> Json? {
  match @kernel.a2ui_path_binding(json) {
    Some(path) =>
      if path.has_prefix("/") {
        @kernel.a2ui_path_value(data, path)
      } else {
        match scope {
          Some(Object(obj)) => obj.get(path)
          _ => None
        }
      }
    None => Some(json)
  }
}

///|
fn resolved_string(json : Json?, data : Json, scope : Json?) -> String {
  match json {
    Some(value) =>
      match resolve_binding(value, data, scope) {
        Some(String(text)) => text
        Some(Number(n, ..)) => n.to_string()
        Some(True) => "true"
        Some(False) => "false"
        _ => ""
      }
    None => ""
  }
}

///|
fn resolved_double(
  json : Json?,
  data : Json,
  scope : Json?,
  fallback : Double,
) -> Double {
  match json {
    Some(value) =>
      match resolve_binding(value, data, scope) {
        Some(Number(n, ..)) => n
        _ => fallback
      }
    None => fallback
  }
}

///|
fn template_path(json : Json) -> String {
  if json is Object(obj) {
    match obj.get("path") {
      Some(String(path)) => path
      _ => ""
    }
  } else {
    ""
  }
}

///|
fn template_component_id(json : Json) -> String {
  if json is Object(obj) {
    match obj.get("componentId") {
      Some(String(id)) => id
      _ => ""
    }
  } else {
    ""
  }
}

///|
fn find_component(
  surface : @kernel.A2uiSurface,
  id : String,
) -> @kernel.A2uiComponent? {
  for component in surface.components {
    if component.id == id {
      return Some(component)
    }
  }
  None
}

///|
fn context_value(
  context : Json?,
  key : String,
  data : Json,
  scope : Json?,
) -> String {
  match context {
    Some(Object(obj)) =>
      match obj.get(key) {
        Some(value) => resolved_string(Some(value), data, scope)
        None => ""
      }
    _ => ""
  }
}

///|
fn action_message(action : Json?, data : Json, scope : Json?) -> Msg {
  match action {
    Some(Object(obj)) =>
      match obj.get("event") {
        Some(Object(event)) => {
          let name = match event.get("name") {
            Some(String(value)) => value
            _ => ""
          }
          let context = event.get("context")
          let task_id = context_value(context, "task_id", data, scope)
          let topic_id = context_value(context, "topic_id", data, scope)
          let output_id = context_value(context, "output_id", data, scope)
          match name {
            "cancel_task" =>
              if task_id == "" {
                Msg::NoticeMsg("操作缺少任务 id。")
              } else {
                Msg::CancelTask(task_id)
              }
            "begin_steer" =>
              if task_id == "" {
                Msg::NoticeMsg("操作缺少任务 id。")
              } else {
                Msg::BeginSteer(task_id)
              }
            "open_task" =>
              if task_id == "" {
                Msg::NoticeMsg("操作缺少任务 id。")
              } else {
                Msg::OpenTask(task_id)
              }
            "open_topic" =>
              if topic_id == "" {
                Msg::NoticeMsg("操作缺少话题 id。")
              } else {
                Msg::OpenTopic(topic_id)
              }
            "open_output" =>
              if output_id == "" {
                Msg::NoticeMsg("操作缺少产出 id。")
              } else {
                Msg::OpenOutput(output_id)
              }
            _ => Msg::NoticeMsg("这个界面操作还不支持。")
          }
        }
        _ => Msg::NoticeMsg("这个界面操作还不支持。")
      }
    _ => Msg::NoticeMsg("这个界面操作还不支持。")
  }
}

///|
fn button_label(
  surface : @kernel.A2uiSurface,
  child : Json?,
  data : Json,
  scope : Json?,
) -> String {
  match child {
    Some(String(id)) =>
      match find_component(surface, id) {
        Some(component) =>
          resolved_string(component.props.get("text"), data, scope)
        None => ""
      }
    _ => resolved_string(child, data, scope)
  }
}

///|
fn render_children_spec(
  surface : @kernel.A2uiSurface,
  spec : Json?,
  scope : Json?,
) -> Array[@core.Node[Msg]] {
  let out : Array[@core.Node[Msg]] = []
  match spec {
    Some(String(id)) =>
      match render_a2ui_component(surface, id, scope) {
        Some(node) => out.push(node)
        None => ()
      }
    Some(Array(ids)) =>
      for id_value in ids {
        if id_value is String(id) {
          match render_a2ui_component(surface, id, scope) {
            Some(node) => out.push(node)
            None => ()
          }
        }
      }
    Some(Object(_)) => {
      let path = template_path(spec.unwrap())
      let component_id = template_component_id(spec.unwrap())
      let source = if path.has_prefix("/") {
        @kernel.a2ui_path_value(surface.data_model, path)
      } else {
        match scope {
          Some(Object(obj)) => obj.get(path)
          _ => None
        }
      }
      match source {
        Some(Array(items)) => {
          let mut index = 0
          for item in items {
            if index < 50 {
              match render_a2ui_component(surface, component_id, Some(item)) {
                Some(node) =>
                  out.push(
                    node
                    |> @core.Node::keyed(component_id + ":" + index.to_string()),
                  )
                None => ()
              }
            }
            index = index + 1
          }
        }
        _ => ()
      }
    }
    _ => ()
  }
  out
}

///|
fn render_a2ui_component(
  surface : @kernel.A2uiSurface,
  id : String,
  scope : Json?,
) -> @core.Node[Msg]? {
  guard find_component(surface, id) is Some(component) else { return None }
  let data = surface.data_model
  match component.type_ {
    "Text" => {
      let variant = resolved_string(component.props.get("variant"), data, scope)
      let size = if variant == "caption" { 12.0 } else { 14.0 }
      let color = if variant == "caption" { ink_dim } else { ink }
      Some(
        @core.text(resolved_string(component.props.get("text"), data, scope), props=[
          @core.Prop::FontSize(size),
          @core.Prop::Color(color),
        ]),
      )
    }
    "Column" | "List" => {
      let children = render_children_spec(
        surface,
        component.props.get("children"),
        scope,
      )
      let gap = resolved_double(component.props.get("gap"), data, scope, 8.0)
      Some(
        @core.column(children, props=[
          @core.Prop::Width(@core.Size::Fill),
          @core.Prop::Gap(gap),
        ]),
      )
    }
    "Row" => {
      let children = render_children_spec(
        surface,
        component.props.get("children"),
        scope,
      )
      let gap = resolved_double(component.props.get("gap"), data, scope, 8.0)
      Some(@core.row(children, props=[@core.Prop::Gap(gap)]))
    }
    "Card" => {
      let children = render_children_spec(
        surface,
        component.props.get("child"),
        scope,
      )
      Some(
        @core.column(children, props=[
          @core.Prop::Width(@core.Size::Fill),
          @core.Prop::Background(@core.rgb(246, 246, 248)),
          @core.Prop::CornerRadius(10.0),
          @core.Prop::Padding(10.0),
          @core.Prop::Gap(4.0),
        ]),
      )
    }
    "Divider" =>
      Some(
        @core.text("─", props=[
          @core.Prop::FontSize(8.0),
          @core.Prop::Color(ink_dim),
        ]),
      )
    "Button" => {
      let label = button_label(
        surface,
        component.props.get("child"),
        data,
        scope,
      )
      let msg = action_message(component.props.get("action"), data, scope)
      Some(
        @core.button(label, msg, props=[
          @core.Prop::Background(@core.rgb(238, 238, 240)),
          @core.Prop::CornerRadius(8.0),
        ]),
      )
    }
    _ => None
  }
}

///|
/// Render a validated surface. Rendering starts at root and ignores nodes
/// unreachable from it; validation has already rejected malformed topology.
pub fn render_a2ui_surface(surface : @kernel.A2uiSurface) -> @core.Node[Msg] {
  match render_a2ui_component(surface, "root", None) {
    Some(node) => node
    None =>
      @core.text("简报界面无效。", props=[
        @core.Prop::FontSize(14.0),
        @core.Prop::Color(ink_dim),
      ])
  }
}
