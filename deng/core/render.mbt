///|
/// Display list: what the shell must draw, in paint order.
/// The shell is a dumb executor — it never hit-tests, never measures
/// layout, never decides anything. Everything semantic stays in MoonBit.
pub(all) enum DrawCmd {
  Rect(
    x~ : Double,
    y~ : Double,
    w~ : Double,
    h~ : Double,
    color~ : UInt32,
    radius~ : Double,
  )
  TextCmd(
    x~ : Double,
    y~ : Double,
    text~ : String,
    size~ : Double,
    bold~ : Bool,
    color~ : UInt32,
    max_w~ : Double,
  )
  ClipPush(x~ : Double, y~ : Double, w~ : Double, h~ : Double)
  ClipPop
}

///|
/// Where the shell should place the native text-input overlay.
/// Overlay input is how the framework gets IME, selection and keybindings
/// for free from the platform — editing canvas text is deferred.
pub(all) struct InputOverlay {
  key : String
  x : Double
  y : Double
  w : Double
  h : Double
  value : String
  placeholder : String
  focused : Bool
}

///|
/// A uniform vertical translation of one scroll viewport since the previous
/// presented frame. Backends may reuse those pixels and repaint only the edge
/// exposed by the scroll; this is presentation metadata, not model truth.
pub(all) struct ScrollMotion {
  key : String
  x : Double
  y : Double
  w : Double
  h : Double
  dy : Double
}

///|
pub(all) struct Frame {
  commands : Array[DrawCmd]
  input : InputOverlay?
  motions : Array[ScrollMotion]
}

///|
fn prop_color(props : Array[Prop], which : String) -> UInt32? {
  for p in props {
    match (which, p) {
      ("color", Color(c)) => return Some(c)
      ("background", Background(c)) => return Some(c)
      _ => ()
    }
  }
  None
}

///|
fn prop_double_opt(props : Array[Prop], which : String) -> Double? {
  for p in props {
    match (which, p) {
      ("corner-radius", CornerRadius(n)) => return Some(n)
      ("padding", Padding(n)) => return Some(n)
      ("font-size", FontSize(n)) => return Some(n)
      _ => ()
    }
  }
  None
}

///|
fn prop_string(props : Array[Prop], which : String) -> String? {
  for p in props {
    if (which, p) is ("placeholder", Placeholder(s)) {
      return Some(s)
    }
  }
  None
}

///|
priv struct ClipRect {
  x : Double
  y : Double
  w : Double
  h : Double
}

///|
fn clip_overlaps(
  clip : ClipRect?,
  x : Double,
  y : Double,
  w : Double,
  h : Double,
) -> Bool {
  match clip {
    Some(c) => x < c.x + c.w && x + w > c.x && y < c.y + c.h && y + h > c.y
    None => true
  }
}

///|
fn clip_intersect(
  clip : ClipRect?,
  x : Double,
  y : Double,
  w : Double,
  h : Double,
) -> ClipRect {
  match clip {
    Some(c) => {
      let x1 = if x > c.x { x } else { c.x }
      let y1 = if y > c.y { y } else { c.y }
      let x2 = if x + w < c.x + c.w { x + w } else { c.x + c.w }
      let y2 = if y + h < c.y + c.h { y + h } else { c.y + c.h }
      {
        x: x1,
        y: y1,
        w: if x2 > x1 {
          x2 - x1
        } else {
          0.0
        },
        h: if y2 > y1 {
          y2 - y1
        } else {
          0.0
        },
      }
    }
    None => { x, y, w, h, }
  }
}

///|
/// Walk a laid-out box tree and emit the frame.
pub fn[Msg] render_frame(boxes : Array[Box[Msg]]) -> Frame {
  let commands : Array[DrawCmd] = []
  let inputs : Array[InputOverlay] = []
  for b in boxes {
    emit_box(
      b,
      commands,
      fn(o) {
        match o {
          Some(input) => inputs.push(input)
          None => ()
        }
      },
      None,
    )
  }
  let mut input : InputOverlay? = None
  for candidate in inputs {
    if candidate.focused {
      input = Some(candidate)
    }
  }
  if input is None && inputs.length() > 0 {
    input = Some(inputs[inputs.length() - 1])
  }
  { commands, input, motions: [], }
}

