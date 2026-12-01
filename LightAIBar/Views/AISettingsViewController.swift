import AppKit

/// A separate window keeps the everyday 340-point panel compact.
@MainActor
final class AISettingsViewController: NSViewController, NSWindowDelegate, NSTextFieldDelegate {
    private static var windowController: NSWindowController?

    private let settings = AISettings.shared
    private let endpointField = NSTextField()
    private let modelField = NSTextField()
    private let apiKeyField = NSSecureTextField()
    private let statusLabel = NSTextField(wrappingLabelWithString: "")
    private var testButton: NSButton!
    private var testTask: Task<Void, Never>?
    private var apiKeyWasEdited = false
    private var loadedAPIKey: String?

    static func show() {
        if let existing = windowController?.window {
            NSApp.activate(ignoringOtherApps: true)
            existing.makeKeyAndOrderFront(nil)
            return
        }
        let controller = AISettingsViewController()
        let window = NSWindow(contentViewController: controller)
        window.title = String(localized: "AI settings")
        window.styleMask = [.titled, .closable]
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
        view = NSView(frame: NSRect(x: 0, y: 0, width: 500, height: 466))
        buildLayout()
    }

    override func viewDidLoad() {
        super.viewDidLoad()
        endpointField.stringValue = settings.baseURL
        modelField.stringValue = settings.model
        do {
            let key = try settings.loadAPIKey()
            loadedAPIKey = key
            apiKeyField.stringValue = key
        } catch {
            setStatus(error.localizedDescription, isError: true)
        }
    }

