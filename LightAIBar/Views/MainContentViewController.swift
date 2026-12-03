import AppKit
import Combine

final class MainContentViewController: NSViewController {
    var onPreferredSizeChange: ((NSSize) -> Void)?

    private var segmented: ModernSegmentedControl!
    private var tabBar: NSStackView!
    private var divider: NSBox!
    private var containerView: NSView!
    private let translationVC = TranslationViewController()
    private let chatVC = AIChatViewController()
    private let historyVC = HistoryViewController()
    private let settingsVC = SettingsViewController()
    private var cancellables: Set<AnyCancellable> = []
    private var lastReportedSize: NSSize = .zero
    private var sizeUpdateScheduled = false

    private var appState: AppState { SharedEnvironment.shared.appState }

    override func loadView() {
        let root = NSView()
        root.translatesAutoresizingMaskIntoConstraints = false
        view = root
        buildLayout()
    }

    override func viewDidLoad() {
        super.viewDidLoad()
        addChild(chatVC)
        addChild(translationVC)
        addChild(historyVC)
        addChild(settingsVC)
        historyVC.onSelectConversation = { [weak self] conversation in
            guard let self else { return }
            self.chatVC.restoreConversation(conversation)
            self.appState.activeTab = .chat
        }
        historyVC.onDeleteConversations = { [weak self] identifiers in
            self?.chatVC.forgetConversations(identifiers)
        }

        // @Published replays its current value on subscribe, so this also
        // shows the initial tab. Child views load lazily on first display,
        // which keeps the translation stack (and its Apple Translation host)
        // unloaded until the Translate tab is actually opened.
        appState.$activeTab
            .removeDuplicates()
            .sink { [weak self] tab in
                self?.applyTab(tab)
            }
            .store(in: &cancellables)
    }

    override func viewDidLayout() {
        super.viewDidLayout()
        guard !sizeUpdateScheduled else { return }
        sizeUpdateScheduled = true
        // Measuring fitting sizes and resizing the panel can trigger another AppKit layout pass.
        DispatchQueue.main.async { [weak self] in
            guard let self else { return }
            self.sizeUpdateScheduled = false
            self.updatePreferredContentSize()
        }
    }

    private func updatePreferredContentSize() {
        // `view.fittingSize` reads the current stretched layout, not the natural
        // minimum: if the window is currently taller than needed, the tabBar
        // absorbs the slack and fittingSize keeps reporting the old height —
        // so the popover never shrinks back after the content shrinks. Sum
        // the children's own fittingSize instead to get the true minimum.
        let content = 8 + tabBar.fittingSize.height + 6 + divider.fittingSize.height + containerView.fittingSize.height
        let size = NSSize(width: 340, height: max(170, content))
        guard size != lastReportedSize else { return }
        lastReportedSize = size
        preferredContentSize = size
        onPreferredSizeChange?(size)
    }

    // MARK: - Layout

