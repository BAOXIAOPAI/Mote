import AppKit

// Original vector artwork. Regenerate every app-icon size from the same geometry.
func drawMark(color: NSColor, sparkColor: NSColor) {
    color.setStroke()
    let letter = NSBezierPath()
    letter.move(to: NSPoint(x: 285, y: 278))
    letter.line(to: NSPoint(x: 453, y: 704))
    letter.line(to: NSPoint(x: 621, y: 278))
    letter.lineWidth = 66
    letter.lineCapStyle = .round
    letter.lineJoinStyle = .round
    letter.stroke()
    let bar = NSBezierPath()
    bar.move(to: NSPoint(x: 347, y: 428)); bar.line(to: NSPoint(x: 559, y: 428))
    bar.lineWidth = 57; bar.lineCapStyle = .round; bar.stroke()
    sparkColor.setFill()
    let spark = NSBezierPath()
    spark.move(to: NSPoint(x: 716, y: 798))
    spark.curve(to: NSPoint(x: 819, y: 689), controlPoint1: NSPoint(x: 730, y: 719), controlPoint2: NSPoint(x: 741, y: 704))
    spark.curve(to: NSPoint(x: 716, y: 580), controlPoint1: NSPoint(x: 741, y: 674), controlPoint2: NSPoint(x: 730, y: 659))
    spark.curve(to: NSPoint(x: 613, y: 689), controlPoint1: NSPoint(x: 702, y: 659), controlPoint2: NSPoint(x: 691, y: 674))
    spark.curve(to: NSPoint(x: 716, y: 798), controlPoint1: NSPoint(x: 691, y: 704), controlPoint2: NSPoint(x: 702, y: 719))
    spark.close(); spark.fill()
}
func render(size: Int, to url: URL) throws {
    let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: size, pixelsHigh: size,
        bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
        colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)!
    NSGraphicsContext.saveGraphicsState()
    NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: rep)
    let transform = NSAffineTransform(); transform.scale(by: CGFloat(size) / 1024); transform.concat()
    let tile = NSBezierPath(roundedRect: NSRect(x: 80, y: 80, width: 864, height: 864), xRadius: 190, yRadius: 190)
    let gradient = NSGradient(starting: NSColor(srgbRed: 0.025, green: 0.19, blue: 0.25, alpha: 1),
                              ending: NSColor(srgbRed: 0.08, green: 0.62, blue: 0.63, alpha: 1))!
    gradient.draw(in: tile, angle: 55)
    NSColor.white.withAlphaComponent(0.18).setStroke(); tile.lineWidth = 3; tile.stroke()
    drawMark(color: .white, sparkColor: NSColor(srgbRed: 0.96, green: 0.88, blue: 0.54, alpha: 1))
    NSGraphicsContext.restoreGraphicsState()
    try rep.representation(using: .png, properties: [:])!.write(to: url)
}
let root = URL(fileURLWithPath: FileManager.default.currentDirectoryPath)
let assets = root.appendingPathComponent("LightAIBar/Assets.xcassets/AppIcon.appiconset")
let iconset = root.appendingPathComponent("work/LightAIBar.iconset")
try FileManager.default.createDirectory(at: iconset, withIntermediateDirectories: true)
for size in [16, 32, 128, 256, 512] {
    for scale in [1, 2] {
        let name = "icon_\(size)x\(size)\(scale == 2 ? "@2x" : "").png"
        try render(size: size * scale, to: assets.appendingPathComponent(name))
        try render(size: size * scale, to: iconset.appendingPathComponent(name))
    }
}
try render(size: 256, to: root.appendingPathComponent("work/icon-preview.png"))
print("Generated app icons at 16–1024 px.")
