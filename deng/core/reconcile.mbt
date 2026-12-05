///|
/// A reified instance: the reconciler's memory of what is currently
/// rendered. Instances carry stable ids across frames; backends key
/// their mirror objects by the same ids.
pub(all) struct Instance[Msg] {
  id : Int32
  kind : Kind
  key : String
  children : Array[Instance[Msg]]
}

///|
/// The reconciler diffs successive UiNode trees and emits ops.
/// M0: positional matching. Reuse requires same kind and same key at
/// the same position; anything else is destroy + create. Correctness
/// never depends on keys — keys only affect reuse quality later.
pub(all) struct Reconciler[Msg] {
  mut next_id : Int32
  handlers : Map[Int32, Handler[Msg]]
  mut instances : Array[Instance[Msg]]
}

///|
pub fn[Msg] Reconciler::new() -> Reconciler[Msg] {
  { next_id: 1, handlers: {}, instances: [], }
}

///|
fn[Msg] Reconciler::alloc(self : Reconciler[Msg]) -> Int32 {
  let id = self.next_id
  self.next_id = id + 1
  id
}

///|
fn[Msg] Reconciler::register_handlers(
  self : Reconciler[Msg],
  node : Node[Msg],
) -> Array[(Event, Int32)] {
  let ids : Array[(Event, Int32)] = []
  for pair in node.on {
    let (event, handler) = pair
    let id = self.alloc()
    self.handlers[id] = handler
    ids.push((event, id))
  }
  ids
}

///|
fn[Msg] Reconciler::emit_create(
  self : Reconciler[Msg],
  node : Node[Msg],
  parent : Int32,
  index : Int32,
  ops : Array[Op],
) -> Instance[Msg] {
  let id = self.alloc()
  let on = self.register_handlers(node)
  ops.push(
    Op::Create(
      id~,
      parent~,
      index~,
      kind=node.kind,
      key=node.key,
      props=node.props,
      text=node.text,
      on~,
    ),
  )
  let children : Array[Instance[Msg]] = []
  for i, child in node.children {
    children.push(self.emit_create(child, id, i, ops))
  }
  { id, kind: node.kind, key: node.key, children, }
}

///|
fn[Msg] emit_remove(instance : Instance[Msg], ops : Array[Op]) -> Unit {
  ops.push(Op::Remove(id=instance.id))
}

///|
fn[Msg] Reconciler::reconcile_node(
  self : Reconciler[Msg],
  old : Instance[Msg]?,
  node : Node[Msg],
  parent : Int32,
  index : Int32,
  ops : Array[Op],
) -> Instance[Msg] {
  match old {
    Some(inst) if inst.kind == node.kind && inst.key == node.key => {
      // reuse: refresh everything (coarse but correct in M0)
      let on = self.register_handlers(node)
      ops.push(Op::Update(id=inst.id, props=node.props, text=node.text, on~))
      let children = self.reconcile_children(
        inst.children,
        node.children,
        inst.id,
        ops,
      )
      { ..inst, children, }
    }
    _ => {
      match old {
        Some(inst) => emit_remove(inst, ops)
        None => ()
      }
      self.emit_create(node, parent, index, ops)
    }
  }
}

///|
fn[Msg] Reconciler::reconcile_children(
  self : Reconciler[Msg],
  old_children : Array[Instance[Msg]],
  new_children : Array[Node[Msg]],
  parent : Int32,
  ops : Array[Op],
) -> Array[Instance[Msg]] {
  let result : Array[Instance[Msg]] = []
  let common = if old_children.length() < new_children.length() {
    old_children.length()
  } else {
    new_children.length()
  }
  for i = 0; i < common; i = i + 1 {
    result.push(
      self.reconcile_node(
        Some(old_children[i]),
        new_children[i],
        parent,
        i,
        ops,
      ),
    )
  }
  // removed tail: emit removals in reverse so backend indices stay valid
  for i = old_children.length() - 1; i >= common; i = i - 1 {
    emit_remove(old_children[i], ops)
  }
  // added tail
  for i = common; i < new_children.length(); i = i + 1 {
    result.push(self.emit_create(new_children[i], parent, i, ops))
  }
  result
}

///|
/// Reconcile a new frame against the retained instances.
/// `parent` is the backend-specific id of the mount point (0 = root).
pub fn[Msg] Reconciler::render(
  self : Reconciler[Msg],
  nodes : Array[Node[Msg]],
  mount : Int32,
  ops : Array[Op],
) -> Unit {
  self.instances = self.reconcile_children(self.instances, nodes, mount, ops)
}

///|
/// Look up a handler by id for the event round trip.
pub fn[Msg] Reconciler::handler(
  self : Reconciler[Msg],
  id : Int32,
) -> Handler[Msg]? {
  self.handlers.get(id)
}
