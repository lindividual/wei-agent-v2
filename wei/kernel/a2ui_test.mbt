///|
fn valid_surface_text() -> String {
  "{\"version\":\"1.0\",\"createSurface\":{\"surfaceId\":\"brief\",\"catalogId\":\"https://wei.agent/a2ui/catalogs/native/v1.json\",\"components\":[{\"id\":\"root\",\"component\":\"Column\",\"children\":[\"title\"]},{\"id\":\"title\",\"component\":\"Text\",\"text\":{\"@path\":\"/title\"}}],\"dataModel\":{\"title\":\"你好\"}}}"
}

///|
test "a2ui accepts a valid createSurface envelope" {
  let result = @kernel.parse_a2ui_message_text(valid_surface_text())
  assert_eq(result.errors.length(), 0)
  assert_true(result.message is Some(_))
  match result.message {
    Some(@kernel.A2uiMessage::CreateSurface(surface)) => {
      assert_eq(surface.id, "brief")
      assert_eq(surface.components.length(), 2)
      let title = @kernel.a2ui_path_value(surface.data_model, "/title")
      assert_eq(title, Some(Json::string("你好")))
    }
    _ => fail("expected createSurface")
  }
}

///|
test "a2ui rejects dangerous strings, unknown components, and malformed envelopes" {
  let dangerous = valid_surface_text().replace(
    old="你好",
    new="https://evil.example",
  )
  assert_true(@kernel.parse_a2ui_message_text(dangerous).errors.length() > 0)
  let unknown = valid_surface_text().replace(old="\"Text\"", new="\"Iframe\"")
  assert_true(@kernel.parse_a2ui_message_text(unknown).errors.length() > 0)
  let two_ops = "{\"version\":\"1.0\",\"createSurface\":{},\"deleteSurface\":{\"surfaceId\":\"x\"}}"
  assert_true(@kernel.parse_a2ui_message_text(two_ops).errors.length() > 0)
}

///|
test "a2ui rejects missing root and component cycles" {
  let missing_root = valid_surface_text().replace(
    old="\"id\":\"root\"",
    new="\"id\":\"notroot\"",
  )
  assert_true(@kernel.parse_a2ui_message_text(missing_root).errors.length() > 0)
  let cyclic = "{\"version\":\"1.0\",\"createSurface\":{\"surfaceId\":\"brief\",\"catalogId\":\"https://wei.agent/a2ui/catalogs/native/v1.json\",\"components\":[{\"id\":\"root\",\"component\":\"Column\",\"children\":[\"card\"]},{\"id\":\"card\",\"component\":\"Card\",\"child\":\"root\"}]}}"
  assert_true(@kernel.parse_a2ui_message_text(cyclic).errors.length() > 0)
}

///|
test "a2ui lifecycle envelopes parse and json paths support arrays" {
  let update = "{\"version\":\"1.0\",\"updateDataModel\":{\"surfaceId\":\"brief\",\"path\":\"/items/0/title\",\"value\":\"新值\"}}"
  let parsed = @kernel.parse_a2ui_message_text(update)
  assert_eq(parsed.errors.length(), 0)
  assert_true(parsed.message is Some(@kernel.A2uiMessage::UpdateDataModel(..)))
  let data = @json.parse("{\"items\":[{\"title\":\"旧值\"}]}") catch {
    _ => fail("parse data")
  }
  assert_eq(
    @kernel.a2ui_path_value(data, "/items/0/title"),
    Some(Json::string("旧值")),
  )
  let delete = "{\"version\":\"1.0\",\"deleteSurface\":{\"surfaceId\":\"brief\"}}"
  assert_true(
    @kernel.parse_a2ui_message_text(delete).message
    is Some(@kernel.A2uiMessage::DeleteSurface(..)),
  )
}

///|
test "a2ui rejects unsupported actions and recursive templates" {
  let bad_action = valid_surface_text()
    .replace(
      old="{\"id\":\"title\",\"component\":\"Text\",\"text\":{\"@path\":\"/title\"}}",
      new="{\"id\":\"title\",\"component\":\"Text\",\"text\":{\"@path\":\"/title\"}},{\"id\":\"btn\",\"component\":\"Button\",\"child\":\"title\",\"action\":{\"event\":{\"name\":\"open_url\"}}}",
    )
    .replace(old="[\"title\"]", new="[\"title\",\"btn\"]")
  assert_true(@kernel.parse_a2ui_message_text(bad_action).errors.length() > 0)
  let recursive_template = "{\"version\":\"1.0\",\"createSurface\":{\"surfaceId\":\"brief\",\"catalogId\":\"https://wei.agent/a2ui/catalogs/native/v1.json\",\"components\":[{\"id\":\"root\",\"component\":\"Column\",\"children\":{\"componentId\":\"root\",\"path\":\"/items\"}}],\"dataModel\":{\"items\":[]}}}"
  assert_true(
    @kernel.parse_a2ui_message_text(recursive_template).errors.length() > 0,
  )
}

///|
test "a2ui lifecycle application updates components, data, and deletion" {
  let parsed = @kernel.parse_a2ui_message_text(valid_surface_text())
  guard parsed.message is Some(@kernel.A2uiMessage::CreateSurface(surface)) else {
    fail("surface")
  }
  let update = @kernel.A2uiMessage::UpdateDataModel(
    surface_id="brief",
    path="/title",
    value=Json::string("新标题"),
  )
  let (updated, errors) = @kernel.apply_a2ui_message(surface, update)
  assert_eq(errors, [])
  assert_eq(
    @kernel.a2ui_path_value(updated.unwrap().data_model, "/title"),
    Some(Json::string("新标题")),
  )
  assert_eq(
    @kernel.a2ui_path_value(surface.data_model, "/title"),
    Some(Json::string("你好")),
  )
  let deleted = @kernel.apply_a2ui_message(
    updated.unwrap(),
    @kernel.A2uiMessage::DeleteSurface(surface_id="brief"),
  )
  assert_eq(deleted.1, [])
  assert_true(deleted.0 is None)
}

///|
test "a2ui updateComponents replaces the validated component list" {
  let parsed = @kernel.parse_a2ui_message_text(valid_surface_text())
  guard parsed.message is Some(@kernel.A2uiMessage::CreateSurface(surface)) else {
    fail("surface")
  }
  let patch_text = "{\"version\":\"1.0\",\"updateComponents\":{\"surfaceId\":\"brief\",\"components\":[{\"id\":\"root\",\"component\":\"Column\",\"children\":[]}]}}"
  let patch = @kernel.parse_a2ui_message_text(patch_text)
  assert_eq(patch.errors, [])
  let (next, errors) = @kernel.apply_a2ui_message(
    surface,
    patch.message.unwrap(),
  )
  assert_eq(errors, [])
  assert_eq(next.unwrap().components.length(), 1)
}
