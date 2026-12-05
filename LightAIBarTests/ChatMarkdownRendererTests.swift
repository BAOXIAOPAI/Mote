import AppKit
import Testing
@testable import LightAIBar

@Suite(.serialized)
@MainActor
struct ChatMarkdownRendererTests {
    private let renderer = ChatMarkdownRenderer()

    @Test func rendersHeadingsWithSemanticSizesAndBoldFonts() {
        let rendered = renderer.render("# Title\n## Section\n### Detail")

        #expect(rendered.string.contains("Title"))
        #expect(rendered.string.contains("Section"))
        #expect(rendered.string.contains("Detail"))
        #expect(font(at: "Title", in: rendered)?.pointSize == 20)
        #expect(font(at: "Section", in: rendered)?.pointSize == 17)
        #expect(font(at: "Detail", in: rendered)?.pointSize == 15)
        #expect(font(at: "Title", in: rendered)?.fontDescriptor.symbolicTraits.contains(.bold) == true)
    }

    @Test func rendersBoldAndItalicTextWithoutDelimiterCharacters() {
        let rendered = renderer.render("A **bold** and *italic* and __also bold__.")

        #expect(rendered.string == "A bold and italic and also bold.")
        #expect(font(at: "bold", in: rendered)?.fontDescriptor.symbolicTraits.contains(.bold) == true)
        #expect(font(at: "italic", in: rendered)?.fontDescriptor.symbolicTraits.contains(.italic) == true)
        #expect(font(at: "also bold", in: rendered)?.fontDescriptor.symbolicTraits.contains(.bold) == true)
    }

    @Test func toleratesUnclosedStreamingEmphasis() {
        let rendered = renderer.render("The answer is **still arriving")

        #expect(rendered.string == "The answer is still arriving")
        #expect(font(at: "still arriving", in: rendered)?.fontDescriptor.symbolicTraits.contains(.bold) == true)

        let italic = renderer.render("*partial reasoning")
        #expect(italic.string == "partial reasoning")
        #expect(font(at: "partial reasoning", in: italic)?.fontDescriptor.symbolicTraits.contains(.italic) == true)
    }

    @Test func rendersUnorderedAndOrderedLists() {
        let rendered = renderer.render("- first\n* second\n+ third\n1. one\n2) two")

        #expect(rendered.string.contains("•\tfirst"))
        #expect(rendered.string.contains("•\tsecond"))
        #expect(rendered.string.contains("•\tthird"))
        #expect(rendered.string.contains("1.\tone"))
        #expect(rendered.string.contains("2)\ttwo"))
        #expect(font(at: "first", in: rendered) != nil)
    }

    @Test func rendersInlineCodeWithMonospacedFontAndBackground() {
        let rendered = renderer.render("Run `swift build` now.")
        let attributes = attributes(at: "swift build", in: rendered)
        let inlineFont = attributes[.font] as? NSFont
        let expectedFamily = NSFont.monospacedSystemFont(ofSize: 12, weight: .regular).familyName

        #expect(rendered.string == "Run swift build now.")
        #expect(inlineFont?.familyName == expectedFamily)
        #expect(attributes[.backgroundColor] as? NSColor != nil)
    }

