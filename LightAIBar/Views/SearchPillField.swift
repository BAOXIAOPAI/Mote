import AppKit

/// Search-field stand-in: translucent rounded pill + magnifier glyph + a
/// borderless NSTextField. Same silhouette as `NSSearchField` but the fill
/// blends with the popover's vibrancy instead of drawing an opaque white card.
final class SearchPillField: NSView, NSTextFieldDelegate {
    var onTextChange: ((String) -> Void)?

    /// Raw placeholder text. Actual `placeholderAttributedString` is re-rendered
    /// on every appearance change so the color tracks light/dark without
    /// relying on vibrancy (which we've disabled on this subtree).
    private var _placeholderText: String?

    var placeholderString: String? {
        get { _placeholderText }
        set {
            _placeholderText = newValue
            refreshPlaceholder()
        }
    }

    private func refreshPlaceholder() {
        guard let s = _placeholderText else {
            textField.placeholderAttributedString = nil
            textField.placeholderString = nil
            return
        }
        // With vibrancy disabled, `tertiaryLabelColor` resolves to its raw
        // baseline, which is so light on a dark popover that the hint reads as
        // bright white. Pick an explicit, appearance-aware gray that sits in
        // roughly the same spot vibrancy used to land `tertiaryLabelColor`.
        let isDark = isDarkAppearance
        let color: NSColor = isDark
            ? NSColor(white: 1, alpha: 0.30)
            : NSColor(white: 0, alpha: 0.30)
        textField.placeholderAttributedString = NSAttributedString(
            string: s,
            attributes: [
                .foregroundColor: color,
                .font: NSFont.systemFont(ofSize: NSFont.systemFontSize),
            ]
        )
    }

    private let textField = PillTextField()
    private let icon = NSImageView()

    /// Popovers with `NSVisualEffectView` material apply vibrancy remapping to
    /// any descendant that opts in. The field editor shared by `NSTextField`
    /// opts in, which tints `insertionPointColor` toward a vibrancy-mapped
    /// accent (reading as purple on a blue-accent system). Opt this subtree
    /// out so the caret renders straight from `controlAccentColor`.
    override var allowsVibrancy: Bool { false }

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        wantsLayer = true
        layer?.cornerRadius = 11
        layer?.cornerCurve = .continuous

        icon.image = NSImage(systemSymbolName: "magnifyingglass", accessibilityDescription: nil)
        icon.contentTintColor = .secondaryLabelColor
        icon.symbolConfiguration = .init(pointSize: 12, weight: .regular)
        icon.translatesAutoresizingMaskIntoConstraints = false

        textField.isBordered = false
        textField.drawsBackground = false
        textField.focusRingType = .none
        textField.font = .systemFont(ofSize: NSFont.systemFontSize)
        textField.delegate = self
        textField.translatesAutoresizingMaskIntoConstraints = false

        addSubview(icon)
        addSubview(textField)

        NSLayoutConstraint.activate([
            heightAnchor.constraint(equalToConstant: 22),
            icon.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 8),
            icon.centerYAnchor.constraint(equalTo: centerYAnchor),
            icon.widthAnchor.constraint(equalToConstant: 14),
            icon.heightAnchor.constraint(equalToConstant: 14),
            textField.leadingAnchor.constraint(equalTo: icon.trailingAnchor, constant: 4),
            textField.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -8),
            textField.centerYAnchor.constraint(equalTo: centerYAnchor),
        ])
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    override func updateLayer() {
        super.updateLayer()
        let isDark = isDarkAppearance
        layer?.backgroundColor = NSColor.lingoPillFill(isDark: isDark).cgColor
    }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        needsDisplay = true
        refreshPlaceholder()
    }

    /// Clicking on the pill's background (outside the text field proper) should
    /// still focus the input, the way the native search-field bezel behaves.
    override func mouseDown(with event: NSEvent) {
        window?.makeFirstResponder(textField)
        tintInsertionPoint()
    }

    /// Programmatically take focus, matching the click path. Used when the
    /// History tab becomes active so the search field is ready to accept
    /// typing without the user clicking first. Pulls the caret to the end
    /// of the current query instead of the select-all that AppKit applies
    /// by default when the field editor gains focus, so typing appends
    /// rather than replaces.
    func focusField() {
        guard let window, window.makeFirstResponder(textField) else { return }
        tintInsertionPoint()
        if let editor = textField.currentEditor() {
            let length = (textField.stringValue as NSString).length
            editor.selectedRange = NSRange(location: length, length: 0)
        }
    }

    func controlTextDidChange(_ notification: Notification) {
        onTextChange?(textField.stringValue)
    }

    func controlTextDidBeginEditing(_ notification: Notification) {
        tintInsertionPoint()
    }

    /// NSTextField's field editor, when hosted inside a popover's vibrancy
    /// material, ends up rendering its insertion caret in a tinted variant of
    /// `controlAccentColor` (reading as purple on a standard blue accent)
    /// instead of the straight accent color that NSTextView uses in the
    /// Translate tab. Pinning the color explicitly brings the two carets back
    /// in sync — dispatched to the next runloop tick because AppKit re-applies
    /// its own color after the focus hand-off completes.
    private func tintInsertionPoint() {
        DispatchQueue.main.async { [weak self] in
            guard let self else { return }
            if let editor = self.textField.currentEditor() as? NSTextView {
                editor.insertionPointColor = .controlAccentColor
            }
        }
    }
}

/// NSTextField subclass whose field editor opts out of vibrancy remapping, so
/// the shared editor's caret/selection colors match other plain text views in
/// the app even when hosted inside a `NSVisualEffectView` popover.
private final class PillTextField: NSTextField {
    override var allowsVibrancy: Bool { false }
}
