///|
test "semantic tree serializes as backend-neutral json" {
  let tree = @ui.panel("Render", [
    @ui.number_slider(
      "opacity",
      "Opacity",
      0.0,
      1.0,
      0.01,
      0.65,
      look=@ui.Blender,
    ),
    @ui.button("apply", "Apply"),
  ])
  let json = tree.to_json_string()
  assert_true(json.contains("\"kind\":\"panel\""))
  assert_true(json.contains("\"kind\":\"number-slider\""))
  assert_true(json.contains("\"look\":\"blender\""))
}

///|
test "reducer updates state" {
  let state = @ui.initial_state_json()
  let next = @ui.reduce_state_json(state, "increment", 0.0, "")
  assert_true(next.contains("\"count\":1"))
  let slid = @ui.reduce_state_json(next, "set-opacity", 0.25, "")
  assert_true(slid.contains("\"opacity\":0.25"))
}

///|
test "bui backend plan maps semantic kinds and look flags" {
  let tree = @ui.panel("Render", [
    @ui.number_slider(
      "opacity",
      "Opacity",
      0.0,
      1.0,
      0.01,
      0.65,
      look=@ui.Blender,
    ),
    @ui.button("apply", "Apply"),
  ])
  let plan = @ui.bui_plan_json(tree)
  assert_true(plan.contains("\"type\":\"panel\""))
  assert_true(plan.contains("\"type\":\"slider\""))
  assert_true(plan.contains("\"html\":0"))
  assert_true(plan.contains("\"html\":1"))
}
