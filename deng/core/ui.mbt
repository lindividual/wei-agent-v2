///|
/// Widget kinds: the semantic vocabulary of the framework.
/// Backends map these to DOM elements or native-rendered widgets.
#derive(Eq)
pub(all) enum Kind {
  Column
  Row
  /// Children share the same rect, painted in order — later on top.
  /// The z-stacking primitive (ZStack in SwiftUI terms): masks,
  /// floating panels and any "above the page" composition live here.
  Overlay
  Scroll
  Text
  Button
  TextInput
  Image
  Spacer
  Custom(String)
}

///|
/// Layout sizes in logical pixels.
#derive(Eq)
pub(all) enum Size {
  Auto
  Px(Double)
  Fill
}

///|
/// Typed properties. Nodes carry an array of these; backends read
/// what they understand. Colors are ARGB (0xAARRGGBB); use `rgb(r, g, b)`
/// for opaque colors — a bare 0xRRGGBB literal has alpha zero and
/// would paint nothing.
#derive(Eq)
pub(all) enum Prop {
  Width(Size)
  Height(Size)
  Gap(Double)
  Padding(Double)
  FontSize(Double)
  Bold(Bool)
  Color(UInt32)
  Background(UInt32)
  Placeholder(String)
  Value(String)
  CornerRadius(Double)
  /// Declarative focus: the view derives it from the model, the shell
  /// applies it to the native overlay. Idempotent by construction.
  Focused(Bool)
  /// Scroll containers only: content sticks to the bottom edge.
  /// Chat semantics — when content is shorter than the viewport it
  /// hugs the bottom instead of floating at the top; when longer,
  /// normal scrolling applies.
  AnchorBottom(Bool)
}

///|
/// Events a node can emit. Payload-carrying events pair with
/// the matching Handler variant.
#derive(Eq)
pub(all) enum Event {
  Click
  Input
  Submit
}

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
  key~ : String = "",
  props~ : Array[Prop] = [],
  on~ : Array[(Event, Handler[Msg])] = [],
  text~ : String = "",
  children~ : Array[Node[Msg]] = [],
) -> Node[Msg] {
  { kind, key, props, on, text, children, }
}

///|
pub fn[Msg] column(
  children : Array[Node[Msg]],
  props~ : Array[Prop] = [],
) -> Node[Msg] {
  Node::new(Column, props~, children~)
}

///|
pub fn[Msg] row(
  children : Array[Node[Msg]],
  props~ : Array[Prop] = [],
) -> Node[Msg] {
  Node::new(Row, props~, children~)
}

///|
pub fn[Msg] overlay(
  children : Array[Node[Msg]],
  key~ : String = "",
  props~ : Array[Prop] = [],
) -> Node[Msg] {
  Node::new(Overlay, key~, props~, children~)
}

///|
pub fn[Msg] scroll(
  child : Node[Msg],
  key~ : String = "",
  props~ : Array[Prop] = [],
) -> Node[Msg] {
  Node::new(Scroll, key~, props~, children=[child])
}

///|
pub fn[Msg] text(content : String, props~ : Array[Prop] = []) -> Node[Msg] {
  Node::new(Text, props~, text=content)
}

///|
pub fn[Msg] button(
  label : String,
  click : Msg,
  props~ : Array[Prop] = [],
) -> Node[Msg] {
  Node::new(Button, props~, text=label, on=[(Click, Handler::Simple(click))])
}

///|
pub fn[Msg] text_input(
  value : String,
  on_input : (String) -> Msg,
  on_submit~ : Msg? = None,
  key~ : String = "",
  props~ : Array[Prop] = [],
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
/// Opaque color from RGB components.
pub fn rgb(r : Int32, g : Int32, b : Int32) -> UInt32 {
  (0xffU << 24) |
  (r.reinterpret_as_uint() << 16) |
  (g.reinterpret_as_uint() << 8) |
  b.reinterpret_as_uint()
}

///|
/// Color with explicit alpha (0 transparent, 255 opaque).
pub fn argb(a : Int32, r : Int32, g : Int32, b : Int32) -> UInt32 {
  ((a & 0xff).reinterpret_as_uint() << 24) |
  ((r & 0xff).reinterpret_as_uint() << 16) |
  ((g & 0xff).reinterpret_as_uint() << 8) |
  (b & 0xff).reinterpret_as_uint()
}

///|
pub extend Kind with Eq::{equal, not_equal}

///|
pub extend Size with Eq::{equal, not_equal}

///|
pub extend Prop with Eq::{equal, not_equal}

///|
pub extend Event with Eq::{equal, not_equal}
