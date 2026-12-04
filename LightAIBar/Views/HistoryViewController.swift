import AppKit
import SwiftData

final class HistoryViewController: NSViewController {
    var onSelectConversation: ((ChatConversation) -> Void)?
    var onDeleteConversations: ((Set<UUID>) -> Void)?

    private enum HistoryKind: Equatable { case chat, translation }

    private var kind = HistoryKind.chat
    private var kindPicker: ModernSegmentedControl!
    private var searchField: SearchPillField!
    private var tableView: NSTableView!
    private var scrollView: NSScrollView!
    private var emptyState: NSStackView!
    private var emptyIcon: NSImageView!
    private var emptyLabel: NSTextField!
    private var countLabel: NSTextField!
    private var clearAllButton: NSButton!

    private var allRecords: [TranslationRecord] = []
    private var filteredRecords: [TranslationRecord] = []
    private var allConversations: [ChatConversation] = []
    private var filteredConversations: [ChatConversation] = []
    private var searchText = "" { didSet { applyFilter() } }

    private var appState: AppState { SharedEnvironment.shared.appState }
    private var modelContext: ModelContext { SharedEnvironment.shared.modelContainer.mainContext }
    private var chatStore: ChatConversationStore { ChatConversationStore(context: modelContext) }

    private static let destructiveTint = NSColor(name: "LightAIBar.HistoryDestructive") { appearance in
        let isDark = appearance.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua
        return isDark
            ? NSColor(red: 0.88, green: 0.42, blue: 0.42, alpha: 1)
            : NSColor(red: 0.68, green: 0.16, blue: 0.16, alpha: 1)
    }

    override func loadView() {
        let root = NSView()
        root.translatesAutoresizingMaskIntoConstraints = false
        view = root
        buildLayout()
    }