    private func buildLayout() {
        endpointField.placeholderString = "https://api.example.com/v1"
        modelField.placeholderString = String(localized: "Model ID from your provider")
        apiKeyField.placeholderString = String(localized: "API key")
        for field in [endpointField, modelField, apiKeyField] {
            field.delegate = self
            field.font = .systemFont(ofSize: NSFont.systemFontSize)
            field.translatesAutoresizingMaskIntoConstraints = false
            field.heightAnchor.constraint(equalToConstant: 26).isActive = true
            field.cell?.isScrollable = true
        }
        let description = hint(String(localized: "Connect a cloud service that supports the Chat Completions API. It answers in Chat; Translate keeps using the translation engines."))
        let endpointHint = hint(String(localized: "Use your provider’s API base URL, usually ending in /v1. Local services are also supported."))
        let keyHint = hint(String(localized: "Saved in macOS Keychain. Clear this field and save to remove the key. Local services may leave it empty."))
        let privacyHint = hint(String(localized: "Chat sends your question and recent messages. Test Connection sends only a fixed sample."))

        let stack = NSStackView(views: [
            description,
            fieldGroup(title: String(localized: "API base URL"), field: endpointField, note: endpointHint),
            fieldGroup(title: String(localized: "Model"), field: modelField),
            fieldGroup(title: String(localized: "API key"), field: apiKeyField, note: keyHint),
            privacyHint,
        ])
        stack.orientation = .vertical
        stack.alignment = .leading
        stack.spacing = 16
        stack.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(stack)
        for child in stack.arrangedSubviews {
            child.widthAnchor.constraint(equalTo: stack.widthAnchor).isActive = true
        }

        statusLabel.font = .systemFont(ofSize: NSFont.smallSystemFontSize)
        statusLabel.maximumNumberOfLines = 3
        statusLabel.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(statusLabel)

        testButton = NSButton(title: String(localized: "Test Connection"), target: self, action: #selector(testConnection))
        testButton.bezelStyle = .rounded
        let saveButton = NSButton(title: String(localized: "Save"), target: self, action: #selector(saveSettings))
        saveButton.bezelStyle = .rounded
        saveButton.keyEquivalent = "\r"
        let buttons = NSStackView(views: [testButton, saveButton])
        buttons.orientation = .horizontal
        buttons.spacing = 8
        buttons.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(buttons)

        NSLayoutConstraint.activate([
            stack.topAnchor.constraint(equalTo: view.topAnchor, constant: 20),
            stack.leadingAnchor.constraint(equalTo: view.leadingAnchor, constant: 24),
            stack.trailingAnchor.constraint(equalTo: view.trailingAnchor, constant: -24),
            statusLabel.topAnchor.constraint(equalTo: stack.bottomAnchor, constant: 16),
            statusLabel.leadingAnchor.constraint(equalTo: stack.leadingAnchor),
            statusLabel.trailingAnchor.constraint(equalTo: stack.trailingAnchor),
            statusLabel.bottomAnchor.constraint(lessThanOrEqualTo: buttons.topAnchor, constant: -10),
            buttons.trailingAnchor.constraint(equalTo: stack.trailingAnchor),
            buttons.bottomAnchor.constraint(equalTo: view.bottomAnchor, constant: -18),
        ])
    }

    private func fieldGroup(title: String, field: NSTextField, note: NSView? = nil) -> NSView {
        let label = NSTextField(labelWithString: title)
        label.font = .systemFont(ofSize: NSFont.systemFontSize, weight: .medium)
        var children: [NSView] = [label, field]
        if let note { children.append(note) }
        let stack = NSStackView(views: children)
        stack.orientation = .vertical
        stack.alignment = .leading
        stack.spacing = 5
        stack.translatesAutoresizingMaskIntoConstraints = false
        field.widthAnchor.constraint(equalTo: stack.widthAnchor).isActive = true
        if let note { note.widthAnchor.constraint(equalTo: stack.widthAnchor).isActive = true }
        return stack
    }

    private func hint(_ text: String) -> NSTextField {
        let label = NSTextField(wrappingLabelWithString: text)
        label.font = .systemFont(ofSize: NSFont.smallSystemFontSize)
        label.textColor = .secondaryLabelColor
        label.maximumNumberOfLines = 0
        label.preferredMaxLayoutWidth = 452
        label.translatesAutoresizingMaskIntoConstraints = false
        return label
    }

    func controlTextDidChange(_ notification: Notification) {
        if notification.object as? NSSecureTextField === apiKeyField { apiKeyWasEdited = true }
        cancelTest()
        setStatus(String(localized: "Unsaved changes"))
    }

    private func draftConfiguration() throws -> AIConfiguration {
        let key: String
        if apiKeyWasEdited {
            key = apiKeyField.stringValue
        } else {
            key = try loadedAPIKey ?? settings.loadAPIKey()
        }
        return AIConfiguration(
            baseURL: endpointField.stringValue.trimmingCharacters(in: .whitespacesAndNewlines),
            model: modelField.stringValue.trimmingCharacters(in: .whitespacesAndNewlines),
            apiKey: key.trimmingCharacters(in: .whitespacesAndNewlines)
        )
    }

    @objc private func saveSettings() {
        cancelTest()
        do {
            let configuration = try draftConfiguration()
            _ = try configuration.endpointURL(requireAPIKey: false)
            try settings.save(
                baseURL: configuration.baseURL,
                model: configuration.model,
                apiKeyUpdate: apiKeyWasEdited ? configuration.apiKey : nil
            )
            loadedAPIKey = configuration.apiKey
            apiKeyWasEdited = false
            setStatus(String(localized: "Saved. Open Chat to start a conversation."))
        } catch {
            setStatus(error.localizedDescription, isError: true)
        }
    }

    @objc private func testConnection() {
        if testTask != nil {
            cancelTest()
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
                    self.setStatus(String(localized: "Connection successful. Save to use these settings."))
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

    private func setStatus(_ text: String, isError: Bool = false) {
        statusLabel.stringValue = text
        statusLabel.textColor = isError ? .systemRed : .secondaryLabelColor
    }

    private func finishTest() {
        testTask = nil
        testButton.title = String(localized: "Test Connection")
    }

    private func cancelTest() {
        testTask?.cancel()
        finishTest()
    }

    func windowWillClose(_ notification: Notification) {
        cancelTest()
        apiKeyField.stringValue = ""
        loadedAPIKey = nil
        Self.windowController = nil
    }
}
