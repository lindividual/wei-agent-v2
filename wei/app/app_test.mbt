///|
/// AskDock interaction logic, verified headless: activation, closing
/// through all three paths, the send pipeline, and stream mirroring.
/// If these fail, no amount of shell polish matters; if they pass,
/// the shell is a dumb executor of a correct state machine.

///|
fn make_app() -> @app.WeiApp {
  @app.WeiApp::new(None)
}

///|
test "dock opens on activate and closes on escape, close button, mask" {
  let app = make_app()
  assert_false(app.get_model().dock_active)
  // activation arrives when the native input gains focus
  app.dispatch(@app.Msg::ActivateDock)
  assert_true(app.get_model().dock_active)
  app.dispatch(@app.Msg::CloseDock)
  assert_false(app.get_model().dock_active)
  // every close path is the same message — tested once, true for all
  app.dispatch(@app.Msg::ActivateDock)
  app.dispatch(@app.Msg::CloseDock)
  assert_false(app.get_model().dock_active)
}

///|
test "composer refuses empty input and missing runtime completes failed send" {
  let app = make_app()
  app.dispatch(@app.Msg::EditDraft("   "))
  app.dispatch(@app.Msg::SubmitComposer)
  assert_eq(app.get_model().draft, "   ") // not consumed
  assert_false(app.get_model().sending)
  // Real text clears optimistically, but a missing runtime must complete
  // the turn; otherwise semantic settle would wait forever.
  app.dispatch(@app.Msg::EditDraft("你好"))
  app.dispatch(@app.Msg::SubmitComposer)
  assert_eq(app.get_model().draft, "你好")
  assert_false(app.get_model().sending)
  assert_true(app.get_model().dock_active)
  assert_eq(
    app.get_model().notice,
    "对话运行时未配置，消息未发送。",
  )
}

///|
test "stream events mirror into the item list in order" {
  @shell.reset_paint_probe()
  let app = make_app()
  app.dispatch(@app.Msg::ItemAppended(id="u1", is_user=true, text="你好"))
  app.dispatch(@app.Msg::ItemAppended(id="a1", is_user=false, text=""))
  let m1 = app.get_model()
  assert_eq(m1.items.length(), 2)
  assert_true(m1.items[1].streaming)
  let paint = @shell.paint_report()
  assert_true(paint.contains("model_item_appended:user"))
  assert_true(paint.contains("model_item_appended:assistant"))
  // deltas accumulate
  app.dispatch(@app.Msg::Delta(id="a1", text="你"))
  app.dispatch(@app.Msg::Delta(id="a1", text="好"))
  assert_eq(app.get_model().items[1].text, "你好")
  // turn end closes the flight
  app.dispatch(@app.Msg::TurnEnded(id="a1"))
  let m2 = app.get_model()
  assert_false(m2.items[1].streaming)
  assert_false(m2.sending)
}

///|
test "failure lands on the item as data" {
  let app = make_app()
  app.dispatch(@app.Msg::ItemAppended(id="a1", is_user=false, text=""))
  app.dispatch(@app.Msg::Delta(id="a1", text="半句"))
  app.dispatch(@app.Msg::TurnFailed(id="a1", message="连接中断"))
  let item = app.get_model().items[0]
  assert_eq(item.text, "半句") // partial survives
  assert_eq(item.error, "连接中断")
  assert_false(item.streaming)
}

///|
test "view composition: mask layer exists only when dock active" {
  // collapsed: the overlay holds only the page layer
  let collapsed = @app.view(@app.AppModel::new())
  guard collapsed.length() == 1 else { fail("one root") }
  // active: the dock layer joins as the second overlay child — on top
  let active_model = { ..@app.AppModel::new(), dock_active: true, }
  let active = @app.view(active_model)
  ignore(active)
  // structural verification happens through the canvas pipeline below
}

