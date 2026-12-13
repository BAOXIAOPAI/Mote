import AppKit

/// Main-thread AppKit renderer for the chat transcript.
///
/// The renderer deliberately keeps the Markdown grammar small and predictable. It is
/// intended for incrementally changing model output, so an unfinished delimiter is
/// treated as an opening delimiter through the end of the current document instead of
/// being shown as raw punctuation.
@MainActor
struct ChatMarkdownRenderer {
    struct CodeBlock: Equatable, Sendable {
        let language: String?
        let code: String

        init(language: String? = nil, code: String) {
            self.language = language
            self.code = code
        }
    }

    init() {}

    /// Renders Markdown and removes Markdown-only syntax from the visible text.
    func render(_ markdown: String) -> NSAttributedString {
        render(markdown: markdown)
    }

    /// Renders Markdown, optionally placing a separately supplied reasoning section
    /// before the answer. Reasoning supplied this way uses the same subdued style as
    /// `<think>…</think>` and `<reasoning>…</reasoning>` blocks in `markdown`.
    func render(markdown: String, reasoning: String? = nil,
                reasoningDisplayMode: AIReasoningDisplayMode = .shown) -> NSAttributedString {
        let result = NSMutableAttributedString()
        var blocks: [Block] = []

        if reasoningDisplayMode == .shown, let reasoning, !reasoning.isEmpty {
            blocks.append(.reasoning(reasoning))
        }
        blocks.append(contentsOf: parseBlocks(reasoningDisplayMode == .shown ? markdown : splitReasoning(markdown).answer))
        let visibleBlocks = reasoningDisplayMode == .shown ? blocks : blocks.filter {
            if case .reasoning = $0 { return false }
            return true
        }
        append(visibleBlocks, to: result)
        return result
    }

    /// Convenience for callers that keep reasoning and the final answer separately.
    func render(reasoning: String, answer: String) -> NSAttributedString {
        render(markdown: answer, reasoning: reasoning)
    }

    /// 将标签推理与正文分离；代码围栏和行内代码里的标签仍是字面代码。
    func splitReasoning(_ markdown: String) -> (answer: String, reasoning: String) {
        var answer = ""
        var reasoning: [String] = []
        var cursor = markdown.startIndex
        var fence: Fence?
        var inlineCodeDelimiterLength: Int?
        while cursor < markdown.endIndex {
            let atLineStart = cursor == markdown.startIndex || markdown[markdown.index(before: cursor)] == "\n"
            if atLineStart, inlineCodeDelimiterLength == nil {
                let end = markdown[cursor...].firstIndex(of: "\n") ?? markdown.endIndex
                let line = String(markdown[cursor..<end])
                if let current = fence {
                    if isFenceClosing(line, matching: current) { fence = nil }
                    answer += line
                    cursor = end
                    if cursor < markdown.endIndex { answer += "\n"; cursor = markdown.index(after: cursor) }
                    continue
                } else if let opening = fenceOpening(in: line) {
                    fence = opening
                    answer += line
                    cursor = end
                    if cursor < markdown.endIndex { answer += "\n"; cursor = markdown.index(after: cursor) }
                    continue
                }
            }
            if markdown[cursor] == "`" {
                var end = cursor
                while end < markdown.endIndex, markdown[end] == "`" { end = markdown.index(after: end) }
                let delimiterLength = markdown.distance(from: cursor, to: end)
                var precedingBackslashes = 0
                var previous = cursor
                while previous > markdown.startIndex {
                    previous = markdown.index(before: previous)
                    guard markdown[previous] == "\\" else { break }
                    precedingBackslashes += 1
                }
                if precedingBackslashes.isMultiple(of: 2) {
                    if let activeLength = inlineCodeDelimiterLength {
                        if delimiterLength == activeLength { inlineCodeDelimiterLength = nil }
                    } else {
                        inlineCodeDelimiterLength = delimiterLength
                    }
                }
                answer += markdown[cursor..<end]
                cursor = end
                continue
            }
            if inlineCodeDelimiterLength == nil, let opening = reasoningOpening(in: markdown, at: cursor) {
                let closing = closingRange(in: markdown, after: opening.range.upperBound, tokens: opening.closingTokens)
                reasoning.append(String(markdown[opening.range.upperBound..<(closing?.lowerBound ?? markdown.endIndex)]))
                cursor = closing?.upperBound ?? markdown.endIndex
            } else {
                answer.append(markdown[cursor])
                cursor = markdown.index(after: cursor)
            }
        }
        return (answer.trimmingCharacters(in: .whitespacesAndNewlines), reasoning.joined(separator: "\n"))
    }

