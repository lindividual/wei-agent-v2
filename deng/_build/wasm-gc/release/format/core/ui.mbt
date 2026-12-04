///|
/// Widget kinds: the semantic vocabulary of the framework.
/// Backends map these to DOM elements or native-rendered widgets.
pub(all) enum Kind {
  Column
  Row
  Scroll
  Text
  Button
  TextInput
  Image
  Spacer
  Custom(String)
} derive(Eq)

///|
/// Layout sizes in logical pixels.
pub(all) enum Size {
  Auto
  Px(Double)
  Fill
} derive(Eq)

///|
/// Typed properties. Nodes carry an array of these; backends read
/// what they understand. Colors are 0xRRGGBB.
pub(all) enum Prop {
  Width(Size)
  Height(Size)
  Gap(Double)
  Padding(Double)
  FontSize(Double)
  Bold(Bool)
  Color(UInt)
  Background(UInt)
  Placeholder(String)
  Value(String)
  CornerRadius(Double)
} derive(Eq)

///|
/// Events a node can emit. Payload-carrying events pair with
/// the matching Handler variant.
pub(all) enum Event {
  Click
  Input
  Submit
} derive(Eq)

///|
/// Typed event handlers. `Simple` fires a fixed message;
/// `Text` constructs the message from the event's string payload.
pub(all) enum Handler[Msg] {
  Simple(Msg)
  Text((String) -> Msg)
}

///|
/// The UI tree. Parameterized by the app's message type so events
/// are typed end to end — no stringly-typed actions anywhere.
pub(all) struct Node[Msg] {
  kind : Kind
  key : String
  props : Array[Prop]
  on : Array[(Event, Handler[Msg])]
  text : String
  children : Array[Node[Msg]]
}

///|
pub fn[Msg] Node::new(
  kind : Kind,
  key? : String = "",
  props? : Array[Prop] = [],
  on? : Array[(Event, Handler[Msg])] = [],
  text? : String = "",
  children? : Array[Node[Msg]] = [],
) -> Node[Msg] {
  { kind, key, props, on, text, children, }
}

///|
pub fn[Msg] column(
  children : Array[Node[Msg]],
  props? : Array[Prop] = [],
) -> Node[Msg] {
  Node::new(Column, props~, children~)
}

///|
pub fn[Msg] row(
  children : Array[Node[Msg]],
  props? : Array[Prop] = [],
) -> Node[Msg] {
  Node::new(Row, props~, children~)
}

///|
pub fn[Msg] scroll(child : Node[Msg], key? : String = "") -> Node[Msg] {
  Node::new(Scroll, key~, children=[child])
}

///|
pub fn[Msg] text(content : String, props? : Array[Prop] = []) -> Node[Msg] {
  Node::new(Text, props~, text=content)
}

///|
pub fn[Msg] button(
  label : String,
  click : Msg,
  props? : Array[Prop] = [],
) -> Node[Msg] {
  Node::new(Button, props~, text=label, on=[(Click, Handler::Simple(click))])
}

///|
pub fn[Msg] text_input(
  value : String,
  on_input : (String) -> Msg,
  on_submit? : Msg? = None,
  key? : String = "",
  props? : Array[Prop] = [],
) -> Node[Msg] {
  let handlers : Array[(Event, Handler[Msg])] = [
    (Input, Handler::Text(on_input)),
  ]
  match on_submit {
    Some(msg) => handlers.push((Submit, Handler::Simple(msg)))
    None => ()
  }
  Node::new(TextInput, key~, props~, text=value, on=handlers)
}

///|
pub fn[Msg] Node::keyed(self : Node[Msg], key : String) -> Node[Msg] {
  { ..self, key, }
}

///|
pub extend Kind with Eq::{equal, not_equal}

///|
pub extend Size with Eq::{equal, not_equal}

///|
pub extend Prop with Eq::{equal, not_equal}

///|
pub extend Event with Eq::{equal, not_equal}
