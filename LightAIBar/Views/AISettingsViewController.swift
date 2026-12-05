import AppKit
import Combine

@MainActor
final class AISettingsViewController: NSViewController, NSWindowDelegate, NSTextFieldDelegate, NSTextViewDelegate {
    private static var windowController: NSWindowController?

    private let settings: AISettings

    init(settings: AISettings = .shared) {
        self.settings = settings
        super.init(nibName: nil, bundle: nil)
    }

    required init?(coder: NSCoder) {
        settings = .shared
        super.init(coder: coder)
    }
    private let profilePopup = CapsulePopUpButton(frame: .zero, pullsDown: false)
    private let presetPopup = CapsulePopUpButton(frame: .zero, pullsDown: false)
    private let exactURL = NSButton(checkboxWithTitle: String(localized: "Use the URL exactly as entered"), target: nil, action: nil)
    private var credentialAddress: String?
    private let endpointField = NSTextField()
    private let endpointPreview = NSTextField(wrappingLabelWithString: "")
    private let modelField = NSTextField()
    private let modelPopup = CapsulePopUpButton(frame: .zero, pullsDown: false)
    private let apiKeyField = NSSecureTextField()
    private let removeKeyButton = NSButton(checkboxWithTitle: String(localized: "Remove saved key"), target: nil, action: nil)
    private let authPopup = CapsulePopUpButton(frame: .zero, pullsDown: false)
    private let headersView = NSTextView()
    private let allowHTTPButton = NSButton(checkboxWithTitle: String(localized: "Allow plain HTTP for this service"), target: nil, action: nil)
    private let streamingButton = NSButton(checkboxWithTitle: String(localized: "Stream answers as they arrive"), target: nil, action: nil)
    private let reasoningPopup = CapsulePopUpButton(frame: .zero, pullsDown: false)
    private let supportsImagesButton = NSButton(checkboxWithTitle: String(localized: "Supports image input"), target: nil, action: nil)
    private let supportsFilesButton = NSButton(checkboxWithTitle: String(localized: "Supports file attachments"), target: nil, action: nil)
    private let supportsToolsButton = NSButton(checkboxWithTitle: String(localized: "Supports tool calls"), target: nil, action: nil)
    private let tokenLimitPopup = CapsulePopUpButton(frame: .zero, pullsDown: false)
    private let tokenLimitField = NSTextField()
    private let systemRolePopup = CapsulePopUpButton(frame: .zero, pullsDown: false)
    private let timeoutField = NSTextField()
    private let statusLabel = NSTextField(wrappingLabelWithString: "")
    private var testButton: NSButton!
    private var modelsButton: NSButton!
    private var testTask: Task<Void, Never>?
    private var modelsTask: Task<Void, Never>?
    private var apiKeyEditOrigin: String?
    private var isLoadingProfile = false
    private var isDirty = false
    private var editingProfileID: UUID?
    private var isUpdatingSettings = false
    private var settingsSubscription: AnyCancellable?

    private let presets: [(String, String, AIAuthentication)] = [
        ("Custom", "", .bearer),
        ("OpenAI", "https://api.openai.com/v1", .bearer),
        ("DeepSeek", "https://api.deepseek.com", .bearer),
        ("OpenRouter", "https://openrouter.ai/api/v1", .bearer),
        ("Gemini OpenAI compatible", "https://generativelanguage.googleapis.com/v1beta/openai", .bearer),
        ("Azure OpenAI v1", "https://YOUR-RESOURCE.openai.azure.com/openai/v1", .apiKey),
        ("阿里云百炼 · 北京", "https://dashscope.aliyuncs.com/compatible-mode/v1", .bearer),
        ("硅基流动 · 中国", "https://api.siliconflow.cn/v1", .bearer),
        ("火山方舟 · 北京", "https://ark.cn-beijing.volces.com/api/v3", .bearer),
        ("Ollama", "http://localhost:11434/v1", .none),
        ("LM Studio", "http://localhost:1234/v1", .none),
    ]

    static func show() {
        if let existing = windowController?.window {
            NSApp.activate(ignoringOtherApps: true)
            existing.makeKeyAndOrderFront(nil)
            return
        }
        let controller = AISettingsViewController()
        let window = NSWindow(contentViewController: controller)
        window.title = String(localized: "AI settings")
        window.styleMask = [.titled, .closable, .miniaturizable, .resizable]
        window.contentMinSize = NSSize(width: 520, height: 390)
        window.isReleasedWhenClosed = false
        window.collectionBehavior = [.moveToActiveSpace, .fullScreenAuxiliary]
        window.level = .floating
        window.delegate = controller
        window.center()
        windowController = NSWindowController(window: window)
        NSApp.activate(ignoringOtherApps: true)
        window.makeKeyAndOrderFront(nil)
    }

