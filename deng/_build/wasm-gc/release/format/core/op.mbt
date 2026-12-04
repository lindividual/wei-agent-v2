///|
/// Mutations emitted by the reconciler. Backends apply these to their
/// mirror tree (DOM nodes or native instances). Handlers cross as ids;
/// the runtime keeps the handler registry, backends never see closures.
pub(all) enum Op {
  Create(
    id~ : Int,
    parent~ : Int,
    index~ : Int,
    kind~ : Kind,
    key~ : String,
    props~ : Array[Prop],
    text~ : String,
    on~ : Array[(Event, Int)]
  )
  Update(
    id~ : Int,
    props~ : Array[Prop],
    text~ : String,
    on~ : Array[(Event, Int)]
  )
  Remove(id~ : Int)
}

///|
pub fn Op::target(self : Op) -> Int {
  match self {
    Create(id~, ..) => id
    Update(id~, ..) => id
    Remove(id~) => id
  }
}
