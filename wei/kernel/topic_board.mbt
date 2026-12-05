///|
/// Semantic organization layer for the single append-only stream.
///
/// Topics do not own messages. They store validated contiguous ranges that
/// point back into the stream, with one main-topic invariant enforced by
/// rejecting overlapping ranges across all topics.
pub(all) struct TopicBoard {
  storage : Storage
  clock : () -> Int64
}

///|
#derive(Show, Debug)
pub(all) suberror TopicError {
  EmptyTitle
  TopicNotFound(String)
  InvalidRange(String)
  InvalidMerge(String)
}

///|
pub fn TopicBoard::new(storage : Storage, clock~ : () -> Int64) -> TopicBoard {
  { storage, clock, }
}

///|
fn item_position(items : Array[Item], id : String) -> Int32? {
  for i, item in items {
    if item.id == id {
      return Some(i)
    }
  }
  None
}

///|
fn range_positions(
  storage : Storage,
  start_item_id : String,
  end_item_id : String,
) -> (Int32, Int32) raise {
  let items = storage.all_items()
  match
    (item_position(items, start_item_id), item_position(items, end_item_id)) {
    (Some(start), Some(end_)) =>
      if start <= end_ {
        (start, end_)
      } else {
        raise TopicError::InvalidRange("start item is after end item")
      }
    _ => raise TopicError::InvalidRange("range item does not exist")
  }
}

///|
fn ensure_range_free(
  storage : Storage,
  start_item_id : String,
  end_item_id : String,
) -> Unit raise {
  let (start, end_) = range_positions(storage, start_item_id, end_item_id)
  for topic in storage.list_topics() {
    for range in storage.topic_ranges(topic.id) {
      let existing = Some(
        range_positions(storage, range.start_item_id, range.end_item_id),
      ) catch {
        _ => None
      }
      match existing {
        Some((old_start, old_end)) =>
          if start <= old_end && old_start <= end_ {
            raise TopicError::InvalidRange("range overlaps an existing topic")
          }
        None => ()
      }
    }
  }
}

///|
fn recent_range_bounds(
  storage : Storage,
  count : Int32,
) -> (String, String) raise {
  if count <= 0 {
    raise TopicError::InvalidRange("count must be positive")
  }
  let items = storage.all_items()
  if items.length() == 0 {
    raise TopicError::InvalidRange("conversation is empty")
  }
  let n = if count > items.length() { items.length() } else { count }
  let first = items.length() - n
  (items[first].id, items[items.length() - 1].id)
}

///|
fn index_topic(storage : Storage, topic : Topic) -> Unit {
  storage.index_search_document({
    type_: "topic",
    ref_id: topic.id,
    title: topic.title,
    body: topic.summary,
    topic_id: Some(topic.id),
    task_id: None,
    created_at_ms: topic.updated_at_ms,
  }) catch {
    _ => ()
  }
}

///|
pub fn TopicBoard::get(self : TopicBoard, id : String) -> Topic? raise {
  for topic in self.storage.list_topics() {
    if topic.id == id {
      return Some(topic)
    }
  }
  None
}

///|
pub fn TopicBoard::list(self : TopicBoard) -> Array[Topic] raise {
  self.storage.list_topics()
}

///|
/// Create a topic. When `last_n` is positive, the newest contiguous stream
/// suffix is annotated atomically at the semantic level (validated before
/// the topic row is written).
pub fn TopicBoard::create(
  self : TopicBoard,
  title~ : String,
  summary~ : String = "",
  last_n~ : Int32 = 0,
  start_item_id~ : String = "",
  end_item_id~ : String = "",
) -> Topic raise {
  let clean = title.trim(chars=" \t\r\n").to_string()
  if clean == "" {
    raise TopicError::EmptyTitle
  }
  if (start_item_id == "") != (end_item_id == "") {
    raise TopicError::InvalidRange(
      "start_item_id and end_item_id must be provided together",
    )
  }
  let bounds = if start_item_id != "" {
    ensure_range_free(self.storage, start_item_id, end_item_id)
    Some((start_item_id, end_item_id))
  } else if last_n > 0 {
    let pair = recent_range_bounds(self.storage, last_n)
    ensure_range_free(self.storage, pair.0, pair.1)
    Some(pair)
  } else {
    None
  }
  let now = (self.clock)()
  let topic = {
    id: self.storage.gen_id(),
    title: clean,
    summary: summary.trim(chars=" \t\r\n").to_string(),
    status: Active,
    created_at_ms: now,
    updated_at_ms: now,
  }
  self.storage.create_topic(topic)
  match bounds {
    Some((start_item_id, end_item_id)) =>
      self.storage.add_topic_range({
        id: self.storage.gen_id(),
        topic_id: topic.id,
        start_item_id,
        end_item_id,
        position: 0,
      })
    None => ()
  }
  index_topic(self.storage, topic)
  topic
}