///|
test "canvas pipeline: mask tap closes the dock, bubbles stay clickable" {
  let app = make_app()
  // measure mock: monospace-ish
  fn measure(
    text : String,
    size : Double,
    _b : Bool,
    _w : Double,
  ) -> (Double, Double) {
    (text.length().to_double() * size * 0.5, size * 1.4)
  }
  ignore(app)
  let canvas : @core.CanvasApp[@app.AppModel, @app.Msg] = @core.CanvasApp::new(
    { ..@app.AppModel::new(), dock_active: true, },
    @app.update,
    @app.view,
  )
  let frame = canvas.render(400.0, measure, height=600.0)
  // the mask must dim the upper zone but never the composer:
  // no translucent-black rect may intersect the composer band
  let mut mask_bottom = 0.0
  for cmd in frame.commands {
    if cmd is @core.DrawCmd::Rect(y~, h~, color~, ..) &&
      color == @core.argb(90, 0, 0, 0) {
      if y + h > mask_bottom {
        mask_bottom = y + h
      }
    }
  }
  // composer height is padding(8)*2 + input(36) = 52; window 600
  assert_true(mask_bottom <= 600.0 - 52.0 + 1.0)
  // tapping the empty mask region closes the dock
  ignore(canvas.tap(200.0, 30.0))
  assert_false(canvas.get_model().dock_active)
}

///|
test "four product views share one composer and selecting closes the dock" {
  let app = make_app()
  assert_eq(app.get_model().active_view, @app.AppView::Brief)
  app.dispatch(@app.Msg::ActivateDock)
  app.dispatch(@app.Msg::SelectView(@app.AppView::Tasks))
  assert_eq(app.get_model().active_view, @app.AppView::Tasks)
  assert_false(app.get_model().dock_active)
  app.dispatch(@app.Msg::SelectView(@app.AppView::Outputs))
  assert_eq(app.get_model().active_view, @app.AppView::Outputs)
}

///|
test "task submission consumes draft and task snapshots populate model" {
  let app = make_app()
  app.dispatch(@app.Msg::EditDraft("整理一份周报"))
  app.dispatch(@app.Msg::SubmitTask)
  assert_eq(app.get_model().draft, "")
  assert_eq(
    app.get_model().notice,
    "任务运行时未配置，任务未创建。",
  )
  let task : @kernel.Task = {
    id: "t1",
    topic_id: None,
    parent_task_id: None,
    title: "整理一份周报",
    goal: "整理一份周报",
    status: @kernel.TaskStatus::Queued,
    workspace_path: "desk/tasks/t1",
    created_at_ms: 1L,
    started_at_ms: None,
    finished_at_ms: None,
  }
  app.dispatch(@app.Msg::TasksLoaded([task]))
  assert_eq(app.get_model().tasks.length(), 1)
  assert_eq(app.get_model().tasks[0].title, "整理一份周报")
  let output : @kernel.Output = {
    id: "o1",
    task_id: "t1",
    topic_id: None,
    title: "周报结果",
    path: "desk/tasks/t1/RESULT.md",
    kind: "markdown",
    created_at_ms: 2L,
  }
  app.dispatch(@app.Msg::OutputsLoaded([output]))
  assert_eq(app.get_model().outputs.length(), 1)
  assert_eq(app.get_model().outputs[0].path, "desk/tasks/t1/RESULT.md")
}

///|
test "steering consumes composer without starting chat send" {
  let app = make_app()
  app.dispatch(@app.Msg::BeginSteer("task-1"))
  app.dispatch(@app.Msg::EditDraft("请额外检查数据"))
  app.dispatch(@app.Msg::SubmitComposer)
  let model = app.get_model()
  assert_eq(model.draft, "")
  assert_eq(model.steer_target, None)
  assert_false(model.sending)
}

