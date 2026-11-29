// swift-tools-version: 6.2
import PackageDescription

// QuickJS 是 vendored 的 C 源码（Sources/CQuickJS，见 include/QUICKJS-NOTICE.txt），
// SQLite 用 macOS SDK 自带的 libsqlite3 —— 两者都不引入第三方 Swift 包。
let package = Package(
  name: "WeiAgent",
  platforms: [.macOS(.v26)],
  products: [
    .library(name: "AgentCore", targets: ["AgentCore"]),
    // 开发用 CLI；不能再叫 wei，否则和 App target Wei 在大小写不敏感的文件系统上串台。
    .executable(name: "wei-cli", targets: ["wei-cli"]),
    .executable(name: "wei-runtime", targets: ["WeiRuntime"]),
    // 唯一的产品 App。打包成 Wei.app，见 scripts/build-app.sh。
    .executable(name: "Wei", targets: ["Wei"]),
    // 图标生成器：把 WeiDesign 里的标志写成打包用的 .icns / PNG。单独一个可执行文件，
    // 因为它要在命令行里跑（build-app.sh），不能拖上一个 SwiftUI 的 runloop。
    .executable(name: "WeiIcon", targets: ["WeiIcon"]),
  ],
  targets: [
    // 品牌资产单独一个 target：品牌色、标志的路径、以及对比度算术 —— 它们是能被检查的事实
    // （品牌色过不过 AA、两条笔画对不对得成镜像），而检查必须放在能链接到它们的地方。
    // **样式不在这里**：字号、间距、圆角、材质一律交还给平台，见 AGENTS.md §4。
    .target(name: "WeiDesign", swiftSettings: [.swiftLanguageMode(.v6)]),
    // markdown 的解析单独一层：**纯逻辑、不碰 IO**，所以两个前端和测试都能链接它。
    // 它只把文本翻成「块 + 行内 span」，怎么画是 WeiApp 的事 —— 见 Markdown.swift 开头的理由。
    .target(name: "WeiMarkdown", swiftSettings: [.swiftLanguageMode(.v6)]),
    // 内核：纯逻辑，**不许碰 IO**。这条边界由 `KernelBoundaryTests` 每次 `swift test` 守着 ——
    // Swift 没有 MoonBit 那种「编到 js/wasm 就编译不过」的强制，所以用一条会跑的检查代替。
    .target(name: "WeiKernel", swiftSettings: [.swiftLanguageMode(.v6)]),
    .target(
      name: "CQuickJS",
      cSettings: [
        .define("_GNU_SOURCE", to: "1"),
        .headerSearchPath("include"),
        // vendored 第三方 C 源码：抑制其自身警告，避免淹没本包警告
        .unsafeFlags(["-Wno-everything"]),
      ]
    ),
    .target(name: "AgentCore",
      dependencies: ["CQuickJS", "WeiKernel"],
      swiftSettings: [.swiftLanguageMode(.v6)],
      linkerSettings: [.linkedLibrary("sqlite3")]
    ),
    // 旧 harness：TurnLoop / Journal / MCP / Skill / Sandbox 等。产品 App 不用它们，
    // 只有 CLI、旧外壳和测试在用（评审结论见 review/README.md 的 Step 3 方案 A）。
    // 单独成 target 是为了让"产品路径到底依赖了什么"在 Package.swift 里就看得见。
    .target(
      name: "AgentHarness",
      dependencies: ["AgentCore", "CQuickJS", "WeiKernel"],
      path: "Sources/AgentHarness",
      swiftSettings: [.swiftLanguageMode(.v6)],
      linkerSettings: [.linkedLibrary("sqlite3")]
    ),
    .executableTarget(
      name: "wei-cli",
      dependencies: ["AgentCore", "AgentHarness"],
      path: "Legacy/wei-cli",
      swiftSettings: [.swiftLanguageMode(.v6)]
    ),
    .executableTarget(
      name: "WeiRuntime",
      dependencies: ["AgentCore", "AgentHarness"],
      swiftSettings: [.swiftLanguageMode(.v6)]
    ),
    // 旧三栏外壳：只做参考和测试，不再作为产品打包。
    .executableTarget(
      name: "WeiClassic",
      dependencies: ["AgentCore", "AgentHarness", "WeiDesign", "WeiMarkdown"],
      path: "Legacy/WeiApp",
      swiftSettings: [.swiftLanguageMode(.v6)]
    ),
    // 产品逻辑：对话、任务板、话题、简报、存储、UI。
    // 做成 library 是为了测试能 @testable import（测试 target 不能依赖 executableTarget）；
    // 可执行壳只剩 Sources/Wei/main.swift，产品名仍是 Wei。
    .target(
      name: "WeiCore",
      dependencies: ["AgentCore", "WeiDesign"],
      path: "Sources/WeiCore",
      swiftSettings: [.swiftLanguageMode(.v6)],
      linkerSettings: [.linkedLibrary("sqlite3")]
    ),
    // 产品 App 的可执行壳：只负责启动 WeiCore 里的 SwiftUI App。
    .executableTarget(
      name: "Wei",
      dependencies: ["WeiCore"],
      path: "Sources/Wei",
      swiftSettings: [.swiftLanguageMode(.v6)],
      linkerSettings: [.linkedLibrary("sqlite3")]
    ),
    // 图标生成器。只依赖 WeiDesign：标志的坐标全在那边，这里不重抄一份。
    .executableTarget(
      name: "WeiIcon",
      dependencies: ["WeiDesign"],
      swiftSettings: [.swiftLanguageMode(.v6)]
    ),
    .testTarget(
      name: "AgentCoreTests",
      // WeiClassic 也进来：旧外壳那套「每条会话一份运行态」的规则还在测。
      dependencies: ["AgentCore", "AgentHarness", "WeiDesign", "WeiMarkdown", "WeiClassic"],
      swiftSettings: [.swiftLanguageMode(.v6)]
    ),
    // 产品自己的测试。之前产品 target 零测试，禁不起数据完整性回归。
    .testTarget(
      name: "WeiTests",
      dependencies: ["WeiCore", "WeiDesign", "WeiMarkdown"],
      path: "Tests/WeiTests",
      swiftSettings: [.swiftLanguageMode(.v6)]
    ),
  ]
)