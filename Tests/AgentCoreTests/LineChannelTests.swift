@testable import AgentCore
@testable import AgentHarness
import Darwin
import XCTest

/// 父子进程管道写端的 SIGPIPE 防护。
///
/// helper 死掉（sandbox-exec 应用 profile 失败、系统内存压力、QuickJS 崩溃）之后，父进程
/// 下一次往它的 stdin 写就会收到 SIGPIPE —— 默认处置是**当场结束宿主进程**，而不是抛错。
/// 那直接否定了「最坏情况只是子进程死掉」。MCPClient 的 stdin 早就关掉了 SIGPIPE，
/// helper 的 stdin 曾经没有；这条用例把那一半钉住。
final class LineChannelTests: XCTestCase {
  func testWriteAfterHelperDeathThrowsInsteadOfKillingHost() throws {
    let pipe = Pipe()
    let readFD = pipe.fileHandleForReading.fileDescriptor
    let writeFD = pipe.fileHandleForWriting.fileDescriptor
    let channel = LineChannel(readFD: readFD, writeFD: writeFD)

    // 先确认防护真的安在写端上。旧实现这里是 0；而真去写会直接把测试进程杀掉，
    // 于是失败信息只剩「进程没了」。所以未安上时就不再执行那次写。
    XCTAssertEqual(fcntl(writeFD, F_GETNOSIGPIPE, 0), 1,
                   "LineChannel 必须在该 fd 上关掉 SIGPIPE，否则 helper 一死宿主进程就被信号带走")
    guard fcntl(writeFD, F_GETNOSIGPIPE, 0) == 1 else { return }

    // helper 死了：管道的读端关闭
    pipe.fileHandleForReading.closeFile()
    // 测试进程要像普通 App 一样用默认处置，这条回归才测得出来；结束后恢复。
    let previous = signal(SIGPIPE, SIG_DFL)
    defer { signal(SIGPIPE, previous) }

    XCTAssertThrowsError(try channel.send(.cancel)) { error in
      guard case let RuntimeChannelError.writeFailed(code) = error else {
        return XCTFail("helper 死后继续写必须抛 writeFailed，实际 \(error)")
      }
      XCTAssertEqual(code, EPIPE, "关掉 SIGPIPE 之后，write 只会老老实实返回 EPIPE")
    }
  }
}
