import AgentCore
import AgentHarness
import XCTest

final class RuntimeTests: XCTestCase {
  private func scratch() -> URL {
    URL(fileURLWithPath: NSTemporaryDirectory())
      .appendingPathComponent("wei-rt-\(UUID().uuidString)")
  }

  // MARK: - 资源上限：这是选 QuickJS 而非 JavaScriptCore 的原因

  func testInfiniteLoopIsInterruptedNotHung() throws {
    let runtime = CodeRuntime(limits: .init(timeoutMillis: 200))
    let started = Date()
    let outcome = runtime.execute("(() => { while (true) {} })()")
    let elapsed = Date().timeIntervalSince(started)

    XCTAssertEqual(outcome.status, RunOutcome.Status.timeout)
    XCTAssertLessThan(elapsed, 2.0, "死循环必须在超时附近被打断，而不是挂住整台机器")
    XCTAssertTrue(outcome.value.contains("200ms"), "错误文案要由宿主给出，模型才知道自己撞了什么限")
  }

  func testMemoryBombIsStoppedByLimit() throws {
    let runtime = CodeRuntime(limits: .init(memoryBytes: 1024 * 1024, timeoutMillis: 10_000))
    let outcome = runtime.execute("(() => { const a = []; while (true) { a.push({ x: 1, y: 'padpadpad' }); } })()")

    XCTAssertEqual(outcome.status, RunOutcome.Status.outOfMemory, "OOM 路径引擎给不出消息，宿主必须自己兜文案")
    XCTAssertTrue(outcome.value.contains("1MB"), "实际文案: \(outcome.value)")
  }

  func testSyntaxGateRejectsBeforeExecutingAnything() throws {
    let runtime = CodeRuntime(capabilities: [.init("edit", ["path", "content"])], handlers: [
      "edit": { _ in XCTFail("语法错误时不得执行任何副作用"); return "" }
    ])
    let outcome = runtime.execute("const x = ;")
    XCTAssertEqual(outcome.status, RunOutcome.Status.syntaxError)
    XCTAssertFalse(outcome.value.isEmpty, "编译错误要原样回灌给模型，它靠这个自己改")
  }

  // MARK: - 能力面：运行时里没有默认能力

  func testNoAmbientCapabilitiesInRuntime() throws {
    let runtime = CodeRuntime()
    let outcome = runtime.execute(
      "(() => [typeof fetch, typeof setTimeout, typeof require, typeof process].join(',') + '|' + (typeof globalThis.console))()")
    XCTAssertEqual(outcome.status, RunOutcome.Status.ok)
    XCTAssertEqual(outcome.value, "undefined,undefined,undefined,undefined|undefined",
                   "code mode 的安全模型前提：运行时默认什么都没有")
  }

  func testSurfaceIsGeneratedFromCapabilityTable() throws {
    let runtime = CodeRuntime(
      capabilities: [.init("edit", ["path", "content"]), .init("read", ["path"]), .init("now", [])],
      handlers: ["edit": { _ in "" }, "read": { _ in "" }, "now": { _ in "" }]
    )
    let surface = runtime.surfaceSource
    XCTAssertTrue(surface.contains("function edit(path, content)"))
    XCTAssertTrue(surface.contains("function read(path)"))
    XCTAssertTrue(surface.contains("function now()"))
    XCTAssertTrue(surface.contains("function print()"), "print 也是注入的能力，不是语言内建的")
  }

  func testUnknownCapabilityIsNotCallable() throws {
    let runtime = CodeRuntime(capabilities: [.init("read", ["path"])], handlers: ["read": { _ in "ok" }])
    let outcome = runtime.execute("(() => typeof edit)()")
    XCTAssertEqual(outcome.value, "undefined", "没注入的能力在运行时里不存在")
  }

  // MARK: - 无状态：同一段脚本跑两遍都要成功

  func testFreshContextPerExecutionAvoidsRedeclaration() throws {
    let runtime = CodeRuntime()
    let script = "(() => { const files = ['a','b']; return files.length; })()"
    XCTAssertEqual(runtime.execute(script).status, RunOutcome.Status.ok)
    XCTAssertEqual(runtime.execute(script).status, RunOutcome.Status.ok, "每步全新 context：const 重复声明不会成为问题")
  }