    /// Returns every fenced code block, including a fence that is still open while
    /// an answer is streaming. The opening language/info string is not part of `code`.
    func codeBlocks(in markdown: String) -> [CodeBlock] {
        parseBlocks(markdown).compactMap { block in
            guard case let .code(codeBlock) = block else { return nil }
            return codeBlock
        }
    }

    /// Returns only code contents, which is convenient for a copy-all-code action.
    func extractCodeBlocks(from markdown: String) -> [String] {
        codeBlocks(in: markdown).map(\.code)
    }

    /// Explicitly named alias for callers that prefer to distinguish contents from
    /// the language metadata available through `codeBlocks(in:)`.
    func extractCodeBlockContents(from markdown: String) -> [String] {
        extractCodeBlocks(from: markdown)
    }

    private enum Block {
        case heading(level: Int, text: String)
        case list(ordered: Bool, marker: String, text: String, indentation: Int)
        case paragraph(String)
        case blank
        case code(CodeBlock)
        case reasoning(String)
    }

    private struct Fence {
        let character: Character
        let length: Int
        let language: String?
    }

    private struct ReasoningOpening {
        let range: Range<String.Index>
        let closingTokens: [String]
    }

    private func parseBlocks(_ markdown: String) -> [Block] {
        guard !markdown.isEmpty else { return [] }
        let normalized = markdown
            .replacingOccurrences(of: "\r\n", with: "\n")
            .replacingOccurrences(of: "\r", with: "\n")
        let lines = normalized.components(separatedBy: "\n")
        var blocks: [Block] = []
        var index = 0

        while index < lines.count {
            let line = lines[index]

            if let fence = fenceOpening(in: line) {
                var contents: [String] = []
                index += 1
                while index < lines.count {
                    if isFenceClosing(lines[index], matching: fence) {
                        index += 1
                        break
                    }
                    contents.append(lines[index])
                    index += 1
                }
                blocks.append(.code(CodeBlock(
                    language: fence.language,
                    code: contents.joined(separator: "\n")
                )))
                continue
            }

            if line.trimmingCharacters(in: .whitespaces).isEmpty {
                blocks.append(.blank)
                index += 1
                continue
            }

            if let heading = heading(in: line) {
                blocks.append(.heading(level: heading.level, text: heading.text))
                index += 1
                continue
            }

            if let list = listItem(in: line) {
                blocks.append(.list(ordered: list.ordered, marker: list.marker, text: list.text, indentation: list.indentation))
                index += 1
                continue
            }

            // A closed tag on one line is left in a paragraph so the inline renderer
            // can keep its surrounding text on the same line. An unclosed opening
            // tag gets its own block and can safely span blank lines while streaming.
            if let opening = reasoningOpening(in: line),
               closingRange(in: line, after: opening.range.upperBound, tokens: opening.closingTokens) == nil {
                let prefix = String(line[..<opening.range.lowerBound])
                if !prefix.isEmpty {
                    blocks.append(.paragraph(prefix))
                }

                var content = [String](arrayLiteral: String(line[opening.range.upperBound...]))
                index += 1
                var suffix: String?
                while index < lines.count {
                    let nextLine = lines[index]
                    if let closing = closingRange(
                        in: nextLine,
                        after: nextLine.startIndex,
                        tokens: opening.closingTokens
                    ) {
                        content.append(String(nextLine[..<closing.lowerBound]))
                        suffix = String(nextLine[closing.upperBound...])
                        index += 1
                        break
                    }
                    content.append(nextLine)
                    index += 1
                }
                blocks.append(.reasoning(content.joined(separator: "\n")))
                if let suffix, !suffix.isEmpty {
                    blocks.append(.paragraph(suffix))
                }
                continue
            }

            var paragraph = [line]
            index += 1
            while index < lines.count && !startsStructuralBlock(lines[index]) {
                paragraph.append(lines[index])
                index += 1
            }
            blocks.append(.paragraph(paragraph.joined(separator: "\n")))
        }

        return blocks
    }

