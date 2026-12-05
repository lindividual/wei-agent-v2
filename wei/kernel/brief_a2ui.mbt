///|
/// Deterministic brief -> A2UI surface projection. The semantic BriefSurface
/// remains the app-facing fallback; this is the durable surface representation
/// rendered through the validated native subset.
fn brief_entry_data(entry : BriefEntry) -> Json {
  Json::object({
    "id": entry.id,
    "kind": entry.kind,
    "ref_id": entry.ref_id,
    "title": entry.title,
    "body": entry.body,
    "status": entry.status,
    "summary": entry.status + " · " + entry.body,
  })
}

///|
fn binding(path : String) -> Json {
  Json::object({ "@path": path })
}

///|
fn component(id : String, type_ : String, props : Map[String, Json]) -> Json {
  props["id"] = Json::string(id)
  props["component"] = Json::string(type_)
  Json::object(props)
}

///|
fn text_component(id : String, text : Json, variant~ : String = "") -> Json {
  let props : Map[String, Json] = { "text": text }
  if variant != "" {
    props["variant"] = Json::string(variant)
  }
  component(id, "Text", props)
}

///|
fn action_button(
  id : String,
  label : String,
  event_name : String,
  context_key : String,
  ref_id : String,
) -> (Json, Json) {
  let label_id = id + "-label"
  let context : Map[String, Json] = {}
  context[context_key] = Json::string(ref_id)
  let action = Json::object({
    "event": Json::object({
      "name": event_name,
      "context": Json::object(context),
    }),
  })
  let button = component(id, "Button", { "child": label_id, "action": action })
  (button, text_component(label_id, Json::string(label)))
}

///|
fn open_action_for_kind(kind : String) -> String {
  match kind {
    "task" => "open_task"
    "topic" => "open_topic"
    "output" => "open_output"
    _ => ""
  }
}

///|
fn context_key_for_open_action(kind : String) -> String {
  match kind {
    "task" => "task_id"
    "topic" => "topic_id"
    "output" => "output_id"
    _ => ""
  }
}

///|
/// Build a createSurface envelope. Generation is intentionally explicit, not
/// model-authored: this is the deterministic fallback surface that establishes
/// the same contract a future brief agent must satisfy.
pub fn brief_a2ui_create_surface_json(surface : BriefSurface) -> Json {
  let components : Array[Json] = []
  let root_children : Array[Json] = []
  let data_sections : Array[Json] = []
  for section_index, section in surface.sections {
    let entries_json = section.entries.map(brief_entry_data)
    data_sections.push(
      Json::object({
        "id": section.id,
        "title": section.title,
        "entries": Json::array(entries_json),
      }),
    )
    if section.entries.length() == 0 {
      continue
    }
    let section_id = "section-" + section_index.to_string()
    let title_id = section_id + "-title"
    let list_id = section_id + "-list"
    root_children.push(Json::string(section_id))
    components.push(
      component(section_id, "Column", {
        "children": Json::array([Json::string(title_id), Json::string(list_id)]),
        "gap": 6,
      }),
    )
    components.push(
      text_component(
        title_id,
        binding("/sections/" + section_index.to_string() + "/title"),
      ),
    )
    let entry_ids : Array[Json] = []
    for entry_index, entry in section.entries {
      let prefix = section_id + "-entry-" + entry_index.to_string()
      let card_id = prefix + "-card"
      let column_id = prefix + "-column"
      let title_text_id = prefix + "-title"
      let body_text_id = prefix + "-body"
      entry_ids.push(Json::string(card_id))
      let entry_path = "/sections/" +
        section_index.to_string() +
        "/entries/" +
        entry_index.to_string()
      let child_ids : Array[Json] = [
        Json::string(title_text_id),
        Json::string(body_text_id),
      ]
      let open_action = open_action_for_kind(entry.kind)
      let open_key = context_key_for_open_action(entry.kind)
      if open_action != "" {
        let open_button_id = prefix + "-open"
        let (open_button, open_label) = action_button(
          open_button_id,
          "打开",
          open_action,
          open_key,
          entry.ref_id,
        )
        components.push(open_button)
        components.push(open_label)
        child_ids.push(Json::string(open_button_id))
      }
      let actionable = entry.kind == "task" &&
        (section.id == "active" || section.id == "attention")
      if actionable {
        let actions_id = prefix + "-actions"
        child_ids.push(Json::string(actions_id))
        let steer_button_id = prefix + "-steer"
        let cancel_button_id = prefix + "-cancel"
        let (steer_button, steer_label) = action_button(
          steer_button_id,
          "插话",
          "begin_steer",
          "task_id",
          entry.ref_id,
        )
        let (cancel_button, cancel_label) = action_button(
          cancel_button_id,
          "取消",
          "cancel_task",
          "task_id",
          entry.ref_id,
        )
        components.push(
          component(actions_id, "Row", {
            "children": Json::array([
              Json::string(steer_button_id),
              Json::string(cancel_button_id),
            ]),
            "gap": 6,
          }),
        )
        components.push(steer_button)
        components.push(steer_label)
        components.push(cancel_button)
        components.push(cancel_label)
      }
      components.push(component(card_id, "Card", { "child": column_id }))
      components.push(
        component(column_id, "Column", {
          "children": Json::array(child_ids),
          "gap": 4,
        }),
      )
      components.push(
        text_component(title_text_id, binding(entry_path + "/title")),
      )
      components.push(
        text_component(
          body_text_id,
          binding(entry_path + "/summary"),
          variant="caption",
        ),
      )
    }
    components.push(
      component(list_id, "List", {
        "children": Json::array(entry_ids),
        "gap": 6,
      }),
    )
  }
  components.push(
    component("root", "Column", {
      "children": Json::array(root_children),
      "gap": 10,
    }),
  )
  Json::object({
    "version": "1.0",
    "createSurface": Json::object({
      "surfaceId": "brief",
      "catalogId": wei_a2ui_catalog_id,
      "components": Json::array(components),
      "dataModel": Json::object({ "sections": Json::array(data_sections) }),
      "metadata": Json::object({ "kind": "brief", "generator": "deterministic" }),
    }),
  })
}

///|
pub fn brief_a2ui_surface_text(surface : BriefSurface) -> String {
  brief_a2ui_create_surface_json(surface).stringify()
}
