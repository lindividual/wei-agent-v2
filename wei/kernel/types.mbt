///|
/// Domain types for the conversation stream — the single source of truth
/// in v2's architecture: one append-only stream, everything else a projection.
///
/// Kinds are stored as text in SQLite so old data survives enum growth;
/// unknown kinds are preserved rather than rejected (forward compatibility
/// for downgrades).
#derive(Eq, Show, Debug)
pub(all) enum ItemKind {
  User
  Assistant
}

///|
pub fn ItemKind::to_text(self : ItemKind) -> String {
  match self {
    User => "user"
    Assistant => "assistant"
  }
}

///|
pub fn ItemKind::from_text(s : String) -> ItemKind? {
  match s {
    "user" => Some(User)
    "assistant" => Some(Assistant)
    _ => None
  }
}

///|
/// One item in the conversation stream.
/// `metadata` is JSON text — the kernel does not interpret it yet;
/// view context (which view the message was sent from) will live there.
#derive(Eq, Show, Debug)
pub(all) struct Item {
  id : String
  kind : ItemKind
  text : String
  created_at_ms : Int64
  metadata : String
}

///|
pub fn Item::new(
  id~ : String,
  kind~ : ItemKind,
  text~ : String,
  created_at_ms~ : Int64,
) -> Item {
  { id, kind, text, created_at_ms, metadata: "{}", }
}