    private func startsStructuralBlock(_ line: String) -> Bool {
        if line.trimmingCharacters(in: .whitespaces).isEmpty { return true }
        if fenceOpening(in: line) != nil { return true }
        if heading(in: line) != nil { return true }
        if listItem(in: line) != nil { return true }
        if let opening = reasoningOpening(in: line),
           closingRange(in: line, after: opening.range.upperBound, tokens: opening.closingTokens) == nil {
            return true
        }
        return false
    }

    private func fenceOpening(in line: String) -> Fence? {
        let start = line.firstNonWhitespaceIndex
        guard start < line.endIndex else { return nil }
        let indentation = line.distance(from: line.startIndex, to: start)
        guard indentation <= 3 else { return nil }

        let character = line[start]
        guard character == "`" || character == "~" else { return nil }

        var cursor = start
        var length = 0
        while cursor < line.endIndex, line[cursor] == character {
            length += 1
            cursor = line.index(after: cursor)
        }
        guard length >= 3 else { return nil }

        let info = line[cursor...].trimmingCharacters(in: .whitespacesAndNewlines)
        let language = info
            .split(whereSeparator: { $0.isWhitespace })
            .first
            .map(String.init)
            .flatMap { $0.isEmpty ? nil : $0 }
        return Fence(character: character, length: length, language: language)
    }

    private func isFenceClosing(_ line: String, matching fence: Fence) -> Bool {
        let start = line.firstNonWhitespaceIndex
        guard start < line.endIndex else { return false }
        let indentation = line.distance(from: line.startIndex, to: start)
        guard indentation <= 3, line[start] == fence.character else { return false }

        var cursor = start
        var length = 0
        while cursor < line.endIndex, line[cursor] == fence.character {
            length += 1
            cursor = line.index(after: cursor)
        }
        guard length >= fence.length else { return false }
        return line[cursor...].trimmingCharacters(in: .whitespaces).isEmpty
    }

    private func heading(in line: String) -> (level: Int, text: String)? {
        let start = line.firstNonWhitespaceIndex
        guard start < line.endIndex else { return nil }

        var cursor = start
        var level = 0
        while cursor < line.endIndex, line[cursor] == "#", level < 4 {
            level += 1
            cursor = line.index(after: cursor)
        }
        guard (1...3).contains(level), cursor < line.endIndex, line[cursor].isWhitespace else {
            return nil
        }

        let textStart = line[cursor...].firstIndex(where: { !$0.isWhitespace }) ?? line.endIndex
        var text = String(line[textStart...]).trimmingCharacters(in: .whitespacesAndNewlines)
        if let closingHash = text.range(of: #"\s+#+$"#, options: .regularExpression) {
            text.removeSubrange(closingHash)
            text = text.trimmingCharacters(in: .whitespacesAndNewlines)
        }
        return (level, text)
    }

    private func listItem(in line: String) -> (ordered: Bool, marker: String, text: String, indentation: Int)? {
        let start = line.firstNonWhitespaceIndex
        guard start < line.endIndex else { return nil }
        let remainder = line[start...]

        if let first = remainder.first, ["-", "*", "+"].contains(first) {
            let afterMarker = remainder.index(after: remainder.startIndex)
            guard afterMarker < remainder.endIndex, remainder[afterMarker].isWhitespace else { return nil }
            let textStart = remainder[afterMarker...].firstIndex(where: { !$0.isWhitespace }) ?? remainder.endIndex
            return (false, "•", String(remainder[textStart...]), line.distance(from: line.startIndex, to: start))
        }

        var cursor = remainder.startIndex
        while cursor < remainder.endIndex, remainder[cursor].isNumber {
            cursor = remainder.index(after: cursor)
        }
        guard cursor > remainder.startIndex, cursor < remainder.endIndex,
              remainder[cursor] == "." || remainder[cursor] == ")" else { return nil }
        let markerEnd = remainder.index(after: cursor)
        guard markerEnd < remainder.endIndex, remainder[markerEnd].isWhitespace else { return nil }
        let textStart = remainder[markerEnd...].firstIndex(where: { !$0.isWhitespace }) ?? remainder.endIndex
        return (true, String(remainder[..<markerEnd]), String(remainder[textStart...]), line.distance(from: line.startIndex, to: start))
    }

