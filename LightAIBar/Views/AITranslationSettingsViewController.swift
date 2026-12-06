import AppKit
import Combine

final class AITranslationSettingsViewController: NSViewController, NSWindowDelegate {
    private static var windowController: NSWindowController?
    private var settings: AppSettings { SharedEnvironment.shared.appSettings }
    private let aiSettings: AISettings

    init(aiSettings: AISettings = .shared) {
        self.aiSettings = aiSettings
        super.init(nibName: nil, bundle: nil)
    }

    required init?(coder: NSCoder) {
        aiSettings = .shared
        super.init(coder: coder)
    }
    private let profiles = CapsulePopUpButton(frame: .zero, pullsDown: false)
    private let destination = NSTextField(labelWithString: "")
    private let promptScroll = NSTextView.scrollableTextView()
    private var promptView: NSTextView { promptScroll.documentView as! NSTextView }
    private let validationLabel = NSTextField(wrappingLabelWithString: "")
    private var profileSubscription: AnyCancellable?

    static func show() {
        if let window = windowController?.window {
            window.makeKeyAndOrderFront(nil)
            return
        }
        let controller = AITranslationSettingsViewController()
        let window = NSWindow(contentViewController: controller)
        window.title = String(localized: "AI Translation")
        window.styleMask = [.titled, .closable, .resizable]
        window.contentMinSize = NSSize(width: 450, height: 350)
        window.isReleasedWhenClosed = false
        window.delegate = controller
        window.level = .floating
        window.collectionBehavior = [.moveToActiveSpace, .fullScreenAuxiliary]
        window.center()
        windowController = NSWindowController(window: window)
        NSApp.activate(ignoringOtherApps: true)
        window.makeKeyAndOrderFront(nil)
    }

    func windowWillClose(_ notification: Notification) { Self.windowController = nil }

    override func loadView() {
        view = SettingsFormLayout.windowContent(size: NSSize(width: 500, height: 380))
        buildLayout()
    }

    override func viewDidLoad() {
        super.viewDidLoad()
        refreshProfiles(selected: settings.aiTranslationProfileID)
        promptView.string = settings.aiTranslationPrompt.template
        profileSubscription = NotificationCenter.default.publisher(for: AISettings.didChangeNotification, object: aiSettings)
            .sink { [weak self] _ in
                guard let self else { return }
                self.refreshProfiles(selected: self.selectedProfileID)
            }
    }

    private var selectedProfileID: UUID? {
        (profiles.selectedItem?.representedObject as? String).flatMap(UUID.init(uuidString:))
    }

    private func refreshProfiles(selected: UUID?) {
        profiles.removeAllItems()
        let follow = NSMenuItem(title: String(localized: "Follow the current Quick Chat model"), action: nil, keyEquivalent: "")
        profiles.menu?.addItem(follow)
        for profile in aiSettings.profiles {
            let address = addressLabel(for: profile)
            let title = [profile.name, profile.model, address ?? ""].filter { !$0.isEmpty }.joined(separator: " · ")
            let item = NSMenuItem(title: title, action: nil, keyEquivalent: "")
            item.toolTip = address
            item.representedObject = profile.id.uuidString
            profiles.menu?.addItem(item)
        }
        if let selected, !aiSettings.profiles.contains(where: { $0.id == selected }) {
            let item = NSMenuItem(title: String(localized: "Selected profile is unavailable"), action: nil, keyEquivalent: "")
            item.representedObject = selected.uuidString
            profiles.menu?.addItem(item)
        }
        profiles.select(profiles.itemArray.first { ($0.representedObject as? String) == selected?.uuidString } ?? follow)
        updateDestination()
    }

    private func addressLabel(for profile: AIProviderProfile) -> String? {
        guard let url = try? profile.configurationWithoutKey.endpointURL(requireAPIKey: false, requireModel: false),
              var parts = URLComponents(url: url, resolvingAgainstBaseURL: false) else { return nil }
        parts.query = nil
        return parts.string
    }

    @objc private func updateDestination() {
        let id = selectedProfileID ?? aiSettings.activeProfileID
        let address = aiSettings.profiles.first { $0.id == id }.flatMap(addressLabel)
        // 已配置的地址已在模型选择器中显示，只在无法解析服务时展示错误。
        destination.stringValue = address == nil
            ? String(localized: "No AI translation service is configured for this selection.") : ""
        destination.isHidden = address != nil
    }

