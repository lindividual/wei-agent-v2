#if os(macOS)
import AppKit
#else
import UIKit
#endif
import CoreGraphics
import Foundation
import SwiftUI

/// wei Agent 的品牌资产。**这里只剩三样：品牌色、标志、以及对比度算术。**
///
/// 字号、间距、圆角、材质一概不在这里 —— 它们全部交还给平台：文字用系统 Text Style
/// （`.body` / `.headline` / `.callout` / `.title2` …），间距用 SwiftUI 栈自己的默认间距与
/// `.padding()`，浮层用 `.glassEffect`。之前那份 11 / 12 / 13 / 15 / 20 的字号阶梯不是尺度，
/// 是一段历史：每一档都从「上次那个数看着还行」开始。
///
/// **刻意不在这里的：灰阶。** 这个 App 的每一个中性色都借 macOS 自己的语义色
/// （`.secondary` / `.tertiary` / `separatorColor` …），因为只有它们回答深色模式、
/// 增强对比度、以及活动窗口与非活动窗口的区别 —— 硬编码的灰在四个场景里错四个。
/// 品牌色在这里规定，灰阶一律借。
public enum Wei {
  // MARK: - 颜色

  /// 一个 sRGB 三元组。留成数字，对比度才是**算**出来的而不是看出来的，
  /// 也才可能有第二个读者（测试）跟它意见不一致。
  public struct RGB: Equatable, Sendable {
    public let red: Double, green: Double, blue: Double

    public init(_ hex: UInt32) {
      red = Double((hex >> 16) & 0xFF) / 255
      green = Double((hex >> 8) & 0xFF) / 255
      blue = Double(hex & 0xFF) / 255
    }

    public init(red: Double, green: Double, blue: Double) {
      self.red = red; self.green = green; self.blue = blue
    }

    /// WCAG 相对亮度：通道先线性化，再按眼睛的权重加权。
    public var luminance: Double {
      func linear(_ channel: Double) -> Double {
        channel <= 0.04045 ? channel / 12.92 : pow((channel + 0.055) / 1.055, 2.4)
      }
      return 0.2126 * linear(red) + 0.7152 * linear(green) + 0.0722 * linear(blue)
    }

    /// WCAG 对比度：同色为 1，白底黑字为 21。
    public func contrast(with other: RGB) -> Double {
      let one = luminance, two = other.luminance
      return (max(one, two) + 0.05) / (min(one, two) + 0.05)
    }

    /// 把本色按 alpha 叠在另一个色上，得到一个**实色**。
    ///
    /// 刻意做实色而不是半透明：结果是一个 token（写下来、测过对比度、当填充用），
    /// 而一个取值取决于背后是什么的颜色不是 token。这些洗色背后只有窗口背景。
    public func opacityBlended(over background: RGB, alpha: Double) -> RGB {
      RGB(red: red * alpha + background.red * (1 - alpha),
          green: green * alpha + background.green * (1 - alpha),
          blue: blue * alpha + background.blue * (1 - alpha))
    }
  }

  /// 一个品牌色在**四种**情形下的取值：两种外观 × 普通 / 增强对比度。
  ///
  /// 只写两套（浅色、深色）是缺陷：系统打开「增强对比度」时，文字与填充要有自己的一组值，
  /// 而不是让平台去猜。规律和外观一样 —— **浅色外观下更深、深色外观下更亮**，
  /// 所以同一个色值在两种情形下都不能直接复用。
  public struct Appearance: Equatable, Sendable {
    public let light: RGB
    public let dark: RGB
    public let highLight: RGB
    public let highDark: RGB

    public init(light: RGB, dark: RGB, highLight: RGB, highDark: RGB) {
      self.light = light; self.dark = dark
      self.highLight = highLight; self.highDark = highDark
    }

    /// 标志这类**不是文字**的颜色：两种外观、两档对比度都是同一组值。
    /// 这不是忽略要求，是它本来就不该跟着外观走 —— 理由见 `Palette.markFill`。
    public static func fixed(_ rgb: RGB) -> Appearance {
      Appearance(light: rgb, dark: rgb, highLight: rgb, highDark: rgb)
    }
  }

