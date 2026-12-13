import AppKit
import CoreGraphics
import Foundation
import os
import SwiftData
import Testing
@testable import Mote

// Keep SharedEnvironment mutations in the existing serialized history/UI suite.
@MainActor
extension ChatConversationTests {
    @Test func emptyChatHasOnlyTheComposerAndReclaimsTranscriptAndStatusSpace() async throws {
        let (stream, response) = AsyncThrowingStream<ChatStreamEvent, Error>.makeStream()
        defer { response.finish() }
        let fixture = try ChatUIFixture(stream: { _, _ in stream })
        defer { fixture.close() }
        let chat = fixture.controller()
        let main = MainContentViewController(chatController: chat)
        let panel = StatusBarPopoverPanel(contentViewController: main)
        defer { panel.close() }
        main.onPreferredSizeChange = { [weak panel] in panel?.setPreferredContentSize($0) }
        let views = uiDescendants(chat.view)
        let transcript = try #require(views.compactMap { $0 as? ChatTranscriptTextView }.first)
        let input = try #require(views.compactMap { $0 as? ChatInputTextView }.first)
        let copy = try #require(views.compactMap { $0 as? NSButton }.first { $0.toolTip == String(localized: "Copy Answer") })
        #expect(transcript.string.isEmpty)
        #expect(transcript.isHiddenOrHasHiddenAncestor)
        #expect(copy.isHiddenOrHasHiddenAncestor)
        #expect(input.placeholder == String(localized: "Ask anything"))
        #expect(input.accessibilityLabel() == String(localized: "Question"))
        let emptyHeight = chat.view.fittingSize.height
        #expect(emptyHeight < 250)
        main.view.layoutSubtreeIfNeeded()
        panel.setPreferredContentSize(main.preferredContentSize)
        let emptyPanelHeight = panel.frame.height
        try saveUISnapshot(panel.contentView!, name: "chat-empty")

        fixture.session.error = "Visible test error"
        try await waitForChatUI { views.compactMap { $0 as? NSTextField }.contains { $0.stringValue == "Visible test error" && !$0.isHiddenOrHasHiddenAncestor } }
        #expect(chat.view.fittingSize.height > emptyHeight)
        fixture.session.error = nil
        fixture.session.draft = "你好"
        #expect(chat.handleSubmitShortcut())
        try await waitForChatUI { !transcript.isHiddenOrHasHiddenAncestor && transcript.string.contains("你好") }
        #expect(chat.view.fittingSize.height > emptyHeight + 200)
        response.yield(.delta("你好，我是 Mote。"))
        response.yield(.finished(reason: "stop"))
        response.finish()
        try await waitForChatUI { !copy.isHiddenOrHasHiddenAncestor && copy.isEnabled }
        try await waitForChatUI { panel.frame.height > emptyPanelHeight + 200 }
        #expect(!views.compactMap { $0 as? NSTextField }.contains { !$0.isHiddenOrHasHiddenAncestor && !$0.stringValue.isEmpty })
        let newChat = try #require(views.compactMap { $0 as? NSButton }.first { $0.title == String(localized: "New Chat") })
        newChat.performClick(nil)
        try await waitForChatUI { transcript.isHiddenOrHasHiddenAncestor && transcript.string.isEmpty }
        #expect(abs(chat.view.fittingSize.height - emptyHeight) < 1)
        try await waitForChatUI { abs(panel.frame.height - emptyPanelHeight) < 1 }
    }

    @Test func savingValidConfigurationClearsOldErrorAndAllowsResendingDraft() async throws {
        let fixture = try ChatUIFixture()
        defer { fixture.close() }
        var config = AIConfiguration(baseURL: "https://example.invalid/v1", model: "fixture", apiKey: "")
        try fixture.settings.save(configuration: config, apiKeyUpdate: nil)
        let chat = fixture.controller()
        let input = try #require(uiDescendants(chat.view).compactMap { $0 as? ChatInputTextView }.first)
        input.string = "keep this question"
        chat.textDidChange(Notification(name: NSText.didChangeNotification, object: input))
        #expect(chat.handleSubmitShortcut())
        #expect(fixture.session.error == AIServiceError.missingConfiguration.localizedDescription)
        #expect(!fixture.session.isSending)
        #expect(fixture.session.draft == "keep this question")
        config.authentication = .none
        try fixture.settings.save(configuration: config, apiKeyUpdate: nil)
        #expect(fixture.session.error == nil)
        #expect(fixture.session.draft == "keep this question")
        let send = try #require(uiDescendants(chat.view).compactMap { $0 as? NSButton }.first { $0.toolTip == String(localized: "Send") })
        try await waitForChatUI { send.isEnabled && input.isEditable }
        send.performClick(nil)
        try await waitForChatUI { !fixture.session.isSending && fixture.session.messages.count == 2 }
        #expect(fixture.session.messages.first?.content == "keep this question")
        try await waitForChatUI { input.isEditable && !send.isEnabled }
    }

