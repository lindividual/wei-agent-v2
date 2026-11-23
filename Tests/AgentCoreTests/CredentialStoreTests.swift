@testable import AgentCore
@testable import AgentHarness
import XCTest

/// key 的存放与解析：文件权限、优先级、以及「坏文件要响亮失败」。
final class CredentialStoreTests: XCTestCase {
  private func makeRoot(_ name: String) throws -> URL {
    let root = URL(fileURLWithPath: NSTemporaryDirectory())
      .appendingPathComponent("wei-cred-\(name)-\(UUID().uuidString)")
    try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    return root
  }

  private func permissions(of url: URL) throws -> Int {
    let attributes = try FileManager.default.attributesOfItem(atPath: url.path)
    return (attributes[.posixPermissions] as? NSNumber)?.intValue ?? 0
  }

  func testSaveThenLoadRoundTrips() throws {
    let store = CredentialStore(runtimeRoot: try makeRoot("roundtrip"))
    try store.save("sk-test-123")
    XCTAssertEqual(try store.load(), "sk-test-123")
    XCTAssertEqual(try store.resolve(env: [:]), "sk-test-123")
  }

  /// key 文件必须只有本人可读。这层权限是「不进钥匙串」这个选择的代价所在。
  func testSavedFileIsOwnerReadableOnly() throws {
    let store = CredentialStore(runtimeRoot: try makeRoot("perms"))
    try store.save("sk-perm")
    let mode = try permissions(of: store.fileURL) & 0o777
    XCTAssertEqual(mode, 0o600, "实际权限：\(String(mode, radix: 8))")
  }

  /// 别的工具把文件改松了，下次读的时候要收回来。
  func testWidenedPermissionsAreTightenedOnRead() throws {
    let store = CredentialStore(runtimeRoot: try makeRoot("tighten"))
    try store.save("sk-tighten")
    try FileManager.default.setAttributes([.posixPermissions: 0o644], ofItemAtPath: store.fileURL.path)
    XCTAssertEqual(try permissions(of: store.fileURL) & 0o777, 0o644, "前置条件：先改松")

    XCTAssertEqual(try store.load(), "sk-tighten")
    XCTAssertEqual(try permissions(of: store.fileURL) & 0o777, 0o600, "读一次就该收回 0600")
  }

  func testMissingFileResolvesToNil() throws {
    let store = CredentialStore(runtimeRoot: try makeRoot("missing"))
    XCTAssertNil(try store.load(), "文件不存在是「还没配置」，不是错误")
    XCTAssertNil(try store.resolve(env: [:]))
  }

  /// 环境变量优先，方便 CI 与临时覆盖。
  func testEnvironmentWinsOverFile() throws {
    let store = CredentialStore(runtimeRoot: try makeRoot("env"))
    try store.save("sk-from-file")
    XCTAssertEqual(try store.resolve(env: ["WEI_API_KEY": "sk-from-env"]), "sk-from-env")
    XCTAssertEqual(try store.resolve(env: ["DEEPSEEK_API_KEY": "sk-deepseek"]), "sk-deepseek")
    XCTAssertEqual(try store.resolve(env: ["WEI_API_KEY": "   "]), "sk-from-file",
                   "空白的环境变量不算数，应该落回文件")
  }

  /// 文件在但解不开，绝不能静默当成「未配置」——那会让用户以为是自己没填。
  func testMalformedFileIsLoud() throws {
    let store = CredentialStore(runtimeRoot: try makeRoot("malformed"))
    try Data("{ 这不是 JSON".utf8).write(to: store.fileURL)
    XCTAssertThrowsError(try store.load()) { error in
      XCTAssertTrue("\(error)".contains("格式不对"), "实际: \(error)")
    }
    XCTAssertThrowsError(try store.resolve(env: [:]))
  }

  func testEmptyKeyIsRejected() throws {
    let store = CredentialStore(runtimeRoot: try makeRoot("empty"))
    XCTAssertThrowsError(try store.save("   "))
    XCTAssertNil(try store.load(), "被拒绝的保存不该留下空文件")
  }

  func testDeleteRemovesTheFile() throws {
    let store = CredentialStore(runtimeRoot: try makeRoot("delete"))
    try store.save("sk-bye")
    try store.delete()
    XCTAssertFalse(FileManager.default.fileExists(atPath: store.fileURL.path))
    try store.delete()   // 再删一次不该报错
  }
}