///|
/// Annotate an explicit contiguous stream range. Ids refer to existing stream
/// items and must be in stream order; overlap with any existing range is
/// rejected to preserve one-main-topic semantics.
pub fn TopicBoard::add_range(
  self : TopicBoard,
  topic_id : String,
  start_item_id~ : String,
  end_item_id~ : String,
) -> TopicRange raise {
  guard self.get(topic_id) is Some(_) else {
    raise TopicError::TopicNotFound(topic_id)
  }
  ensure_range_free(self.storage, start_item_id, end_item_id)
  let range = {
    id: self.storage.gen_id(),
    topic_id,
    start_item_id,
    end_item_id,
    position: self.storage.topic_ranges(topic_id).length(),
  }
  self.storage.add_topic_range(range)
  range
}

///|
/// Annotate the newest contiguous stream suffix with an existing topic.
/// Overlaps are rejected because v2 gives each message one main topic.
pub fn TopicBoard::add_recent_messages(
  self : TopicBoard,
  topic_id : String,
  count : Int32,
) -> TopicRange raise {
  guard self.get(topic_id) is Some(_) else {
    raise TopicError::TopicNotFound(topic_id)
  }
  let (start_item_id, end_item_id) = recent_range_bounds(self.storage, count)
  self.add_range(topic_id, start_item_id~, end_item_id~)
}

///|
/// Merge `source_id` into `target_id`. The target keeps its title/summary;
/// ranges, tasks and outputs move atomically, and the source topic disappears.
/// Message rows themselves are never touched.
pub fn TopicBoard::merge(
  self : TopicBoard,
  source_id : String,
  target_id : String,
) -> Topic raise {
  if source_id == target_id {
    raise TopicError::InvalidMerge("cannot merge a topic into itself")
  }
  guard self.get(source_id) is Some(_) else {
    raise TopicError::TopicNotFound(source_id)
  }
  guard self.get(target_id) is Some(_) else {
    raise TopicError::TopicNotFound(target_id)
  }
  self.storage.merge_topic(source_id, target_id, (self.clock)())
  guard self.get(target_id) is Some(target) else {
    raise TopicError::TopicNotFound(target_id)
  }
  index_topic(self.storage, target)
  target
}

///|
/// Read the stream items annotated by this topic, in stream order. Ranges
/// are inclusive and contiguous; overlapping construction is rejected, so
/// each item appears at most once here.
pub fn TopicBoard::items(
  self : TopicBoard,
  topic_id : String,
) -> Array[Item] raise {
  guard self.get(topic_id) is Some(_) else {
    raise TopicError::TopicNotFound(topic_id)
  }
  let items = self.storage.all_items()
  let out : Array[Item] = []
  for range in self.storage.topic_ranges(topic_id) {
    match
      (
        item_position(items, range.start_item_id),
        item_position(items, range.end_item_id),
      ) {
      (Some(start), Some(end_)) =>
        if start <= end_ {
          for index, item in items {
            if index >= start && index <= end_ {
              out.push(item)
            }
          }
        }
      _ => ()
    }
  }
  out
}

///|
#derive(Show, Debug)
pub(all) struct TopicCompression {
  item_ids : Array[String]
  lines : Array[String]
}

///|
#derive(Show, Debug)
pub(all) struct TopicScopeProjection {
  current_item_ids : Array[String]
  other_item_ids : Array[String]
  current_title : String
  current_summary : String
  other_lines : Array[String]
}

