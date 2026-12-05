import AppKit
import Testing
@testable import LightAIBar

@MainActor
struct MoteIconTests {
    @Test func sharedGlyphPreservesBubbleTailAndCutouts() {
        let glyph = MoteIcon.glyph()
        #expect(glyph.contains(CGPoint(x: 2, y: 8)))
        #expect(glyph.contains(CGPoint(x: 4.5, y: 15)))
        #expect(!glyph.contains(CGPoint(x: 0, y: 0)))
        #expect(!glyph.contains(CGPoint(x: 7, y: 8)))
        #expect(!glyph.contains(CGPoint(x: 11.3, y: 9.9)))
        #expect(glyph.boundingBoxOfPath.minX == 1)
        #expect(glyph.boundingBoxOfPath.maxY == 16.8)
    }

    @Test func statusIconIsAccessibleTemplateAtNativeAndRetinaScale() throws {
        _ = NSApplication.shared
        let image = StatusBarController.makeStatusIcon()
        #expect(image.isTemplate)
        #expect(image.size == NSSize(width: 18, height: 18))
        #expect(image.accessibilityDescription == "Mote")
        // 模板只携带 alpha 遮罩，颜色交给系统；不再依赖外部 PDF 或位图回退。
        for name in [NSAppearance.Name.aqua, .darkAqua] {
            let appearance = try #require(NSAppearance(named: name))
            for scale in [1, 2] {
                let pixels = 18 * scale
                let bitmap = try #require(NSBitmapImageRep(
                    bitmapDataPlanes: nil, pixelsWide: pixels, pixelsHigh: pixels,
                    bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true,
                    isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0))
                let context = try #require(NSGraphicsContext(bitmapImageRep: bitmap))
                NSGraphicsContext.saveGraphicsState()
                NSGraphicsContext.current = context
                context.cgContext.scaleBy(x: CGFloat(scale), y: CGFloat(scale))
                appearance.performAsCurrentDrawingAppearance {
                    image.draw(in: NSRect(x: 0, y: 0, width: 18, height: 18))
                }
                NSGraphicsContext.restoreGraphicsState()
                let opaquePixels = (0..<pixels).reduce(0) { count, y in
                    count + (0..<pixels).filter { x in
                        (bitmap.colorAt(x: x, y: y)?.alphaComponent ?? 0) > 0.5
                    }.count
                }
                #expect(opaquePixels > pixels * pixels / 3)
                #expect(opaquePixels < pixels * pixels * 3 / 4)
                #expect(bitmap.colorAt(x: 0, y: 0)?.alphaComponent == 0)
            }
        }
    }
}