  // MARK: - 与 Journal 合体：重放零副作用

  func testEffectCallsAreJournaledAndReplayedWithoutReexecution() throws {
    let journal = try Journal(path: scratch().appendingPathComponent("journal.sqlite"))
    let runtime = CodeRuntime(
      capabilities: [.init("edit", ["path", "content"])],
      handlers: ["edit": { args in
        let identity = "\(args[0])|\(args[1])"
        switch journal.claim(kind: "edit", identity: identity, sessionID: "s1") {
        case let .execute(slot):
          let result = "wrote \(args[1].count) bytes to \(args[0])"
          try? journal.settle(slot, outcome: result)
          return result
        case let .replay(outcome): return "replayed: " + outcome
        case .denied: return "denied by policy"
        case let .error(reason): return "journal error: \(reason)"
        case .uncertain: return "unknown outcome after interruption"
        }
      }]
    )

    let script = """
      (() => {
        const files = ['a.mbt', 'b.mbt', 'c.mbt']
        const total = files.map(f => f.length + 8).reduce((x, y) => x + y, 0)
        const a = edit('SUMMARY.md', 'total=' + total)
        const b = edit('MARKER', 'nonzero')
        print(a); print(b)
        return total
      })()
      """

    let first = runtime.execute(script)
    XCTAssertEqual(first.status, .ok)
    XCTAssertEqual(first.value, "39")
    XCTAssertEqual(first.invocations.count, 2)
    XCTAssertEqual(journal.executions, 2, "第一遍两个 effect 都是真执行")

    let second = runtime.execute(script)
    XCTAssertEqual(second.status, .ok)
    XCTAssertEqual(second.value, "39", "重放要给出与首次相同的结果")
    XCTAssertEqual(second.invocations, first.invocations, "身份串在两遍之间必须一致")
    XCTAssertEqual(journal.executions, 2, "第二遍不得新增任何真执行")
    XCTAssertEqual(journal.replayHits, 2)
    XCTAssertTrue(second.log.contains("replayed:"), "实际日志: \(second.log)")
  }

  func testDeniedEffectIsStickyInsideRuntime() throws {
    let journal = try Journal(path: scratch().appendingPathComponent("journal.sqlite"))
    let runtime = CodeRuntime(
      capabilities: [.init("publish", ["target"])],
      handlers: ["publish": { args in
        switch journal.claim(kind: "publish", identity: args[0], sessionID: "s1") {
        case let .execute(slot):
          try? journal.markDenied(slot, reason: "human declined")
          return "denied by human"
        case .denied: return "denied by policy (sticky)"
        default: return "?"
        }
      }]
    )
    let script = "(() => publish('prod'))()"
    XCTAssertTrue(runtime.execute(script).value.contains("denied"))
    XCTAssertTrue(runtime.execute(script).value.contains("sticky"),
                  "人的拒绝在同一个 journal 上必须永久生效")
  }

  // MARK: - 输出与异步

  func testPrintOutputIsCapped() throws {
    let runtime = CodeRuntime(limits: .init(maxOutputBytes: 256))
    let outcome = runtime.execute("(() => { for (let i = 0; i < 500; i++) print('line ' + i); return 'done' })()")
    XCTAssertEqual(outcome.status, RunOutcome.Status.ok)
    XCTAssertLessThanOrEqual(outcome.log.utf8.count, 300, "print 必须有上限，否则省下的 token 会被输出吃掉")
    XCTAssertTrue(outcome.log.contains("truncated") || outcome.log.count < 300)
  }

  func testAwaitChainRunsThroughHostDrivenMicrotaskQueue() throws {
    // 没有宿主事件循环，但宿主会排空微任务队列：await 只能在注入的原语上等待
    let runtime = CodeRuntime(capabilities: [.init("fetchValue", ["key"])], handlers: [
      "fetchValue": { _ in "21" }
    ])
    let outcome = runtime.execute("""
      (async () => {
        const key = 'answer'
        const raw = await Promise.resolve(fetchValue(key))
        print('got ' + Number(raw) * 2)
      })()
      """)
    XCTAssertEqual(outcome.status, RunOutcome.Status.ok)
    XCTAssertTrue(outcome.log.contains("got 42"), "实际日志: \(outcome.log)")
  }
}
