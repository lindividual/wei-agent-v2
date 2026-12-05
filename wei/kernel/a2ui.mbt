///|
/// A2UI v1.0 native-subset protocol boundary.
///
/// The wire direction is the real A2UI shape: versioned single-key envelopes,
/// flat adjacency-list components, `@path` bindings, and lifecycle messages.
/// This first implementation deliberately supports a native subset of the
/// catalog and template semantics. Unsupported shapes are validation errors,
/// never partial execution.
#derive(Show, Debug)
pub(all) struct A2uiComponent {
  id : String
  type_ : String
  props : Map[String, Json]
}

///|
#derive(Show, Debug)
pub(all) struct A2uiSurface {
  id : String
  catalog_id : String
  components : Array[A2uiComponent]
  data_model : Json
  metadata : Json
}

///|
#derive(Show, Debug)
pub(all) enum A2uiMessage {
  CreateSurface(A2uiSurface)
  UpdateComponents(surface_id~ : String, components~ : Array[A2uiComponent])
  UpdateDataModel(surface_id~ : String, path~ : String, value~ : Json)
  DeleteSurface(surface_id~ : String)
}

///|
#derive(Show, Debug)
pub(all) struct A2uiValidation {
  message : A2uiMessage?
  errors : Array[String]
}

///|
pub let wei_a2ui_catalog_id : String = "https://wei.agent/a2ui/catalogs/native/v1.json"

///|
fn component_types() -> Array[String] {
  ["Text", "Row", "Column", "List", "Card", "Divider", "Button"]
}

///|
fn allowed_props(type_ : String) -> Array[String] {
  match type_ {
    "Text" => ["text", "variant"]
    "Row" | "Column" => ["children", "gap", "padding", "justify", "align"]
    "List" => ["children", "gap"]
    "Card" => ["child"]
    "Divider" => ["axis"]
    "Button" => ["child", "action", "variant"]
    _ => []
  }
}

///|
fn valid_id(text : String) -> Bool {
  if text.length() == 0 || text.length() > 80 {
    return false
  }
  for c in text {
    let n = c.to_int()
    let digit = n >= 48 && n <= 57
    let upper = n >= 65 && n <= 90
    let lower = n >= 97 && n <= 122
    if !(digit || upper || lower || c == '_' || c == '-' || c == '.') {
      return false
    }
  }
  true
}

///|
fn forbidden_key(key : String) -> Bool {
  let lower = key.to_lower()
  lower == "__proto__" ||
  lower == "constructor" ||
  lower == "prototype" ||
  lower == "src" ||
  lower == "href" ||
  lower == "url" ||
  lower == "script"
}

///|
fn forbidden_string(text : String) -> Bool {
  let lower = text.to_lower()
  lower.contains("http://") ||
  lower.contains("https://") ||
  lower.contains("javascript:") ||
  lower.contains("data:") ||
  lower.contains("<script")
}

///|
fn validate_json_security(
  json : Json,
  depth : Int32,
  errors : Array[String],
  path : String,
) -> Unit {
  if depth > 8 {
    errors.push(path + ": JSON too deep")
    return
  }
  match json {
    String(text) => {
      if text.length() > 2000 {
        errors.push(path + ": string too long")
      }
      if forbidden_string(text) {
        errors.push(path + ": external or executable string is forbidden")
      }
    }
    Array(items) =>
      for i, item in items {
        validate_json_security(
          item,
          depth + 1,
          errors,
          path + "/" + i.to_string(),
        )
      }
    Object(obj) =>
      for key in obj.keys() {
        if forbidden_key(key) {
          errors.push(path + ": forbidden key " + key)
        } else {
          match obj.get(key) {
            Some(value) =>
              validate_json_security(value, depth + 1, errors, path + "/" + key)
            None => ()
          }
        }
      }
    _ => ()
  }
}

///|
fn object_field(json : Json, key : String) -> Json? {
  if json is Object(obj) {
    obj.get(key)
  } else {
    None
  }
}

///|
fn string_field(json : Json, key : String) -> String {
  match object_field(json, key) {
    Some(String(value)) => value
    _ => ""
  }
}

