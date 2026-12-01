import AppKit

final class HistoryRowCell: NSTableCellView {
    private let sourceLabel = NSTextField(labelWithString: "")
    private let targetLabel = NSTextField(labelWithString: "")
    private let engineIcon = NSImageView()
    private let engineLabel = NSTextField(labelWithString: "")
    private let timeLabel = NSTextField(labelWithString: "")
    private let favoriteButton = HistoryIconButton()
    private let deleteButton = HistoryIconButton()

    var onDelete: (() -> Void)?
    var onFavoriteToggle: (() -> Void)?

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        configure()
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    private func configure() {
        sourceLabel.font = .preferredFont(forTextStyle: .callout)
        sourceLabel.textColor = .labelColor
        sourceLabel.maximumNumberOfLines = 1
        sourceLabel.lineBreakMode = .byTruncatingTail
        sourceLabel.translatesAutoresizingMaskIntoConstraints = false

        targetLabel.font = .preferredFont(forTextStyle: .callout)
        targetLabel.textColor = .secondaryLabelColor
        targetLabel.maximumNumberOfLines = 1
        targetLabel.lineBreakMode = .byTruncatingTail
        targetLabel.translatesAutoresizingMaskIntoConstraints = false

        engineIcon.contentTintColor = .tertiaryLabelColor
        engineIcon.symbolConfiguration = .init(pointSize: 10, weight: .regular)
        engineIcon.translatesAutoresizingMaskIntoConstraints = false

        engineLabel.font = .systemFont(ofSize: NSFont.smallSystemFontSize - 1)
        engineLabel.textColor = .tertiaryLabelColor
        engineLabel.translatesAutoresizingMaskIntoConstraints = false

        timeLabel.font = .systemFont(ofSize: NSFont.smallSystemFontSize - 1)
        timeLabel.textColor = .tertiaryLabelColor
        timeLabel.translatesAutoresizingMaskIntoConstraints = false

        let iconConfig = NSImage.SymbolConfiguration(pointSize: 10, weight: .regular)

        // Favorite toggle uses the `star` family rather than any `pin` /
        // `mappin` variant, because the Translate tab already spends the pin
        // glyph space on a different feature (keeping the panel open) and
        // sharing a thumbtack silhouette would muddle the two. A star is the
        // standard "save this for later" affordance on macOS and reads
        // unambiguously at 10pt. Favorited state: `star.fill` + bold weight +
        // one darker label-color step. Unfavorited: outline `star` at the
        // same tertiary tint as the adjacent delete button.
        favoriteButton.image = NSImage(systemSymbolName: "star", accessibilityDescription: String(localized: "Favorite"))?
            .withSymbolConfiguration(iconConfig)
        favoriteButton.imagePosition = .imageOnly
        favoriteButton.isBordered = false
        favoriteButton.bezelStyle = .shadowlessSquare
        favoriteButton.contentTintColor = .tertiaryLabelColor
        favoriteButton.toolTip = String(localized: "Favorite")
        favoriteButton.target = self
        favoriteButton.action = #selector(favoriteTapped)
        favoriteButton.translatesAutoresizingMaskIntoConstraints = false

        // Match the Translate tab's clear-input glyph so the per-row delete
        // reads as a lightweight "remove this entry" affordance — distinct
        // from the `trash` glyph on the footer's "clear all" button, which
        // needs to feel heavier because it nukes everything. Sized down and
        // tinted to a tertiary alpha so it sits as a quiet secondary control,
        // not something that competes with the row's content.
        deleteButton.image = NSImage(systemSymbolName: "xmark.circle.fill", accessibilityDescription: String(localized: "Delete"))?
            .withSymbolConfiguration(iconConfig)
        deleteButton.imagePosition = .imageOnly
        deleteButton.isBordered = false
        deleteButton.bezelStyle = .shadowlessSquare
        deleteButton.contentTintColor = .tertiaryLabelColor
        deleteButton.toolTip = String(localized: "Delete")
        deleteButton.target = self
        deleteButton.action = #selector(deleteTapped)
        deleteButton.translatesAutoresizingMaskIntoConstraints = false

        let footer = NSStackView(views: [engineIcon, engineLabel, NSView(), timeLabel])
        footer.orientation = .horizontal
        footer.spacing = 4
        footer.translatesAutoresizingMaskIntoConstraints = false

        addSubview(sourceLabel)
        addSubview(targetLabel)
        addSubview(footer)
        addSubview(favoriteButton)
        addSubview(deleteButton)

        // Lay out rows directly rather than in a vertical NSStackView: only the
        // source label needs to yield horizontal space to the trailing buttons;
        // Source and target share the same trailing inset so they truncate at
        // the same character width — otherwise rows look uneven when one side's
        // text is short enough to fit the full row and the other isn't. Footer
        // still uses the full width so the timestamp hugs the trailing edge.
        NSLayoutConstraint.activate([
            sourceLabel.topAnchor.constraint(equalTo: topAnchor, constant: 6),
            sourceLabel.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 12),
            sourceLabel.trailingAnchor.constraint(equalTo: favoriteButton.leadingAnchor, constant: -6),

            targetLabel.topAnchor.constraint(equalTo: sourceLabel.bottomAnchor, constant: 4),
            targetLabel.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 12),
            targetLabel.trailingAnchor.constraint(equalTo: favoriteButton.leadingAnchor, constant: -6),

            footer.topAnchor.constraint(equalTo: targetLabel.bottomAnchor, constant: 4),
            footer.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 12),
            footer.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -12),
            footer.bottomAnchor.constraint(equalTo: bottomAnchor, constant: -6),

            favoriteButton.trailingAnchor.constraint(equalTo: deleteButton.leadingAnchor, constant: -4),
            favoriteButton.centerYAnchor.constraint(equalTo: sourceLabel.centerYAnchor),
            favoriteButton.widthAnchor.constraint(equalToConstant: 16),
            favoriteButton.heightAnchor.constraint(equalToConstant: 16),

            deleteButton.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -12),
            deleteButton.centerYAnchor.constraint(equalTo: sourceLabel.centerYAnchor),
            deleteButton.widthAnchor.constraint(equalToConstant: 16),
            deleteButton.heightAnchor.constraint(equalToConstant: 16),
        ])
    }

    func configure(with record: TranslationRecord) {
        sourceLabel.stringValue = record.sourceText
        targetLabel.stringValue = record.targetText
        engineIcon.image = NSImage(systemSymbolName: record.engine.iconName, accessibilityDescription: nil)
        engineLabel.stringValue = record.engine.displayName
        timeLabel.stringValue = Self.formatRelativeTime(record.timestamp)
        setFavorited(record.favoritedAt != nil)
    }

    func setFavorited(_ favorited: Bool) {
        let iconConfig = NSImage.SymbolConfiguration(pointSize: 10, weight: favorited ? .bold : .regular)
        let symbolName = favorited ? "star.fill" : "star"
        let tooltip = favorited
            ? String(localized: "Unfavorite")
            : String(localized: "Favorite")
        favoriteButton.image = NSImage(systemSymbolName: symbolName, accessibilityDescription: tooltip)?
            .withSymbolConfiguration(iconConfig)
        // Favorited star uses `.systemYellow` — the universal "saved / starred"
        // hue across macOS (Mail flags, Reminders, Xcode breakpoints). Picking
        // a label-color instead would fill the glyph near-black in light mode,
        // which reads as grimy rather than celebratory. Unfavorited stays on
        // the same tertiary grey as the adjacent delete button.
        favoriteButton.contentTintColor = favorited ? .systemYellow : .tertiaryLabelColor
        favoriteButton.toolTip = tooltip
    }

    @objc private func deleteTapped() {
        onDelete?()
    }

    @objc private func favoriteTapped() {
        onFavoriteToggle?()
    }

    private static let relativeFormatter: RelativeDateTimeFormatter = {
        let f = RelativeDateTimeFormatter()
        f.unitsStyle = .abbreviated
        return f
    }()

    /// `RelativeDateTimeFormatter` renders sub-minute deltas as "0 seconds ago"
    /// or — if the record is a few milliseconds in the future from clock drift —
    /// "in 0 seconds". Collapse that whole window to a single "Just now" string.
    private static func formatRelativeTime(_ timestamp: Date) -> String {
        if abs(Date().timeIntervalSince(timestamp)) < 60 {
            return String(localized: "Just now")
        }
        return relativeFormatter.localizedString(for: timestamp, relativeTo: Date())
    }
}

/// Borderless icon button used in history rows: kills the stock press tint so `contentTintColor` wins, adds a scale-bounce on click.
private final class HistoryIconButton: NSButton {
    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        commonInit()
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    private func commonInit() {
        (cell as? NSButtonCell)?.highlightsBy = []
        wantsLayer = true
    }

    override func layout() {
        super.layout()
        centerAnchorPoint()
    }

    private func centerAnchorPoint() {
        guard let layer else { return }
        let target = CGPoint(x: 0.5, y: 0.5)
        guard layer.anchorPoint != target else { return }
        let b = layer.bounds
        layer.position = CGPoint(
            x: layer.position.x + b.width * (target.x - layer.anchorPoint.x),
            y: layer.position.y + b.height * (target.y - layer.anchorPoint.y)
        )
        layer.anchorPoint = target
    }

    override func sendAction(_ action: Selector?, to target: Any?) -> Bool {
        playPressBounce()
        return super.sendAction(action, to: target)
    }
}
