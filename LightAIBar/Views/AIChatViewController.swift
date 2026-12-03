import AppKit
import Combine
import SwiftData

final class AIChatViewController: NSViewController, NSTextViewDelegate {
    private let session: ChatSession
    private let settings: AISettings

    init(session: ChatSession = ChatSession(), settings: AISettings = .shared) {
        self.session = session
        self.settings = settings
        super.init(nibName: nil, bundle: nil)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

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
    private var profilePopup: NSPopUpButton!
    private var conversationID: UUID?

    private var appState: AppState { SharedEnvironment.shared.appState }
    private var historyStore: ChatConversationStore {
        ChatConversationStore(context: SharedEnvironment.shared.modelContainer.mainContext)
    }

    override func loadView() {
        view = NSView()
        profilePopup = NSPopUpButton()
        profilePopup.controlSize = .small
        profilePopup.target = self
        profilePopup.action = #selector(selectProfile(_:))
        profilePopup.setAccessibilityLabel(String(localized: "Select AI profile"))
        profilePopup.cell?.lineBreakMode = .byTruncatingMiddle
        profilePopup.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        profilePopup.translatesAutoresizingMaskIntoConstraints = false
        profilePopup.widthAnchor.constraint(lessThanOrEqualToConstant: 140).isActive = true
        profilePopup.widthAnchor.constraint(greaterThanOrEqualToConstant: 72).isActive = true
        let clear = NSButton(title: String(localized: "New Chat"), target: self, action: #selector(clearChat))
        copyButton = NSButton(title: String(localized: "Copy Answer"), target: self, action: #selector(copyAnswer))
        pinButton = NSButton(image: NSImage(), target: self, action: #selector(togglePin))
        pinButton.isBordered = false
        pinButton.imagePosition = .imageOnly
        pinButton.contentTintColor = .labelColor
        pinButton.symbolConfiguration = .init(pointSize: 13, weight: .regular)
        let toolbar = NSStackView(views: [clear, copyButton, NSView(), profilePopup, pinButton])
        toolbar.distribution = .fill
        for button in [clear, copyButton!] {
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
        status.maximumNumberOfLines = 3
        status.isSelectable = true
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
        session.onTurnCompleted = { [weak self] messages, configuration in
            self?.persistConversation(messages: messages, configuration: configuration)
        }
        session.objectWillChange.sink { [weak self] _ in
            self?.scheduleRender()
        }.store(in: &cancellables)
        appState.$isPanelPinned
            .removeDuplicates()
            .sink { [weak self] pinned in self?.updatePinButton(pinned: pinned) }
            .store(in: &cancellables)
        NotificationCenter.default.publisher(for: AISettings.didChangeNotification)
            .sink { [weak self] _ in
                self?.updateProfilePicker()
                self?.scheduleRender()
            }
            .store(in: &cancellables)
        render()
        updateProfilePicker()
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

    /// Coalesce token updates so Markdown layout does not run for every token.
    /// Deferring also matters because `objectWillChange` fires before the new value is stored.
    private func scheduleRender() {
        guard !renderScheduled else { return }
        renderScheduled = true
        let delay: DispatchTimeInterval = session.isSending ? .milliseconds(80) : .milliseconds(0)
        DispatchQueue.main.asyncAfter(deadline: .now() + delay) { [weak self] in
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
            : String(localized: "Follow-ups include the full conversation · New Chat starts over"))
        status.toolTip = session.error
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

    private func updateProfilePicker() {
        profilePopup.removeAllItems()
        for profile in settings.profiles {
            let model = profile.model.isEmpty ? String(localized: "Model not set") : String(profile.model.prefix(36))
            let item = profilePopup.menu?.addItem(withTitle: "\(profile.name) · \(model)", action: nil, keyEquivalent: "")
            item?.representedObject = profile.id.uuidString
        }
        profilePopup.menu?.addItem(.separator())
        let manage = NSMenuItem(title: String(localized: "Manage API settings…"), action: #selector(configure), keyEquivalent: "")
        manage.target = self
        profilePopup.menu?.addItem(manage)
        if let index = settings.profiles.firstIndex(where: { $0.id == settings.activeProfileID }) {
            profilePopup.selectItem(at: index)
        }
        profilePopup.toolTip = String(localized: "Select AI profile")
    }

    @objc private func selectProfile(_ sender: NSPopUpButton) {
        guard let idString = sender.selectedItem?.representedObject as? String,
              let id = UUID(uuidString: idString) else { return }
        settings.activateProfile(id)
    }

    /// Restore a saved transcript as the active conversation without truncating
    /// its context. The selected profile is only a default for the next turn.
    func restoreConversation(_ conversation: ChatConversation) {
        _ = view // History may be opened before the chat view has loaded.
        if let profileID = conversation.profileID,
           settings.profiles.contains(where: { $0.id == profileID }) {
            settings.activateProfile(profileID)
        }
        conversationID = conversation.id
        session.restore(messages: conversation.messages)
        renderer = ChatTranscriptRenderer()
        updateProfilePicker()
        scrollToBottomOnNextRender = true
        scheduleRender()
    }

    func forgetConversations(_ identifiers: Set<UUID>) {
        guard let conversationID, identifiers.contains(conversationID) else { return }
        // Do not let a late response resurrect a conversation the user deleted.
        session.clear()
        self.conversationID = nil
    }

    private func persistConversation(messages: [ChatMessage], configuration: AIConfiguration) {
        let id = conversationID ?? UUID()
        conversationID = id
        do {
            try historyStore.save(id: id, messages: messages,
                                  profileID: configuration.profileID, modelName: configuration.model)
        } catch {
            session.error = String(format: String(localized: "Could not save chat history: %@"), error.localizedDescription)
        }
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
            let configuration = try settings.configuration()
            scrollToBottomOnNextRender = true
            session.send(configuration: configuration)
        } catch {
            session.error = error.localizedDescription
            if settings.baseURL.isEmpty || settings.model.isEmpty { configure() }
        }
    }

    func handleSubmitShortcut() -> Bool {
        guard isViewLoaded, !input.hasMarkedText() else { return false }
        submit()
        return true
    }

    @objc private func configure() {
        updateProfilePicker()
        AISettingsViewController.show()
    }
    @objc private func clearChat() {
        session.clear()
        conversationID = nil
        focusInput()
    }
    @objc private func togglePin() { appState.isPanelPinned.toggle() }
    @objc private func copyAnswer() {
        guard let last = session.messages.last, last.role == "assistant" else { return }
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(last.content, forType: .string)
    }
}

/// Completed turns stay in place as Markdown delimiters arrive in the current answer.
@MainActor
struct ChatTranscriptRenderer {
    struct State: Equatable {
        var messages: [ChatMessage] = []
        var pendingQuestion: String?
        var partialAnswer = ""
    }

    private var shown: State?
    private var pendingAnswerStart: Int?

    /// Updates `storage` to show `state` and returns whether it changed.
    mutating func render(_ state: State, into storage: NSTextStorage) -> Bool {
        guard state != shown else { return false }
        if let shown, shown.messages == state.messages, let start = pendingAnswerStart,
           state.pendingQuestion != nil, shown.pendingQuestion == state.pendingQuestion {
            storage.replaceCharacters(in: NSRange(location: start, length: storage.length - start),
                                      with: Self.pendingAnswer(state.partialAnswer))
        } else {
            let document = Self.documentPrefix(for: state)
            pendingAnswerStart = state.pendingQuestion == nil ? nil : document.length
            if state.pendingQuestion != nil { document.append(Self.pendingAnswer(state.partialAnswer)) }
            storage.setAttributedString(document)
        }
        shown = state
        return true
    }

    private static func pendingAnswer(_ text: String) -> NSAttributedString {
        text.isEmpty ? NSAttributedString(string: String(localized: "Thinking…"), attributes: hint)
                     : ChatAnswerMarkdown.render(text)
    }

    private static func documentPrefix(for state: State) -> NSMutableAttributedString {
        let text = NSMutableAttributedString()
        func add(_ string: String, _ attributes: [NSAttributedString.Key: Any]) {
            text.append(NSAttributedString(string: string, attributes: attributes))
        }
        guard !state.messages.isEmpty || state.pendingQuestion != nil else {
            add(String(localized: "Ask anything"), title)
            add("\n\n" + String(localized: "Explain a concept, rewrite a sentence, or ask a follow-up."), hint)
            add("\n\n" + String(localized: "Your questions and conversation are sent to your configured AI service. Chat history is stored locally until you delete it."), hint)
            return text
        }
        var turns = state.messages.map { (isUser: $0.role == "user", text: $0.content) }
        if let question = state.pendingQuestion { turns.append((isUser: true, text: question)) }
        for (index, turn) in turns.enumerated() {
            if index > 0 { add("\n\n", body) }
            add((turn.isUser ? String(localized: "You") : "AI") + "\n", role)
            if turn.isUser { add(turn.text, body) } else { text.append(ChatAnswerMarkdown.render(turn.text)) }
        }
        if state.pendingQuestion != nil {
            add("\n\n", body)
            add("AI\n", role)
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

@MainActor
private enum ChatAnswerMarkdown {
    static func render(_ source: String) -> NSAttributedString {
        guard let markdown = try? AttributedString(markdown: source) else {
            return NSAttributedString(string: source, attributes: [.font: NSFont.systemFont(ofSize: 13),
                                                                   .foregroundColor: NSColor.labelColor])
        }
        let result = NSMutableAttributedString()
        var markedItems = Set<Int>()
        for (intent, range) in markdown.runs[\.presentationIntent] {
            let parts = intent?.components ?? []
            let kind = parts.first?.kind
            let paragraph = NSMutableParagraphStyle()
            paragraph.lineSpacing = 2
            paragraph.paragraphSpacing = 5
            var size: CGFloat = 13
            var codeBlock = false
            var bold = parts.contains { $0.kind == .tableHeaderRow }
            var prefix = ""
            var separator = "\n"
            switch kind {
            case .header(let level):
                size = level == 1 ? 18 : (level == 2 ? 16 : 14)
                bold = true
                paragraph.paragraphSpacingBefore = 5
            case .codeBlock:
                codeBlock = true
                paragraph.firstLineHeadIndent = 8
                paragraph.headIndent = 8
                paragraph.lineSpacing = 1
            case .tableCell(let column) where column > 0:
                separator = "   │   "
            default: break
            }

            // Foundation gives each list item a stable identity within the parsed document.
            let items = parts.filter { if case .listItem = $0.kind { return true }; return false }
            if let item = items.first, case .listItem(let ordinal) = item.kind {
                let indent = CGFloat(items.count - 1) * 13
                let ordered = parts.first { $0.kind == .orderedList || $0.kind == .unorderedList }?.kind == .orderedList
                let marker = ordered ? "\(ordinal)." : "•"
                let markerWidth = (marker as NSString).size(withAttributes: [.font: NSFont.systemFont(ofSize: 13)]).width
                paragraph.headIndent = indent + ceil(markerWidth) + 8
                paragraph.firstLineHeadIndent = paragraph.headIndent
                paragraph.paragraphSpacing = 3
                if markedItems.insert(item.identity).inserted {
                    prefix = marker + "\t"
                    paragraph.firstLineHeadIndent = indent
                    paragraph.tabStops = [NSTextTab(textAlignment: .left, location: paragraph.headIndent)]
                }
            }
            let quoted = parts.contains { $0.kind == .blockQuote }
            if quoted {
                paragraph.headIndent += 8
                paragraph.firstLineHeadIndent += 8
            }
            let base: [NSAttributedString.Key: Any] = [
                .font: NSFont.systemFont(ofSize: size, weight: bold ? .semibold : .regular),
                .foregroundColor: quoted ? NSColor.secondaryLabelColor : NSColor.labelColor,
                .paragraphStyle: paragraph,
            ]
            if result.length > 0 {
                // Attach the newline to the preceding paragraph to retain its spacing and indents.
                let attributes = result.attributes(at: result.length - 1, effectiveRange: nil)
                result.append(NSAttributedString(string: separator, attributes: attributes))
            }
            if !prefix.isEmpty { result.append(NSAttributedString(string: prefix, attributes: base)) }
            for run in markdown[range].runs {
                var attributes = base
                let inline = run.inlinePresentationIntent ?? []
                let monospace = codeBlock || inline.contains(.code)
                let weight: NSFont.Weight = bold || inline.contains(.stronglyEmphasized) ? .semibold : .regular
                var font = monospace ? NSFont.monospacedSystemFont(ofSize: 12, weight: weight)
                                     : NSFont.systemFont(ofSize: size, weight: weight)
                if inline.contains(.emphasized) { font = NSFontManager.shared.convert(font, toHaveTrait: .italicFontMask) }
                attributes[.font] = font
                if monospace { attributes[.backgroundColor] = NSColor.quaternaryLabelColor }
                if inline.contains(.strikethrough) { attributes[.strikethroughStyle] = NSUnderlineStyle.single.rawValue }
                if let url = run.link, ["https", "http"].contains(url.scheme?.lowercased() ?? "") {
                    attributes[.link] = url
                    attributes[.foregroundColor] = NSColor.linkColor
                }
                var contents = String(markdown[run.range].characters)
                if inline.contains(.softBreak) { contents = "\n" }
                if codeBlock, run.range.upperBound == range.upperBound, contents.hasSuffix("\n") { contents.removeLast() }
                result.append(NSAttributedString(string: contents, attributes: attributes))
            }
        }
        return result
    }
}
