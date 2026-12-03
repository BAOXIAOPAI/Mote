import AppKit

extension NSAttributedString.Key {
    static let chatMessageSource = NSAttributedString.Key("LightAIBar.chatMessageSource")
    static let chatCodeSource = NSAttributedString.Key("LightAIBar.chatCodeSource")
}

/// Completed turns stay intact while only the streamed tail is laid out again.
@MainActor
struct ChatTranscriptRenderer {
    struct State: Equatable {
        var messages: [ChatMessage] = []
        var pendingQuestion: String?
        var partialAnswer = ""
        var pendingAttachments: [StoredChatAttachment] = []
        var partialReasoning = ""
    }

    private var shown: State?
    private var pendingAnswerStart: Int?
    private let processor: ChatAttachmentProcessor?

    init(processor: ChatAttachmentProcessor? = nil) { self.processor = processor }

    mutating func render(_ state: State, into storage: NSTextStorage) -> Bool {
        guard state != shown else { return false }
        if let shown, shown.messages == state.messages, let start = pendingAnswerStart,
           state.pendingQuestion != nil, shown.pendingQuestion == state.pendingQuestion,
           shown.pendingAttachments == state.pendingAttachments {
            storage.replaceCharacters(in: NSRange(location: start, length: storage.length - start), with: Self.pendingAnswer(state))
        } else {
            let document = Self.documentPrefix(for: state, processor: processor)
            pendingAnswerStart = state.pendingQuestion == nil ? nil : document.length
            if state.pendingQuestion != nil { document.append(Self.pendingAnswer(state)) }
            storage.setAttributedString(document)
        }
        shown = state
        return true
    }

    private static func pendingAnswer(_ state: State) -> NSAttributedString {
        if state.partialAnswer.isEmpty && state.partialReasoning.isEmpty {
            return NSAttributedString(string: String(localized: "Thinking…"), attributes: hint)
        }
        return answer(state.partialAnswer, reasoning: state.partialReasoning)
    }

    private static func answer(_ content: String, reasoning: String) -> NSAttributedString {
        let result = NSMutableAttributedString(attributedString: ChatMarkdownRenderer().render(reasoning: reasoning, answer: content))
        if result.length > 0, !content.isEmpty {
            result.addAttribute(.chatMessageSource, value: content, range: NSRange(location: 0, length: result.length))
        }
        return result
    }

    private static func documentPrefix(for state: State, processor: ChatAttachmentProcessor?) -> NSMutableAttributedString {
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
        var turns = state.messages
        if let question = state.pendingQuestion {
            turns.append(ChatMessage(role: "user", content: question, attachments: state.pendingAttachments))
        }
        for (index, turn) in turns.enumerated() {
            if index > 0 { add("\n\n", body) }
            add((turn.role == "user" ? String(localized: "You") : "AI") + "\n", role)
            if turn.role == "user" {
                add(turn.content, body)
                appendAttachments(turn.attachments, to: text, afterText: !turn.content.isEmpty, processor: processor)
            } else {
                text.append(answer(turn.content, reasoning: turn.reasoningContent))
            }
        }
        if state.pendingQuestion != nil {
            add("\n\n", body)
            add("AI\n", role)
        }
        return text
    }

    private static func appendAttachments(_ attachments: [StoredChatAttachment], to text: NSMutableAttributedString, afterText: Bool, processor: ChatAttachmentProcessor?) {
        for (index, attachment) in attachments.enumerated() {
            if afterText || index > 0 { text.append(NSAttributedString(string: "\n", attributes: body)) }
            if attachment.type == .image, let bytes = try? processor?.previewData(for: attachment), let image = NSImage(data: bytes) {
                let thumbnail = NSTextAttachment()
                thumbnail.image = image
                let scale = min(100 / max(image.size.width, 1), 72 / max(image.size.height, 1), 1)
                thumbnail.bounds = NSRect(x: 0, y: -4, width: image.size.width * scale, height: image.size.height * scale)
                text.append(NSAttributedString(attachment: thumbnail))
                text.append(NSAttributedString(string: " ", attributes: body))
            }
            let size = attachment.byteCount.map { " · " + ByteCountFormatter.string(fromByteCount: Int64($0), countStyle: .file) } ?? ""
            text.append(NSAttributedString(string: attachment.fileName + size, attributes: hint))
        }
    }

    private static let body: [NSAttributedString.Key: Any] = [.font: NSFont.systemFont(ofSize: 13), .foregroundColor: NSColor.labelColor]
    private static let role: [NSAttributedString.Key: Any] = [.font: NSFont.systemFont(ofSize: 11, weight: .semibold), .foregroundColor: NSColor.secondaryLabelColor]
    private static let title: [NSAttributedString.Key: Any] = [.font: NSFont.systemFont(ofSize: 13, weight: .semibold), .foregroundColor: NSColor.labelColor]
    private static let hint: [NSAttributedString.Key: Any] = [.font: NSFont.systemFont(ofSize: 13), .foregroundColor: NSColor.secondaryLabelColor]
}

/// Native selection/copy is preserved. A context menu adds actions for the exact
/// answer/code under the pointer, using render-time metadata (not text searching).
final class ChatTranscriptTextView: NSTextView {
    override func menu(for event: NSEvent) -> NSMenu? {
        let menu = super.menu(for: event) ?? NSMenu()
        let index = characterIndexForInsertion(at: convert(event.locationInWindow, from: nil))
        let actions = copyMenuItems(at: index)
        if !actions.isEmpty {
            menu.addItem(.separator())
            for action in actions { menu.addItem(action) }
        }
        return menu
    }

    func copyMenuItems(at index: Int) -> [NSMenuItem] {
        guard let storage = textStorage, index >= 0, index < storage.length else { return [] }
        let attributes = storage.attributes(at: index, effectiveRange: nil)
        var items: [NSMenuItem] = []
        for (key, title) in [(NSAttributedString.Key.chatCodeSource, String(localized: "Copy Code Block")),
                             (.chatMessageSource, String(localized: "Copy Answer"))] {
            guard let source = attributes[key] as? String else { continue }
            let item = NSMenuItem(title: title, action: #selector(copySource(_:)), keyEquivalent: "")
            item.target = self
            item.representedObject = source
            items.append(item)
        }
        return items
    }

    @objc private func copySource(_ sender: NSMenuItem) {
        guard let source = sender.representedObject as? String else { return }
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(source, forType: .string)
    }
}