  /// 品牌：标志自己的两个颜色，而且是**一个色相家族**。
  ///
  /// mint 和 pine 是同一个绿的两个明度（容器 / 两条笔画）。单色相品牌把「两种外观都读得出来」
  /// 全部压在**明度**上：pine 够暗，所以浅色外观用它当 accent；mint 够亮，所以深色外观用它。
  ///
  /// 代价是明确的：**mint 在白底上只有 1.55:1**，所以它在浅色外观里只能是填充。
  /// 这不是选色的缺陷，是选色蕴含的约束 —— 有测试钉着，免得有人「顺手」拿它当浅色 accent。
  public enum Brand {
    /// 标志的容器色。浅色外观的填充，深色外观的 accent。
    public static let mint = RGB(0x78E5A4)
    /// 标志两条笔画的颜色。浅色外观的 accent（白底 5.86:1）。
    public static let pine = RGB(0x30714A)
    /// 深色外观里画在 mint 填充上的字：接近黑的绿，所以和它背后的 mint 同族。
    public static let forest = RGB(0x0E2A1B)

    // ── 增强对比度那一档 ──────────────────────────────────────────────

    /// 更深一档的 pine：白底 **7.97:1**（普通档 5.86:1）。
    /// 小字号的线是 4.5:1，但 §4 要求自定义色按 **7:1** 设计。
    public static let pineDeep = RGB(0x245B3B)
    /// 更亮一档的 mint：深色底上比普通档更强，衬得起画在它上面的深字。
    public static let mintBright = RGB(0xA6F2C6)
    /// 画在亮端填充上的字：比 forest 再深一档，亮填充上才有 7:1。
    public static let forestDeep = RGB(0x06140D)
  }

  /// 两种外观的背景，只作为调色板算术中的底。App 不画它们 —— 窗口背景是平台的。
  public enum Backdrop {
    public static let light = RGB(0xFFFFFF)
    /// 不是纯黑：macOS 深色窗口背景是很暗的灰，拿纯黑算对比度会乐观几个百分点。
    public static let dark = RGB(0x1E1E1E)
  }

  /// 调色板：按每个颜色**干的活**命名，而不是按它长什么样。
  public enum Ink {
    /// 交互色：选中、发送按钮、焦点环、链接。浅色用暗端、深色用亮端 ——
    /// 单色相品牌只有明度这一根轴。
    public static let accent = Appearance(
      light: Brand.pine, dark: Brand.mint,
      highLight: Brand.pineDeep, highDark: Brand.mintBright)
    /// 画在 accent 填充**上**的字与图标。
    public static let onAccent = Appearance(
      light: RGB(0xFFFFFF), dark: Brand.forest,
      highLight: RGB(0xFFFFFF), highDark: Brand.forestDeep)
    /// 洗色用的色相：两种外观都是 mint。它是**填充**，没有文字画在它上面，
    /// 所以增强对比度改的是「用来画它的字」（即 `onHighlight`），不是它自己。
    public static let highlight = Appearance.fixed(Brand.mint)
    /// 画在 highlight 洗色上的字。
    public static let onHighlight = accent
    /// 洗色本身，写成它叠出来的实色。**增强对比度下更实** —— 洗色淡到看不见，
    /// 就等于「这一行被选中了」这件事消失了。
    public static let highlightWash = Appearance(
      light: Brand.mint.opacityBlended(over: Backdrop.light, alpha: 0.15),
      dark: Brand.mint.opacityBlended(over: Backdrop.dark, alpha: 0.22),
      highLight: Brand.mint.opacityBlended(over: Backdrop.light, alpha: 0.26),
      highDark: Brand.mint.opacityBlended(over: Backdrop.dark, alpha: 0.34))
    /// 品牌色当**被选中那一行**的底 —— 洗色的上一档。
    ///
    /// 胶囊和气泡是小东西、看一眼就过；选中的行是四十行里读者要扫过去的一行，
    /// 15% 的洗色不构成「这一行被选中了」。30% 是那个分寸。
    public static let selection = Appearance(
      light: Brand.mint.opacityBlended(over: Backdrop.light, alpha: 0.30),
      dark: Brand.mint.opacityBlended(over: Backdrop.dark, alpha: 0.30),
      highLight: Brand.mint.opacityBlended(over: Backdrop.light, alpha: 0.44),
      highDark: Brand.mint.opacityBlended(over: Backdrop.dark, alpha: 0.44))
  }

  // MARK: - 标志

  /// 标志，作为数据：logo 自己的路径命令，让图标（CoreGraphics）与 App（SwiftUI）画同一个形状。
  ///
  /// 是路径而不是参数，因为标志是**画**出来的：它的容器顶边在中间下凹，
  /// 每条笔画收在一条向左下扫出的尾巴里 —— 那两样就是标志本身。
  /// 曾经把它压缩成「圆角方里两条胶囊」，丢掉的正是这两样。
  ///
  /// 数字是 SVG 的，在它自己的 52×32 盒子里，y 轴也是 SVG 的（向下增长）——
  /// SwiftUI 的 `Path` 同样 y 向下，所以那边一个数都不用翻。
  public enum Mark {
    public static let box = CGSize(width: 52, height: 32)

