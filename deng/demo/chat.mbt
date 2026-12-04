///|
/// Mini-chat: the shape of Wei Agent v2's conversation slice.
/// Exercises what the framework must be good at — a keyed growing
/// list inside a scroll view, a controlled text input, submit paths.
pub(all) struct Message {
  id : Int32
  author : String
  body : String
  outgoing : Bool
}

///|
pub(all) struct ChatModel {
  messages : Array[Message]
  draft : String
  mut next_id : Int32
}

///|
pub(all) enum ChatMsg {
  EditDraft(String)
  Send
  Receive(String)
}

///|
pub fn ChatModel::new() -> ChatModel {
  {
    messages: [
      { id: 1, author: "Lin", body: "早上好", outgoing: false, },
      {
        id: 2,
        author: "me",
        body: "早，今天看地图新版?",
        outgoing: true,
      },
    ],
    draft: "",
    next_id: 3,
  }
}

///|
pub fn chat_update(msg : ChatMsg, model : ChatModel) -> ChatModel {
  match msg {
    EditDraft(s) => { ..model, draft: s, }
    Send => {
      if model.draft == "" {
        return model
      }
      let messages = model.messages
      messages.push({
        id: model.next_id,
        author: "me",
        body: model.draft,
        outgoing: true,
      })
      { messages, draft: "", next_id: model.next_id + 1, }
    }
    Receive(body) => {
      let messages = model.messages
      messages.push({ id: model.next_id, author: "Lin", body, outgoing: false, })
      { ..model, next_id: model.next_id + 1, }
    }
  }
}

///|
fn bubble(m : Message) -> @core.Node[ChatMsg] {
  let bg = if m.outgoing {
    @core.rgb(10, 132, 255)
  } else {
    @core.rgb(233, 233, 235)
  }
  @core.column(
    [
      @core.text(m.author, props=[
        @core.FontSize(11.0),
        @core.Color(@core.rgb(142, 142, 147)),
      ]),
      @core.text(m.body, props=[@core.FontSize(15.0)]),
    ],
    props=[
      @core.Padding(10.0),
      @core.Background(bg),
      @core.CornerRadius(14.0),
      @core.Gap(2.0),
    ],
  ).keyed(m.id.to_string())
}

///|
pub fn chat_view(model : ChatModel) -> Array[@core.Node[ChatMsg]] {
  let bubbles = model.messages.map(bubble)
  [
    @core.column(
      [
        @core.scroll(
          @core.column(bubbles, props=[@core.Gap(8.0)]),
          key="messages",
          props=[@core.Height(@core.Size::Fill)],
        ),
        @core.row(
          [
            @core.text_input(
              model.draft,
              fn(s) { ChatMsg::EditDraft(s) },
              on_submit=Some(ChatMsg::Send),
              key="composer",
              props=[@core.Placeholder("消息"), @core.Width(@core.Size::Fill)],
            ),
            @core.button("发送", ChatMsg::Send),
          ],
          props=[@core.Gap(8.0), @core.Padding(8.0)],
        ),
      ],
      props=[@core.Width(@core.Size::Fill), @core.Height(@core.Size::Fill)],
    ),
  ]
}
