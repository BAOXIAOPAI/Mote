import AppKit

/// Native keyboard/VoiceOver buttons on a single, equal-width capsule track.
final class ModernSegmentedControl: NSView {
    var onSelectionChange: ((Int) -> Void)?
    var selectedSegment = 0 {
        didSet { if oldValue != selectedSegment { updateSelection(animated: true) } }
    }

    private let selection = NSView()
    private var buttons: [IconPillButton] = []

    init(labels: [String]) {
        super.init(frame: .zero)
        wantsLayer = true
        selection.wantsLayer = true
        addSubview(selection)
        for (index, label) in labels.enumerated() {
            let button = IconPillButton()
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
        updateSelection(animated: false)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    @objc private func selectButton(_ button: NSButton) {
        guard selectedSegment != button.tag else { return }
        selectedSegment = button.tag
        onSelectionChange?(button.tag)
    }

    override var intrinsicContentSize: NSSize { NSSize(width: NSView.noIntrinsicMetric, height: 30) }
    override var wantsUpdateLayer: Bool { true }
    override func updateLayer() {
        applySurfaceEdge(radius: bounds.height / 2)
        layer?.backgroundColor = NSColor.lingoPillFill(isDark: isDarkAppearance).cgColor
        selection.applySurfaceEdge(radius: selection.bounds.height / 2)
        selection.layer?.backgroundColor = NSColor(white: 1, alpha: isDarkAppearance ? 0.17 : 0.8).cgColor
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
        updateSelection(animated: false)
        needsDisplay = true
    }
    private func updateSelection(animated: Bool) {
        guard buttons.indices.contains(selectedSegment) else { return }
        for (index, button) in buttons.enumerated() {
            let selected = index == selectedSegment
            button.font = .systemFont(ofSize: 12, weight: selected ? .semibold : .regular)
            button.contentTintColor = selected ? .labelColor : .secondaryLabelColor
            button.setAccessibilityValue(selected ? 1 : 0)
        }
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