///|
fn is_path_binding(json : Json) -> Bool {
  if json is Object(obj) {
    match obj.get("@path") {
      Some(String(path)) => path.has_prefix("/") || !path.contains("/")
      _ => false
    }
  } else {
    false
  }
}

///|
fn validate_binding_or_string(
  json : Json?,
  errors : Array[String],
  path : String,
  required~ : Bool,
) -> Unit {
  match json {
    Some(String(_)) => ()
    Some(value) if is_path_binding(value) => ()
    Some(_) => errors.push(path + ": expected string or @path binding")
    None => if required { errors.push(path + ": required") }
  }
}

///|
fn validate_child_spec(
  json : Json?,
  errors : Array[String],
  path : String,
  required~ : Bool,
) -> Unit {
  match json {
    Some(String(id)) =>
      if !valid_id(id) {
        errors.push(path + ": invalid child id")
      }
    Some(Array(items)) =>
      for i, item in items {
        if item is String(id) {
          if !valid_id(id) {
            errors.push(path + "/" + i.to_string() + ": invalid child id")
          }
        } else {
          errors.push(
            path + "/" + i.to_string() + ": child must be a component id",
          )
        }
      }
    Some(Object(obj)) => {
      // scoped template children: {componentId, path}; expansion is renderer-owned.
      let mut valid = true
      match obj.get("componentId") {
        Some(String(id)) => if !valid_id(id) { valid = false }
        _ => valid = false
      }
      match obj.get("path") {
        Some(String(template_path)) =>
          if !(template_path.has_prefix("/") || !template_path.contains("/")) {
            valid = false
          }
        _ => valid = false
      }
      if !valid {
        errors.push(path + ": invalid template child componentId or path")
      }
    }
    Some(_) => errors.push(path + ": invalid child spec")
    None => if required { errors.push(path + ": required") }
  }
}

///|
fn validate_action(json : Json?, errors : Array[String], path : String) -> Unit {
  match json {
    None => ()
    Some(Object(obj)) =>
      match obj.get("event") {
        Some(Object(event)) => {
          let mut supported = false
          match event.get("name") {
            Some(String(name)) =>
              supported = name == "cancel_task" ||
                name == "begin_steer" ||
                name == "open_task" ||
                name == "open_topic" ||
                name == "open_output"
            _ => ()
          }
          if !supported {
            errors.push(path + ": unsupported action")
          }
          match event.get("context") {
            Some(Object(context)) =>
              for key in context.keys() {
                match context.get(key) {
                  Some(String(_))
                  | Some(Number(_, ..))
                  | Some(True)
                  | Some(False) => ()
                  Some(value) if is_path_binding(value) => ()
                  _ =>
                    errors.push(
                      path + ": action context must be scalar or @path",
                    )
                }
              }
            None => ()
            _ => errors.push(path + ": action context must be an object")
          }
        }
        _ => errors.push(path + ": action must contain event")
      }
    Some(_) => errors.push(path + ": action must be an object")
  }
}

///|
fn parse_component(json : Json, errors : Array[String]) -> A2uiComponent? {
  if !(json is Object(_)) {
    errors.push("component must be an object")
    return None
  }
  let id = string_field(json, "id")
  let type_ = string_field(json, "component")
  if !valid_id(id) {
    errors.push("component has invalid id: " + id)
  }
  let mut known_type = false
  for allowed in component_types() {
    if type_ == allowed {
      known_type = true
    }
  }
  if !known_type {
    errors.push("unsupported component type: " + type_)
  }
  let props : Map[String, Json] = {}
  if json is Object(obj) {
    for key in obj.keys() {
      if key != "id" && key != "component" {
        let mut allowed = false
        for prop in allowed_props(type_) {
          if key == prop {
            allowed = true
          }
        }
        if !allowed {
          errors.push(id + ": unsupported prop " + key)
        }
        match obj.get(key) {
          Some(value) => props[key] = value
          None => ()
        }
      }
    }
  }
  validate_json_security(Json::object(props), 0, errors, "component " + id)
  match type_ {
    "Text" =>
      validate_binding_or_string(
        props.get("text"),
        errors,
        id + ".text",
        required=true,
      )
    "Row" | "Column" | "List" =>
      validate_child_spec(
        props.get("children"),
        errors,
        id + ".children",
        required=true,
      )
    "Card" =>
      validate_child_spec(
        props.get("child"),
        errors,
        id + ".child",
        required=true,
      )
    "Button" => {
      validate_child_spec(
        props.get("child"),
        errors,
        id + ".child",
        required=true,
      )
      validate_action(props.get("action"), errors, id + ".action")
    }
    _ => ()
  }
  Some({ id, type_, props, })
}