    @Test func attachmentPasteKeepsPlainTextAndPersistsThumbnailReferences() async throws {
        let fixture = try ChatUIFixture()
        defer { fixture.close() }
        let chat = fixture.controller()
        let input = try #require(uiDescendants(chat.view).compactMap { $0 as? ChatInputTextView }.first)
        let board = NSPasteboard.withUniqueName()
        defer { board.releaseGlobally() }
        board.setString("ordinary **literal** text", forType: .string)
        #expect(!chat.receiveAttachments(from: board))
        #expect(input.readSelection(from: board, type: .string))
        #expect(input.string == "ordinary **literal** text")
        chat.textDidChange(Notification(name: NSText.didChangeNotification, object: input))
        board.clearContents()
        board.setData(try uiPNG(), forType: .png)
        #expect(input.readSelection(from: board, type: .png))
        try await waitForChatUI { fixture.session.attachments.count == 1 }
        let stored = try #require(fixture.session.attachments.first)
        #expect(stored.type == .image)
        #expect(stored.byteCount ?? 0 > 0)
        #expect(FileManager.default.fileExists(atPath: stored.fileURL.path))
        #expect(FileManager.default.fileExists(atPath: try #require(stored.thumbnailURL).path))
        #expect(input.string == "ordinary **literal** text")
        #expect(!uiDescendants(chat.view).compactMap { $0 as? ChatAttachmentStrip }.first!.isHidden)
        #expect(chat.handleSubmitShortcut())
        try await waitForChatUI { !fixture.session.isSending && fixture.session.messages.count == 2 }
        #expect(fixture.session.messages.first?.attachments == [stored])
        #expect(fixture.session.attachments.isEmpty)
        let record = try #require(try fixture.store.conversations().first)
        #expect(record.messages.first?.attachments == [stored])
        #expect(!String(decoding: record.messagesData, as: UTF8.self).contains("base64"))
        let transcript = try #require(uiDescendants(chat.view).compactMap { $0 as? ChatTranscriptTextView }.first)
        try await waitForChatUI { transcript.string.contains(stored.fileName) }
        var thumbnails = 0
        transcript.textStorage?.enumerateAttribute(.attachment, in: NSRange(location: 0, length: transcript.textStorage!.length)) { value, _, _ in
            if value is NSTextAttachment { thumbnails += 1 }
        }
        #expect(thumbnails == 1)
        let ids = try fixture.store.delete([record.id])
        chat.forgetConversations(ids)
        #expect(!FileManager.default.fileExists(atPath: stored.fileURL.path))
    }

