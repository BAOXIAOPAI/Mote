import AppKit
import Combine
import SwiftData
import UniformTypeIdentifiers

final class AIChatViewController: NSViewController, NSTextViewDelegate {
    private let session: ChatSession
    private let settings: AISettings
    private let defaults: UserDefaults
    private let suppliedProcessor: ChatAttachmentProcessor?
    private var processor: ChatAttachmentProcessor?
    private let speech: SpeechInputService
    var isRequestingSpeechPermission: Bool { speech.state == .requestingPermission }
    private var speechTask: Task<Void, Never>?
    private var speechPrefix = ""
    private var speechGeneration = UUID()
    private var importGeneration = UUID()
    private var importTasks: [UUID: Task<Void, Never>] = [:]
    private var importingCount = 0
    private var reservedImageCount = 0
    private var conversationID: UUID?
    private var renderer = ChatTranscriptRenderer()
    private var renderScheduled = false
    private var expandedReasoning: Set<Int> = []
    private var renderedMessageCount = 0
    private var wasSending = false
    private var scrollToBottomOnNextRender = false
    private var cancellables: Set<AnyCancellable> = []

    static let expandedPreferenceKey = "chat.expanded"
    private(set) var isExpanded: Bool
    var onPreferredSizeChange: (() -> Void)?