    override func viewDidLoad() {
        super.viewDidLoad()
        NotificationCenter.default.addObserver(self, selector: #selector(reloadRecords), name: .translationHistoryDidChange, object: nil)
        NotificationCenter.default.addObserver(self, selector: #selector(reloadRecords), name: .chatHistoryDidChange, object: nil)
        reloadRecords()
    }

    override func viewWillAppear() {
        super.viewWillAppear()
        reloadRecords()
    }

    private func buildLayout() {
        kindPicker = ModernSegmentedControl(labels: [String(localized: "Quick Ask"), String(localized: "Translate")])
        kindPicker.selectedSegment = 0
        kindPicker.translatesAutoresizingMaskIntoConstraints = false
        kindPicker.onSelectionChange = { [weak self] index in
            guard let self else { return }
            self.kind = index == 0 ? .chat : .translation
            self.applyFilter()
        }

        searchField = SearchPillField()
        searchField.placeholderString = String(localized: "Search history…")
        searchField.translatesAutoresizingMaskIntoConstraints = false
        searchField.onTextChange = { [weak self] text in self?.searchText = text }

        let toolbar = NSStackView(views: [kindPicker, searchField])
        toolbar.orientation = .vertical
        toolbar.alignment = .leading
        toolbar.spacing = 10
        toolbar.detachesHiddenViews = true
        toolbar.translatesAutoresizingMaskIntoConstraints = false

        let listCard = SurfaceCardView(radius: 16)
        listCard.translatesAutoresizingMaskIntoConstraints = false

        tableView = NSTableView()
        tableView.headerView = nil
        tableView.intercellSpacing = NSSize(width: 0, height: 0)
        tableView.style = .plain
        tableView.rowHeight = 84
        tableView.backgroundColor = .clear
        tableView.usesAlternatingRowBackgroundColors = false
        tableView.columnAutoresizingStyle = .lastColumnOnlyAutoresizingStyle
        tableView.selectionHighlightStyle = .regular
        tableView.target = self
        tableView.action = #selector(rowClicked)
        tableView.dataSource = self
        tableView.delegate = self
        let col = NSTableColumn(identifier: .init("history"))
        col.minWidth = 0
        col.resizingMask = .autoresizingMask
        tableView.addTableColumn(col)

        scrollView = NSScrollView()
        scrollView.translatesAutoresizingMaskIntoConstraints = false
        scrollView.documentView = tableView
        scrollView.hasVerticalScroller = true
        scrollView.scrollerStyle = .overlay
        scrollView.autohidesScrollers = true
        scrollView.borderType = .noBorder
        scrollView.drawsBackground = false

        emptyIcon = NSImageView()
        emptyIcon.symbolConfiguration = .init(pointSize: 26, weight: .light)
        emptyIcon.contentTintColor = .tertiaryLabelColor
        emptyIcon.translatesAutoresizingMaskIntoConstraints = false

        emptyLabel = NSTextField(labelWithString: String(localized: "No History"))
        emptyLabel.font = .preferredFont(forTextStyle: .callout)
        emptyLabel.textColor = .secondaryLabelColor
        emptyLabel.alignment = .center
        emptyLabel.maximumNumberOfLines = 2
        emptyLabel.lineBreakMode = .byWordWrapping
        emptyLabel.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        emptyLabel.translatesAutoresizingMaskIntoConstraints = false

        emptyState = NSStackView(views: [emptyIcon, emptyLabel])
        emptyState.orientation = .vertical
        emptyState.alignment = .centerX
        emptyState.spacing = 10
        emptyState.translatesAutoresizingMaskIntoConstraints = false

        countLabel = NSTextField(labelWithString: "")
        countLabel.font = .systemFont(ofSize: NSFont.smallSystemFontSize)
        countLabel.textColor = .secondaryLabelColor
        countLabel.translatesAutoresizingMaskIntoConstraints = false

        clearAllButton = IconPillButton()
        clearAllButton.image = NSImage(systemSymbolName: "trash", accessibilityDescription: String(localized: "Clear All"))?
            .withSymbolConfiguration(.init(pointSize: 13, weight: .regular))
        clearAllButton.imagePosition = .imageOnly
        clearAllButton.isBordered = false
        clearAllButton.bezelStyle = .shadowlessSquare
        clearAllButton.contentTintColor = Self.destructiveTint
        clearAllButton.toolTip = String(localized: "Clear All")
        clearAllButton.setAccessibilityLabel(String(localized: "Clear All"))
        clearAllButton.target = self
        clearAllButton.action = #selector(clearAll)
        clearAllButton.translatesAutoresizingMaskIntoConstraints = false

        let footer = NSStackView(views: [countLabel, NSView(), clearAllButton])
        footer.orientation = .horizontal
        footer.alignment = .centerY
        footer.spacing = 8
        footer.translatesAutoresizingMaskIntoConstraints = false

        view.addSubview(toolbar)
        view.addSubview(listCard)
        listCard.addSubview(scrollView)
        listCard.addSubview(emptyState)
        listCard.addSubview(footer)

        NSLayoutConstraint.activate([
            toolbar.topAnchor.constraint(equalTo: view.topAnchor, constant: 10),
            toolbar.leadingAnchor.constraint(equalTo: view.leadingAnchor, constant: 12),
            toolbar.trailingAnchor.constraint(equalTo: view.trailingAnchor, constant: -12),
            kindPicker.widthAnchor.constraint(equalTo: toolbar.widthAnchor),
            searchField.widthAnchor.constraint(equalTo: toolbar.widthAnchor),
            listCard.topAnchor.constraint(equalTo: toolbar.bottomAnchor, constant: 12),
            listCard.leadingAnchor.constraint(equalTo: view.leadingAnchor, constant: 12),
            listCard.trailingAnchor.constraint(equalTo: view.trailingAnchor, constant: -12),
            listCard.bottomAnchor.constraint(equalTo: view.bottomAnchor, constant: -12),
            scrollView.topAnchor.constraint(equalTo: listCard.topAnchor, constant: 4),
            scrollView.leadingAnchor.constraint(equalTo: listCard.leadingAnchor, constant: 4),
            scrollView.trailingAnchor.constraint(equalTo: listCard.trailingAnchor, constant: -4),
            scrollView.bottomAnchor.constraint(equalTo: footer.topAnchor, constant: -6),
            emptyState.centerXAnchor.constraint(equalTo: scrollView.centerXAnchor),
            emptyState.centerYAnchor.constraint(equalTo: scrollView.centerYAnchor),
            emptyState.widthAnchor.constraint(lessThanOrEqualTo: scrollView.widthAnchor, constant: -32),
            emptyLabel.widthAnchor.constraint(lessThanOrEqualTo: emptyState.widthAnchor),
            emptyIcon.widthAnchor.constraint(equalToConstant: 32),
            emptyIcon.heightAnchor.constraint(equalToConstant: 32),
            footer.leadingAnchor.constraint(equalTo: listCard.leadingAnchor, constant: 14),
            footer.trailingAnchor.constraint(equalTo: listCard.trailingAnchor, constant: -10),
            footer.bottomAnchor.constraint(equalTo: listCard.bottomAnchor, constant: -6),
            footer.heightAnchor.constraint(equalToConstant: 30),
            clearAllButton.widthAnchor.constraint(equalToConstant: 28),
            clearAllButton.heightAnchor.constraint(equalToConstant: 28),
            view.heightAnchor.constraint(equalToConstant: 340),
        ])
    }

    @objc private func reloadRecords() {
        let translations = (try? modelContext.fetch(FetchDescriptor<TranslationRecord>(sortBy: [SortDescriptor(\.timestamp, order: .reverse)]))) ?? []
        allRecords = Self.favoritesFirst(translations, favorite: \.favoritedAt)
        do {
            allConversations = try chatStore.conversations()
        } catch {
            showHistoryError(error)
        }
        applyFilter()
    }

    private static func favoritesFirst<T>(_ records: [T], favorite: KeyPath<T, Date?>) -> [T] {
        let favorited = records.filter { $0[keyPath: favorite] != nil }
            .sorted { ($0[keyPath: favorite] ?? .distantPast) < ($1[keyPath: favorite] ?? .distantPast) }
        let recent = records.filter { $0[keyPath: favorite] == nil }
        return favorited + recent
    }

    private func applyFilter() {
        let query = searchText.lowercased()
        filteredRecords = query.isEmpty ? allRecords : allRecords.filter {
            $0.sourceText.localizedCaseInsensitiveContains(query) || $0.targetText.localizedCaseInsensitiveContains(query)
        }
        filteredConversations = query.isEmpty ? allConversations : allConversations.filter { conversation in
            conversation.title.localizedCaseInsensitiveContains(query) ||
                conversation.modelName.localizedCaseInsensitiveContains(query) ||
                conversation.messages.contains { $0.content.localizedCaseInsensitiveContains(query) }
        }
        tableView.reloadData()
        updateSummary()
    }

    private func updateSummary() {
        let count = kind == .chat ? allConversations.count : allRecords.count
        let filteredCount = kind == .chat ? filteredConversations.count : filteredRecords.count
        emptyLabel.stringValue = searchText.isEmpty ? String(localized: "No History") : String(localized: "No Results")
        emptyState.isHidden = filteredCount > 0
        emptyIcon.image = NSImage(
            systemSymbolName: searchText.isEmpty
                ? (kind == .chat ? "bubble.left.and.bubble.right" : "character.book.closed")
                : "magnifyingglass",
            accessibilityDescription: nil
        )
        countLabel.stringValue = kind == .chat
            ? String(format: String(localized: "%lld chats"), count)
            : String(format: String(localized: "%lld records"), count)
        let hasUnfavorited = kind == .chat
            ? allConversations.contains { $0.favoritedAt == nil }
            : allRecords.contains { $0.favoritedAt == nil }
        clearAllButton.isHidden = !hasUnfavorited
        let hasAny = count > 0
        searchField.isHidden = !hasAny
        countLabel.isHidden = !hasAny
    }

    func focusSearchField() {
        DispatchQueue.main.async { [weak self] in
            guard let self, !self.searchField.isHidden, self.view.window != nil else { return }
            self.searchField.focusField()
        }
    }

    @objc private func rowClicked() {
        let index = tableView.clickedRow
        if kind == .chat {
            guard filteredConversations.indices.contains(index) else { return }
            onSelectConversation?(filteredConversations[index])
        } else {
            guard filteredRecords.indices.contains(index) else { return }
            restoreTranslation(filteredRecords[index])
        }
    }

    private func deleteRecord(_ record: TranslationRecord) {
        modelContext.delete(record)
        try? modelContext.save()
        SharedEnvironment.shared.translationManager.endCurrentSession()
        reloadRecords()
    }

    private func deleteConversation(_ conversation: ChatConversation) {
        do {
            let deleted = try chatStore.delete([conversation.id])
            onDeleteConversations?(deleted)
        } catch {
            showHistoryError(error)
        }
        reloadRecords()
    }

    @objc private func clearAll() {
        if kind == .chat {
            do {
                let deleted = try chatStore.deleteUnfavorited()
                onDeleteConversations?(deleted)
            } catch {
                showHistoryError(error)
            }
        } else {
            for record in allRecords where record.favoritedAt == nil { modelContext.delete(record) }
            try? modelContext.save()
            SharedEnvironment.shared.translationManager.endCurrentSession()
        }
        reloadRecords()
    }

    private func toggleFavorite(_ record: TranslationRecord) {
        record.favoritedAt = record.favoritedAt == nil ? Date() : nil
        try? modelContext.save()
        updateSummary()
    }

    private func toggleFavorite(_ conversation: ChatConversation) {
        do {
            try chatStore.toggleFavorite(conversation)
        } catch {
            showHistoryError(error)
        }
        // 保留当前行的位置，仅更新「清空未收藏」按钮；下次打开历史再排序。
        updateSummary()
    }

    private func showHistoryError(_ error: Error) {
        let alert = NSAlert()
        alert.messageText = String(localized: "Could not update chat history.")
        alert.informativeText = error.localizedDescription
        if let window = view.window { alert.beginSheetModal(for: window) }
        else { alert.runModal() }
    }

    func restoreTranslation(_ record: TranslationRecord) {
        appState.isReplayingContent = true
        SharedEnvironment.shared.translationManager.cancelTranslation()
        SharedEnvironment.shared.translationManager.endCurrentSession()
        let settings = SharedEnvironment.shared.appSettings
        appState.sourceLanguage = record.source
        appState.targetLanguage = record.target
        settings.sourceLanguage = record.source
        settings.targetLanguage = record.target
        appState.inputText = record.sourceText
        appState.outputText = record.targetText
        appState.currentEngineType = record.engine
        appState.isTranslating = false
        appState.error = nil
        appState.activeTab = .translate
        DispatchQueue.main.async { [weak self] in self?.appState.isReplayingContent = false }
    }
}

extension HistoryViewController: NSTableViewDataSource, NSTableViewDelegate {
    func numberOfRows(in tableView: NSTableView) -> Int {
        kind == .chat ? filteredConversations.count : filteredRecords.count
    }

    func tableView(_ tableView: NSTableView, viewFor tableColumn: NSTableColumn?, row: Int) -> NSView? {
        if kind == .chat {
            let conversation = filteredConversations[row]
            let cell = ChatHistoryCell()
            cell.configure(with: conversation)
            cell.onDelete = { [weak self, weak cell] in
                guard let self, let cell else { return }
                let index = self.tableView.row(for: cell)
                guard self.filteredConversations.indices.contains(index) else { return }
                self.deleteConversation(self.filteredConversations[index])
            }
            cell.onFavoriteToggle = { [weak self, weak cell] in
                guard let self, let cell else { return }
                let index = self.tableView.row(for: cell)
                guard self.filteredConversations.indices.contains(index) else { return }
                let item = self.filteredConversations[index]
                self.toggleFavorite(item)
                cell.setFavorited(item.favoritedAt != nil)
            }
            return cell
        }
        let cell = HistoryRowCell()
        cell.configure(with: filteredRecords[row])
        cell.onDelete = { [weak self, weak cell] in
            guard let self, let cell else { return }
            let index = self.tableView.row(for: cell)
            guard self.filteredRecords.indices.contains(index) else { return }
            self.deleteRecord(self.filteredRecords[index])
        }
        cell.onFavoriteToggle = { [weak self, weak cell] in
            guard let self, let cell else { return }
            let index = self.tableView.row(for: cell)
            guard self.filteredRecords.indices.contains(index) else { return }
            let record = self.filteredRecords[index]
            self.toggleFavorite(record)
            cell.setFavorited(record.favoritedAt != nil)
        }
        return cell
    }

    func tableView(_ tableView: NSTableView, rowViewForRow row: Int) -> NSTableRowView? {
        let rowView = HistorySeparatorRowView()
        rowView.drawsTopSeparator = row > 0
        return rowView
    }
}

private final class ChatHistoryCell: NSTableCellView {
    private let titleLabel = NSTextField(labelWithString: "")
    private let previewLabel = NSTextField(labelWithString: "")
    private let detailLabel = NSTextField(labelWithString: "")
    private let favoriteButton = IconPillButton()
    private let deleteButton = IconPillButton()
    var onDelete: (() -> Void)?
    var onFavoriteToggle: (() -> Void)?

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        [titleLabel, previewLabel, detailLabel, favoriteButton, deleteButton].forEach { $0.translatesAutoresizingMaskIntoConstraints = false }
        titleLabel.font = .systemFont(ofSize: NSFont.systemFontSize, weight: .medium)
        titleLabel.textColor = .labelColor
        titleLabel.maximumNumberOfLines = 1
        titleLabel.lineBreakMode = .byTruncatingTail
        titleLabel.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        previewLabel.font = .preferredFont(forTextStyle: .callout)
        previewLabel.textColor = .secondaryLabelColor
        previewLabel.maximumNumberOfLines = 1
        previewLabel.lineBreakMode = .byTruncatingTail
        previewLabel.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        detailLabel.font = .systemFont(ofSize: NSFont.smallSystemFontSize)
        detailLabel.textColor = .secondaryLabelColor
        detailLabel.maximumNumberOfLines = 1
        detailLabel.lineBreakMode = .byTruncatingTail
        detailLabel.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)

        configureButton(favoriteButton, symbol: "star", title: String(localized: "Favorite"), action: #selector(favoriteTapped))
        configureButton(deleteButton, symbol: "xmark.circle.fill", title: String(localized: "Delete"), action: #selector(deleteTapped))
        addSubview(titleLabel)
        addSubview(previewLabel)
        addSubview(detailLabel)
        addSubview(favoriteButton)
        addSubview(deleteButton)
        NSLayoutConstraint.activate([
            titleLabel.topAnchor.constraint(equalTo: topAnchor, constant: 12),
            titleLabel.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 14),
            titleLabel.trailingAnchor.constraint(equalTo: favoriteButton.leadingAnchor, constant: -6),
            previewLabel.topAnchor.constraint(equalTo: titleLabel.bottomAnchor, constant: 4),
            previewLabel.leadingAnchor.constraint(equalTo: titleLabel.leadingAnchor),
            previewLabel.trailingAnchor.constraint(equalTo: titleLabel.trailingAnchor),
            detailLabel.topAnchor.constraint(equalTo: previewLabel.bottomAnchor, constant: 6),
            detailLabel.leadingAnchor.constraint(equalTo: titleLabel.leadingAnchor),
            detailLabel.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -14),
            detailLabel.bottomAnchor.constraint(lessThanOrEqualTo: bottomAnchor, constant: -10),
            favoriteButton.trailingAnchor.constraint(equalTo: deleteButton.leadingAnchor, constant: -4),
            favoriteButton.centerYAnchor.constraint(equalTo: titleLabel.centerYAnchor),
            favoriteButton.widthAnchor.constraint(equalToConstant: 28),
            favoriteButton.heightAnchor.constraint(equalToConstant: 28),
            deleteButton.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -10),
            deleteButton.centerYAnchor.constraint(equalTo: titleLabel.centerYAnchor),
            deleteButton.widthAnchor.constraint(equalToConstant: 28),
            deleteButton.heightAnchor.constraint(equalToConstant: 28),
        ])
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    private func configureButton(_ button: NSButton, symbol: String, title: String, action: Selector) {
        button.image = NSImage(systemSymbolName: symbol, accessibilityDescription: title)?
            .withSymbolConfiguration(.init(pointSize: 11, weight: .regular))
        button.imagePosition = .imageOnly
        button.isBordered = false
        button.bezelStyle = .shadowlessSquare
        button.contentTintColor = .secondaryLabelColor
        button.toolTip = title
        button.setAccessibilityLabel(title)
        button.target = self
        button.action = action
    }

