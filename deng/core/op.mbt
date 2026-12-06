///|
/// Mutations emitted by the reconciler. Backends apply these to their
/// mirror tree (DOM nodes or native instances). Handlers cross as ids;
/// the runtime keeps the handler registry, backends never see closures.
pub(all) enum Op {
  Create(
    id~ : Int32,
    parent~ : Int32,
    index~ : Int32,
    kind~ : Kind,
    key~ : String,
    props~ : Array[Prop],
    text~ : String,
    on~ : Array[(Event, Int32)],
  )
  Update(
    id~ : Int32,
    props~ : Array[Prop],
    text~ : String,
    on~ : Array[(Event, Int32)],
  )
  Remove(id~ : Int32)
  /// Move an existing mirror node within/to a parent at an index.
  /// Reconciliation currently uses this for sibling reorder; `parent`
  /// is explicit so backends do not infer ordering semantics.
  Move(id~ : Int32, parent~ : Int32, index~ : Int32)
}

///|
pub fn Op::target(self : Op) -> Int32 {
  match self {
    Create(id~, ..) => id
    Update(id~, ..) => id
    Remove(id~) => id
    Move(id~, ..) => id
  }
}
