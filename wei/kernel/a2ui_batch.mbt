///|
pub(all) struct A2uiBatch {
  messages : Array[A2uiMessage]
  envelopes : Array[Json]
  errors : Array[String]
}

///|
/// Parse either one envelope object or a JSON array of envelope objects.
/// Any invalid member invalidates the whole batch; callers must not apply
/// prefixes of a partially valid response.
pub fn parse_a2ui_batch(
  json : Json,
  catalog_id~ : String = wei_a2ui_catalog_id,
) -> A2uiBatch {
  let messages : Array[A2uiMessage] = []
  let envelopes : Array[Json] = []
  let errors : Array[String] = []
  let items : Array[Json] = match json {
    Array(values) => values
    Object(_) => [json]
    _ => {
      errors.push("A2UI response must be an object or array")
      []
    }
  }
  if items.length() == 0 {
    errors.push("A2UI batch must not be empty")
  }
  if items.length() > 8 {
    errors.push("A2UI batch has too many operations")
  }
  for index, item in items {
    let parsed = parse_a2ui_message(item, catalog_id~)
    for error in parsed.errors {
      errors.push("op " + index.to_string() + ": " + error)
    }
    match parsed.message {
      Some(message) => {
        messages.push(message)
        envelopes.push(item)
      }
      None => ()
    }
  }
  if errors.length() > 0 {
    { messages: [], envelopes: [], errors, }
  } else {
    { messages, envelopes, errors, }
  }
}

///|
pub fn parse_a2ui_batch_text(
  text : String,
  catalog_id~ : String = wei_a2ui_catalog_id,
) -> A2uiBatch {
  let json = @json.parse(text, max_nesting_depth=10) catch {
    _ => return { messages: [], envelopes: [], errors: ["invalid JSON"], }
  }
  parse_a2ui_batch(json, catalog_id~)
}

///|
/// Apply a validated batch atomically in sequence. Delete makes the surface
/// absent; only a later createSurface may recreate it.
pub fn apply_a2ui_batch(
  surface : A2uiSurface,
  batch : A2uiBatch,
) -> (A2uiSurface?, Array[String]) {
  let errors : Array[String] = []
  let mut current : A2uiSurface? = Some(surface)
  for index, message in batch.messages {
    match current {
      Some(existing) => {
        let (next, step_errors) = apply_a2ui_message(existing, message)
        for error in step_errors {
          errors.push("op " + index.to_string() + ": " + error)
        }
        current = next
      }
      None =>
        match message {
          CreateSurface(next) => current = Some(next)
          _ => errors.push("op " + index.to_string() + ": surface is deleted")
        }
    }
  }
  if errors.length() > 0 {
    (Some(surface), errors)
  } else {
    (current, errors)
  }
}

///|
fn copy_props(props : Map[String, Json]) -> Map[String, Json] {
  let out : Map[String, Json] = {}
  for key in props.keys() {
    match props.get(key) {
      Some(value) => out[key] = value
      None => ()
    }
  }
  out
}

///|
pub fn a2ui_component_json(component : A2uiComponent) -> Json {
  let props = copy_props(component.props)
  props["id"] = Json::string(component.id)
  props["component"] = Json::string(component.type_)
  Json::object(props)
}

///|
/// Serialize the current validated surface as a complete createSurface
/// envelope. This is the durable snapshot form; patches are transport/input,
/// not the stored representation.
pub fn a2ui_surface_create_json(surface : A2uiSurface) -> Json {
  Json::object({
    "version": "1.0",
    "createSurface": Json::object({
      "surfaceId": surface.id,
      "catalogId": surface.catalog_id,
      "components": Json::array(surface.components.map(a2ui_component_json)),
      "dataModel": surface.data_model,
      "metadata": surface.metadata,
    }),
  })
}