    func configure(with conversation: ChatConversation) {
        titleLabel.stringValue = conversation.title
        previewLabel.stringValue = conversation.messages.last?.content ?? ""
        detailLabel.stringValue = [conversation.modelName, Self.relativeTime(conversation.updatedAt)].filter { !$0.isEmpty }.joined(separator: " · ")
        titleLabel.toolTip = titleLabel.stringValue
        previewLabel.toolTip = previewLabel.stringValue
        detailLabel.toolTip = detailLabel.stringValue
        setFavorited(conversation.favoritedAt != nil)
    }

    func setFavorited(_ favorited: Bool) {
        let title = favorited ? String(localized: "Unfavorite") : String(localized: "Favorite")
        favoriteButton.image = NSImage(systemSymbolName: favorited ? "star.fill" : "star", accessibilityDescription: title)?
            .withSymbolConfiguration(.init(pointSize: 11, weight: favorited ? .semibold : .regular))
        favoriteButton.contentTintColor = favorited ? .systemYellow : .secondaryLabelColor
        favoriteButton.toolTip = title
        favoriteButton.setAccessibilityLabel(title)
    }

    @objc private func deleteTapped() { onDelete?() }
    @objc private func favoriteTapped() { onFavoriteToggle?() }

    private static let formatter: RelativeDateTimeFormatter = {
        let formatter = RelativeDateTimeFormatter()
        formatter.unitsStyle = .abbreviated
        return formatter
    }()

    private static func relativeTime(_ date: Date) -> String {
        abs(Date().timeIntervalSince(date)) < 60 ? String(localized: "Just now") : formatter.localizedString(for: date, relativeTo: Date())
    }
}
