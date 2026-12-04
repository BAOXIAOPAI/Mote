import AppKit
import Combine

final class AITranslationSettingsViewController: NSViewController, NSWindowDelegate {
    private static var windowController: NSWindowController?
    private var settings: AppSettings { SharedEnvironment.shared.appSettings }
    private let aiSettings = AISettings.shared
    private let profiles = NSPopUpButton()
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
        view = NSView(frame: NSRect(x: 0, y: 0, width: 500, height: 380))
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
        destination.stringValue = address.map { String(localized: "Sends source text to: \($0)") }
            ?? String(localized: "No AI translation service is configured for this selection.")
        destination.toolTip = destination.stringValue
    }

    private func buildLayout() {
        let modelLabel = NSTextField(labelWithString: String(localized: "Translation model"))
        profiles.setAccessibilityLabel(modelLabel.stringValue)
        profiles.cell?.lineBreakMode = .byTruncatingMiddle
        profiles.target = self
        profiles.action = #selector(updateDestination)
        let modelRow = NSStackView(views: [modelLabel, profiles])
        modelRow.alignment = .centerY
        modelRow.spacing = 8
        modelLabel.setContentCompressionResistancePriority(.required, for: .horizontal)

        destination.textColor = .secondaryLabelColor
        destination.font = .systemFont(ofSize: NSFont.smallSystemFontSize)
        destination.lineBreakMode = .byTruncatingMiddle
        let timeoutHint = makeHint(String(localized: "Uses the selected profile’s timeout from AI settings, not the Apple / Google timeout."))
        let promptLabel = NSTextField(labelWithString: String(localized: "Translation prompt template"))
        promptLabel.font = .boldSystemFont(ofSize: NSFont.systemFontSize)
        let promptHint = makeHint(String(localized: "Use {{sourceLang}} for the source language, {{targetLang}} for the target language, and {{text}} once for the source text."))
        validationLabel.font = .systemFont(ofSize: NSFont.smallSystemFontSize)
        validationLabel.textColor = .systemRed
        validationLabel.isHidden = true

        promptScroll.borderType = .bezelBorder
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

        let restore = NSButton(title: String(localized: "Restore Default"), target: self, action: #selector(restoreDefault))
        let cancel = NSButton(title: String(localized: "Cancel"), target: self, action: #selector(close))
        let save = NSButton(title: String(localized: "Save"), target: self, action: #selector(saveSettings))
        cancel.keyEquivalent = "\u{1B}"
        save.keyEquivalent = "\r"
        let buttons = NSStackView(views: [restore, NSView(), cancel, save])
        buttons.alignment = .centerY
        let form = NSStackView(views: [modelRow, destination, timeoutHint, promptLabel, promptHint, promptScroll, validationLabel, buttons])
        form.orientation = .vertical
        form.alignment = .leading
        form.spacing = 8
        form.setCustomSpacing(16, after: timeoutHint)
        form.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(form)
        NSLayoutConstraint.activate([
            form.topAnchor.constraint(equalTo: view.topAnchor, constant: 16),
            form.bottomAnchor.constraint(equalTo: view.bottomAnchor, constant: -16),
            form.leadingAnchor.constraint(equalTo: view.leadingAnchor, constant: 18),
            form.trailingAnchor.constraint(equalTo: view.trailingAnchor, constant: -18),
            modelRow.widthAnchor.constraint(equalTo: form.widthAnchor),
            destination.widthAnchor.constraint(equalTo: form.widthAnchor),
            timeoutHint.widthAnchor.constraint(equalTo: form.widthAnchor),
            promptHint.widthAnchor.constraint(equalTo: form.widthAnchor),
            promptScroll.widthAnchor.constraint(equalTo: form.widthAnchor),
            validationLabel.widthAnchor.constraint(equalTo: form.widthAnchor),
            buttons.widthAnchor.constraint(equalTo: form.widthAnchor),
        ])
    }

    private func makeHint(_ message: String) -> NSTextField {
        let label = NSTextField(wrappingLabelWithString: message)
        label.textColor = .secondaryLabelColor
        label.font = .systemFont(ofSize: NSFont.smallSystemFontSize)
        return label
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
