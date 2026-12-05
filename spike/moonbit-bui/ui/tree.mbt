///|
pub(all) enum Look {
  Browser
  Blender
}

///|
pub(all) enum NodeKind {
  Panel
  Row
  Column
  Label
  Button
  Checkbox
  NumberSlider
  Dropdown
  ProgressBar
  Custom
}

///|
pub(all) struct UiNode {
  kind : NodeKind
  id : String
  text : String
  look : Look
  min : Double
  max : Double
  step : Double
  value : Double
  checked : Bool
  items : Array[String]
  children : Array[UiNode]
}

///|
pub fn UiNode::new(
  kind : NodeKind,
  id? : String = "",
  text? : String = "",
  look? : Look = Browser,
  min? : Double = 0.0,
  max? : Double = 1.0,
  step? : Double = 0.01,
  value? : Double = 0.0,
  checked? : Bool = false,
  items? : Array[String] = [],
  children? : Array[UiNode] = [],
) -> UiNode {
  { kind, id, text, look, min, max, step, value, checked, items, children, }
}

///|
pub fn panel(text : String, children : Array[UiNode]) -> UiNode {
  UiNode::new(Panel, text~, children~)
}

///|
pub fn row(children : Array[UiNode]) -> UiNode {
  UiNode::new(Row, children~)
}

///|
pub fn column(children : Array[UiNode]) -> UiNode {
  UiNode::new(Column, children~)
}

///|
pub fn label(text : String) -> UiNode {
  UiNode::new(Label, text~)
}

///|
pub fn button(id : String, text : String, look? : Look = Browser) -> UiNode {
  UiNode::new(Button, id~, text~, look~)
}

///|
pub fn checkbox(
  id : String,
  text : String,
  checked : Bool,
  look? : Look = Browser,
) -> UiNode {
  UiNode::new(Checkbox, id~, text~, checked~, look~)
}

///|
pub fn number_slider(
  id : String,
  text : String,
  min : Double,
  max : Double,
  step : Double,
  value : Double,
  look? : Look = Browser,
) -> UiNode {
  UiNode::new(NumberSlider, id~, text~, min~, max~, step~, value~, look~)
}

///|
pub fn dropdown(
  id : String,
  items : Array[String],
  value : Double,
  look? : Look = Browser,
) -> UiNode {
  UiNode::new(Dropdown, id~, items~, value~, look~)
}

///|
pub fn progress_bar(value : Double, look? : Look = Browser) -> UiNode {
  UiNode::new(ProgressBar, value~, look~)
}

///|
pub fn custom(id : String, text : String) -> UiNode {
  UiNode::new(Custom, id~, text~, look=Blender)
}

///|
fn kind_name(kind : NodeKind) -> String {
  match kind {
    Panel => "panel"
    Row => "row"
    Column => "column"
    Label => "label"
    Button => "button"
    Checkbox => "checkbox"
    NumberSlider => "number-slider"
    Dropdown => "dropdown"
    ProgressBar => "progress-bar"
    Custom => "custom"
  }
}

///|
fn look_name(look : Look) -> String {
  match look {
    Browser => "browser"
    Blender => "blender"
  }
}

///|
fn strings_json(items : Array[String]) -> Json {
  Json::array(items.map(item => Json::string(item)))
}

///|
pub fn UiNode::to_json(self : UiNode) -> Json {
  Json::object({
    "kind": Json::string(kind_name(self.kind)),
    "id": Json::string(self.id),
    "text": Json::string(self.text),
    "look": Json::string(look_name(self.look)),
    "min": Json::number(self.min),
    "max": Json::number(self.max),
    "step": Json::number(self.step),
    "value": Json::number(self.value),
    "checked": Json::boolean(self.checked),
    "items": strings_json(self.items),
    "children": Json::array(self.children.map(child => child.to_json())),
  })
}

///|
pub fn UiNode::to_json_string(self : UiNode) -> String {
  self.to_json().stringify()
}
