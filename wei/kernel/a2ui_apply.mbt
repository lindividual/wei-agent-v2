///|
fn path_segments(path : String) -> Array[String] {
  let out : Array[String] = []
  let mut cur = ""
  for c in path {
    if c == '/' {
      if cur != "" {
        out.push(cur)
        cur = ""
      }
    } else {
      cur = cur + c.to_string()
    }
  }
  if cur != "" {
    out.push(cur)
  }
  out
}

///|
fn array_index(text : String, len : Int32) -> Int32? {
  if text == "" {
    return None
  }
  let mut n = 0
  for c in text {
    let d = c.to_int()
    if d < 48 || d > 57 {
      return None
    }
    n = n * 10 + d - 48
  }
  if n >= 0 && n < len {
    Some(n)
  } else {
    None
  }
}

///|
fn copy_object(obj : Map[String, Json]) -> Map[String, Json] {
  let out : Map[String, Json] = {}
  for key in obj.keys() {
    match obj.get(key) {
      Some(value) => out[key] = value
      None => ()
    }
  }
  out
}

///|
fn set_json_path_at(
  current : Json,
  segments : Array[String],
  index : Int32,
  value : Json,
) -> Json? {
  if index == segments.length() {
    return Some(value)
  }
  let segment = segments[index]
  match current {
    Object(obj) =>
      match obj.get(segment) {
        Some(child) =>
          match set_json_path_at(child, segments, index + 1, value) {
            Some(next_child) => {
              let next = copy_object(obj)
              next[segment] = next_child
              Some(Json::object(next))
            }
            None => None
          }
        None => None
      }
    Array(items) =>
      match array_index(segment, items.length()) {
        Some(item_index) =>
          match
            set_json_path_at(items[item_index], segments, index + 1, value) {
            Some(next_child) => {
              let next = items.copy()
              next[item_index] = next_child
              Some(Json::array(next))
            }
            None => None
          }
        None => None
      }
    _ => None
  }
}

///|
/// Return a new JSON tree with one existing path replaced. The input tree is
/// never mutated; failed updates leave every observer of the old tree intact.
fn set_json_path(data : Json, path : String, value : Json) -> Json? {
  if path == "" || path == "/" {
    return Some(value)
  }
  let segments = path_segments(path)
  if segments.length() == 0 {
    Some(value)
  } else {
    set_json_path_at(data, segments, 0, value)
  }
}

///|
/// Apply one already-validated lifecycle message to one surface. Errors are
/// explicit; callers must keep the prior surface when they are present.
pub fn apply_a2ui_message(
  surface : A2uiSurface,
  message : A2uiMessage,
) -> (A2uiSurface?, Array[String]) {
  let errors : Array[String] = []
  match message {
    CreateSurface(next) => (Some(next), errors)
    DeleteSurface(surface_id~) =>
      if surface_id == surface.id {
        (None, errors)
      } else {
        errors.push("surface id mismatch")
        (Some(surface), errors)
      }
    UpdateComponents(surface_id~, components~) =>
      if surface_id != surface.id {
        errors.push("surface id mismatch")
        (Some(surface), errors)
      } else {
        (Some({ ..surface, components, }), errors)
      }
    UpdateDataModel(surface_id~, path~, value~) =>
      if surface_id != surface.id {
        errors.push("surface id mismatch")
        (Some(surface), errors)
      } else {
        match set_json_path(surface.data_model, path, value) {
          Some(data_model) => (Some({ ..surface, data_model, }), errors)
          None => {
            errors.push("path does not exist")
            (Some(surface), errors)
          }
        }
      }
  }
}