    /// 一条路径命令，在标志自己的坐标空间里。
    public enum Segment: Equatable, Sendable {
      case move(CGPoint)
      case line(CGPoint)
      case curve(to: CGPoint, control1: CGPoint, control2: CGPoint)
      case close
    }

    /// 容器：平底，**顶边在中间向下弯**。
    public static let container: [Segment] = [
      .move(CGPoint(x: 52, y: 7)),
      .line(CGPoint(x: 52, y: 20.4138)),
      .curve(to: CGPoint(x: 40, y: 32), control1: CGPoint(x: 52, y: 26.8127),
             control2: CGPoint(x: 46.6274, y: 32)),
      .line(CGPoint(x: 12, y: 32)),
      .curve(to: CGPoint(x: 0, y: 20.4138), control1: CGPoint(x: 5.37258, y: 32),
             control2: CGPoint(x: 0, y: 26.8127)),
      .line(CGPoint(x: 0, y: 7)),
      .curve(to: CGPoint(x: 26, y: 10), control1: CGPoint(x: 0, y: 7),
             control2: CGPoint(x: 15.7808, y: 9.80708)),
      .curve(to: CGPoint(x: 52, y: 7), control1: CGPoint(x: 36.1818, y: 10.1922),
             control2: CGPoint(x: 52, y: 7)),
      .close,
    ]

    /// 左笔画：一条**带尾巴**的胶囊，尾巴向左下扫出 —— 那才是 w 的暗示。
    /// 右笔画是它关于 `mirrorAxis` 的镜像，两条因此不可能各走各的。
    public static let stroke: [Segment] = [
      .move(CGPoint(x: 14.5, y: 0)),
      .curve(to: CGPoint(x: 23, y: 8.5), control1: CGPoint(x: 19.1944, y: 0),
             control2: CGPoint(x: 23, y: 3.80558)),
      .line(CGPoint(x: 23, y: 17.5)),
      .curve(to: CGPoint(x: 14.5, y: 26), control1: CGPoint(x: 23, y: 22.1944),
             control2: CGPoint(x: 19.1944, y: 26)),
      .curve(to: CGPoint(x: 6, y: 17.5), control1: CGPoint(x: 9.80558, y: 26),
             control2: CGPoint(x: 6, y: 22.1944)),
      .line(CGPoint(x: 6, y: 10)),
      .line(CGPoint(x: 0, y: 7)),
      .curve(to: CGPoint(x: 8.20312, y: 2.48633), control1: CGPoint(x: 3.14084, y: 7.52347),
             control2: CGPoint(x: 6.0084, y: 4.7933)),
      .curve(to: CGPoint(x: 14, y: 0), control1: CGPoint(x: 9.66048, y: 0.954598),
             control2: CGPoint(x: 11.7188, y: 0)),
      .line(CGPoint(x: 14.5, y: 0)),
      .close,
    ]

    /// 两条笔画关于这个 x 对称。由测试断言，而不是靠眼睛看 ——
    /// 「右边是左边的镜像」正是让它们成为一对的那条性质。
    public static let mirrorAxis: CGFloat = 26

    public static func mirrored(_ segments: [Segment]) -> [Segment] {
      func flip(_ point: CGPoint) -> CGPoint {
        CGPoint(x: 2 * mirrorAxis - point.x, y: point.y)
      }
      return segments.map { segment in
        switch segment {
        case let .move(point): return .move(flip(point))
        case let .line(point): return .line(flip(point))
        case let .curve(to, control1, control2):
          return .curve(to: flip(to), control1: flip(control1), control2: flip(control2))
        case .close: return .close
        }
      }
    }
  }
}

// MARK: - SwiftUI 那一半

extension Wei {
  /// 品牌色，按每个颜色干的活命名。
  ///
  /// **只有品牌色在这里。** 中性色不再包一层别名 —— SwiftUI 自己的 `.secondary` / `.tertiary` /
  /// `.separator` 就是系统语义色，多一层转发只会让人以为这里有什么可调的东西。
  public enum Palette {
    /// 交互色。加在窗口根上 `.tint(...)`，这是平台自己的机制：
    /// 系统的选中、焦点环、默认按钮都会用品牌色。
    public static let accent = dynamic(Ink.accent)
    /// 画在 accent 填充上的字（发送按钮）。
    public static let onAccent = dynamic(Ink.onAccent)
    public static let highlight = dynamic(Ink.highlight)
    public static let onHighlight = dynamic(Ink.onHighlight)
    /// 洗色：胶囊、徽标的底。
    public static let highlightWash = dynamic(Ink.highlightWash)
    /// 被选中那一行的底。
    public static let selection = dynamic(Ink.selection)
    /// 标志自己的两个颜色，**两种外观同一组**。
    ///
    /// 刻意不用 `highlight` / `accent`：那两个在两种外观里换明度，而标志是一张固定的图 ——
    /// 深色外观下笔画会被画成和容器一样的 mint，标志变成一块纯绿。
    public static let markFill = dynamic(.fixed(Brand.mint))
    public static let markInk = dynamic(.fixed(Brand.pine))

