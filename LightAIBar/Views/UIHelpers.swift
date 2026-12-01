import AppKit

extension NSView {
    var isDarkAppearance: Bool {
        effectiveAppearance.bestMatch(from: [.darkAqua, .vibrantDark]) != nil
    }
}

extension NSColor {
    static func lingoPillFill(isDark: Bool) -> NSColor {
        isDark ? NSColor(white: 1, alpha: 0.07) : NSColor(white: 0, alpha: 0.05)
    }
}

extension NSButton {
    func playPressBounce() {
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
        anim.fromValue = 0.7
        anim.toValue = 1.0
        anim.damping = 10
        anim.stiffness = 380
        anim.mass = 0.55
        anim.duration = anim.settlingDuration
        layer.add(anim, forKey: "pressBounce")
    }
}
