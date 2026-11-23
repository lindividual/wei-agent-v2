@testable import AgentCore
@testable import AgentHarness
import XCTest

/// 技能这一层的回归。四件事各测一头：
/// 1. frontmatter 只读它该读的（含块状标量与缩进子项）；
/// 2. 名单在「一个技能都没有」时**逐字节为空** —— 没有技能的人不该为这个功能付一次前缀失效；
/// 3. 发现顺序：项目里的同名技能盖掉全局那个；
/// 4. 展开与拆回是同一条形状的两头（`/skill:` 写进日志之后，前端还认得出读者自己那句话）。
final class SkillTests: XCTestCase {
  private func temporaryRoot(_ name: String) throws -> URL {
    let url = URL(fileURLWithPath: NSTemporaryDirectory())
      .appendingPathComponent("wei-skill-\(name)-\(UUID().uuidString)")
    try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
    return url
  }

  @discardableResult
  private func write(_ relative: String, _ text: String, under root: URL) throws -> String {
    let url = root.appendingPathComponent(relative)
    try FileManager.default.createDirectory(at: url.deletingLastPathComponent(),
                                            withIntermediateDirectories: true)
    try text.write(to: url, atomically: true, encoding: .utf8)
    return url.path
  }

  // MARK: - frontmatter

  func testHeaderReadsNameAndDescription() {
    let text = """
    ---
    name: pdf-report
    description: 把 PDF 里的表格抽成 CSV
    ---

    正文从这里开始。
    """
    let skill = SkillFile.header(text: text, path: "/tmp/pdf-report/SKILL.md")
    XCTAssertEqual(skill?.name, "pdf-report")
    XCTAssertEqual(skill?.description, "把 PDF 里的表格抽成 CSV")
    XCTAssertEqual(skill?.path, "/tmp/pdf-report/SKILL.md")
  }

  /// 带引号与块状标量都是真实文件里会出现的写法：description 一长，编辑器就会替你折行。
  func testHeaderAcceptsQuotesAndBlockScalars() {
    let quoted = """
    ---
    name: "quoted"
    description: '带引号的一行'
    ---
    """
    XCTAssertEqual(SkillFile.header(text: quoted, path: "/x")?.name, "quoted")
    XCTAssertEqual(SkillFile.header(text: quoted, path: "/x")?.description, "带引号的一行")

    let block = """
    ---
    name: folded
    description: >
      把 PDF 里的表格
      抽成 CSV
    ---
    """
    XCTAssertEqual(SkillFile.header(text: block, path: "/x")?.description, "把 PDF 里的表格 抽成 CSV")

    let literal = """
    ---
    name: literal
    description: |
      第一行
      第二行
    ---
    """
    XCTAssertEqual(SkillFile.header(text: literal, path: "/x")?.description, "第一行 第二行")
  }

  /// 在 Windows 上写的（CRLF）技能文件也要读得出来。这一条钉的是上面那个坑的**另一半**：
  /// `"\r\n"` 是一个字素，按字素搜索时单独一个 `"\r"` 搜不到 —— 踩中它，规范化那一步
  /// 会永远短路，而表现是「CRLF 文件一声不响地读不出来」。
  func testHeaderReadsACRLFFile() {
    let text = "---\r\nname: win\r\ndescription: 在 Windows 上写的\r\n---\r\n\r\n正文"
    XCTAssertEqual(SkillFile.header(text: text, path: "/x")?.name, "win")
    XCTAssertEqual(SkillFile.header(text: text, path: "/x")?.description, "在 Windows 上写的")
  }

  /// 开头是 `---` 却一直没闭合：整篇当成 frontmatter 会从正文里编出一个 description。
  func testHeaderRefusesAnUnclosedFence() {
    let text = """
    ---
    name: broken
    description: 有头没有尾

    正文，正文里也有 "description: 假的"。
    """
    XCTAssertNil(SkillFile.header(text: text, path: "/x"))
  }

  /// 不是技能的文件（README、随手记的笔记）要读成 nil —— 这正是「被扫描的目录里可以放普通 markdown」。
  func testHeaderRefusesAFileThatIsNotASkill() {
    XCTAssertNil(SkillFile.header(text: "# 说明\n\n这不是技能。", path: "/x"))
    XCTAssertNil(SkillFile.header(text: "", path: "/x"))
    // 只有 name 没有 description：名单里没有它能用的那一行说明，读它就没有依据。
    XCTAssertNil(SkillFile.header(text: "---\nname: 只有名字\n---\n", path: "/x"))
  }

