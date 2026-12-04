import AppKit

/// Flipped container so engine rows lay out top-to-bottom by their `frame.y`.
final class FlippedListContainer: NSView {
    override var isFlipped: Bool { true }
}

final class EngineRowView: NSView {
    private(set) var engine: TranslationEngineType?
    var isLastRow: Bool = false {
        didSet {
            guard oldValue != isLastRow else { return }
            needsDisplay = true
        }
    }

    private let checkbox = NSButton()
    private let iconView = NSImageView()
    private let label = NSTextField(labelWithString: "")
    private let handleView = NSImageView()
    private let configureButton = IconPillButton()
    private var labelToConfigureConstraint: NSLayoutConstraint!

    private var onToggle: (() -> Void)?
    private var onDragHandleMouseDown: ((NSEvent) -> Void)?

    init() {
        super.init(frame: .zero)
        wantsLayer = true
        setup()
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    private func setup() {
        checkbox.setButtonType(.switch)
        checkbox.title = ""
        // Match the Launch-at-Login checkbox at the top of the Settings tab
        // so the two checkbox styles read as the same control.
        checkbox.controlSize = .small
        checkbox.target = self
        checkbox.action = #selector(checkboxClicked)
        checkbox.translatesAutoresizingMaskIntoConstraints = false

        handleView.image = NSImage(systemSymbolName: "line.3.horizontal", accessibilityDescription: nil)
        handleView.symbolConfiguration = .init(pointSize: 10, weight: .regular)
        handleView.contentTintColor = .secondaryLabelColor
        handleView.translatesAutoresizingMaskIntoConstraints = false

        iconView.symbolConfiguration = .init(pointSize: 14, weight: .regular)
        iconView.contentTintColor = .labelColor
        iconView.translatesAutoresizingMaskIntoConstraints = false

        label.font = .preferredFont(forTextStyle: .body)
        label.lineBreakMode = .byTruncatingTail
        label.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        label.translatesAutoresizingMaskIntoConstraints = false

        addSubview(checkbox)
        addSubview(handleView)
        addSubview(iconView)
        addSubview(label)

        configureButton.title = String(localized: "Configure…")
        configureButton.idleFill = true
        configureButton.controlSize = .small
        configureButton.target = self
        configureButton.action = #selector(configureAITranslation)
        configureButton.setAccessibilityLabel(String(localized: "Configure AI Translation"))
        configureButton.translatesAutoresizingMaskIntoConstraints = false
        addSubview(configureButton)
        labelToConfigureConstraint = label.trailingAnchor.constraint(lessThanOrEqualTo: configureButton.leadingAnchor, constant: -8)

        NSLayoutConstraint.activate([
            checkbox.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 10),
            checkbox.centerYAnchor.constraint(equalTo: centerYAnchor),

            handleView.leadingAnchor.constraint(equalTo: checkbox.trailingAnchor, constant: 8),
            handleView.centerYAnchor.constraint(equalTo: centerYAnchor),
            handleView.widthAnchor.constraint(equalToConstant: 16),
            handleView.heightAnchor.constraint(equalToConstant: 16),

            iconView.leadingAnchor.constraint(equalTo: handleView.trailingAnchor, constant: 10),
            iconView.centerYAnchor.constraint(equalTo: centerYAnchor),
            iconView.widthAnchor.constraint(equalToConstant: 16),
            iconView.heightAnchor.constraint(equalToConstant: 16),

            label.leadingAnchor.constraint(equalTo: iconView.trailingAnchor, constant: 8),
            label.centerYAnchor.constraint(equalTo: centerYAnchor),
            label.trailingAnchor.constraint(lessThanOrEqualTo: trailingAnchor, constant: -10),
            configureButton.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -10),
            configureButton.centerYAnchor.constraint(equalTo: centerYAnchor),
            configureButton.heightAnchor.constraint(equalToConstant: 26),
            configureButton.widthAnchor.constraint(greaterThanOrEqualToConstant: 80),
        ])
    }

    func configure(
        engine: TranslationEngineType,
        isEnabled: Bool,
        canToggleOff: Bool,
        onToggle: @escaping () -> Void,
        onDragHandleMouseDown: @escaping (NSEvent) -> Void
    ) {
        self.engine = engine
        self.onToggle = onToggle
        self.onDragHandleMouseDown = onDragHandleMouseDown
        iconView.image = NSImage(systemSymbolName: engine.iconName, accessibilityDescription: nil)
        label.stringValue = engine.displayName
        checkbox.setAccessibilityLabel(engine.displayName)
        checkbox.state = isEnabled ? .on : .off
        configureButton.isHidden = engine != .ai
        labelToConfigureConstraint.isActive = engine == .ai
        // "At least one engine must stay on": when the checkbox represents the
        // only enabled engine, disable it so the user can't uncheck it. Rows
        // that are already off stay enabled so the user can turn them on.
        checkbox.isEnabled = !isEnabled || canToggleOff
    }

    @objc private func checkboxClicked() { onToggle?() }

    @objc private func configureAITranslation() { AITranslationSettingsViewController.show() }

    /// Keep clicks on controls out of the whole-row drag tracking loop.
    override func hitTest(_ point: NSPoint) -> NSView? {
        let local = convert(point, from: superview)
        if checkbox.frame.contains(local) || (!configureButton.isHidden && configureButton.frame.contains(local)) {
            return super.hitTest(point)
        }
        // Only claim the hit when the point is actually inside our bounds —
        // a flipped parent can ask hitTest for points outside this row.
        return bounds.contains(local) ? self : nil
    }

    override func mouseDown(with event: NSEvent) {
        onDragHandleMouseDown?(event)
    }

    func beginDragVisual() {
        layer?.shadowColor = NSColor.black.cgColor
        layer?.shadowOpacity = 0.2
        layer?.shadowOffset = NSSize(width: 0, height: -2)
        layer?.shadowRadius = 6
    }

    func endDragVisual() {
        layer?.shadowOpacity = 0
    }

    override func draw(_ dirtyRect: NSRect) {
        super.draw(dirtyRect)
        guard !isLastRow else { return }
        let line = NSRect(x: 12, y: 0, width: max(0, bounds.width - 24), height: 1 / (window?.backingScaleFactor ?? 1))
        NSColor.separatorColor.setFill()
        line.fill()
    }
}
