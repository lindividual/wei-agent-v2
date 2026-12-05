///|
/// Application-facing global search projection. Storage owns FTS/LIKE
/// mechanics; this service owns grouping, limits, and indexing helpers so
/// the UI never learns FTS syntax or row shapes.
#derive(Eq, Show, Debug)
pub(all) struct SearchGroup {
  type_ : String
  title : String
  hits : Array[SearchHit]
}

///|
#derive(Eq, Show, Debug)
pub(all) struct SearchResults {
  query : String
  groups : Array[SearchGroup]
  total : Int32
}

///|
pub(all) struct SearchService {
  storage : Storage
}

///|
pub fn SearchService::new(storage : Storage) -> SearchService {
  { storage, }
}

///|
fn group_title(type_ : String) -> String {
  match type_ {
    "message" => "消息"
    "topic" => "话题"
    "task" => "任务"
    "output" => "产出"
    "workspace" => "任务文件"
    _ => type_
  }
}

///|
fn group_order(type_ : String) -> Int32 {
  match type_ {
    "message" => 0
    "topic" => 1
    "task" => 2
    "output" => 3
    "workspace" => 4
    _ => 9
  }
}

///|
/// Index one topic projection. Topic organization is a later slice, but
/// when it creates or updates a topic this is the single indexing path.
pub fn SearchService::index_topic(
  self : SearchService,
  topic : Topic,
) -> Unit raise StorageError {
  self.storage.index_search_document({
    type_: "topic",
    ref_id: topic.id,
    title: topic.title,
    body: topic.summary,
    topic_id: Some(topic.id),
    task_id: None,
    created_at_ms: topic.updated_at_ms,
  })
}

///|
/// Query every projection and return fixed-order, nonempty groups. The
/// storage query is deliberately over-fetched because FTS rank is global;
/// grouping is a presentation concern and must not drop a whole type just
/// because messages dominate the index.
pub fn SearchService::query(
  self : SearchService,
  query : String,
  per_group~ : Int32 = 5,
) -> SearchResults raise StorageError {
  let trimmed = query.trim(chars=" \t\r\n").to_string()
  if trimmed == "" || per_group <= 0 {
    return { query: trimmed, groups: [], total: 0, }
  }
  let hits = self.storage.search(trimmed, per_group * 8)
  let grouped : Array[SearchGroup] = []
  for hit in hits {
    let mut found = false
    for i, group in grouped {
      if group.type_ == hit.type_ {
        if group.hits.length() < per_group {
          grouped[i].hits.push(hit)
        }
        found = true
      }
    }
    if !found {
      grouped.push({
        type_: hit.type_,
        title: group_title(hit.type_),
        hits: [hit],
      })
    }
  }
  grouped.sort_by(fn(a, b) { group_order(a.type_) - group_order(b.type_) })
  let mut total = 0
  for group in grouped {
    total = total + group.hits.length()
  }
  { query: trimmed, groups: grouped, total, }
}