    init(session: ChatSession = ChatSession(), settings: AISettings = .shared,
         attachmentProcessor: ChatAttachmentProcessor? = nil, defaults: UserDefaults = .standard,
         speechService: SpeechInputService = SpeechInputService()) {
        self.session = session
        self.settings = settings
        self.defaults = defaults
        speech = speechService
        suppliedProcessor = attachmentProcessor
        isExpanded = defaults.bool(forKey: Self.expandedPreferenceKey)
        super.init(nibName: nil, bundle: nil)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    private let transcript = ChatTranscriptTextView()
    private let input = ChatInputTextView()
    private let attachmentStrip = ChatAttachmentStrip()
    private let status = NSTextField(wrappingLabelWithString: "")
    private let transcriptCard = SurfaceCardView(radius: 16)
    private var answerActions: NSStackView!
    private var transcriptScroll: NSScrollView!
    private var transcriptHeight: NSLayoutConstraint!
    private var sendButton: NSButton!
    private var copyButton: NSButton!
    private var regenerateButton: NSButton!
    private var expandButton: NSButton!
    private var microphoneButton: NSButton!
    private var attachmentButton: NSButton!
    private var pinButton: NSButton!
    private var profilePopup: NSPopUpButton!

    private var appState: AppState { SharedEnvironment.shared.appState }
    private var historyStore: ChatConversationStore {
        ChatConversationStore(context: SharedEnvironment.shared.modelContainer.mainContext,
                              attachmentProcessor: processor)
    }

    override func loadView() {
        view = NSView()
        do { processor = try suppliedProcessor ?? ChatAttachmentProcessor() }
        catch { session.error = error.localizedDescription }
        renderer = ChatTranscriptRenderer(processor: processor)

        let clear = IconPillButton()
        clear.title = String(localized: "New Chat")
        clear.image = NSImage(systemSymbolName: "square.and.pencil", accessibilityDescription: nil)
        clear.imagePosition = .imageOnly
        clear.toolTip = clear.title
        clear.target = self
        clear.action = #selector(clearChat)
        clear.font = .systemFont(ofSize: 11, weight: .medium)
        clear.symbolConfiguration = .init(pointSize: 12, weight: .medium)
        clear.translatesAutoresizingMaskIntoConstraints = false
        NSLayoutConstraint.activate([
            clear.widthAnchor.constraint(equalToConstant: 28),
            clear.heightAnchor.constraint(equalToConstant: 28),
        ])
        clear.setAccessibilityLabel(clear.title)
        clear.setContentCompressionResistancePriority(.required, for: .horizontal)
        copyButton = symbolButton("doc.on.doc", label: String(localized: "Copy Answer"), action: #selector(copyAnswer))
        regenerateButton = symbolButton("arrow.clockwise", label: String(localized: "Regenerate"), action: #selector(regenerate))
        expandButton = symbolButton("arrow.up.left.and.arrow.down.right", label: String(localized: "Expand chat"), action: #selector(toggleExpansion))
        pinButton = symbolButton("pin.slash", label: String(localized: "Pin panel (keep open until manually closed)"), action: #selector(togglePin))
        profilePopup = CapsulePopUpButton(frame: .zero, pullsDown: false)
        profilePopup.controlSize = .small
        profilePopup.font = .systemFont(ofSize: 11)
        profilePopup.isBordered = false
        profilePopup.target = self
        profilePopup.action = #selector(selectProfile(_:))
        profilePopup.setAccessibilityLabel(String(localized: "Select AI profile"))
        profilePopup.cell?.lineBreakMode = .byTruncatingMiddle
        profilePopup.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        profilePopup.translatesAutoresizingMaskIntoConstraints = false
        profilePopup.widthAnchor.constraint(greaterThanOrEqualToConstant: 64).isActive = true
        profilePopup.widthAnchor.constraint(lessThanOrEqualToConstant: 235).isActive = true
        let configuration = symbolButton("slider.horizontal.3", label: String(localized: "AI settings"), action: #selector(configure))
        let toolbarSpacer = NSView()
        profilePopup.setContentHuggingPriority(.init(rawValue: 251), for: .horizontal)
        let toolbar = NSStackView(views: [profilePopup, toolbarSpacer, clear, expandButton, pinButton, configuration])
        toolbar.spacing = 6
        toolbar.alignment = .centerY
        toolbar.distribution = .fill
        transcriptScroll = scrollView(for: transcript, editable: false)
        transcriptHeight = transcriptScroll.heightAnchor.constraint(equalToConstant: isExpanded ? 390 : 250)
        transcriptHeight.isActive = true
        transcript.isRichText = true
        transcript.onReasoningToggle = { [weak self] identifier in
            guard let self else { return }
            if !self.expandedReasoning.insert(identifier).inserted { self.expandedReasoning.remove(identifier) }
            self.render()
        }
        transcript.setAccessibilityLabel(String(localized: "Conversation"))
        transcript.linkTextAttributes = [.foregroundColor: NSColor.linkColor, .underlineStyle: NSUnderlineStyle.single.rawValue]
        transcriptCard.translatesAutoresizingMaskIntoConstraints = false
        transcriptScroll.translatesAutoresizingMaskIntoConstraints = false
        transcriptCard.addSubview(transcriptScroll)
        NSLayoutConstraint.activate([
            transcriptScroll.leadingAnchor.constraint(equalTo: transcriptCard.leadingAnchor, constant: 4),
            transcriptScroll.trailingAnchor.constraint(equalTo: transcriptCard.trailingAnchor, constant: -4),
            transcriptScroll.topAnchor.constraint(equalTo: transcriptCard.topAnchor, constant: 4),
            transcriptScroll.bottomAnchor.constraint(equalTo: transcriptCard.bottomAnchor, constant: -4),
        ])

        let inputScroll = scrollView(for: input, editable: true)
        inputScroll.heightAnchor.constraint(equalToConstant: 72).isActive = true
        input.delegate = self
        input.placeholder = String(localized: "Ask anything")
        input.setAccessibilityLabel(String(localized: "Question"))
        input.isAutomaticQuoteSubstitutionEnabled = false
        input.isAutomaticDashSubstitutionEnabled = false
        input.registerForDraggedTypes(input.registeredDraggedTypes + ChatInputTextView.attachmentTypes)
        input.onAttachmentPaste = { [weak self] in self?.receiveAttachments(from: $0) ?? false }
        input.canAcceptAttachment = { [weak self] in self?.canAcceptAttachments(from: $0) ?? false }
        attachmentStrip.onRemove = { [weak self] in self?.removeAttachment($0) }
        attachmentButton = symbolButton("plus", label: String(localized: "Add attachments"), action: #selector(showAttachmentMenu(_:)))
        microphoneButton = symbolButton("mic", label: String(localized: "Start voice input"), action: #selector(toggleSpeech))
        let send = IconPillButton()
        send.prominent = true
        send.title = String(localized: "Send")
        send.imagePosition = .imageOnly
        send.symbolConfiguration = .init(pointSize: 14, weight: .semibold)
        send.toolTip = send.title
        send.target = self
        send.action = #selector(submit)
        send.font = .systemFont(ofSize: 11, weight: .semibold)
        send.setContentCompressionResistancePriority(.required, for: .horizontal)
        send.translatesAutoresizingMaskIntoConstraints = false
        NSLayoutConstraint.activate([
            send.widthAnchor.constraint(equalToConstant: 32),
            send.heightAnchor.constraint(equalToConstant: 32),
        ])
        sendButton = send
        let footer = NSStackView(views: [attachmentButton, microphoneButton, NSView(), sendButton])
        footer.spacing = 6
        footer.alignment = .centerY
        let composer = NSStackView(views: [attachmentStrip, inputScroll, footer])
        composer.orientation = .vertical
        composer.alignment = .leading
        composer.spacing = 8
        composer.translatesAutoresizingMaskIntoConstraints = false
        for child in composer.views { child.widthAnchor.constraint(equalTo: composer.widthAnchor).isActive = true }
        let inputCard = SurfaceCardView(radius: 16)
        inputCard.translatesAutoresizingMaskIntoConstraints = false
        inputCard.addSubview(composer)
        NSLayoutConstraint.activate([
            composer.leadingAnchor.constraint(equalTo: inputCard.leadingAnchor, constant: 10),
            composer.trailingAnchor.constraint(equalTo: inputCard.trailingAnchor, constant: -10),
            composer.topAnchor.constraint(equalTo: inputCard.topAnchor, constant: 10),
            composer.bottomAnchor.constraint(equalTo: inputCard.bottomAnchor, constant: -10),
        ])
        status.font = .systemFont(ofSize: 11)
        status.maximumNumberOfLines = 3
        status.isSelectable = true
        status.textColor = .secondaryLabelColor
        answerActions = NSStackView(views: [NSView(), copyButton, regenerateButton])
        answerActions.spacing = 4
        answerActions.alignment = .centerY
        let stack = NSStackView(views: [toolbar, transcriptCard, status, inputCard, answerActions!])
        stack.detachesHiddenViews = true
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
        session.objectWillChange.sink { [weak self] _ in self?.scheduleRender() }.store(in: &cancellables)
        appState.$isPanelPinned.removeDuplicates().sink { [weak self] in self?.updatePinButton(pinned: $0) }.store(in: &cancellables)
        NotificationCenter.default.publisher(for: AISettings.didChangeNotification).sink { [weak self] notification in
            guard let self, let source = notification.object as? AISettings, source === self.settings else { return }
            // 保存或切换后清除旧配置报错，不改草稿、会话或当前请求。
            self.session.resetForConfigurationChange()
            self.updateProfilePicker()
            self.scheduleRender()
        }.store(in: &cancellables)
        NotificationCenter.default.publisher(for: NSWindow.willCloseNotification).sink { [weak self] notification in
            guard let self, let window = notification.object as? NSWindow, window === self.view.window else { return }
            self.stopSpeech()
        }.store(in: &cancellables)
        connectSpeech()
        render()
        updateProfilePicker()
        updateExpansionButton()
    }

    override func viewWillDisappear() {
        super.viewWillDisappear()
        stopSpeech()
    }

    private func symbolButton(_ symbol: String, label: String, action: Selector) -> NSButton {
        let button = IconPillButton()
        button.image = NSImage(systemSymbolName: symbol, accessibilityDescription: nil) ?? NSImage()
        button.target = self
        button.action = action
        button.imagePosition = .imageOnly
        button.symbolConfiguration = .init(pointSize: 13, weight: .regular)
        button.toolTip = label
        button.setAccessibilityLabel(label)
        button.translatesAutoresizingMaskIntoConstraints = false
        NSLayoutConstraint.activate([button.widthAnchor.constraint(equalToConstant: 28), button.heightAnchor.constraint(equalToConstant: 28)])
        return button
    }

    private func scrollView(for text: NSTextView, editable: Bool) -> NSScrollView {
        let scroll = NSScrollView()
        scroll.hasVerticalScroller = true
        scroll.autohidesScrollers = true
        scroll.scrollerStyle = .overlay
        scroll.drawsBackground = false
        scroll.borderType = .noBorder
        text.isEditable = editable
        text.isSelectable = true
        text.isRichText = false
        text.drawsBackground = false
        text.font = .systemFont(ofSize: 13)
        text.textContainerInset = NSSize(width: editable ? 2 : 10, height: editable ? 4 : 12)
        text.textContainer?.lineFragmentPadding = 0
        text.minSize = .zero
        text.maxSize = NSSize(width: CGFloat.greatestFiniteMagnitude, height: CGFloat.greatestFiniteMagnitude)
        text.isVerticallyResizable = true
        text.isHorizontallyResizable = false
        text.autoresizingMask = [.width]
        text.textContainer?.widthTracksTextView = true
        scroll.documentView = text
        return scroll
    }

    private func scheduleRender() {
        guard !renderScheduled else { return }
        renderScheduled = true
        DispatchQueue.main.asyncAfter(deadline: .now() + (session.isSending ? .milliseconds(80) : .milliseconds(0))) { [weak self] in
            guard let self else { return }
            self.renderScheduled = false
            self.render()
        }
    }

    private var activeCapabilities: AIConfiguration {
        (settings.profiles.first { $0.id == settings.activeProfileID } ?? settings.profiles[0]).configurationWithoutKey
    }

    override func viewDidLayout() {
        super.viewDidLayout()
        transcript.layoutTranscript(scrollToBottom: isTranscriptAtBottom)
    }

    private func render() {
        let followsEnd = scrollToBottomOnNextRender || session.isSending || wasSending || renderedMessageCount != session.messages.count || isTranscriptAtBottom
        wasSending = session.isSending
        renderedMessageCount = session.messages.count
        scrollToBottomOnNextRender = false
        // The original completed pair stays in the model until regeneration succeeds.
        let completed = session.isRegenerating ? Array(session.messages.dropLast(2)) : session.messages
        let state = ChatTranscriptRenderer.State(messages: completed, pendingQuestion: session.pendingQuestion,
            partialAnswer: session.partialAnswer, pendingAttachments: session.pendingAttachments,
            partialReasoning: session.partialReasoning, reasoningDisplayMode: activeCapabilities.reasoningDisplayMode,
            expandedReasoning: expandedReasoning, isThinking: session.isSending)
        if let storage = transcript.textStorage, renderer.render(state, into: storage) {
            view.layoutSubtreeIfNeeded()
            transcript.layoutTranscript(scrollToBottom: followsEnd)
        }
        if input.string != session.draft { input.string = session.draft }
        input.isEditable = !session.isSending
        sendButton.title = session.isSending ? String(localized: "Stop") : String(localized: "Send")
        sendButton.image = NSImage(systemSymbolName: session.isSending ? "stop.fill" : "arrow.up", accessibilityDescription: nil)
        sendButton.imagePosition = .imageOnly
        sendButton.toolTip = sendButton.title
        sendButton.setAccessibilityLabel(sendButton.title)
        sendButton.isEnabled = session.isSending || (importingCount == 0 &&
            (!session.draft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || !session.attachments.isEmpty))
        copyButton.isEnabled = session.messages.last?.role == "assistant"
        regenerateButton.isEnabled = session.canRegenerate && importingCount == 0
        attachmentButton.isEnabled = !session.isSending && processor != nil
        microphoneButton.isEnabled = !session.isSending
        attachmentStrip.update(session.attachments, enabled: !session.isSending, processor: processor)
        let hidesTranscript = session.messages.isEmpty && session.pendingQuestion == nil
        let hidesActions = session.messages.last?.role != "assistant"
        let statusText = session.error ?? (session.isSending ? String(localized: "Contacting the AI service…")
            : importingCount > 0 ? String(localized: "Processing attachments…") : "")
        let sizeChanged = transcriptCard.isHidden != hidesTranscript || answerActions.isHidden != hidesActions
            || status.stringValue != statusText
        transcriptCard.isHidden = hidesTranscript
        answerActions.isHidden = hidesActions
        status.stringValue = statusText
        status.isHidden = statusText.isEmpty
        status.toolTip = session.error
        status.textColor = session.error == nil ? .secondaryLabelColor : .systemRed
        updateSpeechButton()
        if sizeChanged {
            // 隐藏 arranged view 后子视图变矮，不保证触发父控制器的 layout；主动通知面板收紧。
            view.layoutSubtreeIfNeeded()
            onPreferredSizeChange?()
        }
    }

    private var isTranscriptAtBottom: Bool {
        guard let document = transcriptScroll.documentView else { return true }
        return transcriptScroll.contentView.bounds.maxY >= document.frame.height - 24
    }

    private func updatePinButton(pinned: Bool) {
        pinButton.image = NSImage(systemSymbolName: pinned ? "pin.fill" : "pin.slash", accessibilityDescription: nil)
        pinButton.toolTip = pinned ? String(localized: "Unpin panel (allow auto-close)") : String(localized: "Pin panel (keep open until manually closed)")
        pinButton.setAccessibilityLabel(pinButton.toolTip)
        pinButton.state = pinned ? .on : .off
    }

    @objc private func toggleExpansion() {
        isExpanded.toggle()
        defaults.set(isExpanded, forKey: Self.expandedPreferenceKey)
        transcriptHeight.constant = isExpanded ? 390 : 250
        updateExpansionButton()
        onPreferredSizeChange?()
        view.needsLayout = true
    }

    private func updateExpansionButton() {
        expandButton.image = NSImage(systemSymbolName: isExpanded ? "arrow.down.right.and.arrow.up.left" : "arrow.up.left.and.arrow.down.right", accessibilityDescription: nil)
        expandButton.toolTip = isExpanded ? String(localized: "Collapse chat") : String(localized: "Expand chat")
        expandButton.setAccessibilityLabel(expandButton.toolTip)
        expandButton.state = isExpanded ? .on : .off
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
        if let index = settings.profiles.firstIndex(where: { $0.id == settings.activeProfileID }) { profilePopup.selectItem(at: index) }
        profilePopup.toolTip = profilePopup.selectedItem?.title ?? String(localized: "Select AI profile")
    }

    @objc private func selectProfile(_ sender: NSPopUpButton) {
        guard let string = sender.selectedItem?.representedObject as? String, let id = UUID(uuidString: string) else { return }
        settings.activateProfile(id)
    }

    func restoreConversation(_ conversation: ChatConversation) {
        _ = view
        stopSpeech()
        discardDraftAttachments()
        if let id = conversation.profileID, settings.profiles.contains(where: { $0.id == id }) { settings.activateProfile(id) }
        conversationID = conversation.id
        session.restore(messages: conversation.messages)
        renderer = ChatTranscriptRenderer(processor: processor)
        expandedReasoning = []
        updateProfilePicker()
        scrollToBottomOnNextRender = true
        scheduleRender()
    }

    func forgetConversations(_ identifiers: Set<UUID>) {
        guard let conversationID, identifiers.contains(conversationID) else { return }
        stopSpeech()
        discardDraftAttachments()
        session.clear()
        self.conversationID = nil
    }

    private func persistConversation(messages: [ChatMessage], configuration: AIConfiguration) {
        let id = conversationID ?? UUID()
        conversationID = id
        do {
            try historyStore.save(id: id, messages: messages, profileID: configuration.profileID, modelName: configuration.model)
        } catch {
            session.error = String(format: String(localized: "Could not save chat history: %@"), error.localizedDescription)
        }
    }

    // MARK: - Attachments

    @objc private func showAttachmentMenu(_ sender: NSButton) {
        let menu = NSMenu()
        for (title, selector) in [(String(localized: "Choose images…"), #selector(chooseImages)),
                                   (String(localized: "Choose files…"), #selector(chooseFiles))] {
            let item = NSMenuItem(title: title, action: selector, keyEquivalent: "")
            item.target = self
            item.toolTip = selector == #selector(chooseImages) && !activeCapabilities.supportsImages
                ? AIServiceError.imagesUnsupported.localizedDescription
                : selector == #selector(chooseFiles) && !activeCapabilities.supportsFiles
                    ? AIServiceError.filesUnsupported.localizedDescription : nil
            menu.addItem(item)
        }
        menu.popUp(positioning: nil, at: NSPoint(x: 0, y: sender.bounds.maxY), in: sender)
    }

    @objc private func chooseImages() { chooseAttachments(imagesOnly: true) }
    @objc private func chooseFiles() { chooseAttachments(imagesOnly: false) }

    private func chooseAttachments(imagesOnly: Bool) {
        guard allowsAttachment(imagesOnly ? .image : .text) else { return }
        guard !session.isSending, let window = view.window else { return }
        let panel = NSOpenPanel()
        panel.canChooseDirectories = false
        panel.allowsMultipleSelection = true
        panel.title = imagesOnly ? String(localized: "Choose images…") : String(localized: "Choose files…")
        if imagesOnly { panel.allowedContentTypes = [.image] }
        // Files without extensions (README, Makefile) are validated by the processor too.
        panel.beginSheetModal(for: window) { [weak self] result in
            guard result == .OK else { return }
            self?.importFiles(panel.urls)
        }
    }

    private func canAcceptAttachments(from pasteboard: NSPasteboard) -> Bool {
        guard !session.isSending else { return false }
        let urls = pasteboard.readObjects(forClasses: [NSURL.self], options: [.urlReadingFileURLsOnly: true]) as? [URL] ?? []
        if !urls.isEmpty {
            for url in urls {
                let type: ChatAttachmentType = ChatAttachmentType.detect(fileName: url.lastPathComponent) == .image ? .image : .text
                guard allowsAttachment(type) else { return false }
            }
            return true
        }
        if ChatInputTextView.attachmentTypes.contains(where: { $0 != .fileURL && pasteboard.data(forType: $0) != nil }) {
            return allowsAttachment(.image)
        }
        return false
    }

    @discardableResult
    func receiveAttachments(from pasteboard: NSPasteboard) -> Bool {
        guard !session.isSending else { return false }
        if let urls = pasteboard.readObjects(forClasses: [NSURL.self], options: [.urlReadingFileURLsOnly: true]) as? [URL], !urls.isEmpty {
            importFiles(urls)
            return true
        }
        for type in ChatInputTextView.attachmentTypes where type != .fileURL {
            if let data = pasteboard.data(forType: type) {
                importImage(data)
                return true
            }
        }
        return false
    }

    func importFiles(_ urls: [URL]) {
        guard !session.isSending else { return }
        importAttachments(urls.map { .file($0) })
    }

    private func importImage(_ data: Data) {
        importAttachments([.image(data)])
    }

    private enum InputAttachment {
        case file(URL), image(Data)

        var isImage: Bool {
            switch self {
            case .file(let url): ChatAttachmentType.detect(fileName: url.lastPathComponent) == .image
            case .image: true
            }
        }
    }

    private func allowsAttachment(_ type: ChatAttachmentType) -> Bool {
        do { try activeCapabilities.validateAttachment(type); return true }
        catch { session.error = error.localizedDescription; return false }
    }

    private func importAttachments(_ sources: [InputAttachment]) {
        guard sources.allSatisfy({ allowsAttachment($0.isImage ? .image : .text) }) else { return }
        guard let processor, !sources.isEmpty else { return }
        let reserved = sources.filter(\.isImage).count
        guard session.attachments.filter({ $0.type == .image }).count + reservedImageCount + reserved <= 6 else {
            session.error = ChatInputError.tooManyImages.localizedDescription
            return
        }
        reservedImageCount += reserved
        let id = conversationID ?? UUID()
        conversationID = id
        let generation = importGeneration
        let taskID = UUID()
        importingCount += 1
        session.error = nil
        render()
        importTasks[taskID] = Task { [weak self] in
            var saved: [StoredChatAttachment] = []
            do {
                try Task.checkCancellation()
                guard let self, self.importGeneration == generation else { throw CancellationError() }
                // Release each payload before reading the next file. Publish only references.
                for source in sources {
                    try Task.checkCancellation()
                    let attachment: ChatAttachment
                    switch source {
                    case .file(let url): attachment = try await processor.processFile(at: url)
                    case .image(let data): attachment = .image(try await processor.processImage(data: data, fileName: String(localized: "Pasted image")))
                    }
                    let stored = try await processor.save(attachment, conversationID: id)
                    saved.append(stored)
                    try Task.checkCancellation()
                    guard self.importGeneration == generation else { throw CancellationError() }
                }
                for item in saved { try self.activeCapabilities.validateAttachment(item.type) }
                self.session.attachments.append(contentsOf: saved)
            } catch {
                if let self, self.importGeneration == generation {
                    if !(error is CancellationError) { self.session.error = error.localizedDescription }
                }
                // A cancelled import still owns its uncommitted files. Run rollback in a
                // fresh task: the processor explicitly rejects already-cancelled callers.
                let rollback = saved
                await Task {
                    for item in rollback { try? await processor.deleteAttachment(id: item.id, conversationID: id) }
                }.value
            }
            guard let self else { return }
            self.importTasks[taskID] = nil
            if self.importGeneration == generation {
                self.importingCount = max(0, self.importingCount - 1)
                self.reservedImageCount = max(0, self.reservedImageCount - reserved)
                self.render()
            }
        }
    }

    private func removeAttachment(_ id: UUID) {
        guard !session.isSending, let item = session.attachments.first(where: { $0.id == id }), let processor else { return }
        session.attachments.removeAll { $0.id == id }
        Task { [weak self] in
            do { try await processor.deleteAttachment(id: item.id, conversationID: item.conversationID) }
            catch { self?.session.error = error.localizedDescription }
        }
    }

    private func discardDraftAttachments() {
        importGeneration = UUID()
        for task in importTasks.values { task.cancel() }
        importTasks.removeAll()
        importingCount = 0
        reservedImageCount = 0
        let drafts = session.attachments
        let retained = Set(session.messages.flatMap(\.attachments).map(\.id))
        session.attachments = []
        guard let processor else { return }
        Task {
            for item in drafts where !retained.contains(item.id) {
                try? await processor.deleteAttachment(id: item.id, conversationID: item.conversationID)
            }
        }
    }

    // MARK: - Voice input

    private func connectSpeech() {
        speech.onStateChange = { [weak self] _ in self?.scheduleRender() }
        speech.onError = { [weak self] error in self?.session.error = Self.speechErrorMessage(error) }
    }

    @objc private func toggleSpeech() {
        guard !session.isSending, !input.hasMarkedText() else { return }
        if speech.state == .listening { speech.stop(); return }
        if speech.state != .idle || speechTask != nil { stopSpeech(); return }
        let generation = UUID()
        speechGeneration = generation
        speechPrefix = input.string
        session.error = nil
        speech.onTranscription = { [weak self] text in
            guard let self, self.speechGeneration == generation, !self.session.isSending else { return }
            let separator = self.speechPrefix.isEmpty || self.speechPrefix.last?.isWhitespace == true ? "" : " "
            self.session.draft = self.speechPrefix + separator + text
            self.input.string = self.session.draft
            self.input.setSelectedRange(NSRange(location: self.input.string.utf16.count, length: 0))
            self.render()
        }
        let service = speech
        speechTask = Task { [weak self] in
            guard !Task.isCancelled, self?.speechGeneration == generation else { return }
            do { try await service.start() }
            catch {
                guard let self, self.speechGeneration == generation else { return }
                self.session.error = (error as? SpeechInputError).map(Self.speechErrorMessage) ?? error.localizedDescription
            }
            guard let self, self.speechGeneration == generation else { return }
            self.speechTask = nil
            self.render()
        }
    }

    func stopVoiceInput() { stopSpeech() }

    private func stopSpeech() {
        speechGeneration = UUID()
        speech.onTranscription = nil
        speech.cancel()
        speechTask?.cancel()
        speechTask = nil
        if isViewLoaded { updateSpeechButton() }
    }

    private func updateSpeechButton() {
        guard microphoneButton != nil else { return }
        let active = speech.state != .idle || speechTask != nil
        microphoneButton.image = NSImage(systemSymbolName: active ? "mic.fill" : "mic", accessibilityDescription: nil)
        microphoneButton.contentTintColor = active ? .systemRed : .labelColor
        microphoneButton.toolTip = active ? String(localized: "Stop voice input") : String(localized: "Start voice input")
        microphoneButton.setAccessibilityLabel(microphoneButton.toolTip)
    }

    private static func speechErrorMessage(_ error: SpeechInputError) -> String {
        switch error {
        case .microphonePermissionDenied:
            String(localized: "Microphone access is denied. Enable Mote in System Settings → Privacy & Security → Microphone.")
        case .speechRecognitionPermissionDenied:
            String(localized: "Speech recognition is denied. Enable Mote in System Settings → Privacy & Security → Speech Recognition.")
        case .speechRecognizerUnavailable:
            String(localized: "Speech recognition is unavailable for the system language. Check your network or try again later.")
        case .audioInputUnavailable:
            String(localized: "No microphone is available. Check your audio input in System Settings.")
        case .audioEngineStartFailed:
            String(localized: "Could not start the microphone. Check your audio input and try again.")
        case .recognitionFailed:
            String(localized: "Speech recognition stopped unexpectedly. Your transcribed text is kept; try again.")
        }
    }

    // MARK: - Actions

    func focusInput() {
        DispatchQueue.main.async { [weak self] in
            guard let self, let window = self.view.window else { return }
            window.makeFirstResponder(self.input)
        }
    }

    func textDidChange(_ notification: Notification) {
        // A user's manual edit takes ownership of the draft over late speech results.
        if speech.state != .idle || speechTask != nil { stopSpeech() }
        session.draft = input.string
    }

    func textView(_ textView: NSTextView, doCommandBy commandSelector: Selector) -> Bool {
        guard commandSelector == #selector(NSResponder.insertNewline(_:)), !textView.hasMarkedText(),
              !(NSApp.currentEvent?.modifierFlags.contains(.shift) ?? false) else { return false }
        submit()
        return true
    }

    @objc private func submit() {
        stopSpeech()
        if session.isSending { session.stop(); focusInput(); return }
        guard !input.hasMarkedText(), importingCount == 0 else { return }
        do {
            let configuration = try settings.configuration()
            scrollToBottomOnNextRender = true
            session.send(configuration: configuration)
        } catch {
            session.error = error.localizedDescription
            if settings.baseURL.isEmpty || settings.model.isEmpty { configure() }
        }
    }

    @objc private func regenerate() {
        guard !session.isSending, importingCount == 0 else { return }
        stopSpeech()
        do {
            let configuration = try settings.configuration()
            scrollToBottomOnNextRender = true
            session.regenerate(configuration: configuration)
        } catch { session.error = error.localizedDescription }
    }

    func handleSubmitShortcut() -> Bool {
        guard isViewLoaded, !input.hasMarkedText() else { return false }
        submit()
        return true
    }

    @objc private func configure() { updateProfilePicker(); AISettingsViewController.show() }
    @objc private func clearChat() {
        stopSpeech()
        discardDraftAttachments()
        session.clear()
        expandedReasoning = []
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

private enum ChatInputError: LocalizedError {
    case tooManyImages
    var errorDescription: String? { String(localized: "You can attach up to six images per message.") }
}
