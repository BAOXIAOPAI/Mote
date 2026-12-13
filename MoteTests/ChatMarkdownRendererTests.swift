import AppKit
import Testing
@testable import Mote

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

    @Test func fencedTokensHaveDistinctDynamicColorsAndReadableContrast() throws {
        let rendered = renderer.render("""
        ```swift
        let title: String = "Mote" // label
        let count = 42
        ```
        ```json
        {"name": "value"}
        ```
        """)
        let colors = try ["let", "String", "\"Mote\"", "// label", "42", "\"name\""].map {
            try color(at: $0, in: rendered)
        }
        #expect(try color(at: "\"value\"", in: rendered) == colors[2])
        #expect(try color(at: "title", in: rendered) == NSColor.textColor)
        #expect(!colors.contains(NSColor.textColor))

        func luminance(_ color: NSColor) -> CGFloat {
            func linear(_ value: CGFloat) -> CGFloat {
                value <= 0.04045 ? value / 12.92 : pow((value + 0.055) / 1.055, 2.4)
            }
            return 0.2126 * linear(color.redComponent) + 0.7152 * linear(color.greenComponent) + 0.0722 * linear(color.blueComponent)
        }
        var light: [NSColor] = []
        for mode in [NSAppearance.Name.aqua, .darkAqua] {
            let appearance = try #require(NSAppearance(named: mode))
            var resolved: [NSColor] = []
            appearance.performAsCurrentDrawingAppearance {
                resolved = colors.compactMap { $0.usingColorSpace(.sRGB) }
            }
            #expect(Set(resolved).count == colors.count)
            // 用略偏灰的卡片底色，给半透明表面留出余量。
            let gray: CGFloat = mode == .aqua ? 0.96 : 0.20
            let background = luminance(NSColor(srgbRed: gray, green: gray, blue: gray, alpha: 1))
            for foreground in resolved {
                let ink = luminance(foreground)
                #expect(foreground.alphaComponent == 1)
                #expect((max(ink, background) + 0.05) / (min(ink, background) + 0.05) >= 4.5)
            }
            if mode == .aqua { light = resolved }
            else { #expect(Set(light).isDisjoint(with: resolved)) }
        }
    }

    @Test func stringsAndNestedCommentsProtectTheirContentsAndUTF16Offsets() throws {
        let code = #"""
        let message = "🧑🏽‍💻 你好 \" // 42" // actual
        /* outer "quoted"
           /* nested */ return 9
        */ let value = 0xFF
        """#
        let rendered = renderer.render("前文 🥳\n```swift\n\(code)\n```")
        let string = try color(at: "\"🧑🏽‍💻", in: rendered)
        let comment = try color(at: "// actual", in: rendered)
        #expect(string != comment)
        #expect(try color(at: "42", in: rendered) == string)
        #expect(try color(at: "quoted", in: rendered) == comment)
        #expect(try color(at: "return", in: rendered) == comment)
        #expect(try color(at: "let value", in: rendered) == color(at: "let message", in: rendered))
        #expect(try color(at: "FF", in: rendered) == color(at: "0x", in: rendered))
        #expect(attributes(at: "FF", in: rendered)[.chatCodeSource] as? String == code)
    }

    @Test func languageRulesAreScopedToEachFence() throws {
        let sample = renderer.render("```swift\nlet n: Int = 12 // note\n```\n```json\n{\"key\": \"val\"}\n```")
        let keyword = try color(at: "let", in: sample)
        let key = try color(at: "\"key\"", in: sample)
        let type = try color(at: "Int", in: sample)
        let number = try color(at: "12", in: sample)
        let string = try color(at: "\"val\"", in: sample)
        let comment = try color(at: "// note", in: sample)
        let cases: [(String, String, String, NSColor)] = [
            ("PY", "def run():  # note", "def", keyword),
            ("python", "n = 4 // 2 # note", "2", number),
            ("python", "n = 4 // 2 # note", "# note", comment),
            ("python", "s = \"\"\"hello\n# words\"\"\"", "# words", string),
            ("sh", "echo $# 12 # args", "12", number),
            ("sh", "echo $# 12 # args", "# args", comment),
            ("js", "const s = `// template`", "template", string),
            ("ts", "interface Point {}", "interface", keyword),
            ("json", #"{"items":["a", "b", {"inner":2}]}"#, "inner", key),
            ("bash", "echo $HOME", "$HOME", type),
            ("go", "func main() {}", "func", keyword),
            ("rs", "fn main() {}", "fn", keyword),
            ("c", "#include <stdio.h>", "#include", type),
            ("c++", "namespace demo {}", "namespace", keyword),
            ("java", "@Override public void run() {}", "@Override", type),
            ("sql", "SeLeCt 1 -- test", "SeLeCt", keyword),
            ("html", "<div data-id='a'>text</div>", "data-id", key),
            ("xml", "<!-- one\ntwo -->", "two", comment),
            ("css", "a { color: #a2b3c4; }", "#a2b3c4", number),
            ("yml", "my-key: true", "my-key", key),
            ("toml", "name = 'value'", "name", key),
        ]
        for (language, code, probe, expected) in cases {
            let rendered = renderer.render("~~~\(language)\n\(code)\n~~~")
            #expect(try color(at: probe, in: rendered) == expected, "\(language) → \(probe)")
        }
        for language in ["", "unknown"] {
            let plain = renderer.render("```\(language)\nlet x = 12\n```")
            #expect(try color(at: "let", in: plain) == NSColor.textColor)
        }
    }

    @Test func streamingPrefixesKeepStableColorsAndBlockMetadata() throws {
        for fence in ["```\n```", "```swift\n```", "```swift\n", "~~~json"] {
            #expect(renderer.extractCodeBlocks(from: fence) == [""])
            #expect(renderer.render(fence).string == (fence.contains("swift") ? "swift\n" : fence.contains("json") ? "json\n" : ""))
        }
        var transcript = ChatTranscriptRenderer()
        var state = ChatTranscriptRenderer.State(pendingQuestion: "Q")
        let view = ChatTranscriptTextView()
        let storage = try #require(view.textStorage)
        let code = "let x = \"🧪\\\"你好\"\n/* comment\n */ let n = 1.25e-2"
        let answer = "```swift\n\(code)\n```\n```json\n{\"items\":[\"a\",\"b\"],\"last\":true}\n```"
        let reference = renderer.render(answer)
        let keyword = try color(at: "let", in: reference)
        let key = try color(at: "items", in: reference)
        for character in answer {
            state.partialAnswer.append(character)
            let changed = transcript.render(state, into: storage)
            #expect(changed)
            if storage.string.contains("let x") { #expect(try color(at: "let x", in: storage) == keyword) }
            if storage.string.contains("items") { #expect(try color(at: "items", in: storage) == key) }
        }
        #expect(try color(at: "\"b\"", in: storage) != key)
        #expect(try color(at: "e-2", in: storage) == color(at: "1.25", in: storage))
        for token in ["swift", "let x", "🧪", "comment", "1.25"] {
            let index = (storage.string as NSString).range(of: token).location
            let sources = view.copyMenuItems(at: index).compactMap { $0.representedObject as? String }
            #expect(sources == [code, answer])
            let attributes = attributes(at: token, in: storage)
            #expect(attributes[.backgroundColor] == nil)
            #expect((attributes[.paragraphStyle] as? NSParagraphStyle)?.lineBreakMode == .byCharWrapping)
        }
    }

    private func color(at token: String, in rendered: NSAttributedString) throws -> NSColor {
        try #require(attributes(at: token, in: rendered)[.foregroundColor] as? NSColor, "\(token) 缺少前景色")
    }

    @Test func rendersTaggedReasoningWithSubduedDynamicSystemStyle() {
        let markdown = "Before\n<think>Inspect the input first.\nThen choose a response.</think>\nFinal answer"
        let rendered = renderer.render(markdown)
        let thought = attributes(at: "Inspect the input first.", in: rendered)

        #expect(rendered.string.contains("Before"))
        #expect(rendered.string.contains("Inspect the input first."))
        #expect(rendered.string.contains("Then choose a response."))
        #expect(rendered.string.contains("Final answer"))
        #expect(!rendered.string.contains("<think>"))
        #expect((thought[.foregroundColor] as? NSColor)?.isEqual(NSColor.secondaryLabelColor) == true)
        // 中文与英文混排共用一种正体次级字号，不出现斜体，也不残留逐行白底。
        #expect((thought[.font] as? NSFont)?.fontDescriptor.symbolicTraits.contains(.italic) == false)
        #expect((thought[.font] as? NSFont)?.pointSize == 12)
        #expect(thought[.backgroundColor] == nil)
        #expect(thought[.chatReasoningSurface] is String)
        #expect(thought[.chatReasoningBlock] != nil)
        let answer = attributes(at: "Final answer", in: rendered)
        #expect(answer[.chatReasoningSurface] == nil)
        #expect(answer[.chatReasoningBlock] == nil)
        #expect((answer[.font] as? NSFont)?.pointSize == 13)
    }

    @Test func reasoningSurfaceCoversInlineCodeWithoutItsOwnOpaqueFill() {
        let rendered = renderer.render("<think>先看 `swift build`，再决定 emoji 🙂</think>\n结论")
        let code = attributes(at: "swift build", in: rendered)

        #expect(code[.chatReasoningSurface] is String)
        #expect(code[.backgroundColor] == nil)
        #expect((code[.foregroundColor] as? NSColor)?.isEqual(NSColor.secondaryLabelColor) == true)
        // 正文里的行内代码仍然保留自己的轻量底色。
        #expect(attributes(at: "swift build", in: renderer.render("先运行 `swift build` 再看结果"))[.backgroundColor] != nil)

        // 与正文同处一段的行内标签只画贴合文字的小胶囊，不占用整行容器。
        let inline = attributes(at: "inline thought", in: renderer.render("Before <think>inline thought</think> after"))
        #expect(inline[.chatReasoningSurface] is String)
        #expect(inline[.chatReasoningBlock] == nil)
        #expect(inline[.backgroundColor] == nil)
        #expect(attributes(at: "Before", in: renderer.render("Before <think>inline thought</think> after"))[.chatReasoningSurface] == nil)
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
        #expect(!storage.string.contains("▸  " + String(localized: "Reasoning")))
        state.reasoningDisplayMode = .collapsed
        changed = transcript.render(state, into: storage)
        #expect(changed)
        #expect(!storage.string.contains("thought"))
        #expect(storage.string.components(separatedBy: "▸  " + String(localized: "Reasoning")).count == 3)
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

    @Test func transcriptReasoningUsesOneSurfacePerTurnWithoutPerLineFills() {
        let messages: [ChatMessage] = [
            .init(role: "user", content: "question"),
            .init(role: "assistant", content: "<think>tagged-thought with `code`</think>\nanswer\n```swift\nlet x = 1\n```",
                   reasoningContent: "separate-thought"),
            .init(role: "assistant", content: "plain answer", reasoningContent: "second-thought"),
        ]
        var transcript = ChatTranscriptRenderer()
        let storage = NSTextStorage()
        var state = ChatTranscriptRenderer.State(messages: messages, reasoningDisplayMode: .collapsed, expandedReasoning: [1])
        var changed = transcript.render(state, into: storage)
        #expect(changed)

        func attributes(at substring: String) -> [NSAttributedString.Key: Any] {
            let range = (storage.string as NSString).range(of: substring)
            return range.location == NSNotFound ? [:] : storage.attributes(at: range.location, effectiveRange: nil)
        }
        let label = "▾  " + String(localized: "Reasoning")
        // 折叠标题：无下划线、次级标签色、整行可点。
        #expect(attributes(at: label)[.underlineStyle] == nil)
        #expect(attributes(at: label)[.chatReasoningToggle] as? Int == 1)
        #expect(attributes(at: "answer")[.chatReasoningToggle] == nil)
        // 思考块与代码块：统一表面属性存在，逐行不透明背景全部清除。
        let first = attributes(at: "separate-thought")[.chatReasoningSurface] as? String
        #expect(first != nil)
        #expect(attributes(at: "tagged-thought")[.chatReasoningSurface] as? String == first)
        #expect(attributes(at: "code")[.chatReasoningSurface] as? String == first)
        #expect(attributes(at: "separate-thought")[.backgroundColor] == nil)
        #expect(attributes(at: "code")[.backgroundColor] == nil)
        #expect(attributes(at: "let x = 1")[.backgroundColor] == nil)
        #expect(attributes(at: "let x = 1")[.chatCodeSource] as? String == "let x = 1")
        #expect(attributes(at: "answer")[.chatReasoningSurface] == nil)
        #expect(attributes(at: "answer")[.chatMessageSource] != nil)
        // 不同轮次的思考块互不合并。
        state.expandedReasoning = [1, 2]
        changed = transcript.render(state, into: storage)
        #expect(changed)
        let second = attributes(at: "second-thought")[.chatReasoningSurface] as? String
        #expect(second != nil && second != first)
        #expect(attributes(at: "second-thought")[.backgroundColor] == nil)
    }

    @Test func reasoningToggleRowClicksToggleOnlyThatTurnAndSkipTheAnswer() throws {
        let scroll = NSScrollView(frame: NSRect(x: 0, y: 0, width: 340, height: 250))
        let text = ChatTranscriptTextView()
        text.isVerticallyResizable = true
        text.isHorizontallyResizable = false
        text.textContainerInset = NSSize(width: 10, height: 12)
        text.textContainer?.lineFragmentPadding = 0
        text.textContainer?.widthTracksTextView = true
        scroll.documentView = text
        var transcript = ChatTranscriptRenderer()
        let messages: [ChatMessage] = [
            .init(role: "user", content: "question"),
            .init(role: "assistant", content: "answer one", reasoningContent: "first-thought"),
            .init(role: "user", content: "next"),
            .init(role: "assistant", content: "answer two", reasoningContent: "second-thought"),
        ]
        let storage = try #require(text.textStorage)
        let state = ChatTranscriptRenderer.State(messages: messages, reasoningDisplayMode: .collapsed)
        let changed = transcript.render(state, into: storage)
        #expect(changed)
        text.layoutTranscript(scrollToBottom: false)
        let layout = try #require(text.layoutManager)
        let container = try #require(text.textContainer)
        let origin = text.textContainerOrigin
        var toggled: [Int] = []
        text.onReasoningToggle = { toggled.append($0) }

        func row(_ substring: String) -> NSRect {
            let range = (storage.string as NSString).range(of: substring)
            let glyphs = layout.glyphRange(forCharacterRange: range, actualCharacterRange: nil)
            return layout.lineFragmentRect(forGlyphAt: glyphs.location, effectiveRange: nil).offsetBy(dx: origin.x, dy: origin.y)
        }
        // 整行（含行尾空白与标题右侧空白）都能切换，答案行与下方空白不能。
        for point in [NSPoint(x: origin.x + 2, y: row("▸  " + String(localized: "Reasoning")).midY),
                      NSPoint(x: origin.x + container.containerSize.width - 2, y: row("▸  " + String(localized: "Reasoning")).midY)] {
            #expect(text.reasoningToggle(at: point) == 1)
        }
        #expect(text.reasoningToggle(at: NSPoint(x: origin.x + 20, y: row("answer one").midY)) == nil)
        #expect(text.reasoningToggle(at: NSPoint(x: origin.x + 20, y: row("next").midY)) == nil)
        #expect(text.reasoningToggle(at: NSPoint(x: origin.x + 20, y: origin.y + layout.usedRect(for: container).maxY + 40)) == nil)

        let event = try #require(NSEvent.mouseEvent(with: .leftMouseDown, location: text.convert(NSPoint(x: origin.x + 20, y: row("▸  " + String(localized: "Reasoning")).midY), to: nil),
                                                    modifierFlags: [], timestamp: 0, windowNumber: 0, context: nil, eventNumber: 0, clickCount: 1, pressure: 1))
        text.mouseDown(with: event)
        #expect(toggled == [1])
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
            #expect(storage.string.contains("▸  " + String(localized: "Reasoning")))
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

    @Test func expandedReasoningDrawsOneContinuousSurfaceInsteadOfPerLineBlocks() throws {
        for appearance in [NSAppearance.Name.aqua, .darkAqua] {
            let scroll = NSScrollView(frame: NSRect(x: 0, y: 0, width: 340, height: 400))
            let text = ChatTranscriptTextView()
            text.appearance = NSAppearance(named: appearance)
            text.isVerticallyResizable = true
            text.isHorizontallyResizable = false
            text.drawsBackground = false
            text.textContainerInset = NSSize(width: 10, height: 12)
            text.textContainer?.lineFragmentPadding = 0
            text.textContainer?.widthTracksTextView = true
            scroll.documentView = text
            var transcript = ChatTranscriptRenderer()
            let storage = try #require(text.textStorage)
            let state = ChatTranscriptRenderer.State(
                messages: [.init(role: "assistant", content: "answer", reasoningContent: "one short\ntwo short\nthree short")],
                reasoningDisplayMode: .collapsed, expandedReasoning: [0])
            let changed = transcript.render(state, into: storage)
            #expect(changed)
            text.layoutTranscript(scrollToBottom: false)
            let layout = try #require(text.layoutManager)
            let container = try #require(text.textContainer)
            let origin = text.textContainerOrigin
            let bitmap = try #require(text.bitmapImageRepForCachingDisplay(in: text.bounds))
            text.cacheDisplay(in: text.bounds, to: bitmap)
            let scale = CGFloat(bitmap.pixelsWide) / text.bounds.width
            func alpha(_ point: NSPoint) -> CGFloat {
                // The text view is flipped, and so are bitmap rows.
                bitmap.colorAt(x: Int(point.x * scale), y: Int(point.y * scale))?.alphaComponent ?? 0
            }
            func glyphBounds(_ substring: String) -> NSRect {
                let range = (storage.string as NSString).range(of: substring)
                return layout.boundingRect(forGlyphRange: layout.glyphRange(forCharacterRange: range, actualCharacterRange: nil), in: container)
                    .offsetBy(dx: origin.x, dy: origin.y)
            }
            // 每一行文字的左右两侧空白都在同一层表面里：逐行贴底的旧画法在右侧是透明的。
            var lastLine = NSRect.zero
            for line in ["one short", "two short", "three short"] {
                let bounds = glyphBounds(line)
                let left = alpha(NSPoint(x: origin.x + 10, y: bounds.midY))
                let right = alpha(NSPoint(x: origin.x + container.containerSize.width - 12, y: bounds.midY))
                #expect(left > 0)
                #expect(abs(left - right) < 0.02)
                lastLine = bounds
            }
            // 思考块与答案之间留有呼吸间距，而不是紧贴在一起。
            let surfaceBottom = lastLine.maxY + 5
            let answerRow = glyphBounds("answer")
            let emptyColumn = origin.x + container.containerSize.width - 12
            #expect(answerRow.minY - surfaceBottom >= 4)
            #expect(alpha(NSPoint(x: emptyColumn, y: (surfaceBottom + answerRow.minY) / 2)) == 0)
            // 答案行本身没有容器底色。
            #expect(alpha(NSPoint(x: emptyColumn, y: answerRow.midY)) == 0)
        }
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
