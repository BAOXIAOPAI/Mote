import AppKit

/// Keep the native pop-up cell (menu tracking, keyboard search and VoiceOver),
/// but seat it in the same capsule as the other toolbar controls.
class CapsulePopUpButton: NSPopUpButton {
    private var hovered = false
    private var pressed = false

    override init(frame: NSRect, pullsDown flag: Bool) {
        super.init(frame: frame, pullsDown: flag)
        isBordered = false
        wantsLayer = true
        controlSize = .small
        font = .systemFont(ofSize: NSFont.smallSystemFontSize, weight: .medium)
        (cell as? NSPopUpButtonCell)?.lineBreakMode = .byTruncatingTail
        addTrackingArea(NSTrackingArea(rect: .zero, options: [.activeAlways, .inVisibleRect, .mouseEnteredAndExited], owner: self))
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    override var intrinsicContentSize: NSSize {
        NSSize(width: super.intrinsicContentSize.width + 12, height: 26)
    }
    override var alignmentRectInsets: NSEdgeInsets { .init() }
    override func mouseEntered(with event: NSEvent) { hovered = true; refreshChrome() }
    override func mouseExited(with event: NSEvent) { hovered = false; refreshChrome() }
    override func mouseDown(with event: NSEvent) {
        pressed = true; refreshChrome()
        defer { pressed = false; refreshChrome() }
        super.mouseDown(with: event)
    }
    override func layout() { super.layout(); refreshChrome() }
    override func viewDidChangeEffectiveAppearance() { super.viewDidChangeEffectiveAppearance(); refreshChrome() }
    override func viewDidChangeBackingProperties() { super.viewDidChangeBackingProperties(); refreshChrome() }

    private func refreshChrome() {
        applySurfaceEdge(radius: bounds.height / 2)
        layer?.backgroundColor = NSColor(white: isDarkAppearance ? 1 : 0,
                                         alpha: pressed ? 0.16 : hovered ? 0.11 : 0.055).cgColor
    }
}

/// NSPopUpButton for picking a `SupportedLanguage`, driven by a closure.
final class LanguagePopUpButton: CapsulePopUpButton {
    var onSelect: ((SupportedLanguage) -> Void)?

    private let languages: [SupportedLanguage]

    init(languages: [SupportedLanguage]) {
        self.languages = languages
        super.init(frame: .zero, pullsDown: false)
        translatesAutoresizingMaskIntoConstraints = false

        removeAllItems()
        for lang in languages {
            addItem(withTitle: lang.displayName)
            lastItem?.representedObject = lang
        }
        target = self
        action = #selector(selectionChanged)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    func select(_ language: SupportedLanguage) {
        if let idx = languages.firstIndex(of: language) {
            selectItem(at: idx)
        }
    }

    @objc private func selectionChanged() {
        guard let item = selectedItem,
              let lang = item.representedObject as? SupportedLanguage else { return }
        onSelect?(lang)
    }
}
