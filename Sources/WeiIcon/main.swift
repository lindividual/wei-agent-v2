// WeiIcon — 把 WeiDesign 里的标志写成打包用的图标文件。
//
//     WeiIcon <output.icns>               生成 iconset 并用 iconutil 打包成 .icns
//     WeiIcon --iconset <dir>             只写 AppIcon.iconset（10 个 PNG，交给 iconutil）
//     WeiIcon --png <file> [--size N]     写单张 PNG（默认 1024×1024，给检查用）
//
// 图标是画出来的，不是提交进仓库的：一张 .icns 是没人能审、也没人能改的二进制，
// 而这里唯一的事实是 Sources/WeiDesign/Icon.swift 那张图。make-app.sh 在打包时调这个工具；
// 任何一步失败都以非零码退出，因为「静默产出一个没图标的 bundle」是最坏的结果。

import CoreGraphics
import Foundation
import WeiDesign

func fail(_ message: String, code: Int32 = 1) -> Never {
  FileHandle.standardError.write(Data("WeiIcon: \(message)\n".utf8))
  exit(code)
}

let usage = """
用法：
  WeiIcon <output.icns>             生成 AppIcon.iconset 并打包成 .icns
  WeiIcon --iconset <dir>           只写 .iconset 的 10 个 PNG
  WeiIcon --png <file> [--size N]   写单张 PNG；N 默认 1024，必须是 16…1024 的 2 的幂
"""

func directory(_ path: String) -> URL {
  let url = URL(fileURLWithPath: path)
  do {
    try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
  } catch {
    fail("建不了目录 \(url.path)：\(error.localizedDescription)")
  }
  return url
}

/// 一层薄封装：拿不到位图或写不出文件，都用同一条可行动的错误说完。
func writePNG(pixels: Int, to url: URL) {
  guard let data = Wei.Icon.pngData(pixels: pixels) else {
    fail("画不出 \(pixels)×\(pixels) 的图标")
  }
  do {
    try data.write(to: url, options: .atomic)
  } catch {
    fail("写不了 \(url.path)：\(error.localizedDescription)")
  }
}

func writeIconset(to url: URL) {
  _ = directory(url.path)
  for entry in Wei.Icon.iconset {
    writePNG(pixels: entry.pixels, to: url.appendingPathComponent(entry.name))
  }
}

func makeICNS(output: URL) {
  let scratch = URL(fileURLWithPath: NSTemporaryDirectory())
    .appendingPathComponent("WeiIcon-\(UUID().uuidString)")
  defer { try? FileManager.default.removeItem(at: scratch) }
  let iconset = scratch.appendingPathComponent("AppIcon.iconset")
  writeIconset(to: iconset)

  _ = directory(output.deletingLastPathComponent().path)
  // iconutil 见不得已有的输出文件，先清掉再让它写。
  try? FileManager.default.removeItem(at: output)

  let iconutil = URL(fileURLWithPath: "/usr/bin/iconutil")
  guard FileManager.default.isExecutableFile(atPath: iconutil.path) else {
    fail("找不到 /usr/bin/iconutil。只想要 PNG 的话用 --iconset <dir>，再自己打包。")
  }

  let process = Process()
  process.executableURL = iconutil
  process.arguments = ["-c", "icns", iconset.path, "-o", output.path]
  process.standardOutput = FileHandle.nullDevice
  let errors = Pipe()
  process.standardError = errors
  do {
    try process.run()
  } catch {
    fail("起不了 iconutil：\(error.localizedDescription)")
  }
  process.waitUntilExit()
  guard process.terminationStatus == 0 else {
    let message = (String(data: errors.fileHandleForReading.readDataToEndOfFile(), encoding: .utf8) ?? "")
      .trimmingCharacters(in: .whitespacesAndNewlines)
    fail("iconutil 退出码 \(process.terminationStatus)：\(message)")
  }
  guard FileManager.default.fileExists(atPath: output.path) else {
    fail("iconutil 报成功，但 \(output.path) 不在")
  }
}

let arguments = Array(CommandLine.arguments.dropFirst())
guard let first = arguments.first else { fail(usage, code: 2) }

switch first {
case "-h", "--help":
  print(usage)

case "--iconset":
  guard arguments.count == 2 else { fail(usage, code: 2) }
  let url = URL(fileURLWithPath: arguments[1])
  writeIconset(to: url)
  print(url.path)

case "--png":
  guard arguments.count == 2 || arguments.count == 4 else { fail(usage, code: 2) }
  var pixels = 1024
  if arguments.count == 4 {
    guard arguments[2] == "--size", let requested = Int(arguments[3]) else {
      fail("--size 后面要跟一个整数。\n\(usage)", code: 2)
    }
    pixels = requested
  }
  guard pixels >= 16, pixels <= 1024, pixels.nonzeroBitCount == 1 else {
    fail("--size 要在 16…1024 之间、且是 2 的幂，收到 \(pixels)")
  }
  let url = URL(fileURLWithPath: arguments[1])
  _ = directory(url.deletingLastPathComponent().path)
  writePNG(pixels: pixels, to: url)
  print(url.path)

default:
  guard arguments.count == 1 else { fail(usage, code: 2) }
  let output = URL(fileURLWithPath: first)
  guard output.pathExtension.lowercased() == "icns" else {
    fail("要一个 .icns 路径（收到 \(output.path)）；只想要 PNG 就用 --iconset 或 --png。")
  }
  makeICNS(output: output)
  print(output.path)
}