///|
fn parse_components(
  json : Json?,
  errors : Array[String],
) -> Array[A2uiComponent] {
  let out : Array[A2uiComponent] = []
  match json {
    Some(Array(items)) => {
      if items.length() == 0 {
        errors.push("components must not be empty")
      }
      if items.length() > 120 {
        errors.push("too many components")
      }
      for item in items {
        match parse_component(item, errors) {
          Some(component) => out.push(component)
          None => ()
        }
      }
    }
    _ => errors.push("components must be an array")
  }
  out
}

///|
fn find_component(
  components : Array[A2uiComponent],
  id : String,
) -> A2uiComponent? {
  for component in components {
    if component.id == id {
      return Some(component)
    }
  }
  None
}

///|
fn child_refs(json : Json?) -> Array[String] {
  let out : Array[String] = []
  match json {
    Some(String(id)) => out.push(id)
    Some(Array(items)) =>
      for item in items {
        if item is String(id) {
          out.push(id)
        }
      }
    Some(Object(obj)) =>
      if obj.get("componentId") is Some(String(id)) {
        out.push(id)
      }
    _ => ()
  }
  out
}

///|
fn visit_component(
  components : Array[A2uiComponent],
  id : String,
  visiting : Array[String],
  visited : Array[String],
  errors : Array[String],
) -> Unit {
  for old in visited {
    if old == id {
      return
    }
  }
  for old in visiting {
    if old == id {
      errors.push("component cycle at " + id)
      return
    }
  }
  match find_component(components, id) {
    None => errors.push("missing component " + id)
    Some(component) => {
      visiting.push(id)
      let refs : Array[String] = []
      for r in child_refs(component.props.get("child")) {
        refs.push(r)
      }
      for r in child_refs(component.props.get("children")) {
        refs.push(r)
      }
      for ref_id in refs {
        visit_component(components, ref_id, visiting, visited, errors)
      }
      ignore(visiting.pop())
      visited.push(id)
    }
  }
}

///|
fn validate_topology(
  components : Array[A2uiComponent],
  errors : Array[String],
) -> Unit {
  match find_component(components, "root") {
    None => errors.push("surface needs a root component")
    Some(_) => {
      let visiting : Array[String] = []
      let visited : Array[String] = []
      visit_component(components, "root", visiting, visited, errors)
    }
  }
  let seen : Array[String] = []
  for component in components {
    for old in seen {
      if old == component.id {
        errors.push("duplicate component id " + component.id)
      }
    }
    seen.push(component.id)
  }
}

///|
fn validate_create(
  body : Json,
  catalog_id : String,
  errors : Array[String],
) -> A2uiSurface? {
  let surface_id = string_field(body, "surfaceId")
  let catalog = string_field(body, "catalogId")
  if !valid_id(surface_id) {
    errors.push("invalid surfaceId")
  }
  if catalog != catalog_id {
    errors.push("unexpected catalogId")
  }
  let components = parse_components(object_field(body, "components"), errors)
  validate_topology(components, errors)
  let data_model = match object_field(body, "dataModel") {
    Some(value) => value
    None => Json::object({})
  }
  let metadata = match object_field(body, "metadata") {
    Some(value) => value
    None => Json::object({})
  }
  validate_json_security(data_model, 0, errors, "dataModel")
  validate_json_security(metadata, 0, errors, "metadata")
  Some({
    id: surface_id,
    catalog_id: catalog,
    components,
    data_model,
    metadata,
  })
}

