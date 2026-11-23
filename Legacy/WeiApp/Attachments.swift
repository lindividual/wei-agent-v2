import AgentCore
import AgentHarness
import AppKit
import Foundation

/// 输入区里挂着的一张图：**还没发出去**的时候它长这样。
///
/// 它比内核的 `ImagePart` 多两样东西，两样都只在这一侧有意义：一个身份（`id`，
/// 用来把那一个从输入区里拿掉），和一个名字（给读屏用 —— 「图片 2」总比「图片」强）。
/// 真正发出去、进日志、上线的是 `part`：字节加上它们的 MIME 类型，别的一概不带。
struct Attachment: Identifiable, Equatable, Sendable {
  let id = UUID()
  let name: String
  let mimeType: String
  let base64: String

  var part: ImagePart { ImagePart(mimeType: mimeType, base64: base64) }
  var bytes: Int { part.byteCount }
}

/// 把一张图读进来。三个入口 —— 文件、剪贴板、这一刻拍下来的屏幕 —— 但只有一份规则。
///
/// 规则里有一条是**上界**：服务端对一张图有自己的上限（DeepSeek 是 10MB），
/// 超过它不是「可能失败」，是一定被拒。与其让读者等到一次 400，不如在选择的那一刻就说清楚，
/// 因为那时他还知道自己在做什么，也还来得及换一张。
/// 读一张图失败的那一句话。
///
/// 单独一个类型是为了能跨线程带回来：`any Error` 不是 `Sendable`，而这一路上真正要
/// 交给界面的东西，从头到尾就只是这句话。
struct AttachmentLoadFailure: Error, Sendable {
  let message: String
}

enum AttachmentLoader {
  /// 一张图的上界：10 MB。
  ///
  /// 为什么必须有它：图片的字节会进日志，也会进**之后每一次请求的请求体** ——
  /// 没有上限时，一次手滑选中一个 200 MB 的文件，会让这条会话往后每次调用都背着它。
  /// 而 10 MB 是这一档里各家服务端常见的上限，超过它多半不是「可能失败」，是会被拒。
  static let byteLimit = 10 * 1024 * 1024

  enum Trouble: Error, CustomStringConvertible, Sendable {
    case unreadable(String)
    case tooBig(String, Int)
    case notAnImage(String)

    var description: String {
      switch self {
      case let .unreadable(name):
        return "读不到「\(name)」：它可能已经不在了，或者没有读取权限。"
      case let .tooBig(name, bytes):
        return "「\(name)」有 \(Self.size(bytes))，超过一张图的 10 MB 上限。压缩一下再发。"
      case let .notAnImage(name):
        return "「\(name)」不是能发出去的图片格式。转成 PNG、JPEG 或 WebP 再试。"
      }
    }

    static func size(_ bytes: Int) -> String {
      let formatter = ByteCountFormatter()
      formatter.countStyle = .file
      return formatter.string(fromByteCount: Int64(bytes))
    }
  }

  /// 从磁盘上的一张图。
  static func load(file url: URL) throws -> Attachment {
    let name = url.lastPathComponent
    // 先问大小再读：把一个 200MB 的文件整个读进内存只为了说它太大，是白花的钱。
    let size = (try? url.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0
    if size > byteLimit { throw Trouble.tooBig(name, size) }
    guard let data = try? Data(contentsOf: url) else { throw Trouble.unreadable(name) }
    return try load(data: data, named: name)
  }

  /// 这一刻拍下来的那张屏幕。
  static func load(png: Data, named name: String) throws -> Attachment {
    guard let image = NSImage(data: png) else { throw Trouble.notAnImage(name) }
    return try load(image: image, named: name)
  }

  /// 我们自己产出的图（截图、粘贴进来的）：**装进上限这件事由我们负责**。
  ///
  /// 读者没有任何办法「压缩一下」一张刚拍下来的截图，而一块 Retina 屏幕的 PNG 上十几 MB
  /// 是常事。所以这一档由我们做：长边先收到 2048（服务端本来也会把图缩到这个量级再看，
  /// 更大的字节只买来更贵的请求），还超就换 JPEG，再超就再缩一半。
  ///
  /// 读者自己挑的文件**不走这条路**：那是他的东西，我们不改它 —— 超了就说清楚（`Trouble.tooBig`），
  /// 让他在自己的工具里决定怎么压。
  static func load(image: NSImage, named name: String) throws -> Attachment {
    guard let data = image.fitted(byteLimit: byteLimit) else { throw Trouble.unreadable(name) }
    return try load(data: data, named: name)
  }

  static func load(data: Data, named name: String) throws -> Attachment {
    guard data.count <= byteLimit else { throw Trouble.tooBig(name, data.count) }
    // 按字节认，不按扩展名：截图可以没有扩展名，粘来的图没有名字。
    guard let mime = ImagePart.sniff(data) else { throw Trouble.notAnImage(name) }
    return Attachment(name: name, mimeType: mime, base64: data.base64EncodedString())
  }
}

/// 一张图 → 装得进上限的字节。
///
/// 剪贴板来的是 TIFF（截图）或平台自己的某种表示，而线上认的是 PNG/JPEG ——
/// 重新编码是这条路上唯一一个能把「复制一张图」变成「发一张图」的动作。
///
/// **全程走 CoreGraphics，不用 AppKit 的 `lockFocus`**：这一段跑在后台线程上
/// （见 `SessionModel.attach(later:)`），而 `lockFocus` 是主线程的用法。
extension NSImage {
  /// 把这张图压进字节上限里。返回 nil 表示压不进去 —— 那得是一张几乎不压缩的位图。
  ///
  /// 长边第一次取 2048：那是模型真的会看到的量级，再大只是更贵的请求。
  /// 每一步都**看真的字节数**再决定下一步，而不是按像素估 —— 缩过的图有多大，
  /// 取决于画面本身（一块纯色和一张照片不是一个量级）。
  func fitted(byteLimit limit: Int) -> Data? {
    guard let tiff = tiffRepresentation,
          let source = NSBitmapImageRep(data: tiff),
          let pixels = source.cgImage else { return nil }
    var edge = 2048
    for _ in 0..<3 {
      if let png = scaled(pixels, longestEdge: edge, quality: nil), png.count <= limit { return png }
      // UI 截图颜色少，PNG 通常更小；真超了就 JPEG（0.85 足够读清代码）。
      if let jpeg = scaled(pixels, longestEdge: edge, quality: 0.85), jpeg.count <= limit {
        return jpeg
      }
      edge /= 2
    }
    return nil
  }

