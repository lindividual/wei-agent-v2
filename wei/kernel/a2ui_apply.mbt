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
fn set_json_path(data : Json, path : String, value : Json) -> Json? {
  if path == "" || path == "/" {
    return Some(value)
  }
  let segments = path_segments(path)
  if segments.length() == 0 {
    return Some(value)
  }
  let last = segments[segments.length() - 1]
  let mut current = data
  for i in 0..<(segments.length() - 1) {
    let seg = segments[i]
    match current {
      Object(obj) =>
        match obj.get(seg) {
          Some(next) => current = next
          None => return None
        }
      Array(items) =>
        match array_index(seg, items.length()) {
          Some(index) => current = items[index]
          None => return None
        }
      _ => return None
    }
  }
  match current {
    Object(obj) => {
      obj[last] = value
      Some(data)
    }
    Array(items) =>
      match array_index(last, items.length()) {
        Some(index) => {
          items[index] = value
          Some(data)
        }
        None => None
      }
    _ => None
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
