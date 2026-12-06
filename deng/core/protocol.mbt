///|
/// Shared wire protocol and agent/automation projection.
///
/// The semantic tree is the authority. Canvas backends rasterize it;
/// native backends mirror it; agents inspect and drive the same tree.
/// Keeping this serialization in the core prevents backend-specific
/// protocol drift.

///|
pub fn size_json(s : Size) -> Json {
  match s {
    Auto => { "type": "auto" }
    Px(n) => { "type": "px", "value": n }
    Fill => { "type": "fill" }
  }
}

///|
pub fn prop_json(p : Prop) -> Json {
  match p {
    Width(s) => { "type": "width", "size": size_json(s) }
    Height(s) => { "type": "height", "size": size_json(s) }
    Gap(n) => { "type": "gap", "value": n }
    Padding(n) => { "type": "padding", "value": n }
    FontSize(n) => { "type": "font-size", "value": n }
    Bold(b) => { "type": "bold", "value": b }
    Color(c) => { "type": "color", "value": c.reinterpret_as_int() }
    Background(c) => { "type": "background", "value": c.reinterpret_as_int() }
    Placeholder(s) => { "type": "placeholder", "value": s }
    Value(s) => { "type": "value", "value": s }
    CornerRadius(n) => { "type": "corner-radius", "value": n }
    BackdropBlur(n) => { "type": "backdrop-blur", "value": n }
    FadeTransition(b) => { "type": "fade-transition", "value": b }
    Focused(b) => { "type": "focused", "value": b }
    AnchorBottom(b) => { "type": "anchor-bottom", "value": b }
    TestId(s) => { "type": "test-id", "value": s }
    SemanticRole(s) => { "type": "semantic-role", "value": s }
    AccessibilityLabel(s) => { "type": "accessibility-label", "value": s }
    AccessibilityHint(s) => { "type": "accessibility-hint", "value": s }
    SemanticState(s) => { "type": "semantic-state", "value": s }
  }
}

///|
pub fn props_json(props : Array[Prop]) -> Json {
  Json::array(props.map(prop_json))
}

///|
pub fn kind_name(k : Kind) -> String {
  match k {
    Column => "column"
    Overlay => "overlay"
    Row => "row"
    Scroll => "scroll"
    Text => "text"
    Button => "button"
    TextInput => "text-input"
    Image => "image"
    Spacer => "spacer"
    Custom(name) => "custom:" + name
  }
}

///|
pub fn event_name(e : Event) -> String {
  match e {
    Click => "click"
    Input => "input"
    Submit => "submit"
  }
}

///|
fn on_json(on : Array[(Event, Int32)]) -> Json {
  Json::array(
    on.map(pair => {
      Json::array([
        Json::string(event_name(pair.0)),
        Json::number(pair.1.to_double()),
      ])
    }),
  )
}

///|
pub fn op_json(op : Op) -> Json {
  match op {
    Create(id~, parent~, index~, kind~, key~, props~, text~, on~) =>
      {
        "op": "create",
        "id": id,
        "parent": parent,
        "index": index,
        "kind": kind_name(kind),
        "key": key,
        "props": props_json(props),
        "text": text,
        "on": on_json(on),
      }
    Update(id~, props~, text~, on~) =>
      {
        "op": "update",
        "id": id,
        "props": props_json(props),
        "text": text,
        "on": on_json(on),
      }
    Remove(id~) => { "op": "remove", "id": id }
    Move(id~, parent~, index~) =>
      { "op": "move", "id": id, "parent": parent, "index": index }
  }
}

///|
pub fn ops_document_json(ops : Array[Op], seq : Int64) -> String {
  Json::object({
    "version": 1,
    "seq": seq.to_double(),
    "ops": Json::array(ops.map(op_json)),
  }).stringify()
}