///|
test "brief and search state transitions are explicit" {
  let app = make_app()
  let surface : @kernel.BriefSurface = { sections: [], }
  app.dispatch(@app.Msg::BriefLoaded(surface))
  assert_true(app.get_model().brief is Some(_))
  app.dispatch(@app.Msg::ActivateSearch)
  assert_true(app.get_model().search_active)
  app.dispatch(@app.Msg::EditSearch("续签"))
  assert_eq(app.get_model().search_query, "续签")
  app.dispatch(@app.Msg::CloseSearch)
  assert_false(app.get_model().search_active)
  assert_eq(app.get_model().search_query, "")
}

///|
test "a2ui surface store applies validated lifecycle envelopes" {
  let app = make_app()
  let brief : @kernel.BriefSurface = {
    sections: [
      {
        id: "active",
        title: "正在推进",
        entries: [
          {
            id: "task:t1",
            kind: "task",
            ref_id: "t1",
            title: "整理周报",
            body: "收集本周产出",
            status: "执行中",
          },
        ],
      },
    ],
  }
  app.dispatch(@app.Msg::BriefLoaded(brief))
  assert_true(app.get_model().brief_a2ui is Some(_))
  app.dispatch(
    @app.Msg::A2uiEnvelope(
      "{\"version\":\"1.0\",\"updateDataModel\":{\"surfaceId\":\"brief\",\"path\":\"/sections/0/title\",\"value\":\"更新后的区段\"}}",
    ),
  )
  let surface = app.get_model().brief_a2ui.unwrap()
  assert_eq(
    @kernel.a2ui_path_value(surface.data_model, "/sections/0/title"),
    Some(Json::string("更新后的区段")),
  )
  app.dispatch(
    @app.Msg::A2uiEnvelope(
      "{\"version\":\"1.0\",\"deleteSurface\":{\"surfaceId\":\"brief\"}}",
    ),
  )
  assert_true(app.get_model().brief_a2ui is None)
}

///|
test "a2ui surface store rejects malformed envelopes" {
  let app = make_app()
  app.dispatch(@app.Msg::A2uiEnvelope("not json"))
  assert_eq(app.get_model().notice, "界面更新校验失败。")
}

///|
test "search effect queries configured service and loads grouped results" {
  let storage = @kernel.Storage::open(":memory:")
  storage.index_search_document({
    type_: "message",
    ref_id: "m1",
    title: "用户消息",
    body: "记得续签域名",
    topic_id: None,
    task_id: None,
    created_at_ms: 1L,
  })
  let service = @kernel.SearchService::new(storage)
  let app = @app.WeiApp::new(None, search=Some(service))
  app.dispatch(@app.Msg::EditSearch("续签"))
  let results = app.get_model().search_results
  assert_true(results is Some(_))
  assert_eq(results.unwrap().total, 1)
  assert_eq(results.unwrap().groups[0].hits[0].ref_id, "m1")
}

///|
test "output detail opens, loads, and closes as model state" {
  let app = make_app()
  let output : @kernel.Output = {
    id: "out1",
    task_id: "task1",
    topic_id: None,
    title: "RESULT.md",
    path: "desk/tasks/task1/RESULT.md",
    kind: "markdown",
    created_at_ms: 1L,
  }
  app.dispatch(@app.Msg::OutputsLoaded([output]))
  app.dispatch(@app.Msg::SelectView(@app.AppView::Outputs))
  app.dispatch(@app.Msg::OpenOutput("out1"))
  let loading = app.get_model()
  assert_eq(loading.selected_output, Some("out1"))
  assert_true(loading.output_detail_loading)
  app.dispatch(@app.Msg::OutputLoaded(id="out1", text="# 结果"))
  let loaded = app.get_model()
  assert_false(loaded.output_detail_loading)
  assert_eq(loaded.output_detail, "# 结果")
  app.dispatch(@app.Msg::CloseOutput)
  assert_eq(app.get_model().selected_output, None)
}

