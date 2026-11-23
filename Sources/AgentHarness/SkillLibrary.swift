import Foundation
import AgentCore

/// 到磁盘上去找技能。
///
/// 「一个 header 是什么意思、两个同名的谁赢」是 `SkillFile` 的事（纯逻辑、有测试）；
/// 这里只知道去哪里找、怎么读文件。根目录是这个项目自己的：**全局在前、项目在后**，
/// 于是项目里的同名技能能盖掉全局那个。
///
/// 扫描两头都有界，因为被扫的目录是用户说了算的：一次最多读 `scanLimit` 个说明书，
/// 每个只读一小段前缀。`SKILL.md` 是「一段头 + 正文」，所以找头只需要前缀 ——
/// 一个装着几千个 markdown 的目录不该能把打开一条会话变成一次漫长遍历。
public struct SkillLibrary: Sendable {
  /// 找过哪些目录（按顺序）。设置页要把这件事说出来：技能没被认出来时，
  /// 读者第一个要问的就是「它到底看的是哪儿」。
  public let roots: [String]
  /// 找到的技能，按发现顺序（同名时后面的赢）。
  public let skills: [Skill]

  /// 一次扫描最多读几个说明书。对一个人的技能收藏（十几个）绰绰有余，
  /// 又小到一个指错的根目录（家目录、一个刚 clone 的 monorepo）拖不住启动。
  public static let scanLimit = 500
  /// 找头时最多读多少字节。description 是一行，头很小；这个上限是给「第一行永远不结束」那种文件的。
  public static let headerBytes = 16_384
  /// 读正文时最多读多少字节。上限的理由和扫描一样：路径来自技能文件，而技能文件来自一个
  /// 读者能控制的目录。技能是指示，四分之一兆的指示不是指示。
  public static let bodyBytes = 262_144

  public init(roots: [String], skills: [Skill]) {
    self.roots = roots
    self.skills = skills
  }

  /// 空的库：没有技能时任何地方都不用为它分支。
  public static let empty = SkillLibrary(roots: [], skills: [])

  // MARK: - 找

  /// 被搜索的目录，**由外到内**：先是全局，再是从根到当前工作目录的每一级。
  ///
  /// 当前工作目录那一份排在最后，于是它赢 —— 离手头这件事最近的技能最该生效。
  /// 每一级祖先都算，不是只算工作区根：提交在仓库根上的技能，在它任何子目录里都适用。
  public static func roots(cwd: String, home: String) -> [String] {
    var roots = [home + "/.wei/skills", home + "/.agents/skills"]
    guard !cwd.isEmpty else { return roots }
    var ancestors: [String] = []
    var current = cwd.hasSuffix("/") ? String(cwd.dropLast()) : cwd
    while !current.isEmpty, current != "/" {
      ancestors.append(current)
      let parent = (current as NSString).deletingLastPathComponent
      if parent == current { break }
      current = parent
    }
    for directory in ancestors.reversed() {
      roots.append(directory + "/.wei/skills")
      roots.append(directory + "/.agents/skills")
    }
    return roots
  }

  /// 从 `cwd` 出发能看到的全部技能。
  ///
  /// 不存在的根、读不出来的文件一律跳过而不是报出来：技能目录天生是可选的，
  /// 而一个因为机器上没有 `~/.agents` 就失败的扫描，会让这个功能在大多数机器上不可用。
  /// 去重交给 `SkillFile.dedup`。
  public static func discover(cwd: String, home: String) -> SkillLibrary {
    let roots = roots(cwd: cwd, home: home)
    var found: [Skill] = []
    var read = 0
    for root in roots {
      if read >= scanLimit { break }
      guard let names = try? FileManager.default.contentsOfDirectory(atPath: root) else { continue }
      for name in names.sorted() {
        if read >= scanLimit { break }
        // 点开头的是编辑器与版本控制的杂物，不是技能。
        if name.hasPrefix(".") { continue }
        let path = root + "/" + name
        // 目录包是 `<名字>/SKILL.md`，平铺技能是 `<名字>.md`。**只下一层**，
        // 递归找 `**/SKILL.md` 找到的是参考资料，不是谁打算拿出来的技能。
        // 是不是目录是唯一决定走哪条路的事；读失败两条路都是跳过，所以没有单独的存在性检查。
        let header: String
        if isDirectory(path) {
          header = path + "/SKILL.md"
        } else if name.hasSuffix(".md") {
          header = path
        } else {
          continue
        }
        guard let text = prefix(header, bytes: headerBytes),
              let skill = SkillFile.header(text: text, path: header) else { continue }
        found.append(skill)
        read += 1
      }
    }
    return SkillLibrary(roots: roots, skills: found)
  }

  // MARK: - 用

  /// 同名里最后出现的那一个。
  public func match(_ name: String) -> Skill? {
    SkillFile.dedup(skills).last { $0.name == name }
  }

  /// 一份名单的文字，给设置页显示用。
  public var listing: [Skill] { SkillFile.dedup(skills) }

  /// 把 `/skill:<名字> …` 展开成模型读到的那一段；名字对不上、或文件读不到，返回 nil。
  ///
  /// 文件读不到是真的会发生：读者正在终端里删东西，而这个页面还开着。那时有用的回答是
  /// 「这个技能现在没有文件了」，而不是一次失败的请求。
  public func expansion(name: String, args: String) -> String? {
    guard let skill = match(name) else { return nil }
    guard let body = body(of: skill) else { return nil }
    return SkillExpansion.block(skill, body: body, args: args)
  }

  /// 直接把一条命令展开。不是 `/skill:` 命令、或名字对不上，返回 nil。
  public func expansion(for command: String) -> String? {
    guard let parts = SkillCommand.parts(command) else { return nil }
    return expansion(name: parts.name, args: parts.args)
  }

  /// 一个技能去掉 frontmatter 的正文。
  public func body(of skill: Skill) -> String? {
    // `prefix` 在文件不在时返回 nil（而不是空串）：把「文件没了」展开成空区块，
    // 等于告诉模型有这么个技能、而它一个字都没说。
    guard FileManager.default.fileExists(atPath: skill.path),
          let text = Self.prefix(skill.path, bytes: Self.bodyBytes) else { return nil }
    return SkillExpansion.stripFrontmatter(text)
  }

  // MARK: - 读

  static func isDirectory(_ path: String) -> Bool {
    var isDirectory: ObjCBool = false
    let exists = FileManager.default.fileExists(atPath: path, isDirectory: &isDirectory)
    return exists && isDirectory.boolValue
  }

  /// 一个文件的前若干字节。文件不存在或读不出来时返回 nil。
  ///
  /// 长度有界，所以一个指错的文件不会把一次扫描变成一次长读。截断可能落在多字节字符中间，
  /// 所以用 `String(decoding:)`（坏字节换成替换字符）而不是会返回 nil 的那个构造器：
  /// 头部本来就只要那几行。
  static func prefix(_ path: String, bytes: Int) -> String? {
    guard let handle = FileHandle(forReadingAtPath: path) else { return nil }
    defer { try? handle.close() }
    guard let data = try? handle.read(upToCount: bytes), !data.isEmpty else { return nil }
    return String(decoding: data, as: UTF8.self)
  }
}
