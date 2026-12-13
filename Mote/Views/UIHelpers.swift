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

/// Tracking areas give immediate feedback. While hovered, recheck the live pointer
/// in case AppKit drops an exit during a drag, a layout change or window tracking.
@MainActor
final class PointerHover: NSObject {
    private weak var view: NSView?
    private let update: (NSPoint?) -> Void
    private var timer: Timer?

    init(in view: NSView, update: @escaping (NSPoint?) -> Void) {
        self.view = view
        self.update = update
        super.init()
        view.addTrackingArea(NSTrackingArea(rect: .zero, options: [
            .activeInKeyWindow, .inVisibleRect, .mouseEnteredAndExited, .mouseMoved,
        ], owner: self))
    }

    // NSObject 不继承 NSResponder 的 ObjC 名称；必须显式匹配 NSTrackingArea 的分发 selector。
    @objc(mouseEntered:) func mouseEntered(with event: NSEvent) { refresh() }
    @objc(mouseMoved:) func mouseMoved(with event: NSEvent) { refresh() }
    @objc(mouseExited:) func mouseExited(with event: NSEvent) { reset() }

    func refresh() {
        guard let view, let window = view.window, window.isKeyWindow, window.isVisible,
              !view.isHiddenOrHasHiddenAncestor, (view as? NSControl)?.isEnabled != false else {
            reset()
            return
        }
        let point = view.convert(window.mouseLocationOutsideOfEventStream, from: nil)
        guard view.visibleRect.contains(point) else {
            reset()
            return
        }
        if timer == nil {
            let notifications = NotificationCenter.default
            notifications.addObserver(self, selector: #selector(windowStoppedTracking(_:)), name: NSWindow.didResignKeyNotification, object: window)
            notifications.addObserver(self, selector: #selector(windowStoppedTracking(_:)), name: NSWindow.willCloseNotification, object: window)
            let timer = Timer(timeInterval: 1.0 / 30, repeats: true) { [weak self] timer in
                guard let self else {
                    timer.invalidate()
                    return
                }
                MainActor.assumeIsolated { self.refresh() }
            }
            self.timer = timer
            RunLoop.main.add(timer, forMode: .common)
        }
        update(point)
    }

    @objc private func windowStoppedTracking(_ notification: Notification) { reset() }

    func reset() {
        guard let timer else { return }
        timer.invalidate()
        self.timer = nil
        NotificationCenter.default.removeObserver(self)
        update(nil)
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
