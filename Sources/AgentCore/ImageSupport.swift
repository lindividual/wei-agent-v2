import Foundation

/// 这个模型能不能看图。
///
/// **它是一条粗规则，不是一张目录。** 这个 App 的模型名是读者自己填的自由文本，
/// 没有一份能查的表；而没有这条规则时，默认那一族模型会让「发一张截图」以一次 400 结束 ——
/// 读者看到的是整个功能坏了，而不是「这个模型不行」。
///
/// 两个方向的误判代价是不对称的，规则就是从这个不对称来的：
/// - 判成「能看」而其实不能 → 服务端拒掉这次请求，**读者看得见**，换一个模型再发一次就行；
/// - 判成「不能看」而其实能 → 图被**静默丢掉**，读者以为它看了，模型答的是别的东西。
///
/// 所以名单里只写**确定不支持**的那些（DeepSeek 的文本模型），其余一律按「能看」处理：
/// 宁可让服务端说话，也不替读者把图丢掉。
public enum ImageSupport {
  /// 确定看不了图的模型名。按包含关系判断，好让 `deepseek-chat-0711` 这类带版本号的名字也落在里面。
  public static let textOnly = ["deepseek-chat", "deepseek-reasoner", "deepseek-coder"]

  public static func seesImages(model: String) -> Bool {
    let name = model.lowercased()
    return !textOnly.contains { name.contains($0) }
  }
}