  /// 缩进的行属于它上面那个键。把 `metadata` 的子项当字段读，会读出一个假的 description。
  func testHeaderSkipsIndentedKeys() {
    let text = """
    ---
    name: nested
    metadata:
      description: 这是元数据里的 description，不是技能自己的
    description: 这才是技能自己的说明
    ---
    """
    XCTAssertEqual(SkillFile.header(text: text, path: "/x")?.description, "这才是技能自己的说明")
  }

  // MARK: - 名单

  func testDedupKeepsTheLaterSkillAndSortsByName() {
    let skills = [
      Skill(name: "b", description: "先出现的 b", path: "/1"),
      Skill(name: "a", description: "a", path: "/2"),
      Skill(name: "b", description: "后出现的 b", path: "/3"),
    ]
    let deduped = SkillFile.dedup(skills)
    XCTAssertEqual(deduped.map(\.name), ["a", "b"], "名字排序稳定，目录里加文件不该让名单重排")
    XCTAssertEqual(deduped.last?.path, "/3", "后出现的那条赢：发现顺序把优先级编码进去了")
  }

  func testCatalogIsEmptyWithoutSkills() {
    XCTAssertEqual(SkillFile.catalog([]), "", "没有技能时必须是空串，不能是一个空区块")
  }

  /// description 是文件里的任意文本，一个 `<` 就可能变成模型读成结构的标记。
  func testCatalogEscapesAndListsEveryField() {
    let catalog = SkillFile.catalog([
      Skill(name: "a&b", description: "小于号 < 与 & 都要转义", path: "/tmp/a/SKILL.md"),
    ])
    XCTAssertTrue(catalog.contains("<available_skills>"))
    XCTAssertTrue(catalog.contains("<name>a&amp;b</name>"))
    XCTAssertTrue(catalog.contains("&lt;"))
    XCTAssertTrue(catalog.contains("<location>/tmp/a/SKILL.md</location>"))
    XCTAssertFalse(catalog.contains("a&b</name>"), "名字里的 & 必须转义")
  }

  // MARK: - 点名

  func testCommandPartsAndListCommand() {
    let parts = SkillCommand.parts("  /skill:pdf-report 把 data.csv 里的数做进去 ")
    XCTAssertEqual(parts?.name, "pdf-report")
    XCTAssertEqual(parts?.args, "把 data.csv 里的数做进去")
    XCTAssertEqual(SkillCommand.parts("/skill:solo")?.name, "solo")
    XCTAssertEqual(SkillCommand.parts("/skill:solo")?.args, "")
    XCTAssertNil(SkillCommand.parts("/skill/other"), "没有冒号就不是命令，是正文")
    XCTAssertNil(SkillCommand.parts("看看 /skill:x"))

    XCTAssertTrue(SkillCommand.isListCommand("/skill"))
    XCTAssertTrue(SkillCommand.isListCommand(" /skill: "))
    XCTAssertFalse(SkillCommand.isListCommand("/skill:one"))
    XCTAssertFalse(SkillCommand.isListCommand("别的"))
  }

  func testStripFrontmatterHandlesCRLFAndBOM() {
    let crlf = "---\r\nname: a\r\ndescription: b\r\n---\r\n\r\n正文\r\n第二行\r\n"
    XCTAssertEqual(SkillExpansion.stripFrontmatter(crlf), "正文\n第二行")
    let bom = "\u{FEFF}---\nname: a\ndescription: b\n---\n正文"
    XCTAssertEqual(SkillExpansion.stripFrontmatter(bom), "正文")
    // 没有围栏的文档原样返回：没有东西可去，编一个边界会把正文删掉。
    XCTAssertEqual(SkillExpansion.stripFrontmatter("正文而已"), "正文而已")
  }

  /// 展开 → 拆回：这是同一个形状的两头，中间那段正文一个字节都不该动。
  func testExpansionRoundTripsThroughParts() {
    let skill = Skill(name: "pdf-report", description: "d", path: "/tmp/pdf/SKILL.md")
    let body = "# 步骤\n\n1. 读文件\n2. 写 CSV"
    let block = SkillExpansion.block(skill, body: body, args: "把 data.csv 里的数做进去")
    let parts = SkillExpansion.parts(of: block)
    XCTAssertEqual(parts?.name, "pdf-report")
    XCTAssertEqual(parts?.args, "把 data.csv 里的数做进去")
    XCTAssertEqual(parts?.body, body)
    XCTAssertTrue(block.contains("References are relative to /tmp/pdf"))

    // 没有读者自己的话时，尾巴上不该多出两个换行。
    let bare = SkillExpansion.block(skill, body: body, args: "")
    XCTAssertEqual(SkillExpansion.parts(of: bare)?.args, "")
    XCTAssertEqual(SkillExpansion.parts(of: bare)?.body, body)
  }

