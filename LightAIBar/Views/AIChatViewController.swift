import AppKit
import Combine

final class AIChatViewController: NSViewController, NSTextViewDelegate {
    private let session = ChatSession()
    private let transcript = NSTextView()
    private let input = NSTextView()
    private let status = NSTextField(wrappingLabelWithString: "")
    private var transcriptScroll: NSScrollView!
    private var sendButton: NSButton!
    private var copyButton: NSButton!
    private var pinButton: NSButton!
    private var renderer = ChatTranscriptRenderer()
    private var renderScheduled = false
    /// Set when the user sends a question, so the transcript shows it even if they had scrolled up.
    private var scrollToBottomOnNextRender = false
    private var cancellables: Set<AnyCancellable> = []

    private var appState: AppState { SharedEnvironment.shared.appState }

    override func loadView() {
        view = NSView()
        let settings = NSButton(title: String(localized: "API Settings"), target: self, action: #selector(configure))
        let clear = NSButton(title: String(localized: "New Chat"), target: self, action: #selector(clearChat))
        copyButton = NSButton(title: String(localized: "Copy Answer"), target: self, action: #selector(copyAnswer))
        pinButton = NSButton(image: NSImage(), target: self, action: #selector(togglePin))
        pinButton.isBordered = false
        pinButton.imagePosition = .imageOnly
        pinButton.contentTintColor = .labelColor
        pinButton.symbolConfiguration = .init(pointSize: 13, weight: .regular)
        let toolbar = NSStackView(views: [clear, copyButton, NSView(), pinButton, settings])
        toolbar.distribution = .fill
        for button in [clear, copyButton!, settings] {
            button.controlSize = .small
            button.bezelStyle = .rounded
        }

        transcriptScroll = scrollView(for: transcript, editable: false)
        transcriptScroll.heightAnchor.constraint(equalToConstant: 250).isActive = true
        // The renderer styles each part of the transcript itself.
        transcript.isRichText = true
        transcript.setAccessibilityLabel(String(localized: "Conversation"))
        let inputScroll = scrollView(for: input, editable: true)
        inputScroll.borderType = .bezelBorder
        inputScroll.heightAnchor.constraint(equalToConstant: 70).isActive = true
        input.delegate = self
        input.setAccessibilityLabel(String(localized: "Question"))
        input.isAutomaticQuoteSubstitutionEnabled = false
        input.isAutomaticDashSubstitutionEnabled = false
        sendButton = NSButton(title: String(localized: "Send"), target: self, action: #selector(submit))
        sendButton.bezelStyle = .rounded
        let hint = NSTextField(labelWithString: String(localized: "Return to send · Shift-Return for a new line"))
        hint.font = .systemFont(ofSize: 10)
        hint.textColor = .secondaryLabelColor
        let footer = NSStackView(views: [hint, NSView(), sendButton])
        status.font = .systemFont(ofSize: 11)
        status.textColor = .secondaryLabelColor
        let stack = NSStackView(views: [toolbar, transcriptScroll, status, inputScroll, footer])
        stack.orientation = .vertical
        stack.alignment = .leading
        stack.spacing = 8
        stack.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(stack)
        NSLayoutConstraint.activate([
            stack.leadingAnchor.constraint(equalTo: view.leadingAnchor, constant: 12),
            stack.trailingAnchor.constraint(equalTo: view.trailingAnchor, constant: -12),
            stack.topAnchor.constraint(equalTo: view.topAnchor, constant: 10),
            stack.bottomAnchor.constraint(equalTo: view.bottomAnchor, constant: -12),
        ])
        for child in stack.views { child.widthAnchor.constraint(equalTo: stack.widthAnchor).isActive = true }
        session.objectWillChange.sink { [weak self] _ in
            self?.scheduleRender()
        }.store(in: &cancellables)
        appState.$isPanelPinned
            .removeDuplicates()
            .sink { [weak self] pinned in self?.updatePinButton(pinned: pinned) }
            .store(in: &cancellables)
        render()
    }

    private func scrollView(for text: NSTextView, editable: Bool) -> NSScrollView {
        let scroll = NSScrollView()
        scroll.hasVerticalScroller = true
        scroll.autohidesScrollers = true
        scroll.drawsBackground = false
        text.isEditable = editable
        text.isSelectable = true
        text.isRichText = false
        text.drawsBackground = false
        text.font = .systemFont(ofSize: 13)
        text.textContainerInset = NSSize(width: 6, height: 6)
        text.isVerticallyResizable = true
        text.isHorizontallyResizable = false
        text.autoresizingMask = [.width]
        text.textContainer?.widthTracksTextView = true
        scroll.documentView = text
        return scroll
    }

    /// Streaming publishes many small changes; render once per run-loop turn.
    /// Deferring also matters because `objectWillChange` fires before the new value is stored.
    private func scheduleRender() {
        guard !renderScheduled else { return }
        renderScheduled = true
        DispatchQueue.main.async { [weak self] in
            guard let self else { return }
            self.renderScheduled = false
            self.render()
        }
    }

    private func render() {
        let followsEnd = scrollToBottomOnNextRender || isTranscriptAtBottom
        scrollToBottomOnNextRender = false
        let state = ChatTranscriptRenderer.State(messages: session.messages,
                                                 pendingQuestion: session.pendingQuestion,
                                                 partialAnswer: session.partialAnswer)
        if let storage = transcript.textStorage, renderer.render(state, into: storage), followsEnd {
            transcript.scrollToEndOfDocument(nil)
        }
        if input.string != session.draft { input.string = session.draft }
        input.isEditable = !session.isSending
        sendButton.title = session.isSending ? String(localized: "Stop") : String(localized: "Send")
        sendButton.isEnabled = session.isSending || !session.draft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        copyButton.isEnabled = session.messages.last?.role == "assistant"
        status.stringValue = session.error ?? (session.isSending
            ? String(localized: "Contacting the AI service…")
            : String(localized: "Follow-ups include up to the last 6 rounds · New Chat starts over"))
        status.textColor = session.error == nil ? .secondaryLabelColor : .systemRed
    }

    /// Whether the transcript shows its last line, so new text should keep it scrolled to the end.
    private var isTranscriptAtBottom: Bool {
        guard let document = transcriptScroll.documentView else { return true }
        return transcriptScroll.contentView.bounds.maxY >= document.frame.height - 24
    }

    private func updatePinButton(pinned: Bool) {
        pinButton.image = NSImage(systemSymbolName: pinned ? "pin.fill" : "pin.slash", accessibilityDescription: nil)
        pinButton.toolTip = pinned
            ? String(localized: "Unpin panel (allow auto-close)")
            : String(localized: "Pin panel (keep open until manually closed)")
        pinButton.setAccessibilityLabel(pinButton.toolTip)
    }

    /// Deferred: when the tab is shown, its view may not be in the window yet.
    func focusInput() {
        DispatchQueue.main.async { [weak self] in
            guard let self, let window = self.view.window else { return }
            window.makeFirstResponder(self.input)
        }
    }

    func textDidChange(_ notification: Notification) { session.draft = input.string }

    func textView(_ textView: NSTextView, doCommandBy commandSelector: Selector) -> Bool {
        guard commandSelector == #selector(NSResponder.insertNewline(_:)), !textView.hasMarkedText(),
              !(NSApp.currentEvent?.modifierFlags.contains(.shift) ?? false) else { return false }
        submit()
        return true
    }

    @objc private func submit() {
        if session.isSending { session.stop(); focusInput(); return }
        guard !input.hasMarkedText() else { return }
        do {
            let configuration = try AISettings.shared.configuration()
            scrollToBottomOnNextRender = true
            session.send(configuration: configuration)
        } catch {
            session.error = error.localizedDescription
            if AISettings.shared.baseURL.isEmpty || AISettings.shared.model.isEmpty { configure() }
        }
    }

    func handleSubmitShortcut() -> Bool {
        guard isViewLoaded, !input.hasMarkedText() else { return false }
        submit()
        return true
    }

    @objc private func configure() { AISettingsViewController.show() }
    @objc private func clearChat() { session.clear(); focusInput() }
    @objc private func togglePin() { appState.isPanelPinned.toggle() }
    @objc private func copyAnswer() {
        guard let last = session.messages.last, last.role == "assistant" else { return }
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(last.content, forType: .string)
    }
}

/// Renders the conversation into a text storage. While an answer streams in,
/// it appends the new text instead of rebuilding the whole transcript.
@MainActor
struct ChatTranscriptRenderer {
    struct State: Equatable {
        var messages: [ChatMessage] = []
        var pendingQuestion: String?
        var partialAnswer = ""
    }

    private var shown: State?

    /// Updates `storage` to show `state` and returns whether it changed.
    mutating func render(_ state: State, into storage: NSTextStorage) -> Bool {
        guard state != shown else { return false }
        if let shown, shown.messages == state.messages,
           let question = state.pendingQuestion, shown.pendingQuestion == question,
           !shown.partialAnswer.isEmpty, state.partialAnswer.hasPrefix(shown.partialAnswer) {
            let added = String(state.partialAnswer.dropFirst(shown.partialAnswer.count))
            storage.append(NSAttributedString(string: added, attributes: Self.body))
        } else {
            storage.setAttributedString(Self.document(for: state))
        }
        shown = state
        return true
    }

    static func document(for state: State) -> NSAttributedString {
        let text = NSMutableAttributedString()
        func add(_ string: String, _ attributes: [NSAttributedString.Key: Any]) {
            text.append(NSAttributedString(string: string, attributes: attributes))
        }
        guard !state.messages.isEmpty || state.pendingQuestion != nil else {
            add(String(localized: "Ask anything"), title)
            add("\n\n" + String(localized: "Explain a concept, rewrite a sentence, or ask a follow-up."), hint)
            add("\n\n" + String(localized: "Your question and recent messages go to the AI service you configured. The conversation stays in memory until you quit."), hint)
            return text
        }
        var turns = state.messages.map { (isUser: $0.role == "user", text: $0.content) }
        if let question = state.pendingQuestion { turns.append((isUser: true, text: question)) }
        for (index, turn) in turns.enumerated() {
            if index > 0 { add("\n\n", body) }
            add((turn.isUser ? String(localized: "You") : "AI") + "\n", role)
            add(turn.text, body)
        }
        if state.pendingQuestion != nil {
            add("\n\nAI\n", role)
            if state.partialAnswer.isEmpty {
                add(String(localized: "Thinking…"), hint)
            } else {
                add(state.partialAnswer, body)
            }
        }
        return text
    }

    private static let body: [NSAttributedString.Key: Any] = [
        .font: NSFont.systemFont(ofSize: 13), .foregroundColor: NSColor.labelColor,
    ]
    private static let role: [NSAttributedString.Key: Any] = [
        .font: NSFont.systemFont(ofSize: 11, weight: .semibold), .foregroundColor: NSColor.secondaryLabelColor,
    ]
    private static let title: [NSAttributedString.Key: Any] = [
        .font: NSFont.systemFont(ofSize: 13, weight: .semibold), .foregroundColor: NSColor.labelColor,
    ]
    private static let hint: [NSAttributedString.Key: Any] = [
        .font: NSFont.systemFont(ofSize: 13), .foregroundColor: NSColor.secondaryLabelColor,
    ]
}