    private func reasoningOpening(in text: String, at index: String.Index? = nil) -> ReasoningOpening? {
        let definitions: [(String, [String])] = [
            ("<think>", ["</think>"]),
            ("<thinking>", ["</thinking>"]),
            ("<reasoning>", ["</reasoning>"]),
            ("<|thinking|>", ["<|end|>", "<|endofthinking|>"]),
        ]

        var best: ReasoningOpening?
        for (opening, closings) in definitions {
            let options: String.CompareOptions = index == nil ? [.caseInsensitive] : [.caseInsensitive, .anchored]
            guard let range = text.range(of: opening, options: options, range: (index ?? text.startIndex)..<text.endIndex) else { continue }
            if best == nil || range.lowerBound < best!.range.lowerBound {
                best = ReasoningOpening(range: range, closingTokens: closings)
            }
        }
        return best
    }

    private func closingRange(
        in text: String,
        after index: String.Index,
        tokens: [String]
    ) -> Range<String.Index>? {
        guard index <= text.endIndex else { return nil }
        var best: Range<String.Index>?
        for token in tokens {
            guard let range = text.range(of: token, options: [.caseInsensitive], range: index..<text.endIndex) else {
                continue
            }
            if best == nil || range.lowerBound < best!.lowerBound {
                best = range
            }
        }
        return best
    }

    private func append(_ blocks: [Block], to result: NSMutableAttributedString) {
        for (index, block) in blocks.enumerated() {
            if index > 0 {
                result.append(NSAttributedString(string: "\n", attributes: bodyAttributes()))
            }

            switch block {
            case let .heading(level, text):
                appendInline(text, to: result, attributes: headingAttributes(level: level))
            case let .list(_, marker, text, indentation):
                let attributes = listAttributes(indentation: indentation, marker: marker)
                result.append(NSAttributedString(string: marker + "\t", attributes: attributes))
                appendInline(text, to: result, attributes: attributes)
            case let .paragraph(text):
                appendInline(text, to: result, attributes: bodyAttributes())
            case .blank:
                break
            case let .code(codeBlock):
                appendCodeBlock(codeBlock, to: result)
            case let .reasoning(text):
                // Leading/trailing empty lines would add blank rows inside the surface.
                let content = text.trimmingCharacters(in: .newlines)
                guard !content.isEmpty else { break }
                let start = result.length
                appendInline(content, to: result, attributes: reasoningAttributes(from: bodyAttributes()), allowReasoning: false)
                // TextKit treats every hard line as its own paragraph, so only the
                // first and last lines carry the breathing room around the block.
                applyBlockSpacing(to: result, range: NSRange(location: start, length: result.length - start), before: 9, after: 11)
            }
        }
    }

    private func appendCodeBlock(_ codeBlock: CodeBlock, to result: NSMutableAttributedString) {
        let start = result.length
        defer {
            if result.length > start {
                result.addAttribute(.chatCodeSource, value: codeBlock.code, range: NSRange(location: start, length: result.length - start))
            }
        }
        let codeAttributes = codeAttributes()
        if let language = codeBlock.language {
            var labelAttributes = codeAttributes
            labelAttributes[.font] = NSFont.systemFont(ofSize: 10, weight: .semibold)
            labelAttributes[.foregroundColor] = NSColor.secondaryLabelColor
            if let paragraph = (codeAttributes[.paragraphStyle] as? NSParagraphStyle)?.mutableCopy() as? NSMutableParagraphStyle {
                paragraph.paragraphSpacingBefore = 4
                paragraph.paragraphSpacing = 6
                labelAttributes[.paragraphStyle] = paragraph
            }
            result.append(NSAttributedString(string: language, attributes: labelAttributes))
            result.append(NSAttributedString(string: "\n", attributes: labelAttributes))
        }
        if !codeBlock.code.isEmpty {
            let body = NSMutableAttributedString(string: codeBlock.code, attributes: codeAttributes)
            CodeSyntaxHighlighter.apply(to: body, language: codeBlock.language)
            result.append(body)
        }
        if result.length > start {
            applyBlockSpacing(to: result, range: NSRange(location: start, length: result.length - start), before: 10, after: 10)
        }
    }