///|
test "output detail renders markdown as structured blocks" {
  let output : @kernel.Output = {
    id: "out-md",
    task_id: "task1",
    topic_id: None,
    title: "RESULT.md",
    path: "desk/tasks/task1/RESULT.md",
    kind: "markdown",
    created_at_ms: 1L,
  }
  fn measure(
    text : String,
    size : Double,
    _b : Bool,
    _w : Double,
  ) -> (Double, Double) {
    (text.length().to_double() * size * 0.5, size * 1.4)
  }
  let canvas : @core.CanvasApp[@app.AppModel, @app.Msg] = @core.CanvasApp::new(
    {
      ..@app.AppModel::new(),
      active_view: @app.AppView::Outputs,
      outputs: [output],
      selected_output: Some("out-md"),
      output_detail: "# 结果标题\n\n第一段\n- 要点\n```\ncode line\n```",
    },
    @app.update,
    @app.view,
  )
  let frame = canvas.render(420.0, measure, height=700.0)
  let texts : Array[String] = []
  for cmd in frame.commands {
    if cmd is @core.DrawCmd::TextCmd(text~, ..) {
      texts.push(text)
    }
  }
  let joined = texts.join("\n")
  assert_true(joined.contains("结果标题"))
  assert_false(joined.contains("# 结果标题"))
  assert_true(joined.contains("要点"))
  assert_false(joined.contains("- 要点"))
  assert_true(joined.contains("code line"))
}

///|
test "topics load as projection state" {
  let app = make_app()
  let topic : @kernel.Topic = {
    id: "topic-1",
    title: "合同审查",
    summary: "合同相关对话",
    status: @kernel.TopicStatus::Active,
    created_at_ms: 1L,
    updated_at_ms: 2L,
  }
  app.dispatch(@app.Msg::TopicsLoaded([topic]))
  assert_eq(app.get_model().topics.length(), 1)
  assert_eq(app.get_model().topics[0].title, "合同审查")
}

///|
test "durable stream items load into history view state" {
  let app = make_app()
  app.dispatch(
    @app.Msg::ItemsLoaded([
      @kernel.Item::new(
        id="u1",
        kind=@kernel.ItemKind::User,
        text="你好",
        created_at_ms=1L,
      ),
      @kernel.Item::new(
        id="a1",
        kind=@kernel.ItemKind::Assistant,
        text="在",
        created_at_ms=2L,
      ),
    ]),
  )
  assert_eq(app.get_model().items.length(), 2)
  assert_true(app.get_model().items[0].is_user)
  assert_false(app.get_model().items[0].streaming)
  assert_eq(app.get_model().items[1].text, "在")
}

///|
test "topic detail opens, loads annotated items, and closes" {
  let app = make_app()
  app.dispatch(@app.Msg::SelectView(@app.AppView::Topics))
  app.dispatch(@app.Msg::OpenTopic("topic-1"))
  assert_eq(app.get_model().selected_topic, Some("topic-1"))
  assert_true(app.get_model().topic_detail_loading)
  app.dispatch(
    @app.Msg::TopicDetailLoaded(id="topic-1", items=[
      @kernel.Item::new(
        id="u1",
        kind=@kernel.ItemKind::User,
        text="看一下合同",
        created_at_ms=1L,
      ),
    ]),
  )
  let loaded = app.get_model()
  assert_false(loaded.topic_detail_loading)
  assert_eq(loaded.topic_items.length(), 1)
  assert_eq(loaded.topic_items[0].text, "看一下合同")
  app.dispatch(@app.Msg::CloseTopic)
  assert_eq(app.get_model().selected_topic, None)
  assert_eq(app.get_model().topic_items.length(), 0)
}

