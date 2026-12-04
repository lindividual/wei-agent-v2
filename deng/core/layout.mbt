///|
/// The layout engine: a small flexbox subset, pure MoonBit.
///
/// Text measurement is injected: the core never touches a font system.
/// Headless tests pass a mock measurer; the macOS shell passes CoreText;
/// the web backend never uses this at all (CSS does the work).
///
/// measure(text, font_size, bold, max_width) -> (width, height)
///

///|
/// A laid-out box: final rect plus a reference back to the source node.
pub(all) struct Box[Msg] {
  node : Node[Msg]
  x : Double
  mut y : Double
  w : Double
  h : Double
  children : Array[Box[Msg]]
  /// total content extent for scroll containers; equals h when not scrolling
  content_h : Double
  /// the scroll offset baked into this box's children, for scrollbar rendering
  mut scrolled_by : Double
}

///|
fn prop_size(props : Array[Prop], which : String) -> Size? {
  for p in props {
    match (which, p) {
      ("width", Width(s)) => return Some(s)
      ("height", Height(s)) => return Some(s)
      _ => ()
    }
  }
  None
}

///|
fn prop_number(props : Array[Prop], which : String, default : Double) -> Double {
  for p in props {
    match (which, p) {
      ("gap", Gap(n)) => return n
      ("padding", Padding(n)) => return n
      ("font-size", FontSize(n)) => return n
      _ => ()
    }
  }
  default
}

///|
fn prop_bool(props : Array[Prop], which : String) -> Bool {
  for p in props {
    if (which, p) is ("bold", Bold(b)) {
      return b
    }
  }
  false
}

///|
/// Intrinsic height of a node laid out at the given width.
fn[Msg] intrinsic_height(
  node : Node[Msg],
  width : Double,
  measure : (String, Double, Bool, Double) -> (Double, Double),
) -> Double {
  let padding = prop_number(node.props, "padding", 0.0)
  let gap = prop_number(node.props, "gap", 0.0)
  match node.kind {
    Text => {
      let size = prop_number(node.props, "font-size", 15.0)
      let bold = prop_bool(node.props, "bold")
      let (_, h) = measure(node.text, size, bold, width - 2.0 * padding)
      h + 2.0 * padding
    }
    Button => {
      let size = prop_number(node.props, "font-size", 15.0)
      let (_, h) = measure(node.text, size, false, 10000.0)
      h + 2.0 * prop_number(node.props, "padding", 8.0)
    }
    TextInput => 36.0
    Column | Scroll => {
      let inner_w = width - 2.0 * padding
      let mut total = 2.0 * padding
      for i, child in node.children {
        if i > 0 {
          total = total + gap
        }
        total = total + intrinsic_height(child, inner_w, measure)
      }
      total
    }
    Overlay => {
      let inner_w = width - 2.0 * padding
      let mut max_h = 0.0
      for child in node.children {
        let h = intrinsic_height(child, inner_w, measure)
        if h > max_h {
          max_h = h
        }
      }
      max_h + 2.0 * padding
    }
    Row => {
      let inner_w = width - 2.0 * padding
      let count = node.children.length()
      if count == 0 {
        return 2.0 * padding
      }
      let share = inner_w / count.to_double()
      let mut max_h = 0.0
      for child in node.children {
        let h = intrinsic_height(child, share, measure)
        if h > max_h {
          max_h = h
        }
      }
      max_h + 2.0 * padding
    }
    Spacer => 0.0
    Image => 40.0
    Custom(_) => 80.0
  }
}

