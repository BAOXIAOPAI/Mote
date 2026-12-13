import AppKit

/// Keep NSButton's native tracking, focus, keyboard equivalents and accessibility.
class IconPillButton: NSButton {
    var prominent = false { didSet { refreshChrome() } }
    var idleFill = false { didSet { refreshChrome() } }
    var isActive = false { didSet { refreshChrome() } }
    private var hovered = false {
        didSet { if oldValue != hovered { refreshChrome() } }
    }
    private var pressed = false
    private lazy var pointerHover = PointerHover(in: self) { [weak self] point in
        self?.hovered = point != nil
    }

    override init(frame: NSRect) {
        super.init(frame: frame)
        wantsLayer = true
        isBordered = false
        setButtonType(.momentaryPushIn)
        (cell as? NSButtonCell)?.highlightsBy = []
        _ = pointerHover
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    override func viewWillMove(toWindow newWindow: NSWindow?) {
        pointerHover.reset()
        super.viewWillMove(toWindow: newWindow)
    }

    override func viewDidHide() {
        super.viewDidHide()
        pointerHover.reset()
    }

    override func mouseDown(with event: NSEvent) {
        pressed = true
        refreshChrome()
        defer {
            pressed = false
            pointerHover.refresh()
            refreshChrome()
        }
        super.mouseDown(with: event)
    }

    override var isEnabled: Bool {
        didSet {
            if !isEnabled { pointerHover.reset() }
            refreshChrome()
        }
    }
    override func layout() { super.layout(); refreshChrome() }
    override func viewDidChangeEffectiveAppearance() { super.viewDidChangeEffectiveAppearance(); refreshChrome() }
    override func viewDidChangeBackingProperties() { super.viewDidChangeBackingProperties(); refreshChrome() }

    private func refreshChrome() {
        guard let layer else { return }
        layer.cornerCurve = .continuous
        layer.cornerRadius = min(bounds.width, bounds.height) / 2
        effectiveAppearance.performAsCurrentDrawingAppearance {
            let hasRestingFill = idleFill || isActive
            let opacity: CGFloat = !isEnabled ? (prominent || hasRestingFill ? 0.045 : 0)
                                   : pressed ? 0.19 : hovered ? 0.12 : hasRestingFill ? 0.065 : 0
            layer.backgroundColor = prominent && isEnabled
                ? NSColor.controlAccentColor.withAlphaComponent(pressed ? 0.75 : hovered ? 0.9 : 1).cgColor
                : NSColor(white: isDarkAppearance ? 1 : 0, alpha: opacity).cgColor
            if prominent { contentTintColor = isEnabled ? .alternateSelectedControlTextColor : .disabledControlTextColor }
        }
    }
}

/// NSButton with a closure target.
final class ActionButton: IconPillButton {
    private let handler: () -> Void

    init(image: NSImage, action: @escaping () -> Void) {
        self.handler = action
        super.init(frame: .zero)
        self.image = image
        wantsLayer = true
        target = self
        self.action = #selector(runHandler)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    @objc func runHandler() {
        playPressBounce()
        handler()
    }
}

/// Copy button that briefly flashes a checkmark on click.
final class CopyFeedbackButton: IconPillButton {
    private let handler: () -> Void
    private var resetTask: DispatchWorkItem?
    private let copyImage: NSImage?
    private let checkImage: NSImage?

    init(action: @escaping () -> Void) {
        self.handler = action
        self.copyImage = NSImage(systemSymbolName: "doc.on.doc", accessibilityDescription: nil)
        self.checkImage = NSImage(systemSymbolName: "checkmark.circle.fill", accessibilityDescription: nil)
        super.init(frame: .zero)
        image = copyImage
        imagePosition = .imageOnly
        isBordered = false
        contentTintColor = .labelColor
        symbolConfiguration = .init(pointSize: 13, weight: .regular)
        translatesAutoresizingMaskIntoConstraints = false
        wantsLayer = true
        target = self
        self.action = #selector(runCopy)
        // Lock the footprint so swapping copy↔checkmark (different symbol widths)
        // doesn't shift neighbouring items in the header stack.
        NSLayoutConstraint.activate([
            widthAnchor.constraint(equalToConstant: 24),
            heightAnchor.constraint(equalToConstant: 24),
        ])
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    @objc private func runCopy() {
        playPressBounce()
        handler()
        showCheckmark()
    }

    private func showCheckmark() {
        // Render the filled circle in green with a white check so the glyph carries its own
        // contrast instead of relying on the panel background.
        let config = NSImage.SymbolConfiguration(pointSize: 13, weight: .regular)
            .applying(.init(paletteColors: [.white, .systemGreen]))
        image = checkImage?.withSymbolConfiguration(config)
        resetTask?.cancel()
        let task = DispatchWorkItem { [weak self] in
            self?.image = self?.copyImage
            self?.contentTintColor = .labelColor
        }
        resetTask = task
        DispatchQueue.main.asyncAfter(deadline: .now() + 1, execute: task)
    }
}