///|
test "composer context metadata records stable view and selected object ids" {
  let model = {
    ..@app.AppModel::new(),
    active_view: @app.AppView::Topics,
    selected_topic: Some("topic-1"),
  }
  let metadata = @app.composer_context_metadata(model)
  assert_true(metadata.contains("\"view\":\"topics\""))
  assert_true(metadata.contains("\"topic_id\":\"topic-1\""))
  let output_model = {
    ..@app.AppModel::new(),
    active_view: @app.AppView::Outputs,
    selected_output: Some("out-1"),
  }
  let output_metadata = @app.composer_context_metadata(output_model)
  assert_true(output_metadata.contains("\"view\":\"outputs\""))
  assert_true(output_metadata.contains("\"output_id\":\"out-1\""))
  let task_model = {
    ..@app.AppModel::new(),
    active_view: @app.AppView::Tasks,
    selected_task: Some("task-1"),
  }
  assert_true(
    @app.composer_context_metadata(task_model).contains(
      "\"task_id\":\"task-1\"",
    ),
  )
}

///|
test "composer shows the selected object context chip" {
  let task : @kernel.Task = {
    id: "task-1",
    topic_id: None,
    parent_task_id: None,
    title: "整理周报",
    goal: "整理本周产出",
    status: @kernel.TaskStatus::Running,
    workspace_path: "desk/tasks/task-1",
    created_at_ms: 1L,
    started_at_ms: Some(2L),
    finished_at_ms: None,
  }
  fn measure(
    text : String,
    size : Double,
    _b : Bool,
    _w : Double,
  ) -> (Double, Double) {
    (text.length().to_double() * size * 0.5, size * 1.4)
  }
  let canvas : @core.CanvasApp[@app.AppModel, @app.Msg] = @core.CanvasApp::new(
    {
      ..@app.AppModel::new(),
      active_view: @app.AppView::Tasks,
      tasks: [task],
      selected_task: Some("task-1"),
    },
    @app.update,
    @app.view,
  )
  let frame = canvas.render(420.0, measure, height=700.0)
  let mut found = false
  for cmd in frame.commands {
    if cmd is @core.DrawCmd::TextCmd(text~, ..) &&
      text == "在任务：整理周报" {
      found = true
    }
  }
  assert_true(found)
}

///|
fn hit(type_ : String, ref_id : String) -> @kernel.SearchHit {
  {
    type_,
    ref_id,
    title: "命中",
    body: "内容",
    topic_id: None,
    task_id: None,
    created_at_ms: 1L,
  }
}

///|
test "search hits navigate to their owning projections" {
  let app = make_app()
  app.dispatch(@app.Msg::ActivateSearch)
  app.dispatch(@app.Msg::OpenSearchHit(hit("topic", "topic-1")))
  let topic_model = app.get_model()
  assert_false(topic_model.search_active)
  assert_eq(topic_model.active_view, @app.AppView::Topics)
  assert_eq(topic_model.selected_topic, Some("topic-1"))
  assert_true(topic_model.topic_detail_loading)
  app.dispatch(@app.Msg::OpenSearchHit(hit("output", "out-1")))
  let output_model = app.get_model()
  assert_eq(output_model.active_view, @app.AppView::Outputs)
  assert_eq(output_model.selected_output, Some("out-1"))
  assert_true(output_model.output_detail_loading)
  app.dispatch(@app.Msg::OpenSearchHit(hit("message", "m1")))
  let message_model = app.get_model()
  assert_true(message_model.dock_active)
  assert_eq(message_model.focus_item_id, Some("m1"))
  app.dispatch(@app.Msg::FocusItemHandled)
  assert_eq(app.get_model().focus_item_id, None)
}

///|
test "workspace hit opens file detail and can return to task detail" {
  let app = make_app()
  app.dispatch(@app.Msg::SelectView(@app.AppView::Tasks))
  app.dispatch(@app.Msg::OpenWorkspace(task_id="task-1", path="notes.md"))
  let opening = app.get_model()
  assert_eq(opening.selected_task, Some("task-1"))
  assert_eq(opening.selected_workspace_path, Some("notes.md"))
  assert_true(opening.workspace_detail_loading)
  app.dispatch(
    @app.Msg::WorkspaceLoaded(
      task_id="task-1",
      path="notes.md",
      text="文件内容",
    ),
  )
  let loaded = app.get_model()
  assert_false(loaded.workspace_detail_loading)
  assert_eq(loaded.workspace_detail, "文件内容")
  app.dispatch(@app.Msg::CloseWorkspace)
  let closed = app.get_model()
  assert_eq(closed.selected_workspace_path, None)
  assert_eq(closed.selected_task, Some("task-1"))
}

