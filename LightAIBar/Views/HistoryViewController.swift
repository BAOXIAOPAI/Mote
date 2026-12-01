import AppKit
import SwiftData

final class HistoryViewController: NSViewController {
    private var searchField: SearchPillField!
    private var tableView: NSTableView!
    private var scrollView: NSScrollView!
    private var emptyLabel: NSTextField!
    private var countLabel: NSTextField!
    private var clearAllButton: NSButton!
    private var bottomDivider: NSBox!

    private var allRecords: [TranslationRecord] = []
    private var filteredRecords: [TranslationRecord] = []
    private var searchText: String = "" {
        didSet { applyFilter() }
    }

    private var appState: AppState { SharedEnvironment.shared.appState }
    private var modelContext: ModelContext {
        SharedEnvironment.shared.modelContainer.mainContext
    }

    /// Softened "destructive red" for the Clear All footer button. Tuned per
    /// appearance — a deep brick red in light mode and a muted warmer red in
    /// dark mode — so the tint reads as destructive without the orangey glow
    /// of `.systemRed` against the popover's vibrancy material.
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
        NotificationCenter.default.addObserver(
            self,
            selector: #selector(reloadRecords),
            name: .translationHistoryDidChange,
            object: nil
        )
        reloadRecords()
    }

    override func viewWillAppear() {
        super.viewWillAppear()
        reloadRecords()
    }

    // MARK: - Layout

    private func buildLayout() {
        // NSSearchField's bezel is drawn outside NSCell.draw on modern macOS,
        // so overriding the cell's draw methods doesn't intercept the white
        // pill. Instead, roll our own pill: translucent rounded background,
        // magnifier glyph, borderless NSTextField for input. Same silhouette
        // as the stock search field, but the fill blends with the popover's
        // vibrancy material instead of reading as a bright white card.
        searchField = SearchPillField()
        searchField.placeholderString = String(localized: "Search history…")
        searchField.translatesAutoresizingMaskIntoConstraints = false
        searchField.onTextChange = { [weak self] text in
            self?.searchText = text
        }

        tableView = NSTableView()
        tableView.headerView = nil
        tableView.rowHeight = 64
        tableView.intercellSpacing = NSSize(width: 0, height: 0)
        // `.plain` + clear background lets the popover's vibrancy material show
        // through. `.inset` draws its own opaque backdrop that makes the History
        // tab look noticeably darker/flatter than the Translate tab.
        tableView.style = .plain
        tableView.backgroundColor = .clear
        tableView.selectionHighlightStyle = .regular
        // Single-click `action` instead of a `selectionDidChange` hook: the
        // action only fires when the row background is clicked — clicks on
        // interactive subviews (like the per-row delete button) are consumed
        // by those controls and don't open the record.
        tableView.target = self
        tableView.action = #selector(rowClicked)
        tableView.dataSource = self
        tableView.delegate = self

        let col = NSTableColumn(identifier: .init("record"))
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
        let trashConfig = NSImage.SymbolConfiguration(pointSize: 13, weight: .regular)
        clearAllButton.image = NSImage(systemSymbolName: "trash", accessibilityDescription: String(localized: "Clear All"))?
            .withSymbolConfiguration(trashConfig)
        clearAllButton.imagePosition = .imageOnly
        clearAllButton.isBordered = false
        clearAllButton.bezelStyle = .shadowlessSquare
        // Straight `.systemRed` reads as too saturated / orangey against the
        // popover's vibrancy material — it calls more attention than a
        // tucked-away footer control should. Use a custom darker red tuned per
        // appearance: a brick red in light mode (deep, grounded), a softened
        // red in dark mode (enough luminance to stay legible on the dark
        // material without glowing).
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

        view.addSubview(searchField)
        view.addSubview(scrollView)
        view.addSubview(emptyLabel)
        view.addSubview(bottomDivider)
        view.addSubview(footer)

        NSLayoutConstraint.activate([
            searchField.topAnchor.constraint(equalTo: view.topAnchor, constant: 8),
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

    // MARK: - Data

    @objc private func reloadRecords() {
        let descriptor = FetchDescriptor<TranslationRecord>(
            sortBy: [SortDescriptor(\.timestamp, order: .reverse)]
        )
        let fetched = (try? modelContext.fetch(descriptor)) ?? []
        // Favorited rows float to the top in favorited-at ascending order
        // (earlier favorites above later ones, per product spec). Unfavorited
        // rows follow in the default timestamp-descending order from the
        // fetch.
        let favorited = fetched
            .filter { $0.favoritedAt != nil }
            .sorted { ($0.favoritedAt ?? .distantPast) < ($1.favoritedAt ?? .distantPast) }
        let unfavorited = fetched.filter { $0.favoritedAt == nil }
        allRecords = favorited + unfavorited
        applyFilter()
    }

    private func applyFilter() {
        let query = searchText.lowercased()
        if query.isEmpty {
            filteredRecords = allRecords
        } else {
            filteredRecords = allRecords.filter {
                $0.sourceText.lowercased().contains(query) ||
                $0.targetText.lowercased().contains(query)
            }
        }
        tableView.reloadData()
        emptyLabel.stringValue = searchText.isEmpty
            ? String(localized: "No History")
            : String(localized: "No Results")
        emptyLabel.isHidden = !filteredRecords.isEmpty
        countLabel.stringValue = String(format: String(localized: "%lld records"), allRecords.count)
        // Clear-all doesn't touch favorited rows, so when every remaining
        // record is favorited the button would be a visible no-op — hide it
        // in that state (and when the list is empty) to match the affordance
        // to what it actually does.
        clearAllButton.isHidden = !allRecords.contains { $0.favoritedAt == nil }
        // When the entire history is empty, the search pill and the footer
        // count both read as visual noise around the "No History" label —
        // collapse them so the empty state is just the centered label.
        let hasAny = !allRecords.isEmpty
        searchField.isHidden = !hasAny
        countLabel.isHidden = !hasAny
        bottomDivider.isHidden = !hasAny
    }

    /// Focus the search pill. Called when the History tab becomes visible so
    /// the user can start searching immediately. Deferred a runloop tick so
    /// `view.window` is wired up even on the first swap into the tab.
    /// The pill collapses on an empty history, so bail quietly in that case
    /// rather than grabbing focus for a hidden control.
    func focusSearchField() {
        DispatchQueue.main.async { [weak self] in
            guard let self, !self.searchField.isHidden, self.view.window != nil else { return }
            self.searchField.focusField()
        }
    }

    // MARK: - Actions

    @objc private func rowClicked() {
        let idx = tableView.clickedRow
        guard idx >= 0, idx < filteredRecords.count else { return }
        openRecord(filteredRecords[idx])
    }

    private func deleteRecord(_ record: TranslationRecord) {
        modelContext.delete(record)
        try? modelContext.save()
        // The in-flight typing session may be holding a reference to this
        // row; force the next translation to create a fresh row.
        SharedEnvironment.shared.translationManager.endCurrentSession()
        reloadRecords()
    }

    @objc private func clearAll() {
        for record in allRecords where record.favoritedAt == nil {
            modelContext.delete(record)
        }
        try? modelContext.save()
        SharedEnvironment.shared.translationManager.endCurrentSession()
        reloadRecords()
    }

    /// Toggle favorite state on a record. Intentionally does NOT call
    /// `reloadRecords()` — per product spec, the row stays where it is in the
    /// current view and only jumps to the top the next time the history tab
    /// is opened (or otherwise refreshed via `viewWillAppear` /
    /// `translationHistoryDidChange`). The cell updates its own star glyph.
    private func toggleFavorite(_ record: TranslationRecord) {
        record.favoritedAt = record.favoritedAt == nil ? Date() : nil
        try? modelContext.save()
    }

    private func openRecord(_ record: TranslationRecord) {
        // Flag the $inputText / $engineList subscribers to skip translation
        // for this tick. Those subscribers dispatch their "should I translate?"
        // check onto the main queue after the sink fires synchronously, so we
        // re-enable the flag via a follow-up main-queue async block —
        // guaranteed to run after every sink-scheduled block from this fill.
        appState.isReplayingContent = true
        SharedEnvironment.shared.translationManager.cancelTranslation()
        // Restoring a row isn't a continuation of whatever session was in
        // flight — if the user edits the restored text, that edit should
        // start a brand new session instead of mutating an unrelated row.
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
        DispatchQueue.main.async { [weak self] in
            self?.appState.isReplayingContent = false
        }
    }
}

extension HistoryViewController: NSTableViewDataSource, NSTableViewDelegate {
    func numberOfRows(in tableView: NSTableView) -> Int {
        filteredRecords.count
    }

    func tableView(_ tableView: NSTableView, viewFor tableColumn: NSTableColumn?, row: Int) -> NSView? {
        let cell = HistoryRowCell()
        cell.configure(with: filteredRecords[row])
        cell.onDelete = { [weak self, weak cell] in
            guard let self, let cell else { return }
            let idx = self.tableView.row(for: cell)
            guard idx >= 0, idx < self.filteredRecords.count else { return }
            self.deleteRecord(self.filteredRecords[idx])
        }
        cell.onFavoriteToggle = { [weak self, weak cell] in
            guard let self, let cell else { return }
            let idx = self.tableView.row(for: cell)
            guard idx >= 0, idx < self.filteredRecords.count else { return }
            let record = self.filteredRecords[idx]
            self.toggleFavorite(record)
            cell.setFavorited(record.favoritedAt != nil)
        }
        return cell
    }

    func tableView(_ tableView: NSTableView, rowViewForRow row: Int) -> NSTableRowView? {
        let rowView = HistorySeparatorRowView()
        // Each row draws its own leading edge separator (a hairline at its
        // top). Row 0 skips it so the list doesn't get a stray line above the
        // first entry — the search bar already provides that visual boundary.
        rowView.drawsTopSeparator = row > 0
        return rowView
    }
}
