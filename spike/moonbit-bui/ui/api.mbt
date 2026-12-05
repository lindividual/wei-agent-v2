///|
#export_name("initial_state")
pub fn initial_state() -> String {
  initial_state_json()
}

///|
#export_name("reduce")
pub fn reduce(
  state_json : String,
  action : String,
  number_value : Double,
  string_value : String,
) -> String {
  reduce_state_json(state_json, action, number_value, string_value)
}

///|
#export_name("view")
pub fn view(state_json : String) -> String {
  view_json(state_json)
}

///|
#export_name("bui_plan")
pub fn bui_plan(state_json : String) -> String {
  bui_plan_json(app_tree_json(state_json))
}
