import AppKit

final class HistoryRowCell: NSTableCellView {
    private let sourceLabel = NSTextField(labelWithString: "")
    private let targetLabel = NSTextField(labelWithString: "")
    private let engineIcon = NSImageView()
    private let engineLabel = NSTextField(labelWithString: "")
    private let timeLabel = NSTextField(labelWithString: "")
    private let favoriteButton = IconPillButton()
    private let deleteButton = IconPillButton()

    var onDelete: (() -> Void)?
    var onFavoriteToggle: (() -> Void)?

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        configure()
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    private func configure() {
        sourceLabel.font = .systemFont(ofSize: NSFont.systemFontSize, weight: .medium)
        sourceLabel.textColor = .labelColor
        sourceLabel.maximumNumberOfLines = 1
        sourceLabel.lineBreakMode = .byTruncatingTail
        sourceLabel.translatesAutoresizingMaskIntoConstraints = false
        sourceLabel.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)

        targetLabel.font = .preferredFont(forTextStyle: .callout)
        targetLabel.textColor = .secondaryLabelColor
        targetLabel.maximumNumberOfLines = 1
        targetLabel.lineBreakMode = .byTruncatingTail
        targetLabel.translatesAutoresizingMaskIntoConstraints = false
        targetLabel.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)

        engineIcon.contentTintColor = .secondaryLabelColor
        engineIcon.symbolConfiguration = .init(pointSize: 10, weight: .regular)
        engineIcon.translatesAutoresizingMaskIntoConstraints = false

        engineLabel.font = .systemFont(ofSize: NSFont.smallSystemFontSize)
        engineLabel.textColor = .secondaryLabelColor
        engineLabel.maximumNumberOfLines = 1
        engineLabel.lineBreakMode = .byTruncatingTail
        engineLabel.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        engineLabel.translatesAutoresizingMaskIntoConstraints = false

        timeLabel.font = .systemFont(ofSize: NSFont.smallSystemFontSize)
        timeLabel.textColor = .secondaryLabelColor
        timeLabel.maximumNumberOfLines = 1
        timeLabel.lineBreakMode = .byTruncatingTail
        timeLabel.setContentHuggingPriority(.required, for: .horizontal)
        timeLabel.translatesAutoresizingMaskIntoConstraints = false

        let iconConfig = NSImage.SymbolConfiguration(pointSize: 11, weight: .regular)

        // Keep favorites distinct from the translation panel's pin action.
        favoriteButton.image = NSImage(systemSymbolName: "star", accessibilityDescription: String(localized: "Favorite"))?
            .withSymbolConfiguration(iconConfig)
        favoriteButton.imagePosition = .imageOnly
        favoriteButton.isBordered = false
        favoriteButton.bezelStyle = .shadowlessSquare
        favoriteButton.contentTintColor = .secondaryLabelColor
        favoriteButton.toolTip = String(localized: "Favorite")
        favoriteButton.setAccessibilityLabel(String(localized: "Favorite"))
        favoriteButton.target = self
        favoriteButton.action = #selector(favoriteTapped)
        favoriteButton.translatesAutoresizingMaskIntoConstraints = false

        // Per-row removal stays visually distinct from the footer's trash.
        deleteButton.image = NSImage(systemSymbolName: "xmark.circle.fill", accessibilityDescription: String(localized: "Delete"))?
            .withSymbolConfiguration(iconConfig)
        deleteButton.imagePosition = .imageOnly
        deleteButton.isBordered = false
        deleteButton.bezelStyle = .shadowlessSquare
        deleteButton.contentTintColor = .secondaryLabelColor
        deleteButton.toolTip = String(localized: "Delete")
        deleteButton.setAccessibilityLabel(String(localized: "Delete"))
        deleteButton.target = self
        deleteButton.action = #selector(deleteTapped)
        deleteButton.translatesAutoresizingMaskIntoConstraints = false

        let spacer = NSView()
        spacer.setContentHuggingPriority(.defaultLow, for: .horizontal)
        let footer = NSStackView(views: [engineIcon, engineLabel, spacer, timeLabel])
        footer.orientation = .horizontal
        footer.alignment = .centerY
        footer.spacing = 4
        footer.translatesAutoresizingMaskIntoConstraints = false

        addSubview(sourceLabel)
        addSubview(targetLabel)
        addSubview(footer)
        addSubview(favoriteButton)
        addSubview(deleteButton)

        // Preview lines yield to the fixed-size action targets; only metadata
        // spans the full row. No row imposes a compact or expanded panel width.
        NSLayoutConstraint.activate([
            sourceLabel.topAnchor.constraint(equalTo: topAnchor, constant: 12),
            sourceLabel.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 14),
            sourceLabel.trailingAnchor.constraint(equalTo: favoriteButton.leadingAnchor, constant: -6),

            targetLabel.topAnchor.constraint(equalTo: sourceLabel.bottomAnchor, constant: 4),
            targetLabel.leadingAnchor.constraint(equalTo: sourceLabel.leadingAnchor),
            targetLabel.trailingAnchor.constraint(equalTo: favoriteButton.leadingAnchor, constant: -6),

            footer.topAnchor.constraint(equalTo: targetLabel.bottomAnchor, constant: 6),
            footer.leadingAnchor.constraint(equalTo: sourceLabel.leadingAnchor),
            footer.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -14),
            footer.bottomAnchor.constraint(lessThanOrEqualTo: bottomAnchor, constant: -10),
            engineIcon.widthAnchor.constraint(equalToConstant: 12),
            engineIcon.heightAnchor.constraint(equalToConstant: 12),

            favoriteButton.trailingAnchor.constraint(equalTo: deleteButton.leadingAnchor, constant: -4),
            favoriteButton.centerYAnchor.constraint(equalTo: sourceLabel.centerYAnchor),
            favoriteButton.widthAnchor.constraint(equalToConstant: 28),
            favoriteButton.heightAnchor.constraint(equalToConstant: 28),

            deleteButton.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -10),
            deleteButton.centerYAnchor.constraint(equalTo: sourceLabel.centerYAnchor),
            deleteButton.widthAnchor.constraint(equalToConstant: 28),
            deleteButton.heightAnchor.constraint(equalToConstant: 28),
        ])
    }

    func configure(with record: TranslationRecord) {
        sourceLabel.stringValue = record.sourceText
        targetLabel.stringValue = record.targetText
        sourceLabel.toolTip = record.sourceText
        targetLabel.toolTip = record.targetText
        engineIcon.image = NSImage(systemSymbolName: record.engine.iconName, accessibilityDescription: nil)
        engineLabel.stringValue = record.engine.displayName
        engineLabel.toolTip = record.engine.displayName
        timeLabel.stringValue = Self.formatRelativeTime(record.timestamp)
        setFavorited(record.favoritedAt != nil)
    }

    func setFavorited(_ favorited: Bool) {
        let iconConfig = NSImage.SymbolConfiguration(pointSize: 11, weight: favorited ? .semibold : .regular)
        let symbolName = favorited ? "star.fill" : "star"
        let tooltip = favorited
            ? String(localized: "Unfavorite")
            : String(localized: "Favorite")
        favoriteButton.image = NSImage(systemSymbolName: symbolName, accessibilityDescription: tooltip)?
            .withSymbolConfiguration(iconConfig)
        favoriteButton.contentTintColor = favorited ? .systemYellow : .secondaryLabelColor
        favoriteButton.toolTip = tooltip
        favoriteButton.setAccessibilityLabel(tooltip)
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
