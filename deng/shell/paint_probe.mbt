///|
/// Paint probe: the platform-independent part of repaint observability.
///
/// The contract this records is deliberately narrower than "pixels were
/// visible":
///   shell event acknowledged → model invalidated → frame pulled →
///   display list produced → backend draw acknowledgement.
/// The first four facts are identical on every backend. The last one is
/// reported by the backend; on AppKit it means `draw(_:)` executed these
/// commands, not yet a compositor-visible pixel proof. Real pixel proof
/// remains platform validation (window capture / ScreenCaptureKit).
///
/// Events are epoch milliseconds plus a monotonic sequence. Sequence is
/// the correctness ordering; milliseconds are the performance timeline.
priv enum PaintEventKind {
  ShellEnter(String)
  ShellExit(String)
  Dirty
  FramePullBegin
  FramePullEnd
  DrawAck
  Mark(String)
}

///|
priv struct PaintEvent {
  seq : Int64
  at_ms : Int64
  kind : PaintEventKind
  frame_seq : Int64
}

///|
priv struct PaintProbe {
  mut next_event_seq : Int64
  mut frame_seq : Int64
  mut invalidation_requests : Int64
  mut dirty_marks : Int64
  mut frame_pulls : Int64
  mut draw_acks : Int64
  mut events : Array[PaintEvent]
}

///|
let paint_probe : PaintProbe = {
  next_event_seq: 0L,
  frame_seq: 0L,
  invalidation_requests: 0L,
  dirty_marks: 0L,
  frame_pulls: 0L,
  draw_acks: 0L,
  events: [],
}

///|
fn paint_now() -> Int64 {
  @async.now()
}

///|
fn record_paint_event(kind : PaintEventKind, frame_seq~ : Int64 = 0L) -> Unit {
  paint_probe.next_event_seq = paint_probe.next_event_seq + 1L
  // Keep a bounded recent history. Dropping half at a time preserves order
  // and avoids making repaint instrumentation a quadratic-memory leak.
  if paint_probe.events.length() >= 512 {
    let kept : Array[PaintEvent] = []
    for i in 256..<paint_probe.events.length() {
      kept.push(paint_probe.events[i])
    }
    paint_probe.events = kept
  }
  paint_probe.events.push({
    seq: paint_probe.next_event_seq,
    at_ms: paint_now(),
    kind,
    frame_seq,
  })
}

///|
fn note_shell_enter(name : String) -> Unit {
  record_paint_event(PaintEventKind::ShellEnter(name))
}

///|
fn note_shell_exit(name : String) -> Unit {
  record_paint_event(PaintEventKind::ShellExit(name))
}

///|
/// Every invalidation request is counted; a Dirty event is recorded only
/// for the false→true transition. Repeated invalidations while already
/// dirty are coalesced by the repaint contract and must not look like
/// multiple required frame pulls.
fn note_invalidate(was_dirty : Bool) -> Unit {
  paint_probe.invalidation_requests = paint_probe.invalidation_requests + 1L
  if !was_dirty {
    paint_probe.dirty_marks = paint_probe.dirty_marks + 1L
    record_paint_event(PaintEventKind::Dirty)
  }
}

///|
/// Allocate the frame sequence at pull begin. The backend paints by this
/// sequence, so a draw acknowledgement can be correlated with exactly one
/// consumed display-list frame rather than with wall-clock approximations.
fn note_frame_pull_begin() -> Int64 {
  paint_probe.frame_pulls = paint_probe.frame_pulls + 1L
  paint_probe.frame_seq = paint_probe.frame_seq + 1L
  let seq = paint_probe.frame_seq
  record_paint_event(PaintEventKind::FramePullBegin, frame_seq=seq)
  seq
}

///|
fn note_frame_pull_end(frame_seq : Int64) -> Unit {
  record_paint_event(PaintEventKind::FramePullEnd, frame_seq~)
}

///|
/// Backends call this after executing the command list for a frame. It is
/// public because platform shells own pixels; the framework owns only the
/// contract and its timestamps. Duplicate acknowledgements are kept: the
/// first one for a frame is the latency boundary, later ones expose extra
/// or partial redraws rather than being silently hidden.
pub fn draw_ack(frame_seq : Int64) -> Unit {
  paint_probe.draw_acks = paint_probe.draw_acks + 1L
  record_paint_event(PaintEventKind::DrawAck, frame_seq~)
}

///|
/// App-owned semantic marker inside the framework-owned timeline. The
/// framework must not know what "user item appended" means; the app can
/// still place that fact at the exact micro-ordering point where its state
/// machine changed. Keep labels stable and low-cardinality.
pub fn paint_mark(label : String) -> Unit {
  record_paint_event(PaintEventKind::Mark(label))
}

///|
fn paint_kind_name(kind : PaintEventKind) -> String {
  match kind {
    ShellEnter(name) => "shell_enter:" + name
    ShellExit(name) => "shell_exit:" + name
    Dirty => "dirty"
    FramePullBegin => "frame_pull_begin"
    FramePullEnd => "frame_pull_end"
    DrawAck => "draw_ack"
    Mark(label) => "mark:" + label
  }
}

///|
fn paint_event_json(event : PaintEvent) -> Json {
  Json::object({
    "seq": event.seq.to_double(),
    "t": event.at_ms.to_double(),
    "kind": paint_kind_name(event.kind),
    "frame": event.frame_seq.to_double(),
  })
}

///|
/// A compact JSON report for tests and for the loopback debug bridge.
/// Counters are process-wide since startup/reset; events are the recent
/// ordered tail. This report itself is observation and does not consume
/// dirty state or frame sequence.
pub fn paint_report() -> String {
  Json::object({
    "counters": Json::object({
      "invalidationRequests": paint_probe.invalidation_requests.to_double(),
      "dirtyMarks": paint_probe.dirty_marks.to_double(),
      "framePulls": paint_probe.frame_pulls.to_double(),
      "frameSeq": paint_probe.frame_seq.to_double(),
      "drawAcks": paint_probe.draw_acks.to_double(),
      "dirty": is_dirty() == 1,
    }),
    "events": Json::array(paint_probe.events.map(paint_event_json)),
  }).stringify()
}

///|
/// Reset observability counters for a measurement run. This deliberately
/// does not mutate application state or the dirty bit: it is a probe reset,
/// not a repaint. Frame sequence restarts only together with the probe;
/// backends treat it as a correlation cookie, not as persistent state.
pub fn reset_paint_probe() -> Unit {
  paint_probe.next_event_seq = 0L
  paint_probe.frame_seq = 0L
  paint_probe.invalidation_requests = 0L
  paint_probe.dirty_marks = 0L
  paint_probe.frame_pulls = 0L
  paint_probe.draw_acks = 0L
  paint_probe.events = []
}
