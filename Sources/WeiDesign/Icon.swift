#if os(macOS)
import AppKit
#endif
import CoreGraphics
import Foundation

extension Wei {
  /// App 图标。**同一张图，两个出口**：运行时 Dock 用 `image(size:)`，打包时 .icns 用
  /// `pngData(pixels:)`；两者都从下面这一份绘制代码出，所以它们画不出两张图。
  ///
  /// 为什么不用 SwiftUI 的 `ImageRenderer`：make-app.sh 在命令行里跑，没有 runloop，
  /// 而 ImageRenderer 需要一个活的 SwiftUI 环境。CoreGraphics 在打包脚本里就能画。
  ///
  /// **图标是一张图，不跟外观走。** Dock 不会因为切了深浅色就换一张，所以这里只有固定的两个品牌
  /// 取值，四套外观的写法在这里没有意义 —— 和 `Wei.Appearance.fixed` 给标志的那条理由是同一条。
  public enum Icon {
    /// iconset 里 macOS 认的十个文件名。**这不是调用者的参数**：少了 @2x 那一半，生成的 .icns
    /// 就没有 Retina 表示，图标在每台现代屏幕上都是糊的 —— 而这种缺陷没人会盯着 16 像素看出来。
    public static let iconset: [(name: String, pixels: Int)] = [
      ("icon_16x16.png", 16),
      ("icon_16x16@2x.png", 32),
      ("icon_32x32.png", 32),
      ("icon_32x32@2x.png", 64),
      ("icon_128x128.png", 128),
      ("icon_128x128@2x.png", 256),
      ("icon_256x256.png", 256),
      ("icon_256x256@2x.png", 512),
      ("icon_512x512.png", 512),
      ("icon_512x512@2x.png", 1024),
    ]

    // ── 构图比例 ──
    // 三个数都是画布或底板的分数，不随像素档变：16 和 1024 是同一个构图，只是分辨率不同。

    /// 底板相对画布的留白。macOS 图标不是铺满画布的方块，四周要留出平台惯有的边距。
    private static let insetFraction: CGFloat = 0.09
    /// 底板圆角相对底板宽度，取 macOS 自己那档比例。
    private static let cornerFraction: CGFloat = 0.225
    /// 标志宽度相对底板宽度。78% 让笔画离圆角还有一段距离，不会顶到边上。
    private static let markFraction: CGFloat = 0.78

    /// 指定像素尺寸的一张图标位图。两个出口都经过它。
    public static func cgImage(pixels: Int) -> CGImage? {
      guard pixels > 0 else { return nil }
      let size = CGFloat(pixels)
      // 预乘 alpha，且背景透明：底板之外是空的，图标才不是一张白底方片。
      guard
        let context = CGContext(
          data: nil,
          width: pixels,
          height: pixels,
          bitsPerComponent: 8,
          bytesPerRow: 0,
          space: CGColorSpaceCreateDeviceRGB(),
          bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        )
      else { return nil }

      // 标志的命令是 SVG 的：y 向下。CoreGraphics 的 y 向上，所以先把整个上下文翻过来，
      // 路径数据就一个数都不用改 —— 否则容器顶边的下凹会跑到下边、笔画的尾巴会向上翘。
      context.translateBy(x: 0, y: size)
      context.scaleBy(x: 1, y: -1)
      context.setShouldAntialias(true)

      // 底板：macOS 的圆角方形，mint 当底、pine 当笔画。
      //
      // 这个方向是**算**出来的，不是挑出来的：pine 画在 mint 上 3.78:1，过 WCAG 对图形元素
      // 的 3:1（图标不是文字，按图形算）。反过来的 mint 笔画配 pine 底在同一对色上比值一样，
      // 但标志自己的容器就是 mint —— 底板用 mint，容器与底板合成同一块地，两条 pine 笔画浮在
      // 品牌自己的那块绿上。换成 pine 底，容器与笔画都得重新配色，画出来的就不再是设计稿里那个
      // 标志了（笔画和容器会互相吃掉）。
      let inset = size * insetFraction
      let tile = CGRect(x: inset, y: inset, width: size - inset * 2, height: size - inset * 2)
      let radius = tile.width * cornerFraction
      context.addPath(CGPath(roundedRect: tile, cornerWidth: radius, cornerHeight: radius, transform: nil))
      context.setFillColor(Brand.mint.cgColor)
      context.fillPath()

      // 标志：按自己的宽高比居中放进底板。高度从 Mark.box 推出来，不是这里再写一个数 ——
      // 「标志有多高」只有一处事实。
      let markWidth = tile.width * markFraction
      let markHeight = markWidth * Mark.box.height / Mark.box.width
      let box = CGRect(x: tile.midX - markWidth / 2, y: tile.midY - markHeight / 2,
                       width: markWidth, height: markHeight)

      // 容器先、笔画后：容器是 mint，落到底板上等于没画（两者同色），
      // 真正要看的是两条 pine 笔画，它们走 MarkShape.cgPath —— 与窗口里的 MarkView 同一条路径。
      context.addPath(MarkShape.cgPath(.container, in: box))
      context.setFillColor(Brand.mint.cgColor)
      context.fillPath()
      context.addPath(MarkShape.cgPath(.strokes, in: box))
      context.setFillColor(Brand.pine.cgColor)
      context.fillPath()

      return context.makeImage()
    }

    #if os(macOS)
    /// 运行时 Dock 用的图。逻辑尺寸是 size 点，位图是 size 像素 —— Dock 要的就是这个尺寸。
    public static func image(size: CGFloat) -> NSImage {
      let side = max(1, size.rounded())
      guard let cg = cgImage(pixels: Int(side)) else {
        return NSImage(size: NSSize(width: side, height: side))
      }
      let image = NSImage(cgImage: cg, size: NSSize(width: side, height: side))
      image.isTemplate = false
      return image
    }

    /// 打包用的 PNG。写成 Data 而不是文件：目录放哪、叫什么名字，是命令行工具的事。
    public static func pngData(pixels: Int) -> Data? {
      guard let image = cgImage(pixels: pixels) else { return nil }
      return NSBitmapImageRep(cgImage: image).representation(using: .png, properties: [:])
    }
    #endif
  }
}

private extension Wei.RGB {
  /// 品牌色在 CoreGraphics 里的样子。显式写 sRGB：品牌色是设计稿上的 sRGB，图标也照它画。
  var cgColor: CGColor {
    CGColor(srgbRed: red, green: green, blue: blue, alpha: 1)
  }
}