    private func applyBlockSpacing(to result: NSMutableAttributedString, range: NSRange, before: CGFloat, after: CGFloat) {
        guard range.length > 0 else { return }
        let source = result.string as NSString
        let first = source.paragraphRange(for: NSRange(location: range.location, length: 0))
        let last = source.paragraphRange(for: NSRange(location: range.location + range.length - 1, length: 0))
        for (paragraph, leading) in [(first, true), (last, false)] {
            let style = (result.attribute(.paragraphStyle, at: paragraph.location, effectiveRange: nil) as? NSParagraphStyle)?.mutableCopy() as? NSMutableParagraphStyle ?? NSMutableParagraphStyle()
            if leading { style.paragraphSpacingBefore = before } else { style.paragraphSpacing = after }
            result.addAttribute(.paragraphStyle, value: style, range: NSIntersectionRange(paragraph, range))
        }
    }

    private func appendInline(
        _ text: String,
        to result: NSMutableAttributedString,
        attributes: [NSAttributedString.Key: Any],
        allowReasoning: Bool = true
    ) {
        guard !text.isEmpty else { return }

        var index = text.startIndex
        var literalStart = index

        func flushLiteral(until end: String.Index) {
            guard literalStart < end else { return }
            result.append(NSAttributedString(string: String(text[literalStart..<end]), attributes: attributes))
        }

        while index < text.endIndex {
            if allowReasoning, text[index] == "<",
               let opening = reasoningOpening(in: text, at: index) {
                flushLiteral(until: index)
                let contentStart = opening.range.upperBound
                if let closing = closingRange(in: text, after: contentStart, tokens: opening.closingTokens) {
                    let content = String(text[contentStart..<closing.lowerBound])
                    appendInline(
                        content,
                        to: result,
                        attributes: reasoningAttributes(from: attributes, block: false),
                        allowReasoning: false
                    )
                    index = closing.upperBound
                    literalStart = index
                    continue
                }

                let content = String(text[contentStart...])
                appendInline(
                    content,
                    to: result,
                    attributes: reasoningAttributes(from: attributes, block: false),
                    allowReasoning: false
                )
                return
            }

            let character = text[index]
            if character == "\\", text.index(after: index) < text.endIndex,
               let escaped = text[text.index(after: index)].unicodeScalars.first,
               "\\`*_".unicodeScalars.contains(escaped) {
                flushLiteral(until: index)
                let next = text.index(after: index)
                let end = text.index(after: next)
                result.append(NSAttributedString(string: String(text[next..<end]), attributes: attributes))
                index = end
                literalStart = index
                continue
            }

            if character == "`", let closing = text.range(of: "`", range: text.index(after: index)..<text.endIndex) {
                flushLiteral(until: index)
                let content = String(text[text.index(after: index)..<closing.lowerBound])
                var inlineCode = attributes
                let baseFont = attributes[.font] as? NSFont ?? NSFont.systemFont(ofSize: 13)
                inlineCode[.font] = NSFont.monospacedSystemFont(ofSize: max(10, baseFont.pointSize - 1), weight: .regular)
                inlineCode[.foregroundColor] = attributes[.chatReasoningSurface] == nil ? NSColor.textColor : NSColor.secondaryLabelColor
                // Reasoning already has one continuous surface, including inline code.
                if attributes[.chatReasoningSurface] == nil {
                    inlineCode[.backgroundColor] = NSColor.labelColor.withAlphaComponent(0.06)
                }
                result.append(NSAttributedString(string: content, attributes: inlineCode))
                index = closing.upperBound
                literalStart = index
                continue
            }

            if character == "[", let separator = text.range(of: "](", range: index..<text.endIndex),
               let closing = text.range(of: ")", range: separator.upperBound..<text.endIndex),
               let url = URL(string: String(text[separator.upperBound..<closing.lowerBound])),
               ["https", "http"].contains(url.scheme?.lowercased() ?? "") {
                flushLiteral(until: index)
                var link = attributes
                link[.link] = url
                link[.foregroundColor] = NSColor.linkColor
                appendInline(String(text[text.index(after: index)..<separator.lowerBound]), to: result, attributes: link)
                index = closing.upperBound
                literalStart = index
                continue
            }

            if text[index] == "*" || text[index] == "_" {
                let marker = String(text[index])
                let next = text.index(after: index)
                let isBold = next < text.endIndex && text[next] == text[index]
                if isBold {
                    let markerEnd = text.index(after: next)
                    flushLiteral(until: index)
                    if let closing = text.range(of: marker + marker, range: markerEnd..<text.endIndex) {
                        let content = String(text[markerEnd..<closing.lowerBound])
                        appendInline(content, to: result, attributes: traitsAttributes(attributes, bold: true))
                        index = closing.upperBound
                        literalStart = index
                        continue
                    }

                    // Streaming tolerance: an opening `**`/`__` styles the rest
                    // of the currently received answer and contributes no raw marker.
                    appendInline(
                        String(text[markerEnd...]),
                        to: result,
                        attributes: traitsAttributes(attributes, bold: true),
                        allowReasoning: allowReasoning
                    )
                    return
                }

                let previous = index > text.startIndex ? text[text.index(before: index)] : nil
                let following = next < text.endIndex ? text[next] : nil
                let isWordUnderscore = marker == "_" && isWordCharacter(previous) && isWordCharacter(following)
                if !isWordUnderscore {
                    flushLiteral(until: index)
                    if let closing = text.range(of: marker, range: next..<text.endIndex),
                       closing.lowerBound > next {
                        let content = String(text[next..<closing.lowerBound])
                        appendInline(content, to: result, attributes: traitsAttributes(attributes, italic: true))
                        index = closing.upperBound
                        literalStart = index
                        continue
                    }

                    // The same tolerance applies to a single italic marker.
                    appendInline(
                        String(text[next...]),
                        to: result,
                        attributes: traitsAttributes(attributes, italic: true),
                        allowReasoning: allowReasoning
                    )
                    return
                }
            }

            index = text.index(after: index)
        }

        flushLiteral(until: text.endIndex)
    }