  /// 仅仅是**提到**一个技能的消息不是框 —— 否则一句引用会把整段回答当成技能正文折起来。
  func testPartsRefusesAnythingThatIsNotAFraming() {
    XCTAssertNil(SkillExpansion.parts(of: "看看这个 <skill name=\"x\"> 吧"))
    XCTAssertNil(SkillExpansion.parts(of: "普通的一句话"))
    // 形状对但结尾多了别的东西：那不是这个函数写出去的。
    let block = SkillExpansion.block(Skill(name: "a", description: "d", path: "/a/SKILL.md"),
                                     body: "正文", args: "")
    XCTAssertNil(SkillExpansion.parts(of: block + "tail"))
  }

  // MARK: - 到磁盘上找

  func testDiscoveryFindsBundlesAndFlatSkillsAndProjectShadowsGlobal() throws {
    let root = try temporaryRoot("discover")
    let home = root.appendingPathComponent("home")
    let workspace = root.appendingPathComponent("ws")
    try write(".wei/skills/shared/SKILL.md",
              "---\nname: shared\ndescription: 全局那份\n---\n全局正文",
              under: home)
    try write(".wei/skills/only-global.md",
              "---\nname: only-global\ndescription: 只在全局\n---\n正文",
              under: home)
    try write(".wei/skills/shared/SKILL.md",
              "---\nname: shared\ndescription: 项目那份\n---\n项目正文",
              under: workspace)
    // 点开头的目录是编辑器与版本控制的杂物，不是技能。
    try write(".wei/skills/.hidden/SKILL.md",
              "---\nname: hidden\ndescription: 不该出现\n---\n", under: workspace)
    // 不是技能的文件：扫描要跳过，而不是报错。
    try write(".wei/skills/README.md", "这里没有 frontmatter", under: workspace)

    let library = SkillLibrary.discover(cwd: workspace.path, home: home.path)
    let names = library.listing.map(\.name)
    XCTAssertEqual(names, ["only-global", "shared"])
    XCTAssertEqual(library.match("shared")?.description, "项目那份", "项目里的同名技能要盖掉全局那个")
    XCTAssertEqual(library.match("shared")?.path,
                   workspace.appendingPathComponent(".wei/skills/shared/SKILL.md").path)

    let roots = SkillLibrary.roots(cwd: workspace.path, home: home.path)
    let globalAt = try XCTUnwrap(roots.firstIndex(of: home.path + "/.wei/skills"))
    let projectAt = try XCTUnwrap(roots.firstIndex(of: workspace.path + "/.wei/skills"))
    XCTAssertLessThan(globalAt, projectAt, "全局在前、项目在后，后读的才赢得同名")
  }

  func testExpansionReadsTheBodyAndRefusesUnknownNames() throws {
    let root = try temporaryRoot("expand")
    let home = root.appendingPathComponent("home")
    let workspace = root.appendingPathComponent("ws")
    try write(".wei/skills/pdf/SKILL.md",
              "---\nname: pdf-report\ndescription: 抽表\n---\n\n# 步骤\n先打开文件",
              under: workspace)
    let library = SkillLibrary.discover(cwd: workspace.path, home: home.path)

    let expanded = try XCTUnwrap(library.expansion(for: "/skill:pdf-report 用 data.csv"))
    XCTAssertTrue(expanded.hasPrefix("<skill name=\"pdf-report\""))
    XCTAssertTrue(expanded.contains("# 步骤"))
    XCTAssertFalse(expanded.contains("description: 抽表"), "frontmatter 已经进过名单，不该再发一遍")
    XCTAssertTrue(expanded.hasSuffix("用 data.csv"))

    XCTAssertNil(library.expansion(for: "/skill:没有这个"), "名字对不上就是 nil，由调用方决定怎么说")
    XCTAssertNil(library.expansion(for: "普通的一句话"))
  }

  /// 名字对不上时那句话必须带上**现在有什么**：只说「没有」，读者下一步只能去翻目录。
  func testUnknownSkillMessageNamesWhatIsThere() throws {
    let root = try temporaryRoot("unknown")
    let home = root.appendingPathComponent("home")
    let workspace = root.appendingPathComponent("ws")
    try write(".wei/skills/pdf/SKILL.md",
              "---\nname: pdf-report\ndescription: 抽表\n---\n正文", under: workspace)
    let library = SkillLibrary.discover(cwd: workspace.path, home: home.path)
    let message = TurnLoop.unknownSkillMessage("typo", library: library)
    XCTAssertTrue(message.contains("typo"))
    XCTAssertTrue(message.contains("pdf-report"))

    let empty = TurnLoop.unknownSkillMessage("typo", library: .empty)
    XCTAssertTrue(empty.contains(".wei/skills"), "一个技能都没有时，要说清楚到哪儿放技能")
  }
}