    private func buildLayout() {
        segmented = ModernSegmentedControl(labels: AppState.Tab.allCases.map(Self.title(for:)))
        segmented.selectedSegment = 0
        segmented.onSelectionChange = { [weak self] _ in self?.tabChanged() }
        segmented.translatesAutoresizingMaskIntoConstraints = false

        tabBar = NSStackView(views: [segmented])
        tabBar.orientation = .horizontal
        tabBar.distribution = .fill
        tabBar.translatesAutoresizingMaskIntoConstraints = false

        divider = NSBox()
        divider.boxType = .separator
        divider.translatesAutoresizingMaskIntoConstraints = false

        containerView = NSView()
        containerView.translatesAutoresizingMaskIntoConstraints = false

        view.addSubview(tabBar)
        view.addSubview(divider)
        view.addSubview(containerView)

        NSLayoutConstraint.activate([
            tabBar.topAnchor.constraint(equalTo: view.topAnchor, constant: 8),
            tabBar.leadingAnchor.constraint(equalTo: view.leadingAnchor, constant: 12),
            tabBar.trailingAnchor.constraint(equalTo: view.trailingAnchor, constant: -12),

            divider.topAnchor.constraint(equalTo: tabBar.bottomAnchor, constant: 6),
            divider.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            divider.trailingAnchor.constraint(equalTo: view.trailingAnchor),
            divider.heightAnchor.constraint(equalToConstant: 1),

            containerView.topAnchor.constraint(equalTo: divider.bottomAnchor),
            containerView.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            containerView.trailingAnchor.constraint(equalTo: view.trailingAnchor),
            containerView.bottomAnchor.constraint(equalTo: view.bottomAnchor),

            // AppKit lowers required constraints on the window/popover's top-level
            // content view to priority 501, so pinning width on `view` lets the
            // content shrink when fittingSize drops (e.g. during translation while
            // the output body is just a spinner). Anchor width on a child view
            // instead — child constraints keep their priority.
            containerView.widthAnchor.constraint(equalToConstant: 340),
            view.heightAnchor.constraint(greaterThanOrEqualToConstant: 170),
        ])

        // Safety net: even if AppKit lowers this one, the child containerView's
        // required width=340 still wins; but this stops the popover/panel from
        // ever growing the content view wider than 340 under edge conditions.
        let maxWidth = view.widthAnchor.constraint(lessThanOrEqualToConstant: 340)
        maxWidth.priority = .required
        maxWidth.isActive = true
    }

    // MARK: - Tabs

    private static func title(for tab: AppState.Tab) -> String {
        switch tab {
        case .chat: String(localized: "Chat")
        case .translate: String(localized: "Translate")
        case .history: String(localized: "History")
        case .settings: String(localized: "Settings")
        }
    }

    @objc private func tabChanged() {
        let tabs = AppState.Tab.allCases
        guard tabs.indices.contains(segmented.selectedSegment) else { return }
        appState.activeTab = tabs[segmented.selectedSegment]
    }

    private func applyTab(_ tab: AppState.Tab) {
        segmented.selectedSegment = AppState.Tab.allCases.firstIndex(of: tab) ?? 0
        switch tab {
        case .chat: showChat()
        case .translate: showTranslate()
        case .history: showHistory()
        case .settings: showSettings()
        }
    }

    private func showChat() {
        swap(to: chatVC.view)
        chatVC.focusInput()
    }

    private func showTranslate() {
        swap(to: translationVC.view)
        // Drop focus into the input with the caret at the end so the user can
        // keep typing immediately after switching tabs, without a click.
        translationVC.focusInputAtEnd()
    }

    private func showHistory() {
        swap(to: historyVC.view)
        // Park the cursor in the search pill so the user can type a query
        // right away. HistoryViewController skips this if the pill is hidden
        // (empty history state).
        historyVC.focusSearchField()
    }

    private func showSettings() {
        swap(to: settingsVC.view)
    }

    // MARK: - Shortcuts

    /// Forward the panel's ⌘C shortcut to the translation tab — only when
    /// that tab is the active one. History and Settings keep their default
    /// copy behavior (e.g. copying selected text from the history search).
    func handleGlobalCopyShortcut() -> Bool {
        guard appState.activeTab == .translate else { return false }
        return translationVC.handleGlobalCopyShortcut()
    }

    func handleSubmitShortcut() -> Bool {
        guard appState.activeTab == .chat else { return false }
        return chatVC.handleSubmitShortcut()
    }

    private func swap(to child: NSView) {
        for sub in containerView.subviews { sub.removeFromSuperview() }
        child.translatesAutoresizingMaskIntoConstraints = false
        containerView.addSubview(child)
        NSLayoutConstraint.activate([
            child.topAnchor.constraint(equalTo: containerView.topAnchor),
            child.bottomAnchor.constraint(equalTo: containerView.bottomAnchor),
            child.leadingAnchor.constraint(equalTo: containerView.leadingAnchor),
            child.trailingAnchor.constraint(equalTo: containerView.trailingAnchor),
        ])
        view.needsLayout = true
    }
}
