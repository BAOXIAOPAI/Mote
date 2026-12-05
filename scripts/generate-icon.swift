import Foundation

// 运行：swift scripts/generate-icon.swift
// 编译应用共用的 glyph()，不维护第二份路径；所有尺寸直接从矢量绘制，不缩放 PNG。
let root = URL(fileURLWithPath: #filePath).standardizedFileURL.deletingLastPathComponent().deletingLastPathComponent()
let fm = FileManager.default
let temporary = fm.temporaryDirectory.appendingPathComponent("mote-icon-\(UUID().uuidString)")
try fm.createDirectory(at: temporary, withIntermediateDirectories: true)
defer { try? fm.removeItem(at: temporary) }
let main = temporary.appendingPathComponent("main.swift")
try #"""
import AppKit

func flip(_ c: CGContext, _ h: CGFloat) { c.translateBy(x: 0, y: h); c.scaleBy(x: 1, y: -1) }

// 保留 A8 设计原稿的几何、渐变和阴影参数。
func drawApp(_ c: CGContext, _ px: CGFloat) {
    let s = px / 1024
    flip(c, px); c.scaleBy(x: s, y: s)
    c.saveGState()
    c.addPath(CGPath(roundedRect: CGRect(x: 100, y: 100, width: 824, height: 824), cornerWidth: 185, cornerHeight: 185, transform: nil)); c.clip()
    let cs = CGColorSpace(name: CGColorSpace.sRGB)!
    let g = CGGradient(colorsSpace: cs, colors: [CGColor(srgbRed: 0.173, green: 0.173, blue: 0.188, alpha: 1), CGColor(srgbRed: 0.016, green: 0.016, blue: 0.02, alpha: 1)] as CFArray, locations: [0, 1])!
    c.drawLinearGradient(g, start: CGPoint(x: 0, y: 100), end: CGPoint(x: 0, y: 924), options: [])
    c.restoreGState()
    c.setShadow(offset: CGSize(width: 0, height: -16 * s), blur: 40 * s, color: CGColor(gray: 0, alpha: 0.7))
    c.translateBy(x: 240, y: 240); c.scaleBy(x: 544 / 18, y: 544 / 18)
    c.addPath(MoteIcon.glyph()); c.setFillColor(CGColor(gray: 1, alpha: 1)); c.fillPath()
}

func png(_ url: URL, _ px: Int) throws {
    let c = CGContext(data: nil, width: px, height: px, bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
    drawApp(c, CGFloat(px))
    let data = NSBitmapImageRep(cgImage: c.makeImage()!).representation(using: .png, properties: [:])!
    try data.write(to: url)
}

let root = URL(fileURLWithPath: CommandLine.arguments[1])
let assets = root.appendingPathComponent("LightAIBar/Assets.xcassets/AppIcon.appiconset")
for base in [16, 32, 128, 256, 512] {
    for scale in [1, 2] {
        let name = "icon_\(base)x\(base)\(scale == 2 ? "@2x" : "").png"
        try png(assets.appendingPathComponent(name), base * scale)
    }
}
try png(root.appendingPathComponent("screenshots/icon.png"), 1024)
print("已从共享 A8 矢量源生成 Mote 图标（16–1024 px）和 screenshots/icon.png。")
"""#.write(to: main, atomically: true, encoding: .utf8)

func run(_ executable: String, _ arguments: [String]) throws {
    let process = Process()
    process.executableURL = URL(fileURLWithPath: executable)
    process.arguments = arguments
    try process.run()
    process.waitUntilExit()
    guard process.terminationStatus == 0 else { exit(process.terminationStatus) }
}
let binary = temporary.appendingPathComponent("generate-icon")
try run("/usr/bin/xcrun", ["swiftc", root.appendingPathComponent("LightAIBar/StatusBar/MoteIcon.swift").path,
                          main.path, "-o", binary.path])
try run(binary.path, [root.path])