    private func traitsAttributes(
        _ attributes: [NSAttributedString.Key: Any],
        bold: Bool = false,
        italic: Bool = false
    ) -> [NSAttributedString.Key: Any] {
        var result = attributes
        let base = attributes[.font] as? NSFont ?? NSFont.systemFont(ofSize: 13)
        result[.font] = font(base, bold: bold, italic: italic)
        return result
    }

    private func font(_ base: NSFont, bold: Bool = false, italic: Bool = false) -> NSFont {
        var traits = base.fontDescriptor.symbolicTraits
        if bold { traits.insert(.bold) }
        if italic { traits.insert(.italic) }
        let descriptor = base.fontDescriptor.withSymbolicTraits(traits)
        return NSFont(descriptor: descriptor, size: base.pointSize) ?? base
    }

    private func isWordCharacter(_ character: Character?) -> Bool {
        guard let character else { return false }
        return character.unicodeScalars.allSatisfy {
            CharacterSet.alphanumerics.contains($0) || $0 == "_"
        }
    }

    private func bodyAttributes() -> [NSAttributedString.Key: Any] {
        let paragraph = NSMutableParagraphStyle()
        paragraph.lineSpacing = 4
        paragraph.paragraphSpacing = 6
        paragraph.lineBreakMode = .byWordWrapping
        return [
            .font: NSFont.systemFont(ofSize: 13),
            .foregroundColor: NSColor.labelColor,
            .paragraphStyle: paragraph,
        ]
    }

