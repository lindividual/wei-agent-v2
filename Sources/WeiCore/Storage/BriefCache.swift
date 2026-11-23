import CryptoKit
import Foundation

struct BriefCacheEntry: Codable, Sendable {
  var cellID: String
  var codeHash: String
  var fingerprint: String
  var deps: [String]
  var nodeJSON: String
  var dataJSON: String?
  var updatedAt: Date
}

/// cell 的缓存键：代码 hash + 状态/文件的全局指纹。
/// 文件指纹包含 path、size、mtime；内容改了但 path 没变也能发现。
enum BriefFingerprint {
  static func codeHash(_ code: String) -> String {
    sha(Data(code.utf8))
  }

  static func make(snapshot: BriefSnapshot, files: [BriefFile]) -> String {
    let encoder = JSONEncoder()
    encoder.outputFormatting = [.sortedKeys]
    var data = Data()
    if let encoded = try? encoder.encode(snapshot) {
      data.append(encoded)
    }
    let sorted = files.sorted { $0.path < $1.path }
    if let encoded = try? encoder.encode(sorted) {
      data.append(encoded)
    }
    return sha(data)
  }

  private static func sha(_ data: Data) -> String {
    SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
  }
}