    @Test func fileImportRemoveAndAbandonedDraftCleanupDoNotDeleteSourceFiles() async throws {
        let fixture = try ChatUIFixture()
        defer { fixture.close() }
        let chat = fixture.controller()
        _ = chat.view
        let file = fixture.directory.appendingPathComponent("notes.swift")
        try Data("let answer = 42\n".utf8).write(to: file)
        let board = NSPasteboard.withUniqueName()
        defer { board.releaseGlobally() }
        board.writeObjects([file as NSURL])
        #expect(chat.receiveAttachments(from: board))
        try await waitForChatUI { fixture.session.attachments.count == 1 }
        let first = try #require(fixture.session.attachments.first)
        let remove = try #require(uiDescendants(chat.view).compactMap { $0 as? NSButton }.first {
            $0.toolTip == String(format: String(localized: "Remove attachment: %@"), "notes.swift")
        })
        remove.performClick(nil)
        try await waitForChatUI { !FileManager.default.fileExists(atPath: first.fileURL.path) }
        #expect(fixture.session.attachments.isEmpty)
        #expect(FileManager.default.fileExists(atPath: file.path))
        chat.importFiles([file])
        try await waitForChatUI { fixture.session.attachments.count == 1 }
        let abandoned = try #require(fixture.session.attachments.first)
        let newChat = try #require(uiDescendants(chat.view).compactMap { $0 as? NSButton }.first { $0.title == String(localized: "New Chat") })
        newChat.performClick(nil)
        try await waitForChatUI { !FileManager.default.fileExists(atPath: abandoned.fileURL.path) }
        #expect(fixture.session.attachments.isEmpty)
        #expect(FileManager.default.fileExists(atPath: file.path))
        #expect(try fixture.store.conversations().isEmpty)
        // A just-started import must not reappear after New Chat.
        chat.importFiles([file])
        newChat.performClick(nil)
        try await Task.sleep(for: .milliseconds(80))
        #expect(fixture.session.attachments.isEmpty)
        let folders = (try? FileManager.default.contentsOfDirectory(at: fixture.processor.storageDirectory, includingPropertiesForKeys: nil)) ?? []
        #expect(folders.isEmpty)
    }

    @Test func imageLimitAndAttachmentOnlySendingAreEnforcedByVisibleControls() async throws {
        let fixture = try ChatUIFixture()
        defer { fixture.close() }
        let chat = fixture.controller()
        _ = chat.view
        let image = fixture.directory.appendingPathComponent("test.png")
        try uiPNG().write(to: image)
        chat.importFiles(Array(repeating: image, count: 7))
        try await waitForChatUI { fixture.session.error != nil }
        #expect(fixture.session.attachments.isEmpty)
        #expect(fixture.session.error == String(localized: "You can attach up to six images per message."))
        // Concurrent paste batches reserve their slots before saving.
        chat.importFiles(Array(repeating: image, count: 4))
        chat.importFiles(Array(repeating: image, count: 4))
        try await waitForChatUI { fixture.session.attachments.count == 4 }
        try await Task.sleep(for: .milliseconds(60))
        #expect(fixture.session.attachments.count == 4)
        let send = try #require(uiDescendants(chat.view).compactMap { $0 as? NSButton }.first { $0.title == String(localized: "Send") })
        try await waitForChatUI { send.isEnabled }
        send.performClick(nil)
        try await waitForChatUI { !fixture.session.isSending && fixture.session.messages.count == 2 }
        #expect(fixture.session.messages.first?.content == "")
        #expect(fixture.session.messages.first?.attachments.count == 4)
    }

    @Test func nativeTranscriptCopiesTheSelectedMessageOrCodeAndShowsReasoning() throws {
        let first = "first **answer**\n```swift\nlet same = 1\n```"
        let second = "second answer\n```swift\nlet same = 2\n```"
        var renderer = ChatTranscriptRenderer()
        let view = ChatTranscriptTextView()
        view.isRichText = true
        let storage = try #require(view.textStorage)
        let changed = renderer.render(.init(messages: [
            .init(role: "user", content: "literal **question**"),
            .init(role: "assistant", content: first, reasoningContent: "quiet thought"),
            .init(role: "user", content: "next"),
            .init(role: "assistant", content: second),
        ], reasoningDisplayMode: .shown), into: storage)
        #expect(changed)
        let firstIndex = (storage.string as NSString).range(of: "let same = 1").location
        let secondIndex = (storage.string as NSString).range(of: "let same = 2").location
        let firstActions = view.copyMenuItems(at: firstIndex)
        let secondActions = view.copyMenuItems(at: secondIndex)
        #expect(firstActions.map(\.title) == [String(localized: "Copy Code Block"), String(localized: "Copy Answer")])
        #expect(firstActions.first?.representedObject as? String == "let same = 1")
        #expect(firstActions.last?.representedObject as? String == first)
        #expect(secondActions.first?.representedObject as? String == "let same = 2")
        #expect(secondActions.last?.representedObject as? String == second)
        let questionIndex = (storage.string as NSString).range(of: "literal **question**").location
        #expect(view.copyMenuItems(at: questionIndex).isEmpty)
        let reasoningIndex = (storage.string as NSString).range(of: "quiet thought").location
        #expect((storage.attribute(.foregroundColor, at: reasoningIndex, effectiveRange: nil) as? NSColor)?.isEqual(NSColor.secondaryLabelColor) == true)
        #expect(view.copyMenuItems(at: -1).isEmpty)
        #expect(view.copyMenuItems(at: storage.length).isEmpty)
    }

    @Test func unsupportedAttachmentPasteFileURLsAndPickerActionsAreBlocked() async throws {
        let fixture = try ChatUIFixture()
        defer { fixture.close() }
        var config = try fixture.settings.configuration()
        config.supportsImages = false
        config.supportsFiles = false
        try fixture.settings.save(configuration: config, apiKeyUpdate: nil)
        let chat = fixture.controller()
        let input = try #require(uiDescendants(chat.view).compactMap { $0 as? ChatInputTextView }.first)
        let board = NSPasteboard.withUniqueName()
        defer { board.releaseGlobally() }
        board.setData(try uiPNG(), forType: .png)
        #expect(input.readSelection(from: board, type: .png)) // 吞掉，不回落到原生富文本粘贴。
        #expect(fixture.session.error == AIServiceError.imagesUnsupported.localizedDescription)
        let image = fixture.directory.appendingPathComponent("test.png")
        try uiPNG().write(to: image)
        board.clearContents()
        board.writeObjects([image as NSURL])
        #expect(chat.receiveAttachments(from: board))
        #expect(fixture.session.error == AIServiceError.imagesUnsupported.localizedDescription)
        let file = fixture.directory.appendingPathComponent("notes.txt")
        try Data("file".utf8).write(to: file)
        board.clearContents()
        board.writeObjects([file as NSURL])
        #expect(input.readSelection(from: board, type: .fileURL))
        #expect(fixture.session.error == AIServiceError.filesUnsupported.localizedDescription)
        chat.importFiles([image, file])
        _ = chat.perform(NSSelectorFromString("chooseImages"))
        #expect(fixture.session.error == AIServiceError.imagesUnsupported.localizedDescription)
        _ = chat.perform(NSSelectorFromString("chooseFiles"))
        #expect(fixture.session.error == AIServiceError.filesUnsupported.localizedDescription)
        try await Task.sleep(for: .milliseconds(50))
        #expect(fixture.session.attachments.isEmpty)
        #expect(input.string.isEmpty)
        // 图片与文件能力独立：关闭图片仍然允许普通文件。
        config.supportsFiles = true
        try fixture.settings.save(configuration: config, apiKeyUpdate: nil)
        chat.importFiles([file])
        try await waitForChatUI { fixture.session.attachments.count == 1 }
        #expect(fixture.session.attachments.first?.type == .text)
        config.supportsFiles = false
        try fixture.settings.save(configuration: config, apiKeyUpdate: nil)
        #expect(chat.handleSubmitShortcut())
        #expect(!fixture.session.isSending)
        #expect(fixture.session.error == AIServiceError.filesUnsupported.localizedDescription)
        #expect(fixture.session.attachments.count == 1)
    }

    @Test func streamingHiddenReasoningShowsOnlyStatusThenScrollsToTheCompleteAnswer() async throws {
        let (stream, continuation) = AsyncThrowingStream<ChatStreamEvent, Error>.makeStream()
        defer { continuation.finish() }
        let fixture = try ChatUIFixture(stream: { _, _ in stream })
        defer { fixture.close() }
        var config = try fixture.settings.configuration()
        config.reasoningDisplayMode = .hidden
        try fixture.settings.save(configuration: config, apiKeyUpdate: nil)
        let chat = fixture.controller()
        let main = MainContentViewController(chatController: chat)
        let panel = StatusBarPopoverPanel(contentViewController: main)
        defer { panel.close() }
        panel.setPreferredContentSize(main.preferredContentSize)
        let transcript = try #require(uiDescendants(chat.view).compactMap { $0 as? ChatTranscriptTextView }.first)
        fixture.session.draft = "question"
        #expect(chat.handleSubmitShortcut())
        continuation.yield(.reasoningDelta(String(repeating: "private-thought\n", count: 1000)))
        try await waitForChatUI { transcript.string.contains(String(localized: "Thinking…")) }
        #expect(!transcript.string.contains("private-thought"))
        let answer = String(repeating: "正文 abc 😀\n", count: 80) + "最后一行完整显示 🧪"
        continuation.yield(.delta(answer))
        try await waitForChatUI { transcript.string.contains("最后一行完整显示") }
        let scroll = try #require(transcript.enclosingScrollView)
        #expect(abs(scroll.contentView.bounds.maxY - transcript.frame.height) < 1)
        continuation.yield(.finished(reason: "stop"))
        continuation.finish()
        try await waitForChatUI { !fixture.session.isSending && fixture.session.messages.count == 2 }
        try await waitForChatUI { !transcript.string.contains(String(localized: "Thinking…")) }
        #expect(!transcript.string.contains("private-thought"))
        #expect(abs(scroll.contentView.bounds.maxY - transcript.frame.height) < 1)
        let layout = try #require(transcript.layoutManager)
        let container = try #require(transcript.textContainer)
        layout.ensureLayout(for: container)
        #expect(transcript.frame.height - layout.usedRect(for: container).maxY - transcript.textContainerOrigin.y >= 12)
    }

    @Test func chatExpansionIsRememberedAndDoesNotWidenOtherTabs() async throws {
        let fixture = try ChatUIFixture()
        defer { fixture.close() }
        fixture.session.restore(messages: [.init(role: "user", content: "question"), .init(role: "assistant", content: "answer")])
        let chat = fixture.controller()
        let main = MainContentViewController(chatController: chat)
        _ = main.view
        let expand = try #require(uiDescendants(chat.view).compactMap { $0 as? NSButton }.first { $0.toolTip == String(localized: "Expand chat") })
        var reported: [NSSize] = []
        main.onPreferredSizeChange = { reported.append($0) }
        expand.performClick(nil)
        #expect(chat.isExpanded)
        #expect(fixture.defaults.bool(forKey: AIChatViewController.expandedPreferenceKey))
        #expect(reported.last?.width == 560)
        let expandedHeight = main.preferredContentSize.height
        for tab in [AppState.Tab.history, .settings, .translate] {
            SharedEnvironment.shared.appState.activeTab = tab
            // @Published's sink runs before AppState stores the new tab.
            await Task.yield()
            main.view.layoutSubtreeIfNeeded()
            try await waitForChatUI { main.preferredContentSize.width == 340 }
        }
        SharedEnvironment.shared.appState.activeTab = .chat
        await Task.yield()
        main.view.layoutSubtreeIfNeeded()
        try await waitForChatUI { main.preferredContentSize.width == 560 }
        let restored = fixture.controller()
        #expect(restored.isExpanded)
        expand.performClick(nil)
        #expect(!chat.isExpanded)
        #expect(main.preferredContentSize.width == 340)
        #expect(main.preferredContentSize.height < expandedHeight)
    }

    @Test func voicePartialReplacementSendCancellationAndPermissionErrorsReachChatUI() async throws {
        let authorization = MockSpeechAuthorizationProvider()
        let recognizers = MockSpeechRecognizerFactory()
        let engine = MockSpeechAudioEngine()
        let speech = SpeechInputService(authorizationProvider: authorization, recognizerFactory: recognizers, audioEngine: engine)
        let fixture = try ChatUIFixture()
        defer { fixture.close() }
        let chat = fixture.controller(speech: speech)
        let input = try #require(uiDescendants(chat.view).compactMap { $0 as? ChatInputTextView }.first)
        input.string = "existing"
        chat.textDidChange(Notification(name: NSText.didChangeNotification, object: input))
        let microphone = try #require(uiDescendants(chat.view).compactMap { $0 as? NSButton }.first { $0.toolTip == String(localized: "Start voice input") })
        microphone.performClick(nil)
        try await waitForChatUI { speech.state == .listening }
        recognizers.recognizer.lastSession?.emit("你", isFinal: false)
        recognizers.recognizer.lastSession?.emit("你好 world", isFinal: false)
        #expect(input.string == "existing 你好 world")
        #expect(fixture.session.draft == "existing 你好 world")
        #expect(microphone.toolTip == String(localized: "Stop voice input"))
        let stale = recognizers.recognizer.lastSession
        #expect(chat.handleSubmitShortcut())
        #expect(speech.state == .idle)
        #expect(engine.stopCount == 1)
        stale?.emit("late dictation must not replace a new draft", isFinal: true)
        try await waitForChatUI { !fixture.session.isSending && fixture.session.messages.count == 2 }
        #expect(fixture.session.messages.first?.content == "existing 你好 world")
        #expect(fixture.session.draft.isEmpty)
        authorization.speechStatus = .denied
        try await waitForChatUI { microphone.isEnabled }
        microphone.performClick(nil)
        try await waitForChatUI {
            fixture.session.error == String(localized: "Speech recognition is denied. Enable Mote in System Settings → Privacy & Security → Speech Recognition.")
        }
        #expect(speech.state == .idle)
    }

    @Test func regenerateToolbarUsesSavedUserTurnWithoutConsumingDraft() async throws {
        let count = OSAllocatedUnfairLock(initialState: 0)
        let fixture = try ChatUIFixture(stream: { messages, _ in
            let number = count.withLock { value in value += 1; return value }
            #expect(messages.last?.content == "original")
            #expect(messages.count == 1)
            return AsyncThrowingStream { continuation in
                continuation.yield(.delta("answer \(number)"))
                continuation.yield(.finished(reason: "stop"))
                continuation.finish()
            }
        })
        defer { fixture.close() }
        let chat = fixture.controller()
        _ = chat.view
        fixture.session.draft = "original"
        #expect(chat.handleSubmitShortcut())
        try await waitForChatUI { !fixture.session.isSending && fixture.session.messages.count == 2 }
        fixture.session.draft = "unsent draft"
        let regenerate = try #require(uiDescendants(chat.view).compactMap { $0 as? NSButton }.first { $0.toolTip == String(localized: "Regenerate") })
        try await waitForChatUI { regenerate.isEnabled }
        regenerate.performClick(nil)
        try await waitForChatUI { fixture.session.messages.last?.content == "answer 2" }
        #expect(fixture.session.messages.count == 2)
        #expect(fixture.session.draft == "unsent draft")
        #expect(try fixture.store.conversations().count == 1)
        #expect(try fixture.store.conversations().first?.messages.last?.content == "answer 2")
    }

    @Test func realPanelShowsOneQuestionWhileRegeneratingAndRestoresOriginalOnStop() async throws {
        let (stream, response) = AsyncThrowingStream<ChatStreamEvent, Error>.makeStream()
        defer { response.finish() }
        let fixture = try ChatUIFixture(stream: { _, _ in stream })
        defer { fixture.close() }
        let chat = fixture.controller()
        let main = MainContentViewController(chatController: chat)
        let panel = StatusBarPopoverPanel(contentViewController: main)
        main.onPreferredSizeChange = { [weak panel] size in panel?.setPreferredContentSize(size) }
        panel.setPreferredContentSize(main.preferredContentSize)
        defer { panel.close() }
        #expect(panel.frame.width == 340)
        let transcript = try #require(uiDescendants(chat.view).compactMap { $0 as? ChatTranscriptTextView }.first)
        let expand = try #require(uiDescendants(chat.view).compactMap { $0 as? NSButton }.first { $0.toolTip == String(localized: "Expand chat") })
        expand.performClick(nil)
        #expect(panel.frame.width == 560)
        let original: [ChatMessage] = [.init(role: "user", content: "unique-question"), .init(role: "assistant", content: "original-answer")]
        fixture.session.restore(messages: original)
        fixture.session.regenerate(configuration: try fixture.settings.configuration())
        response.yield(.reasoningDelta("streamed-thought"))
        response.yield(.delta("replacement-in-progress"))
        try await waitForChatUI { transcript.string.contains("replacement-in-progress") }
        #expect(transcript.string.components(separatedBy: "unique-question").count == 2)
        #expect(!transcript.string.contains("original-answer"))
        #expect(!transcript.string.contains("streamed-thought"))
        fixture.session.stop()
        try await waitForChatUI { transcript.string.contains("original-answer") }
        #expect(!transcript.string.contains("replacement-in-progress"))
        #expect(fixture.session.messages == original)
    }

    @Test func badFileRollsBackAlreadyImportedSiblingsWithoutDeletingOriginals() async throws {
        let fixture = try ChatUIFixture()
        defer { fixture.close() }
        let chat = fixture.controller()
        _ = chat.view
        let good = fixture.directory.appendingPathComponent("first.txt")
        let bad = fixture.directory.appendingPathComponent("bad.bin")
        try Data("original".utf8).write(to: good)
        try Data([0, 255]).write(to: bad)
        chat.importFiles([good, bad])
        try await waitForChatUI {
            guard fixture.session.error != nil else { return false }
            return (try? FileManager.default.contentsOfDirectory(atPath: fixture.processor.storageDirectory.path))?.isEmpty == true
        }
        #expect(fixture.session.attachments.isEmpty)
        #expect(try String(contentsOf: good, encoding: .utf8) == "original")
        #expect(FileManager.default.fileExists(atPath: bad.path))
    }

    @Test func modernChatChromeFitsBothWidthsAndAppearancesWithoutLosingNativeEditing() async throws {
        let fixture = try ChatUIFixture()
        defer { fixture.close() }
        let chat = fixture.controller()
        let main = MainContentViewController(chatController: chat)
        let panel = StatusBarPopoverPanel(contentViewController: main)
        defer { panel.close() }
        main.onPreferredSizeChange = { [weak panel] in panel?.setPreferredContentSize($0) }
        let question = "用原生 AppKit 呈现流畅、清晰的界面。"
        let answer = "## A calmer workspace\nReadable text, **clear hierarchy** and native selection.\n\n```swift\nlet title = \"Liquid Glass\"\nlet identifier = \"" + String(repeating: "long_code_token_", count: 12) + "\"\n```\n\n- Compact when you need it\n- Room to read when expanded"
        fixture.session.restore(messages: [.init(role: "user", content: question), .init(role: "assistant", content: answer)])
        let transcript = try #require(uiDescendants(chat.view).compactMap { $0 as? ChatTranscriptTextView }.first)
        try await waitForChatUI { transcript.string.contains("A calmer workspace") }
        let input = try #require(uiDescendants(chat.view).compactMap { $0 as? ChatInputTextView }.first)
        input.string = "Keep this unsent draft."
        chat.textDidChange(Notification(name: NSText.didChangeNotification, object: input))
        let send = try #require(uiDescendants(chat.view).compactMap { $0 as? NSButton }.first { $0.title == String(localized: "Send") })
        try await waitForChatUI { send.isEnabled }
        let expand = try #require(uiDescendants(chat.view).compactMap { $0 as? NSButton }.first { $0.toolTip == String(localized: "Expand chat") })
        for appearance in [NSAppearance.Name.aqua, .darkAqua] {
            panel.appearance = NSAppearance(named: appearance)
            for width: CGFloat in [340, 560] {
                if chat.isExpanded != (width == 560) { expand.performClick(nil) }
                main.view.layoutSubtreeIfNeeded()
                panel.setPreferredContentSize(main.preferredContentSize)
                panel.contentView?.layoutSubtreeIfNeeded()
                #expect(panel.frame.width == width)
                for button in uiDescendants(chat.view).compactMap({ $0 as? NSButton }) where !button.isHidden {
                    let rect = button.convert(button.bounds, to: chat.view)
                    #expect(rect.minX >= -0.5 && rect.maxX <= width + 0.5)
                    #expect(rect.width >= 24 && rect.height >= 24)
                }
                #expect(input.string == "Keep this unsent draft.")
                #expect(input.isEditable && transcript.isSelectable)
                #expect(send.imagePosition == .imageOnly)
                #expect(transcript.isDarkAppearance == (appearance == .darkAqua))
                #expect(uiDescendants(chat.view).compactMap { $0 as? NSScrollView }.allSatisfy { $0.borderType == .noBorder })
                #expect(!chat.view.hasAmbiguousLayout)
                try saveUISnapshot(panel.contentView!, name: "chat-\(Int(width))-\(appearance.rawValue)")
            }
        }
        let index = (transcript.string as NSString).range(of: question).location
        #expect(transcript.textStorage?.attribute(.chatQuestionSurface, at: index, effectiveRange: nil) != nil)
    }

    @Test func highlightedSwiftFitsCompactChatInBothAppearances() async throws {
        let fixture = try ChatUIFixture()
        defer { fixture.close() }
        try fixture.settings.save(configuration: AIConfiguration(baseURL: "http://localhost:11434/v1", model: "gpt-4o",
            apiKey: "", authentication: .none), apiKeyUpdate: nil)
        let code = """
        struct Player {
            let name: String
            var score = 0
        }
        var ada = Player(name: "Ada")
        ada.score += 5  // First win
        """
        let answer = "Give each `Player` a starting score.\n```swift\n\(code)\n```\nNow `ada.score` is **5**."
        fixture.session.restore(messages: [.init(role: "user", content: "How do I track a score in Swift?"),
                                            .init(role: "assistant", content: answer)])
        let chat = fixture.controller()
        let main = MainContentViewController(chatController: chat)
        let panel = StatusBarPopoverPanel(contentViewController: main)
        defer { panel.close() }
        main.onPreferredSizeChange = { [weak panel] in panel?.setPreferredContentSize($0) }
        let text = try #require(uiDescendants(chat.view).compactMap { $0 as? ChatTranscriptTextView }.first)
        try await waitForChatUI { text.string.contains(code) }
        let layout = try #require(text.layoutManager)
        let container = try #require(text.textContainer)
        for appearance in [NSAppearance.Name.aqua, .darkAqua] {
            panel.appearance = NSAppearance(named: appearance)
            main.view.layoutSubtreeIfNeeded()
            panel.setPreferredContentSize(main.preferredContentSize)
            panel.contentView?.layoutSubtreeIfNeeded()
            text.layoutTranscript(scrollToBottom: true)
            let range = (text.string as NSString).range(of: code)
            let glyphs = layout.glyphRange(forCharacterRange: range, actualCharacterRange: nil)
            let bounds = layout.boundingRect(forGlyphRange: glyphs, in: container)
                .offsetBy(dx: text.textContainerOrigin.x, dy: text.textContainerOrigin.y)
            #expect(panel.frame.width == 340)
            #expect(text.visibleRect.contains(bounds))
            var lines = 0
            layout.enumerateLineFragments(forGlyphRange: glyphs) { _, _, _, _, _ in lines += 1 }
            #expect(lines == code.split(separator: "\n").count)
            #expect(text.copyMenuItems(at: range.location).first?.representedObject as? String == code)
            try saveUISnapshot(panel.contentView!, name: appearance == .aqua ? "chat-preview" : "chat-preview-dark")
        }
    }

    @Test func translationSettingsKeepTheEditorAndValidationWithoutExplanatoryParagraphs() throws {
        let fixture = try ChatUIFixture()
        defer { fixture.close() }
        let controller = AITranslationSettingsViewController(aiSettings: fixture.settings)
        let window = NSWindow(contentViewController: controller)
        defer { window.close() }
        window.setContentSize(NSSize(width: 450, height: 350))
        controller.view.layoutSubtreeIfNeeded()
        let views = uiDescendants(controller.view)
        let labels = views.compactMap { $0 as? NSTextField }.filter { !$0.isHiddenOrHasHiddenAncestor }.map(\.stringValue)
        #expect(Set(labels) == Set([
            String(localized: "Translation model"), String(localized: "Follow the current Quick Chat model"),
            String(localized: "Translation prompt template"), String(localized: "Restore Default"),
            String(localized: "Cancel"), String(localized: "Save"),
        ]))
        let editor = try #require(views.compactMap { $0 as? NSTextView }.first)
        #expect(editor.accessibilityLabel() == String(localized: "Translation prompt template"))
        #expect(editor.enclosingScrollView!.bounds.height >= 120)
        let save = try #require(views.compactMap { $0 as? NSButton }.first { $0.title == String(localized: "Save") })
        #expect(controller.view.bounds.contains(save.convert(save.bounds, to: controller.view)))
        try saveUISnapshot(controller.view, name: "ai-translation-settings")
        editor.string = "missing text placeholder"
        save.performClick(nil)
        #expect(views.compactMap { $0 as? NSTextField }.contains {
            $0.stringValue == String(localized: "Enter translation instructions and include {{text}} exactly once.") && !$0.isHiddenOrHasHiddenAncestor
        })
    }

    @Test func groupedSettingsAndPanelTabsHaveUsableScrollableLayouts() async throws {
        let fixture = try ChatUIFixture()
        defer { fixture.close() }
        let main = MainContentViewController(chatController: fixture.controller())
        let panel = StatusBarPopoverPanel(contentViewController: main)
        defer { panel.close() }
        main.onPreferredSizeChange = { [weak panel] in panel?.setPreferredContentSize($0) }
        for appearance in [NSAppearance.Name.aqua, .darkAqua] {
            panel.appearance = NSAppearance(named: appearance)
            for tab in [AppState.Tab.settings, .history, .translate] {
                SharedEnvironment.shared.appState.activeTab = tab
                await Task.yield()
                main.view.layoutSubtreeIfNeeded()
                panel.setPreferredContentSize(main.preferredContentSize)
                panel.contentView?.layoutSubtreeIfNeeded()
                #expect(panel.frame.width == 340)
                #expect(panel.frame.height > 200)
                try saveUISnapshot(panel.contentView!, name: "\(tab)-\(appearance.rawValue)")
            }
        }
        let controller = AISettingsViewController(settings: fixture.settings)
        let window = NSWindow(contentViewController: controller)
        defer { window.close() }
        for appearance in [NSAppearance.Name.aqua, .darkAqua] {
            window.appearance = NSAppearance(named: appearance)
            for size in [NSSize(width: 520, height: 390), NSSize(width: 700, height: 760)] {
                window.setContentSize(size)
                controller.view.layoutSubtreeIfNeeded()
                let scroll = try #require(uiDescendants(controller.view).compactMap { $0 as? NSScrollView }.first)
                #expect(scroll.bounds.height > 100)
                #expect(scroll.documentView!.bounds.height > scroll.bounds.height)
                let save = try #require(uiDescendants(controller.view).compactMap { $0 as? NSButton }.first { $0.title == String(localized: "Save") })
                #expect(controller.view.bounds.contains(save.convert(save.bounds, to: controller.view)))
                try saveUISnapshot(controller.view, name: "ai-settings-\(Int(size.width))-\(appearance.rawValue)")
            }
        }
    }
}

