import AppKit

extension NSAttributedString.Key {
    static let chatMessageSource = NSAttributedString.Key("LightAIBar.chatMessageSource")
    static let chatCodeSource = NSAttributedString.Key("LightAIBar.chatCodeSource")
    static let chatQuestionSurface = NSAttributedString.Key("LightAIBar.chatQuestionSurface")
    static let chatReasoningToggle = NSAttributedString.Key("LightAIBar.chatReasoningToggle")
    static let chatReasoningSurface = NSAttributedString.Key("LightAIBar.chatReasoningSurface")
    static let chatReasoningBlock = NSAttributedString.Key("LightAIBar.chatReasoningBlock")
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
        var reasoningDisplayMode: AIReasoningDisplayMode = .collapsed
        var expandedReasoning: Set<Int> = []
        var isThinking = true
    }

    private var shown: State?
    private var pendingAnswerStart: Int?
    private let processor: ChatAttachmentProcessor?

    init(processor: ChatAttachmentProcessor? = nil) { self.processor = processor }

    mutating func render(_ state: State, into storage: NSTextStorage) -> Bool {
        guard state != shown else { return false }
        if let shown, shown.messages == state.messages, let start = pendingAnswerStart,
           state.pendingQuestion != nil, shown.pendingQuestion == state.pendingQuestion,
           shown.pendingAttachments == state.pendingAttachments,
           shown.reasoningDisplayMode == state.reasoningDisplayMode, shown.expandedReasoning == state.expandedReasoning {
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
        let visibleAnswer = ChatMarkdownRenderer().splitReasoning(state.partialAnswer).answer
        if visibleAnswer.isEmpty && (state.partialReasoning.isEmpty && state.partialAnswer.isEmpty || state.reasoningDisplayMode == .hidden) {
            return NSAttributedString(string: state.isThinking ? String(localized: "Thinking…") : "", attributes: hint)
        }
        return answer(state.partialAnswer, reasoning: state.partialReasoning,
                      mode: state.reasoningDisplayMode, expanded: state.expandedReasoning.contains(state.messages.count + 1), toggleID: state.messages.count + 1)
    }

    private static func answer(_ content: String, reasoning: String, mode: AIReasoningDisplayMode = .collapsed,
                               expanded: Bool = false, toggleID: Int = 0) -> NSAttributedString {
        let markdown = ChatMarkdownRenderer()
        let parts = markdown.splitReasoning(content)
        let combinedReasoning = [reasoning, parts.reasoning].filter { !$0.isEmpty }.joined(separator: "\n")
        let visibleReasoning: String? = switch mode {
        case .hidden: nil
        case .collapsed: expanded ? combinedReasoning : nil
        case .shown: combinedReasoning
        }
        let result = NSMutableAttributedString(attributedString: markdown.render(markdown: parts.answer,
            reasoning: visibleReasoning, reasoningDisplayMode: mode == .hidden || mode == .collapsed && !expanded ? .hidden : .shown))
        if mode == .collapsed, !combinedReasoning.isEmpty {
            var toggleAttributes = reasoningToggleAttributes(expanded: expanded)
            toggleAttributes[.chatReasoningToggle] = toggleID
            var arrowAttributes = toggleAttributes
            arrowAttributes[.foregroundColor] = NSColor.tertiaryLabelColor
            let label = NSMutableAttributedString(string: expanded ? "▾  " : "▸  ", attributes: arrowAttributes)
            label.append(NSAttributedString(string: String(localized: "Reasoning") + "\n", attributes: toggleAttributes))
            result.insert(label, at: 0)
        }
        // Container surfaces are drawn once, never as opaque per-line rectangles.
        for key in [NSAttributedString.Key.chatCodeSource, .chatReasoningSurface] {
            result.enumerateAttribute(key, in: NSRange(location: 0, length: result.length)) { value, range, _ in
                if value != nil { result.removeAttribute(.backgroundColor, range: range) }
            }
        }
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
            add("\n\n" + String(localized: "Your questions and conversation are sent to your configured AI service. Chat history is stored locally until you delete it."), notice)
            return text
        }
        var turns = state.messages
        if let question = state.pendingQuestion {
            turns.append(ChatMessage(role: "user", content: question, attachments: state.pendingAttachments))
        }
        for (index, turn) in turns.enumerated() {
            if index > 0 { add("\n\n", body) }
            let start = text.length
            add((turn.role == "user" ? String(localized: "You") : "AI") + "\n", roleAttributes(isUser: turn.role == "user"))
            if turn.role == "user" {
                add(turn.content, question)
                appendAttachments(turn.attachments, to: text, afterText: !turn.content.isEmpty, processor: processor)
                let range = NSRange(location: start, length: text.length - start)
                text.addAttribute(.chatQuestionSurface, value: true, range: range)
                text.enumerateAttribute(.paragraphStyle, in: range) { value, subrange, _ in
                    let paragraph = (value as? NSParagraphStyle)?.mutableCopy() as? NSMutableParagraphStyle ?? NSMutableParagraphStyle()
                    paragraph.firstLineHeadIndent = 12
                    paragraph.headIndent = 12
                    paragraph.tailIndent = -12
                    text.addAttribute(.paragraphStyle, value: paragraph, range: subrange)
                }
            } else {
                text.append(answer(turn.content, reasoning: turn.reasoningContent,
                                   mode: state.reasoningDisplayMode, expanded: state.expandedReasoning.contains(index), toggleID: index))
            }
        }
        if state.pendingQuestion != nil {
            add("\n\n", body)
            add("AI\n", roleAttributes(isUser: false))
        }
        return text
    }

    private static func appendAttachments(_ attachments: [StoredChatAttachment], to text: NSMutableAttributedString, afterText: Bool, processor: ChatAttachmentProcessor?) {
        for (index, attachment) in attachments.enumerated() {
            if afterText || index > 0 { text.append(NSAttributedString(string: "\n", attributes: body)) }
            if attachment.type == .image, let bytes = try? processor?.previewData(for: attachment), let image = NSImage(data: bytes) {
                let thumbnail = NSTextAttachment()
                thumbnail.image = image
                let scale = min(160 / max(image.size.width, 1), 110 / max(image.size.height, 1), 1)
                thumbnail.bounds = NSRect(x: 0, y: 0, width: image.size.width * scale, height: image.size.height * scale)
                text.append(NSAttributedString(attachment: thumbnail))
                text.append(NSAttributedString(string: "\n", attributes: body))
            }
            let size = attachment.byteCount.map { " · " + ByteCountFormatter.string(fromByteCount: Int64($0), countStyle: .file) } ?? ""
            text.append(NSAttributedString(string: attachment.fileName + size, attributes: attachmentLabel))
        }
    }

    private static func reasoningToggleAttributes(expanded: Bool) -> [NSAttributedString.Key: Any] {
        let values = attributes(size: 11, weight: .medium, color: .secondaryLabelColor)
        if let paragraph = values[.paragraphStyle] as? NSMutableParagraphStyle {
            paragraph.lineSpacing = 2
            paragraph.paragraphSpacingBefore = 2
            paragraph.paragraphSpacing = expanded ? 0 : 8
        }
        return values
    }

    private static var body: [NSAttributedString.Key: Any] {
        attributes(size: 13, color: .labelColor)
    }

    private static var question: [NSAttributedString.Key: Any] {
        attributes(size: 13, weight: .medium, color: .labelColor)
    }

    private static var title: [NSAttributedString.Key: Any] {
        attributes(size: 22, weight: .semibold, color: .labelColor)
    }

    private static var hint: [NSAttributedString.Key: Any] {
        attributes(size: 13, color: .secondaryLabelColor)
    }

    private static var notice: [NSAttributedString.Key: Any] {
        attributes(size: 11, color: .secondaryLabelColor)
    }

    private static var attachmentLabel: [NSAttributedString.Key: Any] {
        let result = attributes(size: 11, color: .secondaryLabelColor)
        if let paragraph = result[.paragraphStyle] as? NSMutableParagraphStyle {
            // Long file names must remain readable without widening the transcript.
            paragraph.lineBreakMode = .byCharWrapping
        }
        return result
    }

    private static func roleAttributes(isUser: Bool) -> [NSAttributedString.Key: Any] {
        let result = attributes(size: 10, weight: .semibold,
                                color: isUser ? .secondaryLabelColor : .controlAccentColor)
        if let paragraph = result[.paragraphStyle] as? NSMutableParagraphStyle {
            paragraph.paragraphSpacing = 6
        }
        return result
    }

    private static func attributes(size: CGFloat, weight: NSFont.Weight = .regular, color: NSColor) -> [NSAttributedString.Key: Any] {
        let paragraph = NSMutableParagraphStyle()
        paragraph.lineSpacing = 4
        paragraph.paragraphSpacing = 3
        paragraph.lineBreakMode = .byWordWrapping
        return [.font: NSFont.systemFont(ofSize: size, weight: weight), .foregroundColor: color, .paragraphStyle: paragraph]
    }
}