    @Test func rendersAndExtractsMultipleFencedCodeBlocks() {
        let markdown = """
        Intro
        ```swift
        let answer = 42
        ```
        Between
        ```python
        print(answer)
        ```
        """

        let rendered = renderer.render(markdown)
        let blocks = renderer.codeBlocks(in: markdown)

        #expect(blocks == [
            .init(language: "swift", code: "let answer = 42"),
            .init(language: "python", code: "print(answer)"),
        ])
        #expect(renderer.extractCodeBlocks(from: markdown) == ["let answer = 42", "print(answer)"])
        #expect(renderer.extractCodeBlockContents(from: markdown) == renderer.extractCodeBlocks(from: markdown))
        #expect(rendered.string.contains("swift"))
        #expect(rendered.string.contains("let answer = 42"))
        #expect(rendered.string.contains("print(answer)"))

        let codeAttributes = attributes(at: "let answer = 42", in: rendered)
        #expect((codeAttributes[.font] as? NSFont)?.familyName == NSFont.monospacedSystemFont(ofSize: 12, weight: .regular).familyName)
        #expect(codeAttributes[.backgroundColor] as? NSColor != nil)
        #expect((attributes(at: "swift", in: rendered)[.foregroundColor] as? NSColor)?.isEqual(NSColor.secondaryLabelColor) == true)
    }

    @Test func extractsAndRendersAnUnclosedStreamingCodeFence() {
        let markdown = "```swift\nlet value = 1\nreturn value"
        let rendered = renderer.render(markdown)

        #expect(renderer.extractCodeBlocks(from: markdown) == ["let value = 1\nreturn value"])
        #expect(rendered.string == "swift\nlet value = 1\nreturn value")
        #expect(!rendered.string.contains("```"))
        #expect((attributes(at: "let value = 1", in: rendered)[.font] as? NSFont)?.familyName
            == NSFont.monospacedSystemFont(ofSize: 12, weight: .regular).familyName)
    }

    @Test func rendersTaggedReasoningWithSubduedDynamicSystemStyle() {
        let markdown = "Before\n<think>Inspect the input first.\nThen choose a response.</think>\nFinal answer"
        let rendered = renderer.render(markdown)
        let attributes = attributes(at: "Inspect the input first.", in: rendered)

        #expect(rendered.string.contains("Before"))
        #expect(rendered.string.contains("Inspect the input first."))
        #expect(rendered.string.contains("Then choose a response."))
        #expect(rendered.string.contains("Final answer"))
        #expect(!rendered.string.contains("<think>"))
        #expect((attributes[.foregroundColor] as? NSColor)?.isEqual(NSColor.secondaryLabelColor) == true)
        #expect((attributes[.font] as? NSFont)?.fontDescriptor.symbolicTraits.contains(.italic) == true)
    }

    @Test func rendersUnclosedReasoningWhileItIsStillStreaming() {
        let rendered = renderer.render("Answer\n<reasoning>Checking the latest partial result")
        let attributes = attributes(at: "Checking the latest partial result", in: rendered)

        #expect(rendered.string.contains("Answer"))
        #expect(rendered.string.contains("Checking the latest partial result"))
        #expect(!rendered.string.contains("<reasoning>"))
        #expect((attributes[.foregroundColor] as? NSColor)?.isEqual(NSColor.secondaryLabelColor) == true)
    }

    @Test func rendersSeparatelySuppliedReasoningBeforeTheAnswer() {
        let rendered = renderer.render(reasoning: "I compared the candidates.", answer: "The result is ready.")

        #expect(rendered.string.contains("I compared the candidates."))
        #expect(rendered.string.contains("The result is ready."))
        #expect(rendered.string.hasPrefix("I compared the candidates."))
        #expect((attributes(at: "I compared", in: rendered)[.foregroundColor] as? NSColor)?.isEqual(NSColor.secondaryLabelColor) == true)
        #expect((attributes(at: "The result", in: rendered)[.foregroundColor] as? NSColor)?.isEqual(NSColor.labelColor) == true)
    }

    @Test func transcriptReasoningModesKeepFinalAnswerAndToggleEachTurnIndependently() {
        let messages: [ChatMessage] = [
            .init(role: "user", content: "question"),
            .init(role: "assistant", content: "<think>tagged-thought</think>\n**final answer**", reasoningContent: "separate-thought"),
            .init(role: "user", content: "next"),
            .init(role: "assistant", content: "second answer", reasoningContent: "second-thought"),
        ]
        var transcript = ChatTranscriptRenderer()
        let storage = NSTextStorage()
        var state = ChatTranscriptRenderer.State(messages: messages, reasoningDisplayMode: .hidden)
        var changed = transcript.render(state, into: storage)
        #expect(changed)
        #expect(storage.string.contains("final answer"))
        #expect(!storage.string.contains("thought"))
        #expect(!storage.string.contains(String(localized: "Reasoning · click to expand/collapse")))
        state.reasoningDisplayMode = .collapsed
        changed = transcript.render(state, into: storage)
        #expect(changed)
        #expect(!storage.string.contains("thought"))
        #expect(storage.string.components(separatedBy: String(localized: "Reasoning · click to expand/collapse")).count == 3)
        state.expandedReasoning = [1]
        changed = transcript.render(state, into: storage)
        #expect(changed)
        #expect(storage.string.contains("separate-thought"))
        #expect(storage.string.contains("tagged-thought"))
        #expect(!storage.string.contains("second-thought"))
        state.expandedReasoning = []
        changed = transcript.render(state, into: storage)
        #expect(changed)
        #expect(!storage.string.contains("thought"))
        state.reasoningDisplayMode = .shown
        changed = transcript.render(state, into: storage)
        #expect(changed)
        #expect(storage.string.contains("second-thought"))
        #expect(storage.string.contains("final answer"))
    }

    @Test func hiddenStreamingReasoningIsCompactForBothProviderFieldsAndInlineTags() {
        for inline in [false, true] {
            var transcript = ChatTranscriptRenderer()
            let storage = NSTextStorage()
            var changed = false
            let thought = String(repeating: "private ", count: 1000)
            var state = ChatTranscriptRenderer.State(pendingQuestion: "q", partialAnswer: inline ? "<think>" + thought : "",
                partialReasoning: inline ? "" : thought, reasoningDisplayMode: .hidden)
            changed = transcript.render(state, into: storage)
        #expect(changed)
            #expect(storage.string.hasSuffix(String(localized: "Thinking…")))
            #expect(!storage.string.contains("private"))
            state.partialAnswer = inline ? "<think>" + thought + "</think>body" : "body"
            changed = transcript.render(state, into: storage)
            #expect(changed)
            #expect(storage.string.hasSuffix("body"))
            #expect(!storage.string.contains(String(localized: "Thinking…")))
            state.reasoningDisplayMode = .collapsed
            changed = transcript.render(state, into: storage)
            #expect(changed)
            #expect(storage.string.contains(String(localized: "Reasoning · click to expand/collapse")))
            #expect(!storage.string.contains("private"))
            state.expandedReasoning = [1]
            changed = transcript.render(state, into: storage)
            #expect(changed)
            #expect(storage.string.contains("private"))
        }
    }

    @Test func hidesTaggedReasoningWithoutRemovingLiteralTagsInCode() {
        let source = "<think>private</think>\nbody\n```xml\n<think>literal</think>\n```\n`<think>inline</think>`"
        for mode in [AIReasoningDisplayMode.hidden, .collapsed] {
            let result = renderer.render(markdown: source, reasoning: "separate", reasoningDisplayMode: mode)
            #expect(!result.string.contains("private"))
            #expect(!result.string.contains("separate"))
            #expect(result.string.contains("body"))
            #expect(result.string.contains("<think>literal</think>"))
            #expect(result.string.contains("<think>inline</think>"))
        }
    }

    @Test func inlineCodeDelimitersAreLengthAndEscapeAwareWhenSplittingReasoning() {
        let source = "``a`<think>literal</think>`` and `<think>kept</think>`\n"
            + "\\`<think>private</think>\nbody"
        let split = renderer.splitReasoning(source)
        #expect(split.answer == "``a`<think>literal</think>`` and `<think>kept</think>`\n\\`\nbody")
        #expect(split.reasoning == "private")
    }

    @Test func transcriptHeightIncludesLastGlyphAndBottomPaddingAtBothPanelWidths() throws {
        for width: CGFloat in [300, 520] {
            let scroll = NSScrollView(frame: NSRect(x: 0, y: 0, width: width, height: 250))
            let text = ChatTranscriptTextView()
            text.isVerticallyResizable = true
            text.isHorizontallyResizable = false
            text.textContainerInset = NSSize(width: 10, height: 12)
            text.textContainer?.widthTracksTextView = true
            scroll.documentView = text
            var transcript = ChatTranscriptRenderer()
            var changed = false
            let source = String(repeating: "正文 😀 abc\n", count: 80) + "```swift\nlet final = \"🧪最后一行\"\n```"
            let storage = try #require(text.textStorage)
            changed = transcript.render(.init(messages: [.init(role: "assistant", content: source)]), into: storage)
            #expect(changed)
            text.layoutTranscript(scrollToBottom: true)
            let layout = try #require(text.layoutManager)
            let container = try #require(text.textContainer)
            let last = layout.glyphRange(forCharacterRange: NSRange(location: storage.length - 1, length: 1), actualCharacterRange: nil)
            let bounds = layout.boundingRect(forGlyphRange: last, in: container).offsetBy(dx: text.textContainerOrigin.x, dy: text.textContainerOrigin.y)
            #expect(scroll.contentView.bounds.contains(bounds))
            #expect(text.frame.height - bounds.maxY >= 12)
            #expect(abs(scroll.contentView.bounds.maxY - text.frame.height) < 1)
            // 收起、清空后的短文本不能遗留旧高度和滚动位置。
            changed = transcript.render(.init(messages: [.init(role: "assistant", content: "short")]), into: storage)
            #expect(changed)
            text.layoutTranscript(scrollToBottom: true)
            #expect(text.frame.height == scroll.contentSize.height)
        }
    }

    private func attributes(at substring: String, in rendered: NSAttributedString) -> [NSAttributedString.Key: Any] {
        let range = (rendered.string as NSString).range(of: substring)
        guard range.location != NSNotFound else { return [:] }
        return rendered.attributes(at: range.location, effectiveRange: nil)
    }

    private func font(at substring: String, in rendered: NSAttributedString) -> NSFont? {
        attributes(at: substring, in: rendered)[.font] as? NSFont
    }
}