/// Optional local-only visual artifacts; no user history, credentials or network requests.
@MainActor
private func saveUISnapshot(_ view: NSView, name: String) throws {
    guard let directory = ProcessInfo.processInfo.environment["MOTE_UI_SNAPSHOTS"] else { return }
    view.layoutSubtreeIfNeeded()
    let bitmap = try #require(view.bitmapImageRepForCachingDisplay(in: view.bounds))
    view.cacheDisplay(in: view.bounds, to: bitmap)
    let data = try #require(bitmap.representation(using: .png, properties: [:]))
    let folder = URL(fileURLWithPath: directory, isDirectory: true)
    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    try data.write(to: folder.appendingPathComponent(name + ".png"))
}

@MainActor
private final class ChatUIFixture {
    let directory: URL
    let defaults: UserDefaults
    let settings: AISettings
    let session: ChatSession
    let processor: ChatAttachmentProcessor
    let store: ChatConversationStore
    private let domain = "Mote.ChatIntegrationUITests.\(UUID())"
    private let previous: SharedEnvironment?

    init(stream: ChatSession.Stream? = nil) throws {
        _ = NSApplication.shared
        previous = SharedEnvironment.shared
        directory = FileManager.default.temporaryDirectory.appendingPathComponent("Mote-UI-\(UUID())")
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defaults = UserDefaults(suiteName: domain)!
        settings = AISettings(defaults: defaults, keychain: UIChatCredentials())
        try settings.save(configuration: AIConfiguration(baseURL: "http://localhost:11434/v1", model: "ui-test", apiKey: "", authentication: .none), apiKeyUpdate: nil)
        processor = try ChatAttachmentProcessor(applicationSupportDirectory: directory, bundleIdentifier: "test.Mote.UI")
        let container = try ModelContainer(for: TranslationRecord.self, ChatConversation.self, configurations: ModelConfiguration(isStoredInMemoryOnly: true))
        store = ChatConversationStore(context: container.mainContext, attachmentProcessor: processor)
        session = ChatSession(stream: stream ?? { _, _ in
            AsyncThrowingStream { continuation in
                continuation.yield(.reasoningDelta("brief thought"))
                continuation.yield(.delta("**answer**\n```swift\nlet x = 42\n```"))
                continuation.yield(.finished(reason: "stop"))
                continuation.finish()
            }
        })
        SharedEnvironment.shared = SharedEnvironment(appState: AppState(), translationManager: TranslationManager(), appSettings: AppSettings(), modelContainer: container)
    }