///|
fn[Msg] emit_box(
  b : Box[Msg],
  commands : Array[DrawCmd],
  set_input : (InputOverlay?) -> Unit,
  clip : ClipRect?,
) -> Unit {
  let box_visible = clip_overlaps(clip, b.x, b.y, b.w, b.h)
  // background first
  match prop_color(b.node.props, "background") {
    Some(c) if box_visible => {
      let radius = match prop_double_opt(b.node.props, "corner-radius") {
        Some(r) => r
        None => 0.0
      }
      commands.push(Rect(x=b.x, y=b.y, w=b.w, h=b.h, color=c, radius~))
    }
    Some(_) | None => ()
  }
  match b.node.kind {
    Text => {
      let size = match prop_double_opt(b.node.props, "font-size") {
        Some(s) => s
        None => 15.0
      }
      let color = match prop_color(b.node.props, "color") {
        Some(c) => c
        None => rgb(0, 0, 0)
      }
      let bold = {
        let mut found = false
        for p in b.node.props {
          if p is Bold(v) {
            found = v
          }
        }
        found
      }
      let padding = match prop_double_opt(b.node.props, "padding") {
        Some(p) => p
        None => 0.0
      }
      if box_visible {
        commands.push(
          TextCmd(
            x=b.x + padding,
            y=b.y + padding,
            text=b.node.text,
            size~,
            bold~,
            color~,
            max_w=b.w - 2.0 * padding,
          ),
        )
      }
    }
    Button => {
      // buttons get a chrome rect even without explicit background
      if box_visible && prop_color(b.node.props, "background") is None {
        commands.push(
          Rect(x=b.x, y=b.y, w=b.w, h=b.h, color=rgb(10, 132, 255), radius=8.0),
        )
      }
      let size = 14.0
      if box_visible {
        commands.push(
          TextCmd(
            x=b.x + 12.0,
            y=b.y + 8.0,
            text=b.node.text,
            size~,
            bold=false,
            color=rgb(255, 255, 255),
            max_w=b.w,
          ),
        )
      }
    }
    TextInput =>
      set_input(
        Some({
          key: b.node.key,
          x: b.x,
          y: b.y,
          w: b.w,
          h: b.h,
          value: b.node.text,
          placeholder: match prop_string(b.node.props, "placeholder") {
            Some(s) => s
            None => ""
          },
          focused: {
            let mut f = false
            for p in b.node.props {
              if p is Focused(v) {
                f = v
              }
            }
            f
          },
        }),
      )
    Scroll => {
      commands.push(ClipPush(x=b.x, y=b.y, w=b.w, h=b.h))
      let child_clip = clip_intersect(clip, b.x, b.y, b.w, b.h)
      for child in b.children {
        emit_box(child, commands, set_input, Some(child_clip))
      }
      commands.push(ClipPop)
      // scrollbar thumb, only when content overflows. Position and size
      // are proportional: thumb_len/track_len = viewport/content.
      if b.content_h > b.h && b.content_h > 0.0 {
        let track_h = b.h - 8.0
        let thumb_h = {
          let h = track_h * b.h / b.content_h
          if h < 24.0 {
            24.0
          } else {
            h
          }
        }
        let max_offset = b.content_h - b.h
        let frac = if max_offset > 0.0 {
          b.scrolled_by / max_offset
        } else {
          0.0
        }
        let thumb_y = b.y + 4.0 + frac * (track_h - thumb_h)
        commands.push(
          Rect(
            x=b.x + b.w - 5.0,
            y=thumb_y,
            w=3.0,
            h=thumb_h,
            color=0x66000000U,
            radius=1.5,
          ),
        )
      }
      return
    }
    _ => ()
  }
  for child in b.children {
    emit_box(child, commands, set_input, clip)
  }
}
