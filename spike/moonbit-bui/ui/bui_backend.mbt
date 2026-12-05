///|
fn bui_type(kind : NodeKind) -> String {
  match kind {
    Panel => "panel"
    Row => "row"
    Column => "column"
    Label => "label"
    Button => "button"
    Checkbox => "checkbox"
    NumberSlider => "slider"
    Dropdown => "dropdown"
    ProgressBar => "progress"
    Custom => "custom"
  }
}

///|
fn bui_html_flag(look : Look) -> Double {
  match look {
    Browser => 1.0
    Blender => 0.0
  }
}

///|
fn emit_bui_node(
  node : UiNode,
  path : String,
  parent : String,
  ops : Array[Json],
) -> Unit {
  ops.push(
    Json::object({
      "op": Json::string("create"),
      "path": Json::string(path),
      "parent": Json::string(parent),
      "type": Json::string(bui_type(node.kind)),
      "semantic-kind": Json::string(kind_name(node.kind)),
      "html": Json::number(bui_html_flag(node.look)),
      "text": Json::string(node.text),
      "min": Json::number(node.min),
      "max": Json::number(node.max),
      "step": Json::number(node.step),
      "value": Json::number(node.value),
      "checked": Json::boolean(node.checked),
    }),
  )
  for i, child in node.children {
    emit_bui_node(child, path + "/" + i.to_string(), path, ops)
  }
}

///|
pub fn bui_plan_json(tree : UiNode) -> String {
  let ops = []
  emit_bui_node(tree, "/0", "", ops)
  Json::object({ "ops": Json::array(ops) }).stringify()
}