///|
/// Project topic membership for foreground context assembly. Ranges remain
/// references into the append-only stream; this method only maps item ids to
/// the one main topic allowed by range-overlap validation.
pub fn TopicBoard::scope_projection(
  self : TopicBoard,
  topic_id : String,
  items : Array[Item],
) -> TopicScopeProjection? noraise {
  let topics = self.list() catch { _ => return None }
  let mut found = false
  let current_ids : Array[String] = []
  let other_ids : Array[String] = []
  let other_lines : Array[String] = []
  let mut current_title = ""
  let mut current_summary = ""
  for topic in topics {
    let ranges = self.storage.topic_ranges(topic.id) catch { _ => [] }
    let ids : Array[String] = []
    for range in ranges {
      match
        (
          item_position(items, range.start_item_id),
          item_position(items, range.end_item_id),
        ) {
        (Some(start), Some(end_)) =>
          if start <= end_ {
            for index, item in items {
              if index >= start && index <= end_ {
                ids.push(item.id)
              }
            }
          }
        _ => ()
      }
    }
    if topic.id == topic_id {
      found = true
      current_title = topic.title
      current_summary = topic.summary
      for id in ids {
        current_ids.push(id)
      }
    } else {
      for id in ids {
        other_ids.push(id)
      }
      let summary = topic.summary.trim(chars=" \t\r\n").to_string()
      let summary_text = if summary == "" { "无摘要" } else { summary }
      other_lines.push("- " + topic.title + "：" + summary_text)
    }
  }
  if !found {
    return None
  }
  Some({
    current_item_ids: current_ids,
    other_item_ids: other_ids,
    current_title,
    current_summary,
    other_lines,
  })
}

///|
/// Select older stream items whose exact text may be replaced by durable
/// topic summaries. The stream itself is never rewritten; this is only a
/// prompt projection. Compression activates only under character pressure,
/// keeps a contiguous recent suffix verbatim, and never invents a summary
/// for a topic whose summary is empty.
pub fn TopicBoard::compression_projection(
  self : TopicBoard,
  items : Array[Item],
  keep_recent~ : Int32 = 12,
  min_chars~ : Int32 = 8000,
) -> TopicCompression noraise {
  let empty = { item_ids: [], lines: [], }
  let mut total_chars = 0
  for item in items {
    total_chars = total_chars + item.text.length()
  }
  if total_chars < min_chars || items.length() <= keep_recent {
    return empty
  }
  let topics = self.list() catch { _ => return empty }
  let cutoff = items.length() - keep_recent
  let compressed : Array[String] = []
  let lines : Array[String] = []
  for topic in topics {
    let summary = topic.summary.trim(chars=" \t\r\n").to_string()
    if summary == "" {
      continue
    }
    let ranges = self.storage.topic_ranges(topic.id) catch { _ => [] }
    let mut used = false
    for range in ranges {
      match
        (
          item_position(items, range.start_item_id),
          item_position(items, range.end_item_id),
        ) {
        (Some(start), Some(end_)) =>
          if start <= end_ {
            for index, item in items {
              if index >= start && index <= end_ && index < cutoff {
                if !compressed.iter().any(fn(id) { id == item.id }) {
                  compressed.push(item.id)
                  used = true
                }
              }
            }
          }
        _ => ()
      }
    }
    if used {
      lines.push("- " + topic.title + "：" + summary)
    }
  }
  { item_ids: compressed, lines, }
}

///|
pub fn TopicBoard::rename(
  self : TopicBoard,
  topic_id : String,
  title : String,
) -> Topic raise {
  let clean = title.trim(chars=" \t\r\n").to_string()
  if clean == "" {
    raise TopicError::EmptyTitle
  }
  guard self.get(topic_id) is Some(old) else {
    raise TopicError::TopicNotFound(topic_id)
  }
  let next = { ..old, title: clean, updated_at_ms: (self.clock)(), }
  self.storage.update_topic_text(next)
  index_topic(self.storage, next)
  next
}

///|
/// Replace the topic's refined title/summary atomically at the projection
/// level. Original stream items are never edited; failure before this call
/// leaves the prior summary intact.
pub fn TopicBoard::refine(
  self : TopicBoard,
  topic_id : String,
  title~ : String,
  summary~ : String,
) -> Topic raise {
  let clean_title = title.trim(chars=" \t\r\n").to_string()
  let clean_summary = summary.trim(chars=" \t\r\n").to_string()
  if clean_title == "" {
    raise TopicError::EmptyTitle
  }
  guard self.get(topic_id) is Some(old) else {
    raise TopicError::TopicNotFound(topic_id)
  }
  let next = {
    ..old,
    title: clean_title,
    summary: clean_summary,
    updated_at_ms: (self.clock)(),
  }
  self.storage.update_topic_text(next)
  index_topic(self.storage, next)
  next
}

///|
pub fn TopicBoard::set_status(
  self : TopicBoard,
  topic_id : String,
  status : TopicStatus,
) -> Topic raise {
  guard self.get(topic_id) is Some(old) else {
    raise TopicError::TopicNotFound(topic_id)
  }
  self.storage.update_topic_status(topic_id, status, (self.clock)())
  let next = { ..old, status, updated_at_ms: (self.clock)(), }
  index_topic(self.storage, next)
  next
}
