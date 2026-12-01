import AppKit

/// NSButton with a closure target.
final class ActionButton: NSButton {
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
final class CopyFeedbackButton: NSButton {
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
        bezelStyle = .regularSquare
        contentTintColor = .labelColor
        symbolConfiguration = .init(pointSize: 13, weight: .regular)
        translatesAutoresizingMaskIntoConstraints = false
        wantsLayer = true
        target = self
        self.action = #selector(runCopy)
        // Lock the footprint so swapping copy↔checkmark (different symbol widths)
        // doesn't shift neighbouring items in the header stack.
        NSLayoutConstraint.activate([
            widthAnchor.constraint(equalToConstant: 18),
            heightAnchor.constraint(equalToConstant: 18),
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
