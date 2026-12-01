import AppKit

/// History uses single-selection with a custom tinted background. Replace the
/// stock alternating-row + accent-blue selection with a flat hairline divider +
/// a soft neutral tint (WeChat-style) so the selected row reads as highlighted
/// without hijacking focus from the content. `isEmphasized = false` keeps row
/// text at its configured label colors instead of flipping to white.
final class HistorySeparatorRowView: NSTableRowView {
    /// NSTableRowView uses a flipped coordinate system, so `y:0` is the visual
    /// top of the row. The hairline is drawn at `y:0` and each row owns the
    /// divider above it — set false on the first row to suppress the leading
    /// edge line.
    var drawsTopSeparator: Bool = true { didSet { needsDisplay = true } }

    override var isEmphasized: Bool {
        get { false }
        set { _ = newValue }
    }

    override func drawSelection(in dirtyRect: NSRect) {
        guard selectionHighlightStyle != .none else { return }
        let isDark = isDarkAppearance
        let fill = isDark
            ? NSColor(white: 1, alpha: 0.10)
            : NSColor(white: 0, alpha: 0.06)
        fill.setFill()
        bounds.fill()
    }

    override func draw(_ dirtyRect: NSRect) {
        super.draw(dirtyRect)
        guard drawsTopSeparator else { return }
        let line = NSRect(x: 12, y: 0, width: bounds.width - 24, height: 0.5)
        NSColor.labelColor.withAlphaComponent(0.07).setFill()
        NSBezierPath(rect: line).fill()
    }
}