    private func headingAttributes(level: Int) -> [NSAttributedString.Key: Any] {
        let paragraph = NSMutableParagraphStyle()
        paragraph.paragraphSpacingBefore = level == 1 ? 10 : 8
        paragraph.paragraphSpacing = 6
        paragraph.lineSpacing = 2
        paragraph.lineBreakMode = .byWordWrapping
        let size: CGFloat = switch level {
        case 1: 20
        case 2: 17
        default: 15
        }
        return [
            .font: NSFont.systemFont(ofSize: size, weight: .bold),
            .foregroundColor: NSColor.labelColor,
            .paragraphStyle: paragraph,
        ]
    }

    private func listAttributes(indentation: Int, marker: String) -> [NSAttributedString.Key: Any] {
        let paragraph = NSMutableParagraphStyle()
        paragraph.lineSpacing = 3
        paragraph.paragraphSpacing = 4
        paragraph.lineBreakMode = .byWordWrapping
        // Bound nesting so deeply indented output still has a readable text column
        // at 340pt. Multi-digit ordered markers need a wider hanging indent.
        paragraph.firstLineHeadIndent = CGFloat(min(indentation, 12)) * 4
        let markerWidth = (marker as NSString).size(withAttributes: [.font: NSFont.systemFont(ofSize: 13)]).width
        paragraph.headIndent = paragraph.firstLineHeadIndent + min(56, max(20, ceil(markerWidth) + 8))
        paragraph.tabStops = [NSTextTab(textAlignment: .left, location: paragraph.headIndent)]
        return [
            .font: NSFont.systemFont(ofSize: 13),
            .foregroundColor: NSColor.labelColor,
            .paragraphStyle: paragraph,
        ]
    }

    private func codeAttributes() -> [NSAttributedString.Key: Any] {
        let paragraph = NSMutableParagraphStyle()
        paragraph.lineSpacing = 3
        paragraph.paragraphSpacing = 0
        paragraph.firstLineHeadIndent = 10
        paragraph.headIndent = 10
        paragraph.tailIndent = -10
        // Native character wrapping retains long URLs and code tokens at either
        // panel width, without making the transcript horizontally scrollable.
        paragraph.lineBreakMode = .byCharWrapping
        return [
            .font: NSFont.monospacedSystemFont(ofSize: 12, weight: .regular),
            .foregroundColor: NSColor.textColor,
            .backgroundColor: codeBackgroundColor,
            .paragraphStyle: paragraph,
        ]
    }

    private func reasoningAttributes(from base: [NSAttributedString.Key: Any], block: Bool = true) -> [NSAttributedString.Key: Any] {
        var result = base
        result[.font] = NSFont.systemFont(ofSize: 12)
        result[.foregroundColor] = NSColor.secondaryLabelColor
        result.removeValue(forKey: .backgroundColor)
        // Both provider reasoning and inline <think> use the same TextKit surface.
        // A distinct identity keeps separate reasoning blocks from merging.
        result[.chatReasoningSurface] = UUID().uuidString
        guard block else { return result }
        result[.chatReasoningBlock] = true
        let paragraph = (base[.paragraphStyle] as? NSParagraphStyle)?.mutableCopy() as? NSMutableParagraphStyle ?? NSMutableParagraphStyle()
        paragraph.firstLineHeadIndent = 14
        paragraph.headIndent = 14
        paragraph.tailIndent = -12
        paragraph.lineSpacing = 3
        paragraph.paragraphSpacingBefore = 0
        paragraph.paragraphSpacing = 0
        result[.paragraphStyle] = paragraph
        return result
    }

    private var codeBackgroundColor: NSColor {
        // AppKit's semantic colors resolve again when the attributed string is
        // displayed after an appearance change, unlike a hard-coded RGB value.
        NSColor.controlBackgroundColor
    }
}

private extension String {
    var firstNonWhitespaceIndex: String.Index {
        firstIndex(where: { !$0.isWhitespace }) ?? endIndex
    }
}