    private func buildLayout() {
        let modelLabel = NSTextField(labelWithString: String(localized: "Translation model"))
        profiles.setAccessibilityLabel(modelLabel.stringValue)
        profiles.cell?.lineBreakMode = .byTruncatingMiddle
        profiles.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        profiles.setContentHuggingPriority(.defaultLow, for: .horizontal)
        profiles.target = self
        profiles.action = #selector(updateDestination)
        let modelRow = NSStackView(views: [modelLabel, profiles])
        modelRow.alignment = .centerY
        modelRow.spacing = 8
        modelLabel.setContentCompressionResistancePriority(.required, for: .horizontal)

        destination.textColor = .secondaryLabelColor
        destination.font = .systemFont(ofSize: NSFont.smallSystemFontSize)
        destination.lineBreakMode = .byTruncatingMiddle
        let promptLabel = NSTextField(labelWithString: String(localized: "Translation prompt template"))
        promptLabel.font = .boldSystemFont(ofSize: NSFont.systemFontSize)
        validationLabel.font = .systemFont(ofSize: NSFont.smallSystemFontSize)
        validationLabel.textColor = .systemRed
        validationLabel.isHidden = true

        promptScroll.borderType = .noBorder
        promptScroll.drawsBackground = false
        promptScroll.scrollerStyle = .overlay
        promptScroll.autohidesScrollers = true
        promptView.drawsBackground = false
        promptScroll.hasVerticalScroller = true
        promptScroll.heightAnchor.constraint(greaterThanOrEqualToConstant: 120).isActive = true
        promptView.setAccessibilityLabel(promptLabel.stringValue)
        promptView.isRichText = false
        promptView.allowsUndo = true
        promptView.isAutomaticQuoteSubstitutionEnabled = false
        promptView.isAutomaticDashSubstitutionEnabled = false
        promptView.isAutomaticTextReplacementEnabled = false
        promptView.isAutomaticSpellingCorrectionEnabled = false
        promptView.font = .systemFont(ofSize: NSFont.systemFontSize)
        promptView.textContainerInset = NSSize(width: 6, height: 6)

        let restore = SettingsFormLayout.button(String(localized: "Restore Default"), target: self, action: #selector(restoreDefault))
        let cancel = SettingsFormLayout.button(String(localized: "Cancel"), target: self, action: #selector(close))
        let save = SettingsFormLayout.button(String(localized: "Save"), target: self, action: #selector(saveSettings), primary: true)
        cancel.keyEquivalent = "\u{1B}"
        save.keyEquivalent = "\r"
        let buttons = NSStackView(views: [restore, NSView(), cancel, save])
        buttons.alignment = .centerY
        let modelGroup = SettingsFormLayout.group([modelRow, destination], spacing: 6)
        let editorGroup = SettingsFormLayout.group([promptLabel, SettingsFormLayout.input(promptScroll)], spacing: 6)
        let form = SettingsFormLayout.column([modelGroup, editorGroup], spacing: 12)
        let inset: CGFloat = 16
        let scroll = SettingsFormLayout.scrollForm(form, inset: inset)
        view.addSubview(scroll)

        let footer = NSStackView(views: [validationLabel, buttons])
        footer.orientation = .vertical
        footer.alignment = .leading
        footer.spacing = 4
        footer.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(footer)

        // Give spare height to the editor. At the minimum window size the
        // document can exceed the viewport without pushing the actions away.
        let fitViewport = form.heightAnchor.constraint(equalTo: scroll.heightAnchor, constant: -2 * inset)
        fitViewport.priority = .defaultLow
        NSLayoutConstraint.activate([
            fitViewport,
            form.heightAnchor.constraint(greaterThanOrEqualTo: scroll.heightAnchor, constant: -2 * inset),
            scroll.topAnchor.constraint(equalTo: view.topAnchor),
            scroll.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            scroll.trailingAnchor.constraint(equalTo: view.trailingAnchor),
            scroll.bottomAnchor.constraint(equalTo: footer.topAnchor, constant: -8),
            footer.leadingAnchor.constraint(equalTo: view.leadingAnchor, constant: inset),
            footer.trailingAnchor.constraint(equalTo: view.trailingAnchor, constant: -inset),
            footer.bottomAnchor.constraint(equalTo: view.bottomAnchor, constant: -12),
            validationLabel.widthAnchor.constraint(equalTo: footer.widthAnchor),
            buttons.widthAnchor.constraint(equalTo: footer.widthAnchor),
        ])
    }

    @objc private func restoreDefault() {
        promptView.string = AITranslationPrompt.standard.template
        validationLabel.isHidden = true
    }

    @objc private func saveSettings() {
        guard let prompt = AITranslationPrompt(template: promptView.string) else {
            validationLabel.stringValue = String(localized: "Enter translation instructions and include {{text}} exactly once.")
            validationLabel.isHidden = false
            view.window?.makeFirstResponder(promptView)
            return
        }
        settings.aiTranslationProfileID = selectedProfileID
        settings.aiTranslationPrompt = prompt
        close()
    }

    @objc private func close() { view.window?.close() }
}
