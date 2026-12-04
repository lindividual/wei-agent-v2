///|
/// Server-Sent Events parser, pure and incremental.
/// Feed arbitrary byte chunks in, get events out — the parser owns
/// all buffering state so the network layer stays dumb.
///
/// Follows the WHATWG spec subset that LLM providers actually use:
/// `data:` lines (multi-line joined with \n), `event:`, `id:`,
/// comment lines starting with ':', events dispatched on blank lines.
/// Lines are terminated by \n, \r, or \r\n.
#derive(Eq, Show, Debug)
pub(all) struct SseEvent {
  data : String
  event : String
  id : String
}

///|
pub struct SseParser {
  mut buf : String
  mut data : String
  mut event : String
  mut id : String
  mut has_data : Bool
}

///|
pub fn SseParser::new() -> SseParser {
  { buf: "", data: "", event: "", id: "", has_data: false, }
}

///|
fn SseParser::reset_event(self : SseParser) -> Unit {
  self.data = ""
  self.event = ""
  self.id = ""
  self.has_data = false
}

///|
/// Process one complete line (without terminator). Returns the
/// dispatched event if this line completes one.
fn SseParser::line(self : SseParser, line : String) -> SseEvent? {
  if line == "" {
    // blank line: dispatch if any data was collected
    if self.has_data {
      let ev = { data: self.data, event: self.event, id: self.id, }
      self.reset_event()
      return Some(ev)
    }
    self.reset_event()
    return None
  }
  if line.has_prefix(":") {
    return None // comment / keep-alive
  }
  let (field, value) = match line.find(":") {
    Some(i) => {
      let f = line[:i].to_string()
      let rest = line[i + 1:]
      // strip exactly one leading space per spec
      let v = if rest.has_prefix(" ") {
        rest[1:].to_string()
      } else {
        rest.to_string()
      }
      (f, v)
    }
    None => (line, "")
  }
  match field {
    "data" => {
      self.data = if self.has_data { self.data + "\n" + value } else { value }
      self.has_data = true
    }
    "event" => self.event = value
    "id" => self.id = value
    _ => () // retry and unknown fields: parsed, ignored
  }
  None
}

///|
/// Feed a chunk of text. Returns all events completed by this chunk.
/// Incomplete trailing lines stay buffered for the next feed.
pub fn SseParser::feed(self : SseParser, chunk : String) -> Array[SseEvent] {
  let events : Array[SseEvent] = []
  let text = self.buf + chunk
  let mut start = 0
  let mut i = 0
  while i < text.length() {
    let c = text[i]
    if c == '\n' {
      let line = text[start:i].to_string()
      match self.line(line) {
        Some(ev) => events.push(ev)
        None => ()
      }
      i = i + 1
      start = i
    } else if c == '\r' {
      let line = text[start:i].to_string()
      match self.line(line) {
        Some(ev) => events.push(ev)
        None => ()
      }
      // \r\n counts as one terminator
      if i + 1 < text.length() && text[i + 1] == '\n' {
        i = i + 2
      } else {
        i = i + 1
      }
      start = i
    } else {
      i = i + 1
    }
  }
  self.buf = text[start:].to_string()
  events
}

///|
/// Signal end of stream: flush any terminated-but-undispatched event.
/// An event missing its final blank line is still delivered — providers
/// regularly close the stream right after the last data line.
pub fn SseParser::finish(self : SseParser) -> Array[SseEvent] {
  let events : Array[SseEvent] = []
  if self.buf != "" {
    let pending = self.buf
    self.buf = ""
    match self.line(pending) {
      Some(ev) => events.push(ev)
      None => ()
    }
  }
  if self.has_data {
    events.push({ data: self.data, event: self.event, id: self.id, })
    self.reset_event()
  }
  events
}