    func controller(speech: SpeechInputService = SpeechInputService()) -> AIChatViewController {
        AIChatViewController(session: session, settings: settings, attachmentProcessor: processor, defaults: defaults, speechService: speech)
    }

    func close() {
        session.clear()
        SharedEnvironment.shared = previous
        defaults.removePersistentDomain(forName: domain)
        try? FileManager.default.removeItem(at: directory)
    }
}

@MainActor
private final class UIChatCredentials: AICredentialStore {
    func readAPIKey(account: String) -> String? { nil }
    func storeAPIKey(_ value: String, account: String) {}
    func deleteAPIKey(account: String) {}
}

@MainActor
private func uiDescendants(_ view: NSView) -> [NSView] {
    // NSStackView 会把隐藏的 arranged view 暂时从 subviews 中移除。
    let children = (view as? NSStackView)?.views ?? view.subviews
    return [view] + children.flatMap(uiDescendants)
}

@MainActor
private func waitForChatUI(_ condition: () -> Bool) async throws {
    for _ in 0..<400 {
        if condition() { return }
        try await Task.sleep(for: .milliseconds(5))
    }
    try #require(condition(), "Chat UI did not reach its expected state")
}

private func uiPNG() throws -> Data {
    let context = try #require(CGContext(data: nil, width: 40, height: 20, bitsPerComponent: 8, bytesPerRow: 160,
        space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
    context.setFillColor(CGColor(red: 0.2, green: 0.5, blue: 0.8, alpha: 1))
    context.fill(CGRect(x: 0, y: 0, width: 40, height: 20))
    let image = try #require(context.makeImage())
    return try #require(NSBitmapImageRep(cgImage: image).representation(using: .png, properties: [:]))
}
