import AppKit
import KeyboardShortcuts

/// Quiet content surface over the panel material. Only the outer shell uses live glass.
class SurfaceCardView: NSView {
    private let radius: CGFloat

    init(radius: CGFloat = 16) {
        self.radius = radius
        super.init(frame: .zero)
        wantsLayer = true
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    override var wantsUpdateLayer: Bool { true }
    override func updateLayer() {
        applySurfaceEdge(radius: radius)
        layer?.backgroundColor = isDarkAppearance ? NSColor(white: 1, alpha: 0.065).cgColor
                                                  : NSColor(white: 1, alpha: 0.54).cgColor
    }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        needsDisplay = true
    }

    override func viewDidChangeBackingProperties() {
        super.viewDidChangeBackingProperties()
        needsDisplay = true
    }
}

/// Pill-shaped host for a plain `NSTextField`. Wraps the unbezeled field in
/// the same translucent rounded background used by `RecorderPillBox`, so the
/// timeout input visually matches the shortcut recorder.
final class PillFieldBox: SurfaceCardView {
    private let field: NSTextField

    init(field: NSTextField) {
        self.field = field
        super.init(radius: 11)
        translatesAutoresizingMaskIntoConstraints = false

        field.translatesAutoresizingMaskIntoConstraints = false
        addSubview(field)

        // Center the field's intrinsic-height frame in the pill instead of
        // stretching it to the pill's full 22pt: NSTextFieldCell anchors its
        // text to the top of the cell rect, so a stretched field draws its
        // digit above the pill's vertical center. The lessThanOrEqual cap
        // protects the pill's rounded ends if the intrinsic height ever
        // exceeds 22pt at a different control size.
        let heightCap = field.heightAnchor.constraint(lessThanOrEqualToConstant: 22)
        heightCap.priority = .required

        NSLayoutConstraint.activate([
            heightAnchor.constraint(equalToConstant: 22),
            field.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 6),
            field.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -6),
            field.centerYAnchor.constraint(equalTo: centerYAnchor),
            heightCap,
        ])
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    override var allowsVibrancy: Bool { false }

    /// Clicks on the pill padding focus the field, matching how a bezeled
    /// NSTextField's chrome normally captures a click.
    override func mouseDown(with event: NSEvent) {
        window?.makeFirstResponder(field)
    }
}

/// Pill-shaped host for `KeyboardShortcuts.RecorderCocoa`. The stock recorder
/// (an `NSSearchField` subclass) paints an opaque white bezel that fights the
/// popover's vibrancy material. We strip the bezel off the recorder and draw
/// our own translucent rounded background that matches the History tab's
/// search field, so the two controls read as the same visual style.
final class RecorderPillBox: SurfaceCardView {
    private let recorder: KeyboardShortcuts.RecorderCocoa

    init(recorder: KeyboardShortcuts.RecorderCocoa) {
        self.recorder = recorder
        super.init(radius: 11)
        translatesAutoresizingMaskIntoConstraints = false

        recorder.isBezeled = false
        recorder.isBordered = false
        recorder.drawsBackground = false
        recorder.focusRingType = .none
        recorder.controlSize = .small
        recorder.font = .systemFont(ofSize: NSFont.smallSystemFontSize)
        recorder.translatesAutoresizingMaskIntoConstraints = false
        addSubview(recorder)

        // Match PillFieldBox: center the recorder's intrinsic-height frame in
        // the pill rather than stretching it. Stretching pushed the search
        // field cell's text rect above center because the cell sizes its
        // content layout from the top of its bounds. The lessThanOrEqual cap
        // keeps the pill's rounded ends intact if intrinsic ever grows past
        // 22pt.
        let heightCap = recorder.heightAnchor.constraint(lessThanOrEqualToConstant: 22)
        heightCap.priority = .required

        NSLayoutConstraint.activate([
            heightAnchor.constraint(equalToConstant: 22),
            recorder.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 6),
            recorder.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -6),
            recorder.centerYAnchor.constraint(equalTo: centerYAnchor),
            heightCap,
        ])
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    /// Same rationale as `SearchPillField`: opt this subtree out of vibrancy so
    /// the caret and placeholder colors resolve straight from the label /
    /// accent palette instead of a vibrancy-tinted variant.
    override var allowsVibrancy: Bool { false }

    /// Clicks on the pill padding around the recorder should still focus it,
    /// matching how the stock search field bezel behaves.
    override func mouseDown(with event: NSEvent) {
        window?.makeFirstResponder(recorder)
    }
}