///|
/// Parse and validate one versioned single-key envelope. Any error means the
/// caller must reject the whole message; partial application is forbidden.
pub fn parse_a2ui_message(
  json : Json,
  catalog_id~ : String = wei_a2ui_catalog_id,
) -> A2uiValidation {
  let errors : Array[String] = []
  if string_field(json, "version") != "1.0" {
    errors.push("unsupported or missing version")
  }
  if !(json is Object(_)) {
    errors.push("envelope must be an object")
    return { message: None, errors, }
  }
  let mut key_count = 0
  let create = object_field(json, "createSurface")
  let update_components = object_field(json, "updateComponents")
  let update_data = object_field(json, "updateDataModel")
  let delete_surface = object_field(json, "deleteSurface")
  for key in [create, update_components, update_data, delete_surface] {
    if key is Some(_) {
      key_count = key_count + 1
    }
  }
  if key_count != 1 {
    errors.push("envelope must contain exactly one operation")
    return { message: None, errors, }
  }
  let message : A2uiMessage? = match create {
    Some(body) =>
      match validate_create(body, catalog_id, errors) {
        Some(surface) => Some(CreateSurface(surface))
        None => None
      }
    None =>
      match update_components {
        Some(body) => {
          let surface_id = string_field(body, "surfaceId")
          let components = parse_components(
            object_field(body, "components"),
            errors,
          )
          validate_topology(components, errors)
          if !valid_id(surface_id) {
            errors.push("invalid updateComponents surfaceId")
          }
          Some(UpdateComponents(surface_id~, components~))
        }
        None =>
          match update_data {
            Some(body) => {
              let surface_id = string_field(body, "surfaceId")
              let path = string_field(body, "path")
              if !valid_id(surface_id) {
                errors.push("invalid updateDataModel surfaceId")
              }
              if !path.has_prefix("/") {
                errors.push("updateDataModel path must be absolute")
              }
              let value = match object_field(body, "value") {
                Some(v) => v
                None => Json::null()
              }
              validate_json_security(value, 0, errors, "updateDataModel.value")
              Some(UpdateDataModel(surface_id~, path~, value~))
            }
            None =>
              match delete_surface {
                Some(body) => {
                  let surface_id = string_field(body, "surfaceId")
                  if !valid_id(surface_id) {
                    errors.push("invalid deleteSurface surfaceId")
                  }
                  Some(DeleteSurface(surface_id~))
                }
                None => None
              }
          }
      }
  }
  if errors.length() > 0 {
    { message: None, errors, }
  } else {
    { message, errors, }
  }
}

///|
pub fn parse_a2ui_message_text(
  text : String,
  catalog_id~ : String = wei_a2ui_catalog_id,
) -> A2uiValidation {
  let json = @json.parse(text, max_nesting_depth=10) catch {
    _ => return { message: None, errors: ["invalid JSON"], }
  }
  parse_a2ui_message(json, catalog_id~)
}

///|
/// Resolve a JSON-pointer-ish `/a/0/b` path in the surface data model.
pub fn a2ui_path_value(data : Json, path : String) -> Json? {
  if path == "" || path == "/" {
    return Some(data)
  }
  let mut current = data
  let mut segment = ""
  let mut started = false
  fn finish_segment(cur : Json, seg : String) -> Json? {
    if cur is Object(obj) {
      obj.get(seg)
    } else if cur is Array(items) {
      let mut index = 0
      let mut numeric = seg.length() > 0
      for c in seg {
        let n = c.to_int()
        if n < 48 || n > 57 {
          numeric = false
        } else {
          index = index * 10 + n - 48
        }
      }
      if numeric && index >= 0 && index < items.length() {
        Some(items[index])
      } else {
        None
      }
    } else {
      None
    }
  }
  for c in path {
    if !started {
      if c == '/' {
        started = true
      } else {
        return None
      }
    } else if c == '/' {
      match finish_segment(current, segment) {
        Some(next) => current = next
        None => return None
      }
      segment = ""
    } else {
      segment = segment + c.to_string()
    }
  }
  finish_segment(current, segment)
}

///|
pub fn a2ui_path_binding(json : Json) -> String? {
  if json is Object(obj) {
    match obj.get("@path") {
      Some(String(path)) => Some(path)
      _ => None
    }
  } else {
    None
  }
}
