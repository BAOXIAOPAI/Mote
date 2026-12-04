import AppKit

extension NSView {
    var isDarkAppearance: Bool {
        effectiveAppearance.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua
    }

    var hairlineWidth: CGFloat { 1 / (window?.backingScaleFactor ?? NSScreen.main?.backingScaleFactor ?? 1) }

    func applySurfaceEdge(radius: CGFloat) {
        layer?.cornerCurve = .continuous
        layer?.cornerRadius = radius
        layer?.borderWidth = hairlineWidth
        let contrast = NSWorkspace.shared.accessibilityDisplayShouldIncreaseContrast
        layer?.borderColor = NSColor(white: isDarkAppearance ? 1 : 0,
                                     alpha: contrast ? 0.42 : (isDarkAppearance ? 0.15 : 0.11)).cgColor
    }
}

extension NSColor {
    static func lingoPillFill(isDark: Bool) -> NSColor {
        isDark ? NSColor(white: 1, alpha: 0.07) : NSColor(white: 0, alpha: 0.05)
    }
}

extension NSButton {
    func playPressBounce() {
        guard !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion else { return }
        wantsLayer = true
        guard let layer = self.layer else { return }
        let center = CGPoint(x: 0.5, y: 0.5)
        if layer.anchorPoint != center {
            let bounds = layer.bounds
            let dx = bounds.width * (center.x - layer.anchorPoint.x)
            let dy = bounds.height * (center.y - layer.anchorPoint.y)
            layer.anchorPoint = center
            layer.position = CGPoint(x: layer.position.x + dx, y: layer.position.y + dy)
        }
        let anim = CASpringAnimation(keyPath: "transform.scale")
        anim.fromValue = 0.94
        anim.toValue = 1.0
        anim.damping = 10
        anim.stiffness = 380
        anim.mass = 0.55
        anim.duration = anim.settlingDuration
        layer.add(anim, forKey: "pressBounce")
    }
}
