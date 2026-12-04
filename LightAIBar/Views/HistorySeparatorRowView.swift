import AppKit

/// Inset hover/selection surfaces keep the card's rounded edges visible.
/// Preserve label colors rather than switching selected content to white.
final class HistorySeparatorRowView: NSTableRowView {
    private var isHovered = false {
        didSet {
            if oldValue != isHovered { needsDisplay = true }
        }
    }
    private lazy var pointerHover = PointerHover(in: self) { [weak self] point in
        self?.isHovered = point != nil
    }

    /// NSTableRowView uses a flipped coordinate system, so `y:0` is the visual
    /// top of the row. The hairline is drawn at `y:0` and each row owns the
    /// divider above it — set false on the first row to suppress the leading
    /// edge line.
    var drawsTopSeparator: Bool = true { didSet { needsDisplay = true } }

    override var isEmphasized: Bool {
        get { false }
        set { _ = newValue }
    }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        if window != nil { pointerHover.refresh() }
    }

    override func viewWillMove(toWindow newWindow: NSWindow?) {
        pointerHover.reset()
        super.viewWillMove(toWindow: newWindow)
    }

    override func viewDidHide() {
        super.viewDidHide()
        pointerHover.reset()
    }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        needsDisplay = true
    }

    override func drawBackground(in dirtyRect: NSRect) {
        super.drawBackground(in: dirtyRect)
        guard isHovered, !isSelected else { return }
        NSColor.labelColor.withAlphaComponent(isDarkAppearance ? 0.06 : 0.035).setFill()
        NSBezierPath(roundedRect: bounds.insetBy(dx: 4, dy: 4), xRadius: 10, yRadius: 10).fill()
    }

    override func drawSelection(in dirtyRect: NSRect) {
        guard selectionHighlightStyle != .none else { return }
        let isDark = isDarkAppearance
        let fill = isDark
            ? NSColor(white: 1, alpha: 0.10)
            : NSColor(white: 0, alpha: 0.06)
        fill.setFill()
        NSBezierPath(roundedRect: bounds.insetBy(dx: 4, dy: 4), xRadius: 10, yRadius: 10).fill()
    }

    override func draw(_ dirtyRect: NSRect) {
        super.draw(dirtyRect)
        guard drawsTopSeparator, bounds.width > 28 else { return }
        let line = NSRect(x: 14, y: 0, width: bounds.width - 28, height: hairlineWidth)
        NSColor.separatorColor.withAlphaComponent(0.45).setFill()
        NSBezierPath(rect: line).fill()
    }
}