/// Native selection/copy is preserved. A context menu adds actions for the exact
/// answer/code under the pointer, using render-time metadata (not text searching).
final class ChatTranscriptTextView: NSTextView {
    var onReasoningToggle: ((Int) -> Void)?

    override func mouseDown(with event: NSEvent) {
        if let identifier = reasoningToggle(at: convert(event.locationInWindow, from: nil)) {
            onReasoningToggle?(identifier)
            return
        }
        super.mouseDown(with: event)
    }

    /// Use the actual line fragment, not the nearest insertion index: the trailing
    /// whitespace is clickable, but the answer and spacing below it are not.
    func reasoningToggle(at point: NSPoint) -> Int? {
        guard let storage = textStorage, storage.length > 0,
              let layout = layoutManager, let container = textContainer else { return nil }
        layout.ensureLayout(for: container)
        let origin = textContainerOrigin
        let local = NSPoint(x: point.x - origin.x, y: point.y - origin.y)
        // The whole row is clickable, including empty space right of a short label.
        guard local.x >= 0, local.x <= container.containerSize.width,
              local.y >= 0, local.y <= layout.usedRect(for: container).maxY else { return nil }
        let glyph = layout.glyphIndex(for: local, in: container)
        guard glyph < layout.numberOfGlyphs else { return nil }
        let row = layout.lineFragmentRect(forGlyphAt: glyph, effectiveRange: nil)
        guard row.contains(local) else { return nil }
        let index = layout.characterIndexForGlyph(at: glyph)
        return storage.attribute(.chatReasoningToggle, at: index, effectiveRange: nil) as? Int
    }