///|
fn string_prop(props : Array[Prop], which : String) -> String? {
  for p in props {
    match (which, p) {
      ("test-id", TestId(s)) => return Some(s)
      ("semantic-role", SemanticRole(s)) => return Some(s)
      ("accessibility-label", AccessibilityLabel(s)) => return Some(s)
      ("accessibility-hint", AccessibilityHint(s)) => return Some(s)
      ("semantic-state", SemanticState(s)) => return Some(s)
      ("placeholder", Placeholder(s)) => return Some(s)
      _ => ()
    }
  }
  None
}

///|
fn bool_prop(props : Array[Prop], which : String) -> Bool {
  for p in props {
    match (which, p) {
      ("focused", Focused(b)) => return b
      ("anchor-bottom", AnchorBottom(b)) => return b
      _ => ()
    }
  }
  false
}

///|
pub fn[Msg] node_test_id(node : Node[Msg]) -> String {
  match string_prop(node.props, "test-id") {
    Some(id) => id
    None => ""
  }
}

///|
fn[Msg] inferred_role(node : Node[Msg]) -> String {
  match string_prop(node.props, "semantic-role") {
    Some(role) => role
    None =>
      match node.kind {
        Button => "button"
        TextInput => "text-input"
        Text => "text"
        Scroll => "scroll"
        Image => "image"
        _ => "container"
      }
  }
}

///|
fn first_nonempty(values : Array[String]) -> String {
  for value in values {
    if value != "" {
      return value
    }
  }
  ""
}

///|
fn[Msg] automation_label(node : Node[Msg]) -> String {
  let explicit = match string_prop(node.props, "accessibility-label") {
    Some(label) => label
    None => ""
  }
  let placeholder = match string_prop(node.props, "placeholder") {
    Some(value) => value
    None => ""
  }
  first_nonempty([
    explicit,
    node.text,
    placeholder,
    node_test_id(node),
    node.key,
  ])
}

///|
fn[Msg] automation_node_json(node : Node[Msg], path : String) -> Json {
  let children : Array[Json] = []
  for i, child in node.children {
    children.push(automation_node_json(child, path + "/" + i.to_string()))
  }
  let state = match string_prop(node.props, "semantic-state") {
    Some(value) => value
    None => ""
  }
  let hint = match string_prop(node.props, "accessibility-hint") {
    Some(value) => value
    None => ""
  }
  {
    "path": path,
    "kind": kind_name(node.kind),
    "role": inferred_role(node),
    "key": node.key,
    "test_id": node_test_id(node),
    "label": automation_label(node),
    "hint": hint,
    "state": state,
    "text": node.text,
    "focused": bool_prop(node.props, "focused"),
    "events": Json::array(node.on.map(pair => Json::string(event_name(pair.0)))),
    "children": Json::array(children),
  }
}

///|
/// Versioned agent-facing projection of the current semantic tree.
pub fn[Msg] automation_tree_json(nodes : Array[Node[Msg]]) -> String {
  let roots : Array[Json] = []
  for i, node in nodes {
    roots.push(automation_node_json(node, "/" + i.to_string()))
  }
  Json::object({
    "version": 1,
    "backend": "semantic",
    "tree": Json::array(roots),
  }).stringify()
}

///|
pub fn[Msg] find_test_id(
  nodes : Array[Node[Msg]],
  test_id : String,
) -> Node[Msg]? {
  for node in nodes {
    if node_test_id(node) == test_id {
      return Some(node)
    }
    match find_test_id(node.children, test_id) {
      Some(found) => return Some(found)
      None => ()
    }
  }
  None
}

///|
/// Resolve a semantic action against the current pure view tree. This
/// deliberately bypasses backend hit testing: agents address intent,
/// not pixels.
pub fn[Msg] handler_for_test_id(
  nodes : Array[Node[Msg]],
  test_id : String,
  event : Event,
) -> Handler[Msg]? {
  match find_test_id(nodes, test_id) {
    Some(node) => {
      for pair in node.on {
        let (candidate, handler) = pair
        if candidate == event {
          return Some(handler)
        }
      }
      None
    }
    None => None
  }
}
