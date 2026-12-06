///|
/// A reified instance: the reconciler's memory of what is currently
/// rendered. Instances carry stable ids across frames; backends key
/// their mirror objects by the same ids. Handler ids are part of the
/// instance lifecycle so updates do not allocate a new identity for
/// every frame and removals cannot leave stale actions behind.
pub(all) struct Instance[Msg] {
  id : Int32
  kind : Kind
  key : String
  on : Array[(Event, Int32)]
  children : Array[Instance[Msg]]
}

///|
/// The reconciler diffs successive UiNode trees and emits ops.
///
/// Matching rules:
/// - non-empty keys are matched by `(key, kind)` within the sibling list;
/// - empty-keyed nodes keep positional matching;
/// - anything else is destroy + create.
///
/// Reordered keyed siblings are reused and emit `Move`. Ops are emitted
/// in an order a mirror backend can apply incrementally: creates are
/// appended, obsolete nodes are removed, then the sibling order is
/// transformed with explicit moves.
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
fn[Msg] has_event(on : Array[(Event, Handler[Msg])], event : Event) -> Bool {
  for pair in on {
    if pair.0 == event {
      return true
    }
  }
  false
}

///|
fn event_id(on : Array[(Event, Int32)], event : Event) -> Int32? {
  for pair in on {
    if pair.0 == event {
      return Some(pair.1)
    }
  }
  None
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
/// Reuse handler ids for events that still exist on the same instance.
/// The closure/message value is refreshed in place; ids disappear only
/// when the event or the instance disappears. This keeps long streaming
/// sessions from leaking one identity per frame.
fn[Msg] Reconciler::refresh_handlers(
  self : Reconciler[Msg],
  old_on : Array[(Event, Int32)],
  node : Node[Msg],
) -> Array[(Event, Int32)] {
  let ids : Array[(Event, Int32)] = []
  for pair in node.on {
    let (event, handler) = pair
    match event_id(old_on, event) {
      Some(id) => {
        self.handlers[id] = handler
        ids.push((event, id))
      }
      None => {
        let id = self.alloc()
        self.handlers[id] = handler
        ids.push((event, id))
      }
    }
  }
  for old_pair in old_on {
    let (event, id) = old_pair
    if !has_event(node.on, event) {
      self.handlers.remove(id)
    }
  }
  ids
}

///|
fn[Msg] Reconciler::unregister_instance(
  self : Reconciler[Msg],
  instance : Instance[Msg],
) -> Unit {
  for pair in instance.on {
    self.handlers.remove(pair.1)
  }
  for child in instance.children {
    self.unregister_instance(child)
  }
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
  { id, kind: node.kind, key: node.key, on, children, }
}

///|
fn[Msg] Reconciler::emit_remove_instance(
  self : Reconciler[Msg],
  instance : Instance[Msg],
  ops : Array[Op],
) -> Unit {
  ops.push(Op::Remove(id=instance.id))
  self.unregister_instance(instance)
}

///|
fn[Msg] same_identity(kind : Kind, key : String, node : Node[Msg]) -> Bool {
  kind == node.kind && key == node.key
}

///|
fn[Msg] find_match(
  old_children : Array[Instance[Msg]],
  used : Map[Int32, Bool],
  node : Node[Msg],
  position : Int32,
) -> Int32? {
  if node.key != "" {
    for i, old in old_children {
      if !used.get_or_default(i, false) &&
        same_identity(old.kind, old.key, node) {
        return Some(i)
      }
    }
    return None
  }
  if position < old_children.length() {
    let old = old_children[position]
    if !used.get_or_default(position, false) &&
      same_identity(old.kind, old.key, node) {
      return Some(position)
    }
  }
  None
}

///|
fn[Msg] index_of_instance(
  instances : Array[Instance[Msg]],
  id : Int32,
) -> Int32? {
  for i, instance in instances {
    if instance.id == id {
      return Some(i)
    }
  }
  None
}

///|
/// Reuse one matching instance and recursively reconcile its children.
fn[Msg] Reconciler::reuse_node(
  self : Reconciler[Msg],
  old : Instance[Msg],
  node : Node[Msg],
  ops : Array[Op],
) -> Instance[Msg] {
  let on = self.refresh_handlers(old.on, node)
  ops.push(Op::Update(id=old.id, props=node.props, text=node.text, on~))
  let children = self.reconcile_children(
    old.children,
    node.children,
    old.id,
    ops,
  )
  { ..old, children, on, }
}

///|
fn[Msg] Reconciler::reconcile_children(
  self : Reconciler[Msg],
  old_children : Array[Instance[Msg]],
  new_children : Array[Node[Msg]],
  parent : Int32,
  ops : Array[Op],
) -> Array[Instance[Msg]] {
  let desired : Array[Instance[Msg]] = []
  let current = old_children.copy()
  let used : Map[Int32, Bool] = Map([])

  // Create or reuse every desired child. New nodes are appended for now;
  // explicit moves below put every reused/new node in final order.
  for position, node in new_children {
    match find_match(old_children, used, node, position) {
      Some(old_index) => {
        used.set(old_index, true)
        desired.push(self.reuse_node(old_children[old_index], node, ops))
      }
      None => {
        let created = self.emit_create(node, parent, current.length(), ops)
        current.push(created)
        desired.push(created)
      }
    }
  }

  // Remove obsolete instances. Removal is recursive in backend semantics;
  // the reconciler still has to unregister every descendant handler itself.
  for old_index = old_children.length() - 1
      old_index >= 0
      old_index = old_index - 1 {
    if !used.get_or_default(old_index, false) {
      let obsolete = old_children[old_index]
      match index_of_instance(current, obsolete.id) {
        Some(current_index) => {
          self.emit_remove_instance(obsolete, ops)
          ignore(current.remove(current_index))
        }
        None => ()
      }
    }
  }

  // Transform the remaining sibling order into the desired order. Moving
  // each position left-to-right is verbose in the worst case but simple,
  // deterministic, and backend-agnostic.
  for index, wanted in desired {
    match index_of_instance(current, wanted.id) {
      Some(current_index) =>
        if current_index != index {
          ops.push(Op::Move(id=wanted.id, parent~, index~))
          let moved = current.remove(current_index)
          current.insert(index, moved)
        }
      None => ()
    }
  }
  desired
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

///|
/// Number of live handler registrations. Exposed for lifecycle tests and
/// diagnostics; backends should not depend on it as a rendering input.
pub fn[Msg] Reconciler::handler_count(self : Reconciler[Msg]) -> Int32 {
  self.handlers.length()
}