    override func resetCursorRects() {
        super.resetCursorRects()
        guard let storage = textStorage, let layout = layoutManager, let container = textContainer else { return }
        layout.ensureLayout(for: container)
        storage.enumerateAttribute(.chatReasoningToggle, in: NSRange(location: 0, length: storage.length)) { value, range, _ in
            guard value != nil else { return }
            let glyphs = layout.glyphRange(forCharacterRange: range, actualCharacterRange: nil)
            layout.enumerateLineFragments(forGlyphRange: glyphs) { row, _, _, _, _ in
                self.addCursorRect(row.offsetBy(dx: self.textContainerOrigin.x, dy: self.textContainerOrigin.y), cursor: .pointingHand)
            }
        }
    }

    func layoutTranscript(scrollToBottom: Bool) {
        guard let scroll = enclosingScrollView, let layout = layoutManager, let container = textContainer else { return }
        let width = max(1, scroll.contentSize.width)
        setFrameSize(NSSize(width: width, height: frame.height))
        container.containerSize = NSSize(width: max(1, width - 2 * textContainerInset.width), height: .greatestFiniteMagnitude)
        layout.ensureLayout(for: container)
        let used = max(layout.usedRect(for: container).maxY, layout.extraLineFragmentRect.maxY)
        setFrameSize(NSSize(width: width, height: max(scroll.contentSize.height, ceil(used + 2 * textContainerInset.height + 16))))
        if scrollToBottom {
            scroll.contentView.scroll(to: NSPoint(x: 0, y: max(0, frame.height - scroll.contentSize.height)))
            scroll.reflectScrolledClipView(scroll.contentView)
        }
    }