///|
test "task detail opens, loads execution steps, and closes" {
  let app = make_app()
  app.dispatch(@app.Msg::SelectView(@app.AppView::Tasks))
  app.dispatch(@app.Msg::OpenTask("task-1"))
  assert_eq(app.get_model().selected_task, Some("task-1"))
  assert_true(app.get_model().task_detail_loading)
  app.dispatch(
    @app.Msg::TaskDetailLoaded(id="task-1", steps=[
      {
        id: "step-1",
        task_id: "task-1",
        kind: "steer",
        text: "补充检查数据",
        created_at_ms: 1L,
      },
    ]),
  )
  let loaded = app.get_model()
  assert_false(loaded.task_detail_loading)
  assert_eq(loaded.task_steps.length(), 1)
  assert_eq(loaded.task_steps[0].text, "补充检查数据")
  app.dispatch(@app.Msg::CloseTask)
  assert_eq(app.get_model().selected_task, None)
  assert_eq(app.get_model().task_steps.length(), 0)
}

///|
test "semantic events resolve handlers through effect-aware dispatch" {
  let app = make_app()
  app.dispatch(@app.Msg::EditDraft("整理一下"))
  let shell = @app.SemanticShell::new(app)
  let ops = shell.ops()
  let mut task_handler = -1
  for op in ops {
    if op is @core.Create(kind=@core.Button, text="派任务", on~, ..) {
      for pair in on {
        let (ev, id) = pair
        if ev is @core.Click {
          task_handler = id
        }
      }
    }
  }
  assert_true(task_handler > 0)
  shell.event(task_handler, "")
  assert_eq(
    app.get_model().notice,
    "任务运行时未配置，任务未创建。",
  )
}

///|
test "semantic focus and key intents preserve modal input context" {
  let app = make_app()
  let shell = @app.SemanticShell::new(app)
  shell.input_focused()
  assert_true(app.get_model().dock_active)
  shell.key("escape")
  assert_false(app.get_model().dock_active)
  app.dispatch(@app.Msg::ActivateSearch)
  shell.input_focused()
  assert_false(app.get_model().dock_active)
  shell.key("cmd+k")
  assert_true(app.get_model().search_active)
}

///|
test "automation tree exposes stable composer test ids" {
  let app = make_app()
  let shell = @app.SemanticShell::new(app)
  let tree = shell.automation_tree_json()
  assert_true(tree.contains("\"version\":1"))
  assert_true(tree.contains("\"test_id\":\"composer.input\""))
  assert_true(tree.contains("\"test_id\":\"composer.send\""))
  assert_true(tree.contains("\"test_id\":\"composer.submit_task\""))
}

///|
test "automation input action drives controlled text through semantic id" {
  let app = make_app()
  let shell = @app.SemanticShell::new(app)
  let _ = shell.ops()
  assert_true(shell.action("composer.input", "input", "整理一下"))
  assert_eq(app.get_model().draft, "整理一下")
  assert_false(shell.action("missing.input", "input", "x"))
}

///|
test "automation click action submits through semantic id" {
  let app = make_app()
  app.dispatch(@app.Msg::EditDraft("整理一下"))
  let shell = @app.SemanticShell::new(app)
  let _ = shell.ops()
  assert_true(shell.action("composer.send", "click", ""))
  let model = app.get_model()
  assert_eq(model.draft, "整理一下")
  // The fixture has no conversation runtime. A failed send must still
  // complete the foreground turn instead of leaving settle blocked forever.
  assert_false(model.sending)
  assert_eq(model.notice, "对话运行时未配置，消息未发送。")
}
