import AgentCore
import AgentHarness
import SwiftUI
import WeiDesign

/// 一张图的缩略图。**发送前和发送后是同一个画法** —— 输入区里挂着的和对话里发出去的是同一张图，
/// 两个画法迟早会分叉，而分叉的样子是「我发的那张和我附的那张看着不像一张」。
struct PictureThumb: View {
  let part: ImagePart
  /// 解码缓存的身份。由调用方给：会话内它是唯一的（见 `PictureStore`）。
  let key: String
  let side: CGFloat

  var body: some View {
    Group {
      if let image = PictureStore.shared.image(part, key: key) {
        Image(nsImage: image)
          .resizable()
          // 缩略图**填满**而不是完整放下：这个尺寸上认不出边角，要认出的是中间那块
          // （一个窗口、一个对话框），而完整放下会得到一个「大盒子里浮着张小图」的空框。
          .scaledToFill()
      } else {
        // 解不出来也要画出东西来：一个空分支会让点击无处可点，也让人以为图丢了。
        Image(systemName: "photo.badge.exclamationmark")
          .foregroundStyle(.secondary)
          .frame(maxWidth: .infinity, maxHeight: .infinity)
          .background(.quaternary)
      }
    }
    .frame(width: side, height: side)
    .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
    .overlay {
      RoundedRectangle(cornerRadius: 8, style: .continuous)
        .strokeBorder(.separator, lineWidth: 1)
    }
  }
}

/// 放大看的那一张：保持比例，而且**不放大到超过它自己**。
/// `maxWidth` 是上限不是目标 —— 一张 1 像素的图被拉满整栏就是一片模糊，那是图片功能的反面。
struct PictureFull: View {
  let part: ImagePart
  let key: String

  private static let tallest: CGFloat = 300
  private static let widest: CGFloat = 420

  var body: some View {
    if let image = PictureStore.shared.image(part, key: key) {
      Image(nsImage: image)
        .resizable()
        .scaledToFit()
        .frame(maxWidth: min(image.size.width, Self.widest), maxHeight: Self.tallest,
               alignment: .trailing)
        .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
        .overlay {
          RoundedRectangle(cornerRadius: 8, style: .continuous)
            .strokeBorder(.separator, lineWidth: 1)
        }
    }
  }
}

/// 读者发出去的图片：**一行缩略图**，点开一张看大的。
///
/// 一行而不是一列全尺寸：三张窗口截图竖着排比整个对话还高，读者已经知道内容的东西
/// 把正在说的那件事顶出了屏幕。缩略图是一行，不论几张。
///
/// 打开是**原地长高、再点收回**，和这条对话里「显示全部」同一个手势：
/// 读者想看哪张图，由他在那一刻决定，而不是每条消息都先付一遍地方。
struct SentPictures: View {
  let images: [ImagePart]

  @State private var opened: Int?

  static let side: CGFloat = 64
  private static let gap: CGFloat = 6

  var body: some View {
    VStack(alignment: .trailing, spacing: Self.gap) {
      if let opened, images.indices.contains(opened) {
        PictureFull(part: images[opened], key: images[opened].pictureKey)
      }
      // **贴右的那一行**：一句话在右边，它的图也必须从右边排起。
      // 一个会撑满宽度的容器（\`HStack\`、\`LazyVGrid\`）会把缩略图推到左边去，
      // 于是同一句话的图和字分居两头 —— 这不是风格问题，是读起来像两句话。
      ThumbnailRow(side: Self.side, gap: Self.gap) {
        ForEach(images.indices, id: \.self) { index in
          Button {
            // 同一张既是打开它的路，也是收回它的路：再点一次就是那个显然的逆动作，
            // 而在 64 点的小图上再放一个关闭按钮，是给一个只有一种含义的动作加一个东西去找。
            opened = opened == index ? nil : index
          } label: {
            PictureThumb(part: images[index], key: images[index].pictureKey, side: Self.side)
              .overlay {
                // 打开的那张要标出来，否则滚过去之后读者看着一张大图，不知道是哪个缩略图打开的
                RoundedRectangle(cornerRadius: 8, style: .continuous)
                  .strokeBorder(Wei.Palette.accent, lineWidth: opened == index ? 2 : 0)
              }
          }
          .buttonStyle(.plain)
          .help(opened == index ? "收起这张图" : "放大这张图")
          .accessibilityLabel(opened == index
                              ? "收起图片 \(index + 1)，共 \(images.count) 张"
                              : "放大图片 \(index + 1)，共 \(images.count) 张")
        }
      }
    }
  }
}

/// 缩略图那一行：**放不下就换行**，而且整块贴着右边。
///
/// 两个都不是自己发明的规矩，各自挡着一个真的坏法：
/// - \`HStack\` 不换行，过了宽度它就开始挤孩子 —— 被挤到零宽的缩略图是一张**消失**的图，
///   读者自己发的那张，没了，没有报错、也没有可点的地方。
/// - 撑满宽度的容器（\`LazyVGrid\`）会把缩略图摆到左边，而它上面那句话在右边。
///
/// 所以行的划分和摆放都在这里，用提议来的宽度算：多少列放得下、每一行从右往左摆。
private struct ThumbnailRow: Layout {
  let side: CGFloat
  let gap: CGFloat

  /// 每行放几个。整块宽度按「n 个方块 + n-1 个间隔」算，两个方块之间不能没有间隔。
  private func rows(count: Int, width: CGFloat) -> [Range<Int>] {
    let perRow = max(1, Int((width + gap) / (side + gap)))
    return stride(from: 0, to: count, by: perRow).map { $0..<min($0 + perRow, count) }
  }

  /// 一行放得下时整块有多宽。也是「没有可用的宽度提议」时的答案。
  private func intrinsicWidth(_ count: Int) -> CGFloat {
    CGFloat(count) * side + CGFloat(max(0, count - 1)) * gap
  }

  func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
    let count = subviews.count
    // 提议可能是无穷大（没有宽度约束的父容器会说「随便多宽」），而 `Int(无穷)` 会当场崩。
    // 无穷就按一行放得下算：父容器随后会再约束它，而这里只需要一个有限的数。
    let proposed = proposal.width ?? 0
    let width = proposed.isFinite && proposed > 0 ? proposed : intrinsicWidth(count)
    let lines = rows(count: count, width: width)
    return CGSize(width: width,
                  height: CGFloat(lines.count) * side + CGFloat(max(0, lines.count - 1)) * gap)
  }

  func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize,
                     subviews: Subviews, cache: inout ()) {
    let lines = rows(count: subviews.count, width: bounds.width)
    for (row, range) in lines.enumerated() {
      let y = bounds.minY + CGFloat(row) * (side + gap)
      // 从右边界往回摆：每一行的最后一张与下面的气泡齐边。
      var x = bounds.maxX - CGFloat(range.count) * side - CGFloat(range.count - 1) * gap
      for index in range {
        subviews[index].place(at: CGPoint(x: x, y: y), anchor: .topLeading,
                              proposal: ProposedViewSize(width: side, height: side))
        x += side + gap
      }
    }
  }
}