///|
/// Intrinsic width of a node ignoring wrapping (for row distribution).
fn[Msg] intrinsic_width(
  node : Node[Msg],
  measure : (String, Double, Bool, Double) -> (Double, Double),
) -> Double {
  let padding = prop_number(node.props, "padding", 0.0)
  match node.kind {
    Text => {
      let size = prop_number(node.props, "font-size", 15.0)
      let bold = prop_bool(node.props, "bold")
      let (w, _) = measure(node.text, size, bold, 10000.0)
      w + 2.0 * padding
    }
    Button => {
      let size = prop_number(node.props, "font-size", 15.0)
      let (w, _) = measure(node.text, size, false, 10000.0)
      w + 2.0 * prop_number(node.props, "padding", 8.0) + 16.0
    }
    TextInput => 160.0
    Spacer => 0.0
    _ => 100.0
  }
}

///|
fn[Msg] shift_box(b : Box[Msg], dy : Double) -> Unit {
  b.y = b.y + dy
  for child in b.children {
    shift_box(child, dy)
  }
}

///|
/// Lay out a node tree into boxes. Width is the constraint handed down;
/// height is computed from content unless overridden by a container
/// distributing fill space.
pub fn[Msg] layout(
  node : Node[Msg],
  x : Double,
  y : Double,
  width : Double,
  measure : (String, Double, Bool, Double) -> (Double, Double),
  height_override~ : Double = 0.0,
) -> Box[Msg] {
  let padding = prop_number(node.props, "padding", 0.0)
  let gap = prop_number(node.props, "gap", 0.0)
  match node.kind {
    Overlay => {
      let inner_x = x + padding
      let inner_w = width - 2.0 * padding
      // definite height rules mirror columns
      let content_h = intrinsic_height(node, width, measure)
      let node_h = if height_override > 0.0 {
        height_override
      } else {
        match prop_size(node.props, "height") {
          Some(Px(n)) => n
          _ => content_h
        }
      }
      let boxes : Array[Box[Msg]] = []
      for child in node.children {
        // every child gets the full overlay rect; fill-height children
        // stretch to it, auto children keep their intrinsic height
        let child_h = match prop_size(child.props, "height") {
          Some(Fill) => node_h - 2.0 * padding
          Some(Px(n)) => n
          _ => intrinsic_height(child, inner_w, measure)
        }
        boxes.push(
          layout(
            child,
            inner_x,
            y + padding,
            inner_w,
            measure,
            height_override=child_h,
          ),
        )
      }
      {
        node,
        x,
        y,
        w: width,
        h: node_h,
        children: boxes,
        content_h,
        scrolled_by: 0.0,
      }
    }
    Column | Scroll => {
      let inner_x = x + padding
      let inner_w = width - 2.0 * padding
      // pass 1: measure children
      let heights : Array[Double] = []
      let mut fill_count = 0
      let mut auto_total = 0.0
      for child in node.children {
        match prop_size(child.props, "height") {
          Some(Fill) => {
            fill_count = fill_count + 1
            heights.push(-1.0)
          }
          Some(Px(n)) => {
            heights.push(n)
            auto_total = auto_total + n
          }
          _ => {
            let h = intrinsic_height(child, inner_w, measure)
            heights.push(h)
            auto_total = auto_total + h
          }
        }
      }
      let gaps_total = if node.children.length() > 1 {
        gap * (node.children.length() - 1).to_double()
      } else {
        0.0
      }
      let content_h = auto_total + gaps_total + 2.0 * padding
      // definite height: override (from parent fill distribution) wins,
      // then explicit props, then content
      let node_h = if height_override > 0.0 {
        height_override
      } else {
        match prop_size(node.props, "height") {
          Some(Px(n)) => n
          _ => content_h
        }
      }
      // fill children share leftover space inside a definite-height column
      let leftover = node_h - content_h
      let fill_share = if fill_count > 0 && leftover > 0.0 {
        leftover / fill_count.to_double()
      } else {
        0.0
      }
      // pass 2: arrange
      let boxes : Array[Box[Msg]] = []
      let mut cur_y = y + padding
      for i, child in node.children {
        let child_h = heights[i]
        let h = if child_h < 0.0 { fill_share } else { child_h }
        boxes.push(
          layout(child, inner_x, cur_y, inner_w, measure, height_override=h),
        )
        cur_y = cur_y + h + gap
      }
      // bottom anchoring: chat semantics. Only meaningful for scroll
      // containers whose content is shorter than the viewport — shift
      // the whole content down so it hugs the bottom edge.
      if node.kind is Scroll {
        let anchored = {
          let mut found = false
          for p in node.props {
            if p is AnchorBottom(true) {
              found = true
            }
          }
          found
        }
        if anchored && content_h < node_h {
          let shift = node_h - content_h
          for b in boxes {
            shift_box(b, shift)
          }
        }
      }
      {
        node,
        x,
        y,
        w: width,
        h: node_h,
        children: boxes,
        content_h,
        scrolled_by: 0.0,
      }
    }
    Row => {
      let inner_x = x + padding
      let inner_w = width - 2.0 * padding
      let count = node.children.length()
      let gaps_total = if count > 1 {
        gap * (count - 1).to_double()
      } else {
        0.0
      }
      // pass 1: widths
      let widths : Array[Double] = []
      let mut fill_count = 0
      let mut auto_total = 0.0
      for child in node.children {
        match prop_size(child.props, "width") {
          Some(Fill) => {
            fill_count = fill_count + 1
            widths.push(-1.0)
          }
          Some(Px(n)) => {
            widths.push(n)
            auto_total = auto_total + n
          }
          _ => {
            let w = intrinsic_width(child, measure)
            widths.push(w)
            auto_total = auto_total + w
          }
        }
      }
      let fill_share = if fill_count > 0 {
        let remaining = inner_w - auto_total - gaps_total
        let share = remaining / fill_count.to_double()
        if share > 0.0 {
          share
        } else {
          0.0
        }
      } else {
        0.0
      }
      // pass 2: arrange
      let boxes : Array[Box[Msg]] = []
      let mut cur_x = inner_x
      let mut max_h = 0.0
      for i, child in node.children {
        let w = if widths[i] < 0.0 { fill_share } else { widths[i] }
        let b = layout(child, cur_x, y + padding, w, measure)
        if b.h > max_h {
          max_h = b.h
        }
        boxes.push(b)
        cur_x = cur_x + w + gap
      }
      let node_h = if height_override > max_h + 2.0 * padding {
        height_override
      } else {
        max_h + 2.0 * padding
      }
      {
        node,
        x,
        y,
        w: width,
        h: node_h,
        children: boxes,
        content_h: max_h + 2.0 * padding,
        scrolled_by: 0.0,
      }
    }
    Text => {
      let size = prop_number(node.props, "font-size", 15.0)
      let bold = prop_bool(node.props, "bold")
      let (_, h) = measure(node.text, size, bold, width - 2.0 * padding)
      let node_h = h + 2.0 * padding
      {
        node,
        x,
        y,
        w: width,
        h: node_h,
        children: [],
        content_h: node_h,
        scrolled_by: 0.0,
      }
    }
    Button => {
      let h = intrinsic_height(node, width, measure)
      { node, x, y, w: width, h, children: [], content_h: h, scrolled_by: 0.0, }
    }
    TextInput => {
      let h = 36.0
      { node, x, y, w: width, h, children: [], content_h: h, scrolled_by: 0.0, }
    }
    Spacer => {
      let h = if height_override > 0.0 { height_override } else { 0.0 }
      { node, x, y, w: width, h, children: [], content_h: h, scrolled_by: 0.0, }
    }
    Image =>
      {
        node,
        x,
        y,
        w: width,
        h: 40.0,
        children: [],
        content_h: 40.0,
        scrolled_by: 0.0,
      }
    Custom(_) => {
      let h = if height_override > 0.0 { height_override } else { 80.0 }
      { node, x, y, w: width, h, children: [], content_h: h, scrolled_by: 0.0, }
    }
  }
}
