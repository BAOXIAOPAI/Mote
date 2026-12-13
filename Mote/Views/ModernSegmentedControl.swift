import AppKit

/// Native keyboard/VoiceOver buttons on a single, equal-width capsule track.
final class ModernSegmentedControl: NSView {
    private static let unselectedLabelColor = NSColor(name: nil) { appearance in
        let dark = appearance.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua
        return NSColor(white: dark ? 0.78 : 0.28, alpha: 1)
    }

    var onSelectionChange: ((Int) -> Void)?
    var selectedSegment = 0 {
        didSet { if oldValue != selectedSegment { updateSelection(animated: true) } }
    }

    private let hover = NSView()
    private let selection = NSView()
    private var buttons: [NSButton] = []
    private lazy var pointerHover = PointerHover(in: self) { [weak self] point in
        self?.updateHover(at: point)
    }

    init(labels: [String]) {
        super.init(frame: .zero)
        wantsLayer = true
        hover.wantsLayer = true
        hover.isHidden = true
        addSubview(hover)
        selection.wantsLayer = true
        addSubview(selection)
        for (index, label) in labels.enumerated() {
            let button = NSButton(frame: .zero)
            button.setButtonType(.momentaryPushIn)
            button.isBordered = false
            (button.cell as? NSButtonCell)?.highlightsBy = []
            button.title = label
            button.tag = index
            button.target = self
            button.action = #selector(selectButton(_:))
            button.setAccessibilityLabel(label)
            button.setAccessibilityRole(.radioButton)
            addSubview(button)
            buttons.append(button)
        }
        setAccessibilityRole(.radioGroup)
        _ = pointerHover
        updateSelection(animated: false)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    @objc private func selectButton(_ button: NSButton) {
        guard selectedSegment != button.tag else { return }
        selectedSegment = button.tag
        onSelectionChange?(button.tag)
    }

    override func viewWillMove(toWindow newWindow: NSWindow?) {
        pointerHover.reset()
        super.viewWillMove(toWindow: newWindow)
    }

    override func viewDidHide() {
        super.viewDidHide()
        pointerHover.reset()
    }

    override var intrinsicContentSize: NSSize { NSSize(width: NSView.noIntrinsicMetric, height: 30) }
    override var wantsUpdateLayer: Bool { true }
    override func updateLayer() {
        let dark = isDarkAppearance
        applySurfaceEdge(radius: bounds.height / 2)
        layer?.backgroundColor = NSColor(white: dark ? 1 : 0, alpha: dark ? 0.08 : 0.075).cgColor

        hover.layer?.cornerCurve = .continuous
        hover.layer?.cornerRadius = max(0, bounds.height - 6) / 2
        hover.layer?.backgroundColor = NSColor(white: dark ? 1 : 0, alpha: dark ? 0.06 : 0.045).cgColor

        selection.layer?.cornerCurve = .continuous
        selection.layer?.cornerRadius = hover.layer?.cornerRadius ?? 0
        selection.layer?.backgroundColor = NSColor(white: 1, alpha: dark ? 0.24 : 1).cgColor
        selection.layer?.borderWidth = dark ? hairlineWidth : 0
        selection.layer?.borderColor = NSColor(white: 1, alpha: 0.19).cgColor
        selection.layer?.shadowColor = NSColor.black.cgColor
        selection.layer?.shadowOpacity = dark ? 0 : 0.14
        selection.layer?.shadowRadius = 2
        selection.layer?.shadowOffset = CGSize(width: 0, height: -1)
    }
    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        needsDisplay = true
    }
    override func viewDidChangeBackingProperties() {
        super.viewDidChangeBackingProperties()
        needsDisplay = true
    }
    override func layout() {
        super.layout()
        let track = bounds.insetBy(dx: 3, dy: 3)
        let width = max(0, track.width / CGFloat(max(buttons.count, 1)))
        for (index, button) in buttons.enumerated() {
            button.frame = NSRect(x: track.minX + CGFloat(index) * width, y: track.minY,
                                  width: width, height: max(0, track.height))
        }
        moveSelection(animated: false)
        pointerHover.refresh()
        needsDisplay = true
    }

    private func updateHover(at point: NSPoint?) {
        guard let point, let button = buttons.first(where: { $0.frame.contains(point) }),
              button.tag != selectedSegment else {
            hover.isHidden = true
            return
        }
        hover.frame = button.frame.insetBy(dx: 1, dy: 0)
        hover.isHidden = false
    }

    private func updateSelection(animated: Bool) {
        for (index, button) in buttons.enumerated() {
            let selected = index == selectedSegment
            button.font = .systemFont(ofSize: 12, weight: selected ? .semibold : .regular)
            button.contentTintColor = selected ? .labelColor : Self.unselectedLabelColor
            button.setAccessibilityValue(selected ? 1 : 0)
        }
        moveSelection(animated: animated)
        pointerHover.refresh()
    }

    private func moveSelection(animated: Bool) {
        selection.isHidden = !buttons.indices.contains(selectedSegment)
        guard !selection.isHidden else { return }
        let target = buttons[selectedSegment].frame
        if animated && !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion {
            NSAnimationContext.runAnimationGroup { context in
                context.duration = 0.16
                context.timingFunction = CAMediaTimingFunction(name: .easeOut)
                selection.animator().frame = target
            }
        } else {
            selection.frame = target
        }
    }
}
