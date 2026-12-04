import AppKit

/// A nonactivating, menu-bar-anchored panel that can remain visible while pinned.
@MainActor
final class StatusBarPopoverPanel: NSPanel {
    private var anchorScreenX: CGFloat?
    private let contentContainer = PanelContentSurface()
    private let rootContentVC: NSViewController

    init(contentViewController: NSViewController) {
        self.rootContentVC = contentViewController
        super.init(
            contentRect: NSRect(x: 0, y: 0, width: 340, height: 260),
            styleMask: [.nonactivatingPanel, .borderless, .fullSizeContentView],
            backing: .buffered,
            defer: false
        )

        isFloatingPanel = true
        level = .statusBar
        hidesOnDeactivate = false
        isMovable = false
        isReleasedWhenClosed = false
        backgroundColor = .clear
        isOpaque = false
        hasShadow = true
        animationBehavior = .none

        let material: NSView
        if #available(macOS 26.0, *) {
            material = Self.glass(embedding: contentContainer)
        } else {
            let effect = NSVisualEffectView()
            effect.material = .popover
            effect.blendingMode = .behindWindow
            effect.state = .active
            effect.wantsLayer = true
            effect.layer?.cornerCurve = .continuous
            effect.layer?.cornerRadius = PanelContentSurface.radius
            effect.layer?.masksToBounds = true
            effect.addSubview(contentContainer)
            material = effect
        }
        contentView = material
        contentContainer.translatesAutoresizingMaskIntoConstraints = false
        NSLayoutConstraint.activate([
            contentContainer.topAnchor.constraint(equalTo: material.topAnchor),
            contentContainer.bottomAnchor.constraint(equalTo: material.bottomAnchor),
            contentContainer.leadingAnchor.constraint(equalTo: material.leadingAnchor),
            contentContainer.trailingAnchor.constraint(equalTo: material.trailingAnchor),
        ])

        embed(contentViewController)
    }

    @available(macOS 26.0, *)
    private static func glass(embedding content: NSView) -> NSView {
        let glass = NSGlassEffectView()
        glass.style = .regular
        glass.cornerRadius = PanelContentSurface.radius
        glass.contentView = content
        return glass
    }

    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { false }

    override func cancelOperation(_ sender: Any?) {
        if SharedEnvironment.shared.appState.isPanelPinned { return }
        close()
    }

    /// ⌘W is an explicit user action — close unconditionally, the same as
    /// clicking the menu bar icon or firing the global shortcut. The pin lock
    /// only suppresses *implicit* auto-close (click-outside, Esc).
    ///
    /// ⌘C with no active selection on the Translation tab routes to the
    /// translation VC's "copy whole output" path so users don't have to
    /// reach for the output's copy button. A real selection still wins.
    override func performKeyEquivalent(with event: NSEvent) -> Bool {
        let cmd = event.modifierFlags.intersection(.deviceIndependentFlagsMask) == .command
        if cmd, event.keyCode == 36 || event.keyCode == 76,
           let main = rootContentVC as? MainContentViewController,
           main.handleSubmitShortcut() {
            return true
        }
        if cmd, event.charactersIgnoringModifiers == "w" {
            close()
            return true
        }
        if cmd, event.charactersIgnoringModifiers == "c",
           let main = rootContentVC as? MainContentViewController,
           main.handleGlobalCopyShortcut() {
            return true
        }
        return super.performKeyEquivalent(with: event)
    }

    private func embed(_ vc: NSViewController) {
        let child = vc.view
        child.translatesAutoresizingMaskIntoConstraints = false
        contentContainer.addSubview(child)
        NSLayoutConstraint.activate([
            child.topAnchor.constraint(equalTo: contentContainer.topAnchor),
            child.bottomAnchor.constraint(equalTo: contentContainer.bottomAnchor),
            child.leadingAnchor.constraint(equalTo: contentContainer.leadingAnchor),
            child.trailingAnchor.constraint(equalTo: contentContainer.trailingAnchor),
        ])
    }

    func anchor(below rect: NSRect, gap: CGFloat = 5) {
        anchorScreenX = rect.midX
        let width = frame.width
        let desiredX = rect.midX - width / 2
        let screen = NSScreen.screens.first { $0.frame.contains(NSPoint(x: rect.midX, y: rect.midY)) }
        let topLeftX = screen.map { max($0.visibleFrame.minX, min(desiredX, $0.visibleFrame.maxX - width)) } ?? desiredX
        let topLeftY = rect.minY - gap
        setFrameTopLeftPoint(NSPoint(x: topLeftX, y: topLeftY))
    }

    func setPreferredContentSize(_ size: NSSize) {
        // `setContentSize` pins the frame's bottom-left origin, so shrinking
        // (e.g. History → Translate tab switch) drops the top edge away from
        // the status icon. Keep its original center even if the screen edge clamps us.
        let visible = screen?.visibleFrame
        let desiredX = (anchorScreenX ?? frame.midX) - size.width / 2
        let x = visible.map { max($0.minX, min(desiredX, $0.maxX - size.width)) } ?? desiredX
        let topLeft = NSPoint(x: x, y: frame.maxY)
        setContentSize(size)
        setFrameTopLeftPoint(topLeft)
    }
}

private final class PanelContentSurface: SurfaceCardView {
    static let radius: CGFloat = 18
    init() { super.init(radius: Self.radius) }

    override func updateLayer() {
        applySurfaceEdge(radius: Self.radius)
        layer?.masksToBounds = true
    }
}
