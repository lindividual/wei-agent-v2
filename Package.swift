// swift-tools-version: 6.0
import PackageDescription

// QuickJS 是 vendored 的 C 源码（Sources/CQuickJS，见 include/QUICKJS-NOTICE.txt），
// SQLite 用 macOS SDK 自带的 libsqlite3 —— 两者都不引入第三方 Swift 包。
let package = Package(
  name: "WeiAgent",
  platforms: [.macOS(.v14)],
  products: [
    .library(name: "AgentCore", targets: ["AgentCore"]),
    .executable(name: "wei", targets: ["wei"]),
    .executable(name: "wei-runtime", targets: ["WeiRuntime"]),
    .executable(name: "WeiApp", targets: ["WeiApp"]),
  ],
  targets: [
    .target(
      name: "CQuickJS",
      cSettings: [
        .define("_GNU_SOURCE", to: "1"),
        .headerSearchPath("include"),
        // vendored 第三方 C 源码：抑制其自身警告，避免淹没本包警告
        .unsafeFlags(["-Wno-everything"]),
      ]
    ),
    .target(
      name: "AgentCore",
      dependencies: ["CQuickJS"],
      swiftSettings: [.swiftLanguageMode(.v5)],
      linkerSettings: [.linkedLibrary("sqlite3"), .linkedFramework("Security")]
    ),
    .executableTarget(
      name: "wei",
      dependencies: ["AgentCore"],
      swiftSettings: [.swiftLanguageMode(.v5)]
    ),
    .executableTarget(
      name: "WeiRuntime",
      dependencies: ["AgentCore"],
      swiftSettings: [.swiftLanguageMode(.v5)]
    ),
    .executableTarget(
      name: "WeiApp",
      dependencies: ["AgentCore"],
      swiftSettings: [.swiftLanguageMode(.v5)]
    ),
    .testTarget(
      name: "AgentCoreTests",
      dependencies: ["AgentCore"],
      swiftSettings: [.swiftLanguageMode(.v5)]
    ),
  ]
)