    /// 四种情形**一次问清**：`bestMatch` 在给定的一组候选里挑最接近当前外观的那个，
    /// 所以「深色 + 增强对比度」是一个查询，而不是两个 `if` 叠起来。
    private static func dynamic(_ brand: Appearance) -> Color {
      #if os(macOS)
      return Color(platformColor: NSColor(name: nil) { current in
        switch current.bestMatch(from: [.aqua, .darkAqua,
                                        .accessibilityHighContrastAqua,
                                        .accessibilityHighContrastDarkAqua]) {
        case .accessibilityHighContrastDarkAqua?: return platformColor(brand.highDark)
        case .accessibilityHighContrastAqua?: return platformColor(brand.highLight)
        case .darkAqua?: return platformColor(brand.dark)
        default: return platformColor(brand.light)
        }
      })
      #else
      return Color(uiColor: UIColor { traits in
        let dark = traits.userInterfaceStyle == .dark
        let highContrast = traits.accessibilityContrast == .high
        switch (dark, highContrast) {
        case (true, true): return platformColor(brand.highDark)
        case (false, true): return platformColor(brand.highLight)
        case (true, false): return platformColor(brand.dark)
        case (false, false): return platformColor(brand.light)
        }
      })
      #endif
    }

    #if os(macOS)
    private static func platformColor(_ rgb: RGB) -> NSColor {
      NSColor(srgbRed: rgb.red, green: rgb.green, blue: rgb.blue, alpha: 1)
    }
    #else
    private static func platformColor(_ rgb: RGB) -> UIColor {
      UIColor(red: rgb.red, green: rgb.green, blue: rgb.blue, alpha: 1)
    }
    #endif
  }

  /// 标志的形状。绝对命令，在 SVG 的坐标空间里，**这里不翻 y** ——
  /// SwiftUI 的 `Path` 和 SVG 一样是 y 向下。
  public struct MarkShape: Shape {
    public enum Part: Sendable { case container, strokes }
    let part: Part
    public init(_ part: Part) { self.part = part }

    public func path(in rect: CGRect) -> Path {
      Path(Self.cgPath(part, in: rect))
    }

    /// 同一套放置逻辑的第二个出口：生成图标的 Wei.Icon（CoreGraphics）与 App 里的 MarkView
    /// 都走这里，所以 Dock 里那张图和窗口里那张图不可能各画各的。
    ///
    /// y 轴与 Mark.container 的数据一样是**向下**的；把路径画进 CGContext 那一侧负责翻上下文
    /// （见 Wei.Icon.cgImage），命令里一个坐标都不重抄。
    public static func cgPath(_ part: Part, in rect: CGRect) -> CGPath {
      let scale = min(rect.width / Wei.Mark.box.width, rect.height / Wei.Mark.box.height)
      let origin = CGPoint(x: rect.minX + (rect.width - Wei.Mark.box.width * scale) / 2,
                           y: rect.minY + (rect.height - Wei.Mark.box.height * scale) / 2)
      func place(_ point: CGPoint) -> CGPoint {
        CGPoint(x: origin.x + point.x * scale, y: origin.y + point.y * scale)
      }
      let commands: [[Wei.Mark.Segment]] = part == .container
        ? [Wei.Mark.container]
        : [Wei.Mark.stroke, Wei.Mark.mirrored(Wei.Mark.stroke)]
      let path = CGMutablePath()
      for command in commands {
        for segment in command {
          switch segment {
          case let .move(point): path.move(to: place(point))
          case let .line(point): path.addLine(to: place(point))
          case let .curve(to, control1, control2):
            path.addCurve(to: place(to), control1: place(control1), control2: place(control2))
          case .close: path.closeSubpath()
          }
        }
      }
      return path
    }
  }

  /// 标志。App 画 mark 只用这一个 view。
  public struct MarkView: View {
    let height: CGFloat
    public init(height: CGFloat = 18) { self.height = height }

    public var body: some View {
      let width = height * Mark.box.width / Mark.box.height
      ZStack {
        MarkShape(.container).fill(Palette.markFill)
        MarkShape(.strokes).fill(Palette.markInk)
      }
      .frame(width: width, height: height)
    }
  }
}