  /// 缩到长边 `longestEdge`（只缩不放）再编码。`quality` 为 nil 是 PNG，否则是 JPEG。
  private func scaled(_ image: CGImage, longestEdge: Int, quality: Double?) -> Data? {
    let longest = max(image.width, image.height)
    let scale = longest > longestEdge ? Double(longestEdge) / Double(longest) : 1
    let width = max(1, Int((Double(image.width) * scale).rounded()))
    let height = max(1, Int((Double(image.height) * scale).rounded()))
    // 24 位、不要 alpha：发给模型的图不需要透明，而少一个通道就是少一份字节。
    guard let context = CGContext(data: nil, width: width, height: height,
                                  bitsPerComponent: 8, bytesPerRow: 0,
                                  space: CGColorSpaceCreateDeviceRGB(),
                                  bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue)
    else { return nil }
    context.interpolationQuality = .high
    context.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))
    guard let output = context.makeImage() else { return nil }
    let bitmap = NSBitmapImageRep(cgImage: output)
    guard let quality else { return bitmap.representation(using: .png, properties: [:]) }
    return bitmap.representation(using: .jpeg, properties: [.compressionFactor: quality])
  }
}

/// 一张图在解码缓存里的名字：**按字节**，不按它在哪一行。
///
/// 按行 id 命名会把昨天那张截图画进今天的消息：行 id 是**每条会话各自**从 1 数起的，
/// `item-3` 在一条会话里是这张图、在另一条里是另一张，而缓存只认名字。
///
/// 长度加上首尾各一段就足够把两张图分开 —— 完整哈希几兆字节只为给它起个名字，
/// 比这个名字省下的钱贵。
extension ImagePart {
  var pictureKey: String {
    "image:\(base64.count):\(base64.prefix(48)):\(base64.suffix(48))"
  }
}

/// 解码过的图片，按 key 留着。
///
/// 一个缓存而不是每次重解码，理由是**滚动**：一行离开屏幕再回来会被重新构造，
/// 没有这个缓存的话，每经过一次就会把同一张 4K 截图重新解一遍。
///
/// key 由调用方给，而调用方给的是**这张图的字节**（见 `ImagePart.pictureKey`）：
/// 按「哪一行」命名的话，两条会话里同一个行号会把一张图画成另一张。
@MainActor
final class PictureStore {
  static let shared = PictureStore()

  /// 留着的张数。
  ///
  /// **必须有上限**：一张 4K 截图解码出来是几十 MB，而滚过去的每一张都会进来 ——
  /// 一条带很多图的会话能靠这个缓存把内存吃光。16 张远多于任何一屏能同时看见的数量，
  /// 而被挤掉的只是「已经滚过去的那几张」，它们再出现时重解一次就够了。
  private static let capacity = 16

  private var images: [String: NSImage] = [:]
  /// 进来的顺序，用来淘汰最早那张（数组很短，不值得为它写一个链表）。
  private var order: [String] = []
  /// 认不出来的不留在表里，但也不每帧重试一遍 —— 记住「这个 key 不行」比记图片便宜得多。
  private var failed: Set<String> = []

  func image(_ part: ImagePart, key: String) -> NSImage? {
    if let found = images[key] { return found }
    guard !failed.contains(key) else { return nil }
    guard let data = Data(base64Encoded: part.base64), let image = NSImage(data: data) else {
      failed.insert(key)
      return nil
    }
    images[key] = image
    order.append(key)
    while order.count > Self.capacity {
      images.removeValue(forKey: order.removeFirst())
    }
    return image
  }
}
