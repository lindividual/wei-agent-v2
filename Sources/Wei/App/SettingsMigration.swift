import Foundation

/// 从旧 bundle id（dev.wei.mvp）搬 UserDefaults。
/// 数据库和凭据路径不变；只有标准域会随 bundle id 换。
enum LegacySettings {
  static func migrateIfNeeded() {
    guard let old = UserDefaults(suiteName: "dev.wei.mvp") else { return }
    let keys = ["wei.mvp.settings", "wei.mvp.brief.cells", "wei.mvp.brief.code"]
    for key in keys where UserDefaults.standard.object(forKey: key) == nil {
      if let value = old.object(forKey: key) {
        UserDefaults.standard.set(value, forKey: key)
      }
    }
  }
}