    override func drawBackground(in rect: NSRect) {
        super.drawBackground(in: rect)
        guard let storage = textStorage, let layout = layoutManager, let container = textContainer,
              storage.length > 0 else { return }
        let origin = textContainerOrigin
        let visible = layout.glyphRange(forBoundingRect: rect.offsetBy(dx: -origin.x, dy: -origin.y), in: container)
        let characters = layout.characterRange(forGlyphRange: visible, actualGlyphRange: nil)
        guard characters.length > 0 else { return }
        let cards: [(key: NSAttributedString.Key, radius: CGFloat, fill: NSColor)] = [
            (.chatQuestionSurface, 14, NSColor.controlAccentColor.withAlphaComponent(isDarkAppearance ? 0.15 : 0.075)),
            (.chatCodeSource, 10, NSColor(white: isDarkAppearance ? 0 : 1, alpha: isDarkAppearance ? 0.24 : 0.72)),
        ]
        for card in cards {
            storage.enumerateAttribute(card.key, in: characters) { value, range, _ in
                guard value != nil else { return }
                // Expand to the entire surface when only a portion is scrolled into view.
                var fullRange = NSRange()
                _ = storage.attribute(card.key, at: range.location, longestEffectiveRange: &fullRange,
                                      in: NSRange(location: 0, length: storage.length))
                let glyphs = layout.glyphRange(forCharacterRange: fullRange, actualCharacterRange: nil)
                let glyphBounds = layout.boundingRect(forGlyphRange: glyphs, in: container)
                // A container with no glyph on its last paragraph must not collapse
                // to the empty extra line fragment.
                guard glyphBounds.height > 0 else { return }
                var frame = glyphBounds.offsetBy(dx: origin.x, dy: origin.y)
                frame.origin.x = origin.x
                frame.size.width = max(0, container.containerSize.width)
                guard frame.intersects(rect), frame.width > 0 else { return }
                drawCard(frame, radius: card.radius, fill: card.fill)
            }
        }
        storage.enumerateAttribute(.chatReasoningSurface, in: characters) { value, range, _ in
            guard value != nil else { return }
            var fullRange = NSRange()
            _ = storage.attribute(.chatReasoningSurface, at: range.location, longestEffectiveRange: &fullRange,
                                  in: NSRange(location: 0, length: storage.length))
            let glyphs = layout.glyphRange(forCharacterRange: fullRange, actualCharacterRange: nil)
            // Whole paragraphs get one full-width quote container; a tag that shares
            // a paragraph with answer text gets a pill around its own glyphs.
            guard storage.attribute(.chatReasoningBlock, at: range.location, effectiveRange: nil) == nil else {
                let glyphBounds = layout.boundingRect(forGlyphRange: glyphs, in: container)
                guard glyphBounds.height > 0 else { return }
                var frame = glyphBounds.offsetBy(dx: origin.x, dy: origin.y)
                frame.origin.x = origin.x
                frame.size.width = max(0, container.containerSize.width)
                guard frame.intersects(rect), frame.width > 0 else { return }
                drawReasoningContainer(frame)
                return
            }
            drawReasoningPills(glyphs, rect: rect)
        }
    }

    private func drawCard(_ frame: NSRect, radius: CGFloat, fill: NSColor) {
        let path = NSBezierPath(roundedRect: frame.insetBy(dx: 0, dy: -5), xRadius: radius, yRadius: radius)
        fill.setFill()
        path.fill()
        NSColor.labelColor.withAlphaComponent(NSWorkspace.shared.accessibilityDisplayShouldIncreaseContrast ? 0.4 : 0.09).setStroke()
        path.lineWidth = hairlineWidth
        path.stroke()
    }

    /// Quieter than a code card: a light translucent fill and a leading accent
    /// bar instead of a full outline, so the answer stays the visual focus.
    private func drawReasoningContainer(_ frame: NSRect) {
        let contrast = NSWorkspace.shared.accessibilityDisplayShouldIncreaseContrast
        let inset = frame.insetBy(dx: 0, dy: -5)
        let path = NSBezierPath(roundedRect: inset, xRadius: 9, yRadius: 9)
        NSColor(white: isDarkAppearance ? 1 : 0,
                alpha: contrast ? (isDarkAppearance ? 0.16 : 0.1) : (isDarkAppearance ? 0.07 : 0.045)).setFill()
        path.fill()
        let bar = NSBezierPath(roundedRect: NSRect(x: inset.minX + 5, y: inset.minY + 7, width: 2.5, height: max(0, inset.height - 14)),
                               xRadius: 1.25, yRadius: 1.25)
        NSColor.controlAccentColor.withAlphaComponent(isDarkAppearance ? 0.6 : 0.5).setFill()
        bar.fill()
    }

    private func drawReasoningPills(_ glyphs: NSRange, rect: NSRect) {
        guard let layout = layoutManager, let container = textContainer else { return }
        let origin = textContainerOrigin
        NSColor(white: isDarkAppearance ? 1 : 0, alpha: isDarkAppearance ? 0.1 : 0.06).setFill()
        layout.enumerateLineFragments(forGlyphRange: glyphs) { _, _, _, line, _ in
            let part = NSIntersectionRange(line, glyphs)
            guard part.length > 0 else { return }
            let pill = layout.boundingRect(forGlyphRange: part, in: container)
                .offsetBy(dx: origin.x, dy: origin.y).insetBy(dx: -3, dy: 1)
            guard pill.intersects(rect), pill.width > 0, pill.height > 0 else { return }
            NSBezierPath(roundedRect: pill, xRadius: 4, yRadius: 4).fill()
        }
    }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        needsDisplay = true
    }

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
