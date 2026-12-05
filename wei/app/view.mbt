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
  if model.notice != "" {
    rows.push(
      @core.text(model.notice, props=[
        @core.Prop::FontSize(12.0),
        @core.Prop::Color(@core.rgb(255, 255, 255)),
        @core.Prop::Padding(4.0),
      ]),
    )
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
fn page_layer(model : AppModel) -> @core.Node[Msg] {
  if model.items.length() == 0 {
    @core.column(
      [
        @core.text("Wei", props=[
          @core.Prop::FontSize(28.0),
          @core.Prop::Bold(true),
          @core.Prop::Color(ink),
          @core.Prop::Padding(8.0),
        ]),
        @core.text("说一句什么，开始第一段对话。", props=[
          @core.Prop::FontSize(15.0),
          @core.Prop::Color(ink_dim),
          @core.Prop::Padding(8.0),
        ]),
      ],
      props=[
        @core.Prop::Width(@core.Size::Fill),
        @core.Prop::Height(@core.Size::Fill),
      ],
    )
  } else {
    // the page behind the dock: for the chat slice the page IS the
    // conversation's home — topics/tasks/briefs land here in later slices
    @core.column(
      [
        @core.text("对话", props=[
          @core.Prop::FontSize(20.0),
          @core.Prop::Bold(true),
          @core.Prop::Color(ink),
          @core.Prop::Padding(8.0),
        ]),
      ],
      props=[
        @core.Prop::Width(@core.Size::Fill),
        @core.Prop::Height(@core.Size::Fill),
      ],
    )
  }
}

///|
fn composer(model : AppModel) -> @core.Node[Msg] {
  @core.row(
    [
      @core.text_input(
        model.draft,
        fn(text) { Msg::EditDraft(text) },
        on_submit=Some(Msg::SubmitComposer),
        key="composer",
        props=[
          @core.Prop::Width(@core.Size::Fill),
          @core.Prop::Placeholder("说一句…"),
          @core.Prop::Focused(model.dock_active),
        ],
      ),
      @core.button("发送", Msg::SubmitComposer),
    ],
    props=[
      @core.Prop::Width(@core.Size::Fill),
      @core.Prop::Gap(8.0),
      @core.Prop::Padding(8.0),
    ],
  )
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
