///|
/// The canvas app: the native rendering pipeline.
/// view → layout → display list, plus hit testing over the box tree.
/// Pure MoonBit — the shell only supplies a measure implementation,
/// forwards pointer coordinates, and paints what it is told.
pub(all) struct CanvasApp[Model, Msg] {
  mut model : Model
  update : (Msg, Model) -> Model
  view : (Model) -> Array[Node[Msg]]
  mut boxes : Array[Box[Msg]]
  mut frame : Frame
  /// Model revisions invalidate the retained layout. Scrolling itself is
  /// ephemeral view state and deliberately does not.
  mut model_revision : Int64
  mut layout_revision : Int64
  mut layout_width : Double
  mut layout_height : Double
  mut layout_valid : Bool
  mut base_boxes : Array[Box[Msg]]
  mut prior_scroll_offsets : Map[String, Double]
  /// Scroll offsets keyed by scroll-node key ("" for unkeyed — the first
  /// unkeyed scroll node shares that slot, so key your scroll nodes).
  /// This is ephemeral view state, deliberately NOT in the model:
  /// viewport position is not user-meaningful data, must survive model
  /// updates, and has no business in the journal.
  scroll_offsets : Map[String, Double]
}

///|
pub fn[Model, Msg] CanvasApp::new(
  model : Model,
  update : (Msg, Model) -> Model,
  view : (Model) -> Array[Node[Msg]],
) -> CanvasApp[Model, Msg] {
  {
    model,
    update,
    view,
    boxes: [],
    frame: { commands: [], input: None, motions: [], },
    model_revision: 0L,
    layout_revision: -1L,
    layout_width: -1.0,
    layout_height: -1.0,
    layout_valid: false,
    base_boxes: [],
    prior_scroll_offsets: {},
    scroll_offsets: {},
  }
}

///|
/// Run the pipeline for the current model at the given width.
pub fn[Model, Msg] CanvasApp::render(
  self : CanvasApp[Model, Msg],
  width : Double,
  measure : (String, Double, Bool, Double) -> (Double, Double),
  height~ : Double = 0.0,
) -> Frame {
  let layout_stale = !self.layout_valid ||
    self.layout_revision != self.model_revision ||
    self.layout_width != width ||
    self.layout_height != height
  if layout_stale {
    let nodes = (self.view)(self.model)
    let base_boxes : Array[Box[Msg]] = []
    let mut y = 0.0
    for node in nodes {
      // roots asking for fill height get the window height
      let wants_fill = {
        let mut found = false
        for p in node.props {
          if p is Height(Fill) {
            found = true
          }
        }
        found
      }
      let b = if wants_fill && height > 0.0 {
        layout(node, 0.0, y, width, measure, height_override=height)
      } else {
        layout(node, 0.0, y, width, measure)
      }
      base_boxes.push(b)
      y = y + b.h
    }
    self.base_boxes = base_boxes
    self.layout_revision = self.model_revision
    self.layout_width = width
    self.layout_height = height
    self.layout_valid = true
  }
  // Scroll offsets are baked into mutable box positions. Clone the retained
  // base tree so changing an offset never corrupts the layout cache itself.
  let boxes : Array[Box[Msg]] = []
  for b in self.base_boxes {
    boxes.push(clone_box(b))
  }
  for b in boxes {
    apply_scroll_offsets(b, self.scroll_offsets)
  }
  self.boxes = boxes
  let base_frame = render_frame(boxes)
  let motions : Array[ScrollMotion] = []
  if !layout_stale {
    for b in boxes {
      collect_scroll_motions(
        b,
        self.scroll_offsets,
        self.prior_scroll_offsets,
        motions,
      )
    }
  }
  self.prior_scroll_offsets = self.scroll_offsets.copy()
  self.frame = {
    commands: base_frame.commands,
    input: base_frame.input,
    motions,
  }
  self.frame
}

///|
fn[Msg] collect_scroll_motions(
  b : Box[Msg],
  offsets : Map[String, Double],
  prior : Map[String, Double],
  out : Array[ScrollMotion],
) -> Unit {
  if b.node.kind is Scroll {
    let current = offsets.get(b.node.key).unwrap_or(0.0)
    let before = prior.get(b.node.key).unwrap_or(0.0)
    if current != before {
      out.push({
        key: b.node.key,
        x: b.x,
        y: b.y,
        w: b.w,
        h: b.h,
        dy: before - current,
      })
    }
  }
  for child in b.children {
    collect_scroll_motions(child, offsets, prior, out)
  }
}

