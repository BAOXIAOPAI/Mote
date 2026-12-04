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
    private var emptyLabel: NSTextField!
    private var countLabel: NSTextField!
    private var clearAllButton: NSButton!
    private var bottomDivider: NSBox!

    private var allRecords: [TranslationRecord] = []
    private var filteredRecords: [TranslationRecord] = []
    private var allConversations: [ChatConversation] = []
    private var filteredConversations: [ChatConversation] = []
    private var searchText = "" { didSet { applyFilter() } }

    private var appState: AppState { SharedEnvironment.shared.appState }
    private var modelContext: ModelContext { SharedEnvironment.shared.modelContainer.mainContext }
    private var chatStore: ChatConversationStore { ChatConversationStore(context: modelContext) }

    private static let destructiveTint = NSColor(name: "LightAIBar.HistoryDestructive") { appearance in
        let isDark = appearance.bestMatch(from: [.darkAqua, .vibrantDark]) != nil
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

        tableView = NSTableView()
        tableView.headerView = nil
        tableView.rowHeight = 64
        tableView.intercellSpacing = NSSize(width: 0, height: 0)
        tableView.style = .plain
        tableView.backgroundColor = .clear
        tableView.selectionHighlightStyle = .regular
        tableView.target = self
        tableView.action = #selector(rowClicked)
        tableView.dataSource = self
        tableView.delegate = self
        let col = NSTableColumn(identifier: .init("history"))
        col.resizingMask = .autoresizingMask
        tableView.addTableColumn(col)

        scrollView = NSScrollView()
        scrollView.translatesAutoresizingMaskIntoConstraints = false
        scrollView.documentView = tableView
        scrollView.hasVerticalScroller = true
        scrollView.drawsBackground = false

        emptyLabel = NSTextField(labelWithString: String(localized: "No History"))
        emptyLabel.textColor = .secondaryLabelColor
        emptyLabel.alignment = .center
        emptyLabel.translatesAutoresizingMaskIntoConstraints = false

        countLabel = NSTextField(labelWithString: "")
        countLabel.font = .systemFont(ofSize: NSFont.smallSystemFontSize)
        countLabel.textColor = .secondaryLabelColor
        countLabel.translatesAutoresizingMaskIntoConstraints = false

        clearAllButton = NSButton()
        clearAllButton.image = NSImage(systemSymbolName: "trash", accessibilityDescription: String(localized: "Clear All"))?
            .withSymbolConfiguration(.init(pointSize: 13, weight: .regular))
        clearAllButton.imagePosition = .imageOnly
        clearAllButton.isBordered = false
        clearAllButton.bezelStyle = .shadowlessSquare
        clearAllButton.contentTintColor = Self.destructiveTint
        clearAllButton.toolTip = String(localized: "Clear All")
        clearAllButton.target = self
        clearAllButton.action = #selector(clearAll)
        clearAllButton.translatesAutoresizingMaskIntoConstraints = false

        bottomDivider = NSBox()
        bottomDivider.boxType = .separator
        bottomDivider.translatesAutoresizingMaskIntoConstraints = false

        let footer = NSStackView(views: [countLabel, NSView(), clearAllButton])
        footer.orientation = .horizontal
        footer.spacing = 8
        footer.translatesAutoresizingMaskIntoConstraints = false

        view.addSubview(kindPicker)
        view.addSubview(searchField)
        view.addSubview(scrollView)
        view.addSubview(emptyLabel)
        view.addSubview(bottomDivider)
        view.addSubview(footer)

        NSLayoutConstraint.activate([
            kindPicker.topAnchor.constraint(equalTo: view.topAnchor, constant: 8),
            kindPicker.leadingAnchor.constraint(equalTo: view.leadingAnchor, constant: 12),
            kindPicker.trailingAnchor.constraint(equalTo: view.trailingAnchor, constant: -12),
            searchField.topAnchor.constraint(equalTo: kindPicker.bottomAnchor, constant: 8),
            searchField.leadingAnchor.constraint(equalTo: view.leadingAnchor, constant: 12),
            searchField.trailingAnchor.constraint(equalTo: view.trailingAnchor, constant: -12),
            scrollView.topAnchor.constraint(equalTo: searchField.bottomAnchor, constant: 8),
            scrollView.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            scrollView.trailingAnchor.constraint(equalTo: view.trailingAnchor),
            scrollView.bottomAnchor.constraint(equalTo: bottomDivider.topAnchor),
            emptyLabel.centerXAnchor.constraint(equalTo: scrollView.centerXAnchor),
            emptyLabel.centerYAnchor.constraint(equalTo: scrollView.centerYAnchor),
            bottomDivider.bottomAnchor.constraint(equalTo: footer.topAnchor, constant: -4),
            bottomDivider.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            bottomDivider.trailingAnchor.constraint(equalTo: view.trailingAnchor),
            bottomDivider.heightAnchor.constraint(equalToConstant: 1),
            footer.leadingAnchor.constraint(equalTo: view.leadingAnchor, constant: 12),
            footer.trailingAnchor.constraint(equalTo: view.trailingAnchor, constant: -12),
            footer.bottomAnchor.constraint(equalTo: view.bottomAnchor, constant: -6),
            footer.heightAnchor.constraint(equalToConstant: 22),
            view.heightAnchor.constraint(equalToConstant: 280),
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
        emptyLabel.isHidden = filteredCount > 0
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
        bottomDivider.isHidden = !hasAny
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
    private let favoriteButton = NSButton()
    private let deleteButton = NSButton()
    var onDelete: (() -> Void)?
    var onFavoriteToggle: (() -> Void)?

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        [titleLabel, previewLabel, detailLabel, favoriteButton, deleteButton].forEach { $0.translatesAutoresizingMaskIntoConstraints = false }
        titleLabel.font = .preferredFont(forTextStyle: .callout)
        titleLabel.textColor = .labelColor
        titleLabel.lineBreakMode = .byTruncatingTail
        previewLabel.font = .preferredFont(forTextStyle: .callout)
        previewLabel.textColor = .secondaryLabelColor
        previewLabel.lineBreakMode = .byTruncatingTail
        detailLabel.font = .systemFont(ofSize: NSFont.smallSystemFontSize - 1)
        detailLabel.textColor = .tertiaryLabelColor

        configureButton(favoriteButton, symbol: "star", title: String(localized: "Favorite"), action: #selector(favoriteTapped))
        configureButton(deleteButton, symbol: "xmark.circle.fill", title: String(localized: "Delete"), action: #selector(deleteTapped))
        addSubview(titleLabel)
        addSubview(previewLabel)
        addSubview(detailLabel)
        addSubview(favoriteButton)
        addSubview(deleteButton)
        NSLayoutConstraint.activate([
            titleLabel.topAnchor.constraint(equalTo: topAnchor, constant: 6),
            titleLabel.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 12),
            titleLabel.trailingAnchor.constraint(equalTo: favoriteButton.leadingAnchor, constant: -6),
            previewLabel.topAnchor.constraint(equalTo: titleLabel.bottomAnchor, constant: 3),
            previewLabel.leadingAnchor.constraint(equalTo: titleLabel.leadingAnchor),
            previewLabel.trailingAnchor.constraint(equalTo: titleLabel.trailingAnchor),
            detailLabel.topAnchor.constraint(equalTo: previewLabel.bottomAnchor, constant: 3),
            detailLabel.leadingAnchor.constraint(equalTo: titleLabel.leadingAnchor),
            detailLabel.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -12),
            detailLabel.bottomAnchor.constraint(equalTo: bottomAnchor, constant: -5),
            favoriteButton.trailingAnchor.constraint(equalTo: deleteButton.leadingAnchor, constant: -4),
            favoriteButton.centerYAnchor.constraint(equalTo: titleLabel.centerYAnchor),
            favoriteButton.widthAnchor.constraint(equalToConstant: 16),
            favoriteButton.heightAnchor.constraint(equalToConstant: 16),
            deleteButton.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -12),
            deleteButton.centerYAnchor.constraint(equalTo: titleLabel.centerYAnchor),
            deleteButton.widthAnchor.constraint(equalToConstant: 16),
            deleteButton.heightAnchor.constraint(equalToConstant: 16),
        ])
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    private func configureButton(_ button: NSButton, symbol: String, title: String, action: Selector) {
        button.image = NSImage(systemSymbolName: symbol, accessibilityDescription: title)?
            .withSymbolConfiguration(.init(pointSize: 10, weight: .regular))
        button.imagePosition = .imageOnly
        button.isBordered = false
        button.bezelStyle = .shadowlessSquare
        button.contentTintColor = .tertiaryLabelColor
        button.toolTip = title
        button.target = self
        button.action = action
    }

    func configure(with conversation: ChatConversation) {
        titleLabel.stringValue = conversation.title
        previewLabel.stringValue = conversation.messages.last?.content ?? ""
        detailLabel.stringValue = [conversation.modelName, Self.relativeTime(conversation.updatedAt)].filter { !$0.isEmpty }.joined(separator: " · ")
        setFavorited(conversation.favoritedAt != nil)
    }

    func setFavorited(_ favorited: Bool) {
        let title = favorited ? String(localized: "Unfavorite") : String(localized: "Favorite")
        favoriteButton.image = NSImage(systemSymbolName: favorited ? "star.fill" : "star", accessibilityDescription: title)?
            .withSymbolConfiguration(.init(pointSize: 10, weight: favorited ? .bold : .regular))
        favoriteButton.contentTintColor = favorited ? .systemYellow : .tertiaryLabelColor
        favoriteButton.toolTip = title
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