    override func loadView() {
        view = SettingsFormLayout.windowContent(size: NSSize(width: 560, height: 650))
        buildLayout()
    }

    override func viewDidLoad() {
        super.viewDidLoad()
        loadActiveProfile()
        settingsSubscription = NotificationCenter.default.publisher(for: AISettings.didChangeNotification)
            .sink { [weak self] notification in
                guard let self, let source = notification.object as? AISettings,
                      source === self.settings, !self.isUpdatingSettings else { return }
                // A draft stays attached to the profile shown in this window,
                // even when the chat picker selects another active profile.
                if self.isDirty, self.settings.profiles.contains(where: { $0.id == self.editingProfileID }) {
                    self.populateProfiles()
                } else {
                    self.cancelTasks()
                    self.loadActiveProfile()
                }
            }
    }

    private func buildLayout() {
        let description = hint(String(localized: "Use an OpenAI-compatible Chat Completions service. Quick Chat uses the active profile. AI Translation can follow it or use a different profile."))
        profilePopup.target = self
        profilePopup.action = #selector(selectProfile)
        let addProfile = SettingsFormLayout.button("+", target: self, action: #selector(addProfile))
        let removeProfile = SettingsFormLayout.button("−", target: self, action: #selector(removeProfile))
        addProfile.setAccessibilityLabel(String(localized: "New AI profile"))
        removeProfile.setAccessibilityLabel(String(localized: "Delete this profile?"))
        let profiles = NSStackView(views: [profilePopup, addProfile, removeProfile, presetPopup])
        profiles.orientation = .horizontal
        profiles.spacing = 6
        for popup in [profilePopup, presetPopup, modelPopup] {
            popup.cell?.lineBreakMode = .byTruncatingTail
            popup.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        }
        profilePopup.setContentHuggingPriority(NSLayoutConstraint.Priority(200), for: .horizontal)

        exactURL.target = self
        exactURL.action = #selector(markDirty)
        for (name, _, _) in presets { presetPopup.addItem(withTitle: name) }
        presetPopup.target = self
        presetPopup.action = #selector(applyPreset(_:))

        endpointField.placeholderString = "https://api.example.com/v1"
        modelField.placeholderString = String(localized: "Model ID or deployment name")
        apiKeyField.placeholderString = String(localized: "Enter a new key to replace the saved key")
        for field in [endpointField, modelField, apiKeyField, tokenLimitField, timeoutField] {
            field.delegate = self
            field.font = .systemFont(ofSize: NSFont.systemFontSize)
            field.translatesAutoresizingMaskIntoConstraints = false
            field.heightAnchor.constraint(greaterThanOrEqualToConstant: 26).isActive = true
            field.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
            field.cell?.isScrollable = true
        }
        endpointPreview.font = .systemFont(ofSize: NSFont.smallSystemFontSize)
        endpointPreview.textColor = .secondaryLabelColor
        endpointPreview.maximumNumberOfLines = 2
        endpointPreview.translatesAutoresizingMaskIntoConstraints = false
        endpointField.target = self
        endpointField.action = #selector(endpointChanged)
        removeKeyButton.target = self
        removeKeyButton.action = #selector(markDirty)

        let endpointGroup = fieldGroup(title: String(localized: "API base URL or complete Chat Completions URL"),
                                       field: endpointField, note: endpointPreview)
        modelPopup.target = self
        modelPopup.action = #selector(selectModel(_:))
        modelPopup.isHidden = true
        modelsButton = SettingsFormLayout.button(String(localized: "Fetch models"), target: self, action: #selector(fetchModels))
        let modelRow = NSStackView(views: [SettingsFormLayout.input(modelField), modelsButton, modelPopup])
        modelRow.orientation = .horizontal
        modelRow.alignment = .centerY
        modelRow.spacing = 6
        modelField.setContentHuggingPriority(.defaultLow, for: .horizontal)

        authPopup.addItems(withTitles: [String(localized: "Bearer token"), String(localized: "api-key header"), String(localized: "No authentication")])
        authPopup.item(at: 0)?.representedObject = AIAuthentication.bearer.rawValue
        authPopup.item(at: 1)?.representedObject = AIAuthentication.apiKey.rawValue
        authPopup.item(at: 2)?.representedObject = AIAuthentication.none.rawValue
        authPopup.target = self
        authPopup.action = #selector(markDirty)

        headersView.font = .systemFont(ofSize: NSFont.systemFontSize)
        headersView.isRichText = false
        headersView.isAutomaticQuoteSubstitutionEnabled = false
        headersView.isAutomaticDashSubstitutionEnabled = false
        headersView.delegate = self
        let headersScroll = NSScrollView()
        headersView.isVerticallyResizable = true
        headersView.autoresizingMask = [.width]
        headersView.textContainer?.widthTracksTextView = true
        headersScroll.documentView = headersView
        headersScroll.hasVerticalScroller = true
        headersScroll.borderType = .noBorder
        headersScroll.drawsBackground = false
        headersScroll.scrollerStyle = .overlay
        headersScroll.autohidesScrollers = true
        headersView.drawsBackground = false
        headersView.textContainerInset = NSSize(width: 2, height: 2)
        headersScroll.translatesAutoresizingMaskIntoConstraints = false
        headersScroll.heightAnchor.constraint(equalToConstant: 56).isActive = true
        let headersGroup = fieldGroup(title: String(localized: "Additional headers (one per line, Name: Value)"),
                                      field: SettingsFormLayout.input(headersScroll))

        allowHTTPButton.target = self
        allowHTTPButton.action = #selector(markDirty)
        streamingButton.target = self
        streamingButton.action = #selector(markDirty)
        reasoningPopup.addItems(withTitles: [String(localized: "Hide reasoning"), String(localized: "Collapse reasoning"), String(localized: "Show reasoning")])
        reasoningPopup.item(at: 0)?.representedObject = AIReasoningDisplayMode.hidden.rawValue
        reasoningPopup.item(at: 1)?.representedObject = AIReasoningDisplayMode.collapsed.rawValue
        reasoningPopup.item(at: 2)?.representedObject = AIReasoningDisplayMode.shown.rawValue
        reasoningPopup.target = self
        reasoningPopup.action = #selector(markDirty)
        for control in [supportsImagesButton, supportsFilesButton, supportsToolsButton] {
            control.target = self
            control.action = #selector(markDirty)
        }

        tokenLimitPopup.addItems(withTitles: [String(localized: "No output limit"), "max_completion_tokens", "max_tokens"])
        tokenLimitPopup.item(at: 0)?.representedObject = "none"
        tokenLimitPopup.item(at: 1)?.representedObject = AITokenLimitField.maxCompletionTokens.rawValue
        tokenLimitPopup.item(at: 2)?.representedObject = AITokenLimitField.maxTokens.rawValue
        tokenLimitPopup.target = self
        tokenLimitPopup.action = #selector(markDirty)
        tokenLimitField.placeholderString = String(localized: "Optional")
        let tokenInput = SettingsFormLayout.input(tokenLimitField)
        let tokenRow = NSStackView(views: [tokenLimitPopup, tokenInput])
        tokenRow.orientation = .horizontal
        tokenRow.spacing = 8
        tokenInput.widthAnchor.constraint(equalToConstant: 100).isActive = true

        systemRolePopup.addItems(withTitles: ["system", "developer", String(localized: "Omit instructions")])
        systemRolePopup.item(at: 0)?.representedObject = AISystemRole.system.rawValue
        systemRolePopup.item(at: 1)?.representedObject = AISystemRole.developer.rawValue
        systemRolePopup.item(at: 2)?.representedObject = AISystemRole.none.rawValue
        systemRolePopup.target = self
        systemRolePopup.action = #selector(markDirty)
        timeoutField.placeholderString = "120"
        let advancedRow = NSStackView(views: [
            fieldGroup(title: String(localized: "Instructions role"), field: systemRolePopup),
            fieldGroup(title: String(localized: "Timeout in seconds"), field: timeoutField),
        ])
        advancedRow.orientation = .horizontal
        advancedRow.distribution = .fillEqually
        advancedRow.spacing = 16

        let keyHint = hint(settings.usesDevelopmentCredentialFile
            ? String(localized: "Development build: credentials are stored in a private local file, not Keychain (not encrypted). Do not use production secrets. Rebuilding keeps them.")
            : String(localized: "Stored in Keychain per service origin. The saved value is never displayed here."))
        let statusLabel = self.statusLabel
        statusLabel.font = .systemFont(ofSize: NSFont.smallSystemFontSize)
        statusLabel.maximumNumberOfLines = 3
        statusLabel.translatesAutoresizingMaskIntoConstraints = false

        testButton = SettingsFormLayout.button(String(localized: "Test Connection"), target: self, action: #selector(testConnection))
        let saveButton = SettingsFormLayout.button(String(localized: "Save"), target: self, action: #selector(saveSettings), primary: true)
        saveButton.keyEquivalent = "\r"
        let buttons = NSStackView(views: [NSView(), testButton, saveButton])
        buttons.orientation = .horizontal
        buttons.spacing = 8

        let service = SettingsFormLayout.group([
            description, profiles, endpointGroup, exactURL,
            fieldGroup(title: String(localized: "Model"), field: modelRow),
        ])
        let credentials = SettingsFormLayout.group([
            fieldGroup(title: String(localized: "API key"), field: apiKeyField, note: keyHint),
            removeKeyButton,
            fieldGroup(title: String(localized: "Authentication"), field: authPopup),
            headersGroup,
            allowHTTPButton,
        ])
        let capabilities = NSStackView(views: [supportsImagesButton, supportsFilesButton, supportsToolsButton])
        capabilities.orientation = .vertical
        capabilities.spacing = 4
        let options = SettingsFormLayout.group([
            streamingButton,
            fieldGroup(title: String(localized: "Reasoning display"), field: reasoningPopup),
            capabilities,
            hint(String(localized: "Tools are optional. Only the local UTC clock is available; unknown tools are rejected and calls are limited to three rounds.")),
            fieldGroup(title: String(localized: "Output token limit"), field: tokenRow),
            advancedRow,
        ])
        let stack = SettingsFormLayout.column([service, credentials, options], spacing: 12)
        let scroll = SettingsFormLayout.scrollForm(stack, inset: 16)
        view.addSubview(scroll)
        let footer = SettingsFormLayout.column([statusLabel, buttons], spacing: 4)
        view.addSubview(footer)
        NSLayoutConstraint.activate([
            scroll.topAnchor.constraint(equalTo: view.topAnchor),
            scroll.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            scroll.trailingAnchor.constraint(equalTo: view.trailingAnchor),
            scroll.bottomAnchor.constraint(equalTo: footer.topAnchor, constant: -8),
            footer.leadingAnchor.constraint(equalTo: view.leadingAnchor, constant: 16),
            footer.trailingAnchor.constraint(equalTo: view.trailingAnchor, constant: -16),
            footer.bottomAnchor.constraint(equalTo: view.bottomAnchor, constant: -12),
            modelPopup.widthAnchor.constraint(lessThanOrEqualToConstant: 180),
        ])
    }

    private func fieldGroup(title: String, field: NSView, note: NSView? = nil) -> NSView {
        let label = NSTextField(wrappingLabelWithString: title)
        label.font = .systemFont(ofSize: NSFont.systemFontSize, weight: .medium)
        let input = field is NSTextField ? SettingsFormLayout.input(field) : field
        var children: [NSView] = [label, input]
        if let note { children.append(note) }
        return SettingsFormLayout.column(children, spacing: 4)
    }

    private func hint(_ text: String) -> NSTextField {
        let label = NSTextField(wrappingLabelWithString: text)
        label.font = .systemFont(ofSize: NSFont.smallSystemFontSize)
        label.textColor = .secondaryLabelColor
        label.maximumNumberOfLines = 0
        label.translatesAutoresizingMaskIntoConstraints = false
        return label
    }

    private func loadActiveProfile() {
        isLoadingProfile = true
        let profile = settings.profiles.first(where: { $0.id == settings.activeProfileID }) ?? settings.profiles[0]
        editingProfileID = profile.id
        presetPopup.selectItem(at: 0)
        modelPopup.isHidden = true
        modelPopup.removeAllItems()
        setStatus("")
        exactURL.state = profile.useExactURL == true ? .on : .off
        endpointField.stringValue = profile.baseURL
        modelField.stringValue = profile.model
        allowHTTPButton.state = profile.allowsInsecureHTTP ? .on : .off
        streamingButton.state = profile.streaming ? .on : .off
        selectPopup(reasoningPopup, value: profile.reasoningDisplayMode.rawValue)
        supportsImagesButton.state = profile.supportsImages ? .on : .off
        supportsFilesButton.state = profile.supportsFiles ? .on : .off
        supportsToolsButton.state = profile.supportsTools ? .on : .off
        selectPopup(authPopup, value: profile.authentication.rawValue)
        let tokenValue = profile.maxOutputTokens.map(String.init) ?? ""
        tokenLimitField.stringValue = tokenValue
        selectPopup(tokenLimitPopup, value: profile.maxOutputTokens == nil ? "none" : profile.tokenLimitField.rawValue)
        selectPopup(systemRolePopup, value: profile.systemRole.rawValue)
        timeoutField.stringValue = String(profile.timeoutInterval)
        apiKeyField.stringValue = ""
        apiKeyEditOrigin = nil
        removeKeyButton.state = .off
        headersView.string = ""
        apiKeyField.placeholderString = String(localized: "Enter API key")
        removeKeyButton.isEnabled = false
        credentialAddress = nil
        refreshCredentials()
        tokenLimitField.isEnabled = profile.maxOutputTokens != nil
        populateProfiles()
        updatePreview()
        isDirty = false
        isLoadingProfile = false
    }

    private func populateProfiles() {
        profilePopup.removeAllItems()
        for profile in settings.profiles {
            profilePopup.addItem(withTitle: profile.name)
            profilePopup.lastItem?.representedObject = profile.id.uuidString
        }
        if let item = profilePopup.itemArray.first(where: { ($0.representedObject as? String) == editingProfileID?.uuidString }) {
            profilePopup.select(item)
        }
    }

    private func selectPopup(_ popup: NSPopUpButton, value: String) {
        if let item = popup.itemArray.first(where: { ($0.representedObject as? String) == value }) {
            popup.select(item)
        }
    }

    private func selectedValue<T: RawRepresentable>(_ popup: NSPopUpButton, as type: T.Type) -> T? where T.RawValue == String {
        guard let rawValue = popup.selectedItem?.representedObject as? String else { return nil }
        return T(rawValue: rawValue)
    }

    func controlTextDidChange(_ notification: Notification) {
        if notification.object as? NSTextField === endpointField {
            discardCredentialsForChangedOrigin()
            modelPopup.isHidden = true
        }
        if notification.object as? NSSecureTextField === apiKeyField {
            if !apiKeyField.stringValue.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { removeKeyButton.state = .off }
            apiKeyEditOrigin = endpointField.stringValue
        }
        markDirty()
    }

    func controlTextDidEndEditing(_ notification: Notification) {
        if notification.object as? NSTextField === endpointField { refreshCredentials() }
    }

    func textDidChange(_ notification: Notification) {
        guard !isLoadingProfile else { return }
        credentialAddress = endpointField.stringValue
        markDirty()
    }

    @objc private func markDirty() {
        guard !isLoadingProfile else { return }
        isDirty = true
        cancelTasks()
        updatePreview()
        setStatus(String(localized: "Unsaved changes"))
        tokenLimitField.isEnabled = tokenLimitPopup.indexOfSelectedItem > 0
    }

    @objc private func endpointChanged() {
        discardCredentialsForChangedOrigin()
        markDirty()
        refreshCredentials()
    }

    private func discardCredentialsForChangedOrigin() {
        guard let previous = credentialAddress ?? apiKeyEditOrigin,
              !sameOrigin(previous, endpointField.stringValue) else { return }
        // 输入框内容不静默丢弃：若它属于旧地址，保存时会明确报错要求重填。
        headersView.string = ""
        removeKeyButton.state = .off
        credentialAddress = nil
        allowHTTPButton.state = .off
        removeKeyButton.isEnabled = false
        apiKeyField.placeholderString = String(localized: "Enter API key")
    }

    /// 输入框内容即真相：粘贴、自动填充和辅助功能写入不一定触发 controlTextDidChange，
    /// 只靠回调标记会静默丢弃用户已填写的密钥。返回 nil 表示保留已保存的密钥。
    private func typedAPIKey(for address: String) throws -> String? {
        guard removeKeyButton.state != .on else { return nil }
        let typed = apiKeyField.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !typed.isEmpty else { return nil }
        // 只有在能确定密钥是为另一个主机填写时才拒绝；地址尚未写完时不误报。
        if let origin = apiKeyEditOrigin, originsConflict(origin, address) {
            throw AISettingsError.apiKeyOriginMismatch
        }
        return typed
    }

    private func originsConflict(_ first: String, _ second: String) -> Bool {
        func parsed(_ value: String) -> URLComponents? {
            guard let components = URLComponents(string: value.trimmingCharacters(in: .whitespacesAndNewlines)),
                  components.host != nil, components.scheme != nil else { return nil }
            return components
        }
        guard parsed(first) != nil, parsed(second) != nil else { return false }
        return !sameOrigin(first, second)
    }

    private func refreshCredentials() {
        let address = endpointField.stringValue
        guard let editingProfileID, !address.isEmpty, !sameOrigin(credentialAddress ?? "", address) else { return }
        do {
            let credentials = try settings.credentials(for: address, profileID: editingProfileID)
            credentialAddress = address
            let hasSavedKey = !credentials.key.isEmpty
            headersView.string = credentials.headers.keys.sorted().map { "\($0): \(credentials.headers[$0] ?? "")" }.joined(separator: "\n")
            removeKeyButton.isEnabled = hasSavedKey
            apiKeyField.placeholderString = hasSavedKey
                ? (settings.usesDevelopmentCredentialFile ? String(localized: "Saved key in private development file") : String(localized: "Saved key in Keychain"))
                : String(localized: "Enter API key")
            setStatus("")
        } catch {
            // A corrupt stored value must still be replaceable or removable.
            if error is DecodingError || error as? AISettingsError == .developmentCredentialReadFailed { removeKeyButton.isEnabled = true }
            setStatus(error.localizedDescription, isError: true)
        }
    }

    private func draftConfiguration() throws -> AIConfiguration {
        guard let editingProfileID, settings.profiles.contains(where: { $0.id == editingProfileID }),
              let authentication = selectedValue(authPopup, as: AIAuthentication.self),
              let systemRole = selectedValue(systemRolePopup, as: AISystemRole.self),
              let reasoningMode = selectedValue(reasoningPopup, as: AIReasoningDisplayMode.self) else {
            throw AIServiceError.missingConfiguration
        }
        let headers = try AIConfiguration.parseHeaders(headersView.string)
        let tokenField: AITokenLimitField
        if tokenLimitPopup.selectedItem?.representedObject as? String == "none" {
            tokenField = .maxCompletionTokens
        } else if let selected = selectedValue(tokenLimitPopup, as: AITokenLimitField.self) {
            tokenField = selected
        } else {
            throw AIServiceError.missingConfiguration
        }
        let tokenLimit = tokenLimitField.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
        let parsedTokenLimit = tokenLimitPopup.indexOfSelectedItem > 0 ? Int(tokenLimit) : nil
        if tokenLimitPopup.indexOfSelectedItem > 0, (parsedTokenLimit ?? 0) <= 0 {
            throw AIServiceError.invalidTokenLimit
        }
        let timeoutText = timeoutField.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
        let timeout = timeoutText.isEmpty ? 120 : TimeInterval(timeoutText)
        guard let timeout, (1...600).contains(timeout) else { throw AIServiceError.invalidTimeout }
        let address = endpointField.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
        let typedKey = try typedAPIKey(for: address)
        let replacesKey = removeKeyButton.state == .on || typedKey != nil
        let usesDraftHeaders = credentialAddress.map { sameOrigin($0, address) } == true
        let stored: AISettings.Credentials
        if replacesKey && usesDraftHeaders {
            stored = AISettings.Credentials()
        } else {
            do {
                stored = try settings.credentials(for: address, profileID: editingProfileID)
            } catch is DecodingError where replacesKey {
                stored = AISettings.Credentials()
            } catch AISettingsError.developmentCredentialReadFailed where replacesKey {
                stored = AISettings.Credentials()
            }
        }
        let key: String
        if removeKeyButton.state == .on {
            key = ""
        } else if let typedKey {
            key = typedKey
        } else {
            key = stored.key
        }
        var configuration = AIConfiguration(
            baseURL: address,
            model: modelField.stringValue.trimmingCharacters(in: .whitespacesAndNewlines),
            apiKey: key.trimmingCharacters(in: .whitespacesAndNewlines),
            authentication: authentication,
            customHeaders: usesDraftHeaders ? headers : stored.headers,
            allowsInsecureHTTP: allowHTTPButton.state == .on,
            streaming: streamingButton.state == .on,
            maxOutputTokens: parsedTokenLimit,
            tokenLimitField: tokenField,
            systemRole: systemRole,
            useExactURL: exactURL.state == .on,
            timeoutInterval: timeout,
            reasoningDisplayMode: reasoningMode,
            supportsImages: supportsImagesButton.state == .on,
            supportsFiles: supportsFilesButton.state == .on,
            supportsTools: supportsToolsButton.state == .on
        )
        configuration.profileID = editingProfileID
        return configuration
    }

    private func sameOrigin(_ first: String, _ second: String) -> Bool {
        guard let lhs = URLComponents(string: first.trimmingCharacters(in: .whitespacesAndNewlines)), let rhs = URLComponents(string: second.trimmingCharacters(in: .whitespacesAndNewlines)), lhs.host != nil, lhs.scheme != nil else { return false }
        return lhs.scheme?.lowercased() == rhs.scheme?.lowercased()
            && lhs.host?.lowercased() == rhs.host?.lowercased()
            && (lhs.port ?? defaultPort(for: lhs.scheme)) == (rhs.port ?? defaultPort(for: rhs.scheme))
    }

    private func defaultPort(for scheme: String?) -> Int? {
        switch scheme?.lowercased() {
        case "https": 443
        case "http": 80
        default: nil
        }
    }

    private func updatePreview() {
        do {
            let address = endpointField.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
            let configuration = AIConfiguration(baseURL: address, model: modelField.stringValue.isEmpty ? "preview" : modelField.stringValue,
                                                apiKey: "", authentication: .none,
                                                allowsInsecureHTTP: allowHTTPButton.state == .on, useExactURL: exactURL.state == .on)
            endpointPreview.stringValue = "POST  \(try configuration.endpointURL(requireAPIKey: false).absoluteString)"
            endpointPreview.textColor = .secondaryLabelColor
        } catch {
            let address = endpointField.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
            if address.isEmpty {
                endpointPreview.stringValue = ""
            } else if let url = URL(string: address), url.scheme?.lowercased() == "https" {
                endpointPreview.stringValue = String(localized: "The URL contains invalid settings. Check its path and query parameters.")
            } else {
                endpointPreview.stringValue = error.localizedDescription
            }
            endpointPreview.textColor = .systemRed
        }
    }

    @objc private func saveSettings() { _ = saveCurrentProfile(showStatus: true) }

    @discardableResult
    private func saveCurrentProfile(showStatus: Bool) -> Bool {
        cancelTasks()
        isUpdatingSettings = true
        defer { isUpdatingSettings = false }
        do {
            guard let editingProfileID else { throw AIServiceError.missingConfiguration }
            let configuration = try draftConfiguration()
            let keyUpdate: String? = try typedAPIKey(for: configuration.baseURL)
                ?? (removeKeyButton.state == .on ? "" : nil)
            if removeKeyButton.state != .on { _ = try configuration.endpointURL() }
            try settings.save(configuration: configuration, apiKeyUpdate: keyUpdate, profileID: editingProfileID)
            apiKeyEditOrigin = nil
            removeKeyButton.state = .off
            apiKeyField.stringValue = ""
            credentialAddress = nil
            refreshCredentials()
            isDirty = false
            if showStatus {
                if (try? configuration.endpointURL()) == nil {
                    setStatus(String(localized: "Saved without an API key. Enter a key before sending with this profile."), isError: true)
                } else {
                    setStatus(String(localized: "Saved. The current conversation is unchanged."))
                }
            }
            return true
        } catch {
            setStatus(error.localizedDescription, isError: true)
            return false
        }
    }

    @objc private func testConnection() {
        if testTask != nil {
            cancelTasks()
            setStatus(String(localized: "Connection test stopped."))
            return
        }
        do {
            let configuration = try draftConfiguration()
            _ = try configuration.endpointURL()
            setStatus(String(localized: "Testing connection…"))
            testButton.title = String(localized: "Stop Test")
            testTask = Task { [weak self] in
                do {
                    _ = try await AIChatService().reply(to: [ChatMessage(role: "user", content: "Reply with OK.")], configuration: configuration)
                    guard !Task.isCancelled, let self else { return }
                    self.setStatus(String(localized: "The service returned a complete answer. Save to use this profile."))
                    self.finishTest()
                } catch {
                    guard !Task.isCancelled, let self else { return }
                    self.setStatus(error.localizedDescription, isError: true)
                    self.finishTest()
                }
            }
        } catch {
            setStatus(error.localizedDescription, isError: true)
        }
    }

    @objc private func fetchModels() {
        guard modelsTask == nil else { return }
        do {
            let configuration = try draftConfiguration()
            modelsButton.isEnabled = false
            setStatus(String(localized: "Fetching models…"))
            modelsTask = Task { [weak self] in
                do {
                    let models = try await AIChatService().models(configuration: configuration)
                    guard !Task.isCancelled, let self else { return }
                    self.modelPopup.removeAllItems()
                    for model in models {
                        self.modelPopup.addItem(withTitle: model)
                        self.modelPopup.lastItem?.representedObject = model
                    }
                    self.modelPopup.isHidden = models.isEmpty
                    if models.isEmpty {
                        self.setStatus(String(localized: "The service returned no models. Enter a model ID manually."), isError: true)
                    } else {
                        self.modelPopup.insertItem(withTitle: String(localized: "Select a model"), at: 0)
                        self.modelPopup.selectItem(at: 0)
                        self.setStatus(String(localized: "Select a model or keep editing its ID."))
                    }
                } catch {
                    guard !Task.isCancelled, let self else { return }
                    self.setStatus(error.localizedDescription, isError: true)
                }
                self?.modelsTask = nil
                self?.modelsButton.isEnabled = true
            }
        } catch {
            setStatus(error.localizedDescription, isError: true)
        }
    }

    @objc private func selectModel(_ sender: NSPopUpButton) {
        if let model = sender.selectedItem?.representedObject as? String { modelField.stringValue = model }
        markDirty()
    }

    @objc private func selectProfile() {
        guard let idString = profilePopup.selectedItem?.representedObject as? String,
              let id = UUID(uuidString: idString),
              id != editingProfileID || id != settings.activeProfileID else { return }
        if id != editingProfileID, !resolveUnsavedChanges() { populateProfiles(); return }
        cancelTasks()
        isUpdatingSettings = true
        defer { isUpdatingSettings = false }
        settings.activateProfile(id)
        if id != editingProfileID { loadActiveProfile() }
    }

    @objc private func addProfile() {
        let alert = NSAlert()
        alert.messageText = String(localized: "New AI profile")
        alert.informativeText = String(localized: "Give this API configuration a short name.")
        let nameField = NSTextField(string: "")
        nameField.placeholderString = String(localized: "For example, Local model")
        nameField.frame = NSRect(x: 0, y: 0, width: 240, height: 24)
        alert.accessoryView = nameField
        alert.addButton(withTitle: String(localized: "Create"))
        alert.addButton(withTitle: String(localized: "Cancel"))
        guard alert.runModal() == .alertFirstButtonReturn else { return }
        guard resolveUnsavedChanges() else { return }
        cancelTasks()
        isUpdatingSettings = true
        defer { isUpdatingSettings = false }
        _ = settings.addProfile(name: nameField.stringValue)
        loadActiveProfile()
    }

    @objc private func removeProfile() {
        guard let editingProfileID else { return }
        guard settings.profiles.count > 1 else {
            setStatus(String(localized: "Keep at least one profile."), isError: true)
            return
        }
        let alert = NSAlert()
        alert.messageText = String(localized: "Delete this profile?")
        alert.informativeText = String(localized: "Its settings and saved credentials will be removed.")
        alert.addButton(withTitle: String(localized: "Delete"))
        alert.addButton(withTitle: String(localized: "Cancel"))
        guard alert.runModal() == .alertFirstButtonReturn else { return }
        cancelTasks()
        isUpdatingSettings = true
        defer { isUpdatingSettings = false }
        do {
            try settings.deleteProfile(editingProfileID)
            loadActiveProfile()
        } catch {
            setStatus(error.localizedDescription, isError: true)
        }
    }

    @objc private func applyPreset(_ sender: NSPopUpButton) {
        guard sender.indexOfSelectedItem >= 0 else { return }
        let (_, url, auth) = presets[sender.indexOfSelectedItem]
        guard !url.isEmpty else { return }
        endpointField.stringValue = url
        selectPopup(authPopup, value: auth.rawValue)
        if auth == .none { apiKeyField.stringValue = ""; apiKeyEditOrigin = nil }
        exactURL.state = .off
        modelField.stringValue = ""
        modelPopup.isHidden = true
        endpointChanged()
    }

    private func cancelTasks() {
        testTask?.cancel()
        testTask = nil
        modelsTask?.cancel()
        modelsTask = nil
        testButton?.title = String(localized: "Test Connection")
        modelsButton?.isEnabled = true
    }

    private func finishTest() {
        testTask = nil
        testButton.title = String(localized: "Test Connection")
    }

    private func setStatus(_ text: String, isError: Bool = false) {
        statusLabel.stringValue = text
        statusLabel.toolTip = text
        statusLabel.isSelectable = true
        statusLabel.textColor = isError ? .systemRed : .secondaryLabelColor
    }

    private func resolveUnsavedChanges() -> Bool {
        guard isDirty else { return true }
        let alert = NSAlert()
        alert.messageText = String(localized: "Save changes to this profile?")
        alert.addButton(withTitle: String(localized: "Save"))
        alert.addButton(withTitle: String(localized: "Discard"))
        alert.addButton(withTitle: String(localized: "Cancel"))
        switch alert.runModal() {
        case .alertFirstButtonReturn: return saveCurrentProfile(showStatus: false)
        case .alertSecondButtonReturn: return true
        default: return false
        }
    }

    func windowShouldClose(_ sender: NSWindow) -> Bool { resolveUnsavedChanges() }

    func windowWillClose(_ notification: Notification) {
        cancelTasks()
        apiKeyField.stringValue = ""
        Self.windowController = nil
    }
}