///|
fn[Msg] clone_box(b : Box[Msg]) -> Box[Msg] {
  let children : Array[Box[Msg]] = []
  for child in b.children {
    children.push(clone_box(child))
  }
  {
    node: b.node,
    x: b.x,
    y: b.y,
    w: b.w,
    h: b.h,
    children,
    content_h: b.content_h,
    scrolled_by: b.scrolled_by,
  }
}

///|
/// Translate the children of scroll containers by their current offset.
/// Done once, on the box tree, so painting and hit-testing share the
/// same coordinates — one source of truth, no inverse math anywhere.
fn[Msg] apply_scroll_offsets(
  b : Box[Msg],
  offsets : Map[String, Double],
) -> Unit {
  if b.node.kind is Scroll {
    let offset = offsets.get(b.node.key).unwrap_or(0.0)
    b.scrolled_by = offset
    if offset != 0.0 {
      for child in b.children {
        translate_box(child, -offset)
      }
    }
  }
  for child in b.children {
    apply_scroll_offsets(child, offsets)
  }
}

///|
fn[Msg] translate_box(b : Box[Msg], dy : Double) -> Unit {
  b.y = b.y + dy
  for child in b.children {
    translate_box(child, dy)
  }
}

///|
fn[Msg] hit_in_box(b : Box[Msg], x : Double, y : Double) -> Bool {
  x >= b.x && x <= b.x + b.w && y >= b.y && y <= b.y + b.h
}

///|
/// Deepest-first search for a box that contains the point and carries
/// a click handler. Children paint on top of parents, so they win.
fn[Msg] find_click(b : Box[Msg], x : Double, y : Double) -> Handler[Msg]? {
  return find_click_clipped(b, x, y, clip=None)
}

///|
/// `clip` is the enclosing scroll viewport, if any: content scrolled
/// outside it is not hittable, exactly as it is not visible.
fn[Msg] find_click_clipped(
  b : Box[Msg],
  x : Double,
  y : Double,
  clip~ : (Double, Double, Double, Double)?,
) -> Handler[Msg]? {
  if !hit_in_box(b, x, y) {
    return None
  }
  match clip {
    Some((cx, cy, cw, ch)) =>
      if x < cx || x > cx + cw || y < cy || y > cy + ch {
        return None
      }
    None => ()
  }
  let child_clip = if b.node.kind is Scroll {
    Some((b.x, b.y, b.w, b.h))
  } else {
    clip
  }
  for i = b.children.length() - 1; i >= 0; i = i - 1 {
    match find_click_clipped(b.children[i], x, y, clip=child_clip) {
      Some(h) => return Some(h)
      None => ()
    }
  }
  for pair in b.node.on {
    if pair.0 is Click {
      return Some(pair.1)
    }
  }
  None
}

///|
/// Return the message hit at one point without applying it. Shell app
/// wrappers need this separation so clicks pass through their effect-aware
/// dispatch path instead of mutating the canvas directly.
pub fn[Model, Msg] CanvasApp::tap_hit(
  self : CanvasApp[Model, Msg],
  x : Double,
  y : Double,
) -> Msg? {
  for i = self.boxes.length() - 1; i >= 0; i = i - 1 {
    match find_click(self.boxes[i], x, y) {
      Some(Handler::Simple(msg)) => return Some(msg)
      Some(Handler::Text(f)) => return Some(f(""))
      None => ()
    }
  }
  None
}

///|
/// Hit test and dispatch. Returns true when a handler consumed the tap.
pub fn[Model, Msg] CanvasApp::tap(
  self : CanvasApp[Model, Msg],
  x : Double,
  y : Double,
) -> Bool {
  match self.tap_hit(x, y) {
    Some(msg) => {
      self.dispatch(msg)
      true
    }
    None => false
  }
}

///|
pub fn[Model, Msg] CanvasApp::get_model(self : CanvasApp[Model, Msg]) -> Model {
  self.model
}

///|
/// Direct dispatch for shell-originated events (overlay input text
/// changes, submit, menu commands).
pub fn[Model, Msg] CanvasApp::dispatch(
  self : CanvasApp[Model, Msg],
  msg : Msg,
) -> Unit {
  self.model = (self.update)(msg, self.model)
  self.model_revision = self.model_revision + 1L
}

