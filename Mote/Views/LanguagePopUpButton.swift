import AppKit

/// Keep the native pop-up cell (menu tracking, keyboard search and VoiceOver),
/// but seat it in the same capsule as the other toolbar controls.
class CapsulePopUpButton: NSPopUpButton {
    private var hovered = false {
        didSet { if oldValue != hovered { refreshChrome() } }
    }
    private var pressed = false
    private lazy var pointerHover = PointerHover(in: self) { [weak self] point in
        self?.hovered = point != nil
    }

    override init(frame: NSRect, pullsDown flag: Bool) {
        super.init(frame: frame, pullsDown: flag)
        isBordered = false
        wantsLayer = true
        controlSize = .small
        font = .systemFont(ofSize: NSFont.smallSystemFontSize, weight: .medium)
        (cell as? NSPopUpButtonCell)?.lineBreakMode = .byTruncatingTail
        _ = pointerHover
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    override var intrinsicContentSize: NSSize {
        NSSize(width: super.intrinsicContentSize.width + 12, height: 26)
    }
    override var alignmentRectInsets: NSEdgeInsets { .init() }
    override func viewWillMove(toWindow newWindow: NSWindow?) {
        pointerHover.reset()
        super.viewWillMove(toWindow: newWindow)
    }

    override func viewDidHide() {
        super.viewDidHide()
        pointerHover.reset()
    }

    override func mouseDown(with event: NSEvent) {
        pointerHover.reset()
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
