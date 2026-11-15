import Foundation

/// 请求大小的估算。没有真 tokenizer，所以这里只回答一个问题：
/// **这个数字会不会让我在超窗之后才发现？**
///
/// 「字符数 ÷ 4」是这一格原来的实现，它在两处都偏低，而且两处都真实踩过：
/// 1. **中文**。一个汉字在主流词表里约占 0.6–1 个 token，不是 1/4 个 —— CJK 文本因此被低估 2–4 倍。
/// 2. **固定开销**。工具 schema 每个请求都进请求体，而旧实现只数了 messages，
///    一个字节都没算它（参考项目实测这部分 1,314 token/请求，于是一句 "hi" 被算成 ~10 token）。
///
/// 低估用量不是「保守」，是**危险的方向**：它让 `estimated > budget` 更晚触发，
/// 也就是在 API 已经拒了之后才发现。所以这里的口径一律偏高，
/// 真正的精度由「用 provider 实报的 prompt_tokens 做锚」提供，不靠这个估算。
public enum TokenEstimate {
  /// ASCII 按 4 字节/token（英文散文的经验值）；其余按 1 标量 ≈ 1 token 的上界。
  /// 星平面字符（emoji 等）在主流词表里常占 2–4 个 token，所以记 2，免得又留一个低估。
  public static func tokens(_ text: String) -> Int {
    var ascii = 0
    var wide = 0
    for scalar in text.unicodeScalars {
      if scalar.isASCII { ascii += 1 } else { wide += scalar.value > 0xFFFF ? 2 : 1 }
    }
    return ascii / 4 + wide
  }

  /// 一张图的估算。**没有解码器就算不出真实大小** —— 图片的 token 数由画面的像素决定，
  /// 不由字节数决定 —— 所以这里只回答「它会不会让这一格失真」：
  ///
  /// - 字节数除以 4 是一个上界（JPEG 的压缩率可以很高，上界就是所有可能里最大的那个）；
  /// - 但一张 4MB 的截图不该把预算撑爆：服务端会把图缩到大约 1024×1024 再看，
  ///   而那一档约 1400 token（1024 × 1024 ÷ 750，参考项目用的同一口径）。
  ///
  /// 取两者的小值。真正的数字由 provider 实报的 prompt_tokens 兜底 —— 第一次调用之后就锚住了。
  public static func tokens(image: ImagePart) -> Int {
    min(image.base64.count / 4, 1400)
  }

  /// JSON 结构（工具 schema 等）按序列化后的文本估。
  /// 序列化失败返回 0 —— 调用方不该为此停下，但也不该把 0 当成「很小」。
  public static func tokens(json: Any) -> Int {
    guard let data = try? JSONSerialization.data(withJSONObject: json),
          let text = String(data: data, encoding: .utf8) else { return 0 }
    return tokens(text)
  }
}