///|
/// Deepest scroll container under the point, with its depth in clicks.
fn[Msg] find_scroll(b : Box[Msg], x : Double, y : Double) -> Box[Msg]? {
  if !hit_in_box(b, x, y) {
    return None
  }
  for i = b.children.length() - 1; i >= 0; i = i - 1 {
    match find_scroll(b.children[i], x, y) {
      Some(s) => return Some(s)
      None => ()
    }
  }
  if b.node.kind is Scroll {
    return Some(b)
  }
  None
}

///|
/// Mouse wheel / trackpad scroll. Adjusts the offset of the scroll
/// container under the pointer, clamped to its content extent.
/// Returns true when a scroll container consumed the delta.
pub fn[Model, Msg] CanvasApp::wheel(
  self : CanvasApp[Model, Msg],
  x : Double,
  y : Double,
  delta_y : Double,
) -> Bool {
  for i = self.boxes.length() - 1; i >= 0; i = i - 1 {
    match find_scroll(self.boxes[i], x, y) {
      Some(scroll_box) => {
        let key = scroll_box.node.key
        let current = self.scroll_offsets.get(key).unwrap_or(0.0)
        let max_offset = if scroll_box.content_h > scroll_box.h {
          scroll_box.content_h - scroll_box.h
        } else {
          0.0
        }
        let mut next = current + delta_y
        if next < 0.0 {
          next = 0.0
        }
        if next > max_offset {
          next = max_offset
        }
        if next != current {
          self.scroll_offsets[key] = next
        }
        return true
      }
      None => ()
    }
  }
  false
}

///|
/// Current scroll offset of a keyed scroll node — the app needs this
/// for "stick to bottom" logic in chat views.
pub fn[Model, Msg] CanvasApp::scroll_offset(
  self : CanvasApp[Model, Msg],
  key : String,
) -> Double {
  self.scroll_offsets.get(key).unwrap_or(0.0)
}

///|
/// Scroll a keyed container to its bottom — chat auto-stick on new content.
/// Computed from the current box tree, so call after render.
pub fn[Model, Msg] CanvasApp::scroll_to_bottom(
  self : CanvasApp[Model, Msg],
  key : String,
) -> Unit {
  for b in self.boxes {
    match find_scroll_keyed(b, key) {
      Some(scroll_box) => {
        let max_offset = if scroll_box.content_h > scroll_box.h {
          scroll_box.content_h - scroll_box.h
        } else {
          0.0
        }
        self.scroll_offsets[key] = max_offset
        return
      }
      None => ()
    }
  }
}

///|
fn[Msg] find_scroll_keyed(b : Box[Msg], key : String) -> Box[Msg]? {
  if b.node.kind is Scroll && b.node.key == key {
    return Some(b)
  }
  for child in b.children {
    match find_scroll_keyed(child, key) {
      Some(s) => return Some(s)
      None => ()
    }
  }
  None
}

///|
fn[Msg] find_keyed_box(b : Box[Msg], key : String) -> Box[Msg]? {
  if b.node.key == key {
    return Some(b)
  }
  for child in b.children {
    match find_keyed_box(child, key) {
      Some(found) => return Some(found)
      None => ()
    }
  }
  None
}

///|
/// Scroll a keyed container so a keyed descendant becomes visible. Positions
/// in the current box tree already have the old scroll offset baked in, so
/// add it back before computing the descendant's unscrolled content y.
pub fn[Model, Msg] CanvasApp::scroll_to_key(
  self : CanvasApp[Model, Msg],
  scroll_key : String,
  target_key : String,
  padding~ : Double = 8.0,
) -> Bool {
  for b in self.boxes {
    match find_scroll_keyed(b, scroll_key) {
      Some(scroll_box) =>
        match find_keyed_box(scroll_box, target_key) {
          Some(target) => {
            let current = self.scroll_offsets.get(scroll_key).unwrap_or(0.0)
            let content_y = target.y + current
            let max_offset = if scroll_box.content_h > scroll_box.h {
              scroll_box.content_h - scroll_box.h
            } else {
              0.0
            }
            let mut next = content_y - scroll_box.y - padding
            if next < 0.0 {
              next = 0.0
            }
            if next > max_offset {
              next = max_offset
            }
            self.scroll_offsets[scroll_key] = next
            return true
          }
          None => return false
        }
      None => ()
    }
  }
  false
}

///|
/// Programmatic scroll control. Chat views pin to the bottom when new
/// content arrives and the user was already at the bottom.
pub fn[Model, Msg] CanvasApp::set_scroll(
  self : CanvasApp[Model, Msg],
  key : String,
  offset : Double,
) -> Unit {
  self.scroll_offsets[key] = offset
}
