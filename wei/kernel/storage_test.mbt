///|
fn item(id : String, kind : ItemKind, text : String, at : Int64) -> Item {
  Item::new(id~, kind~, text~, created_at_ms=at)
}

///|
test "open creates schema and round-trips items" {
  let s = @kernel.Storage::open(":memory:")
  s.insert(item("a", User, "你好", 1000L))
  s.insert(item("b", Assistant, "你好！有什么可以帮你？", 1001L))
  let items = s.all_items()
  assert_eq(items.length(), 2)
  assert_eq(items[0].text, "你好")
  assert_eq(items[1].kind, Assistant)
  assert_eq(items[0].metadata, "{}")
  s.close()
}

///|
test "stream order is by timestamp then insertion" {
  let s = @kernel.Storage::open(":memory:")
  s.insert(item("c", User, "third", 1002L))
  s.insert(item("a", User, "first", 1000L))
  s.insert(item("b", User, "second", 1001L))
  let items = s.all_items()
  let texts = items.map(fn(i) { i.text })
  assert_eq(texts, ["first", "second", "third"])
  s.close()
}

///|
test "update_text grows an in-flight assistant reply" {
  let s = @kernel.Storage::open(":memory:")
  s.insert(item("u", User, "问题", 1000L))
  s.insert(item("a", Assistant, "", 1001L))
  s.update_text("a", "正在")
  s.update_text("a", "正在回答")
  let items = s.all_items()
  assert_eq(items[1].text, "正在回答")
  // user item untouched
  assert_eq(items[0].text, "问题")
  s.close()
}

///|
test "migration is idempotent across reopen" {
  let path = "/tmp/wei_kernel_test_reopen.sqlite"
  // clean slate: the file persists across test runs
  @fs.remove_file(path) catch {
    _ => ()
  }
  {
    let s = @kernel.Storage::open(path)
    s.insert(item("x", User, "persisted", 1000L))
    s.close()
  }
  // reopen: same migrations must not run twice
  let s2 = @kernel.Storage::open(path)
  let items = s2.all_items()
  assert_eq(items.length(), 1)
  assert_eq(items[0].text, "persisted")
  s2.close()
}
