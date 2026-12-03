import AppKit
import CoreGraphics
import CoreText
import Foundation
import os
import SwiftData
import Testing
@testable import LightAIBar

/// 全部文件均在临时目录生成，网络只走独立 URLProtocol；不访问 AISettings、真实密钥或真实 AI。
@Suite(.serialized)
@MainActor
struct ChatIntegrationServiceTests {
    private let configuration = AIConfiguration(baseURL: "https://chat-integration.invalid/v1", model: "test-model",
                                                apiKey: "", authentication: .none, systemRole: .none)

    @Test func legacyMessagesAndStoredAttachmentsDecodeWithDefaults() throws {
        let old = Data(#"[{"role":"user","content":"旧问题"},{"role":"assistant","content":"旧回答","attachments":null,"reasoningContent":null}]"#.utf8)
        let messages = try JSONDecoder().decode([ChatMessage].self, from: old)
        #expect(messages == [.init(role: "user", content: "旧问题"), .init(role: "assistant", content: "旧回答")])
        #expect(messages.allSatisfy { $0.attachments.isEmpty && $0.reasoningContent.isEmpty })
        let workspace = try ChatIntegrationWorkspace()
        defer { workspace.remove() }
        let stored = workspace.reference()
        var object = try #require(JSONSerialization.jsonObject(with: JSONEncoder().encode(stored)) as? [String: Any])
        object.removeValue(forKey: "byteCount")
        let decoded = try JSONDecoder().decode(StoredChatAttachment.self, from: JSONSerialization.data(withJSONObject: object))
        #expect(decoded.byteCount == nil)
        #expect(decoded == stored)
    }

    @Test func persistenceContainsOnlyReferencesAndReasoningNotAttachmentBytes() async throws {
        let workspace = try ChatIntegrationWorkspace()
        defer { workspace.remove() }
        let stored = try await workspace.saveText("独有文件正文不能写入会话 JSON", named: "notes.txt")
        let image = try await workspace.saveImage()
        let messages: [ChatMessage] = [.init(role: "user", content: "", attachments: [stored, image]),
                                       .init(role: "assistant", content: "答案", reasoningContent: "思考过程")]
        let container = try memoryContainer()
        let store = ChatConversationStore(context: container.mainContext, attachmentProcessor: workspace.processor)
        let record = try store.save(id: workspace.conversationID, messages: messages, profileID: nil, modelName: "test")
        let encoded = String(decoding: record.messagesData, as: UTF8.self)
        #expect(!encoded.contains("base64"))
        #expect(!encoded.contains("独有文件正文不能写入会话 JSON"))
        #expect(!encoded.contains(try Data(contentsOf: image.fileURL).base64EncodedString()))
        #expect(record.messages == messages)
        #expect(record.title == "notes.txt")
        #expect(stored.byteCount == "独有文件正文不能写入会话 JSON".utf8.count)
        let objects = try #require(JSONSerialization.jsonObject(with: record.messagesData) as? [[String: Any]])
        let references = try #require(objects.first?["attachments"] as? [[String: Any]])
        #expect(references.count == 2)
        for reference in references {
            #expect(reference["fileURL"] is String)
            #expect(reference["data"] == nil)
            #expect(reference["text"] == nil)
            #expect(reference["thumbnailData"] == nil)
        }
        let loaded = try await workspace.processor.load(stored)
        #expect(loaded.id == stored.id)
        #expect(loaded.fileName == stored.fileName)
        #expect(loaded.type == stored.type)
        #expect(loaded.data.count == stored.byteCount)
    }

    @Test func pureTextRequestsKeepStringsAllContextAndNoLocalMetadata() async throws {
        let workspace = try ChatIntegrationWorkspace()
        defer { workspace.remove() }
        let service = makeService(workspace.processor)
        var messages: [ChatMessage] = []
        for index in 0..<12 {
            messages += [.init(role: "user", content: String(repeating: "完整上下文", count: 600) + "\(index)"),
                         .init(role: "assistant", content: "answer \(index)", reasoningContent: "不作为正文发送")]
        }
        messages.append(.init(role: "user", content: "  最后一问\n"))
        IntegrationChatURLProtocol.reset()
        #expect(try await collect(service, messages: messages) == [.delta("OK"), .finished(reason: "stop")])
        let sent = try capturedMessages()
        #expect(sent.count == messages.count)
        for (actual, expected) in zip(sent, messages) {
            #expect(actual["role"] as? String == expected.role)
            #expect(actual["content"] as? String == expected.content)
            #expect(actual["attachments"] == nil)
            #expect(actual["reasoningContent"] == nil)
            #expect(actual["reasoning_content"] == nil)
        }
    }

    @Test func textCodeAndPDFAttachmentsUseNamedSafeFencesAndStringContent() async throws {
        let workspace = try ChatIntegrationWorkspace()
        defer { workspace.remove() }
        let text = try await workspace.saveText("第一行\n\n最后一行", named: "notes.txt")
        let code = try await workspace.saveText("let code = \"``````\"\n```\n保留所有正文", named: "odd\n```name.swift")
        let pdf = try await workspace.savePDF("Extracted PDF integration text")
        IntegrationChatURLProtocol.reset()
        _ = try await collect(makeService(workspace.processor), messages: [.init(role: "user", content: "", attachments: [text, code, pdf])])
        let sent = try capturedMessages()
        let content = try #require(sent.last?["content"] as? String)
        #expect(content.contains("File: \"notes.txt\"\n```\n第一行\n\n最后一行\n```"))
        #expect(content.contains("File: \"odd\\n```name.swift\"\n```````\nlet code"))
        #expect(content.contains("let code = \"``````\"\n```\n保留所有正文\n```````"))
        #expect(content.contains("File: \"report.pdf\""))
        #expect(content.contains("Extracted PDF integration text"))
        #expect(!content.contains("%PDF-"))
        #expect(!content.contains("base64"))
    }

    @Test func mixedAttachmentsUseTextAndMultipleImageURLPartsAndAllowImageOnly() async throws {
        let workspace = try ChatIntegrationWorkspace()
        defer { workspace.remove() }
        let first = try await workspace.saveImage(name: "first.png")
        let file = try await workspace.saveText("文件提取文本", named: "input.md")
        let second = try await workspace.saveImage(name: "second.png")
        let service = makeService(workspace.processor)
        for content in ["请检查", ""] {
            IntegrationChatURLProtocol.reset()
            let attachments = content.isEmpty ? [first] : [first, file, second]
            _ = try await collect(service, messages: [.init(role: "user", content: content, attachments: attachments)])
            let sent = try capturedMessages()
            let parts = try #require(sent.last?["content"] as? [[String: Any]])
            #expect(parts.count == (content.isEmpty ? 2 : 3))
            #expect(parts.first?["type"] as? String == "text")
            let text = try #require(parts.first?["text"] as? String)
            if content.isEmpty { #expect(text.isEmpty) }
            else { #expect(text.hasPrefix("请检查\n\nFile: \"input.md\"")); #expect(text.contains("文件提取文本")) }
            let images = content.isEmpty ? [first] : [first, second]
            for (part, stored) in zip(parts.dropFirst(), images) {
                #expect(part["type"] as? String == "image_url")
                let value = try #require(part["image_url"] as? [String: String])
                let url = try #require(value["url"])
                guard case .image(let loaded) = try await workspace.processor.load(stored) else {
                    Issue.record("应加载为图片")
                    return
                }
                #expect(url == loaded.dataURL)
                #expect(loaded.data == (try Data(contentsOf: stored.fileURL)))
                #expect(url.hasPrefix("data:image/"))
                let encoded = try #require(url.split(separator: ",", maxSplits: 1).last)
                #expect(Data(base64Encoded: String(encoded)) != nil)
            }
        }
    }

    @Test func laterTurnsAndReopenedProcessorReloadHistoricalReferences() async throws {
        let workspace = try ChatIntegrationWorkspace()
        defer { workspace.remove() }
        let stored = try await workspace.saveText("第一版磁盘文本", named: "history.txt")
        let image = try await workspace.saveImage()
        let first: [ChatMessage] = [.init(role: "user", content: "", attachments: [stored, image])]
        IntegrationChatURLProtocol.reset()
        _ = try await collect(makeService(workspace.processor), messages: first)
        // 证明不是只在首次附加时提取或缓存字节；下轮从恢复的引用重新加载。
        try Data("后续从磁盘重新读取".utf8).write(to: stored.fileURL)
        let saved = first + [.init(role: "assistant", content: "旧回答", reasoningContent: "旧推理"),
                             .init(role: "user", content: "追问")]
        let restored = try JSONDecoder().decode([ChatMessage].self, from: JSONEncoder().encode(saved))
        let reopened = try ChatAttachmentProcessor(applicationSupportDirectory: workspace.url, bundleIdentifier: ChatIntegrationWorkspace.bundleID)
        IntegrationChatURLProtocol.reset()
        _ = try await collect(makeService(reopened), messages: restored)
        let sent = try capturedMessages()
        #expect(sent.count == 3)
        let parts = try #require(sent.first?["content"] as? [[String: Any]])
        #expect(parts.first?["text"] as? String == "File: \"history.txt\"\n```\n后续从磁盘重新读取\n```")
        #expect(parts.last?["type"] as? String == "image_url")
        #expect(sent[1]["content"] as? String == "旧回答")
        #expect(sent[2]["content"] as? String == "追问")
    }

    @Test func missingAttachmentInEarlierContextFailsBeforeAnyRequest() async throws {
        let workspace = try ChatIntegrationWorkspace()
        defer { workspace.remove() }
        let stored = try await workspace.saveText("will disappear", named: "missing.txt")
        try FileManager().removeItem(at: stored.fileURL)
        IntegrationChatURLProtocol.reset()
        let messages: [ChatMessage] = [.init(role: "user", content: "旧问题", attachments: [stored]),
                                       .init(role: "assistant", content: "旧回答"), .init(role: "user", content: "新问题")]
        await #expect(throws: ChatAttachmentError.unreadableFile) {
            try await collect(makeService(workspace.processor), messages: messages)
        }
        #expect(IntegrationChatURLProtocol.requests.isEmpty)
    }

    @Test(arguments: ["external", "attachmentID", "conversationID", "otherRoot", "traversal", "thumbnail"])
    func forgedReferencesCannotSendExternalFiles(_ variant: String) async throws {
        let workspace = try ChatIntegrationWorkspace()
        defer { workspace.remove() }
        let original = try await workspace.saveText("safe", named: "safe.txt")
        let external = workspace.url.appendingPathComponent("external.txt")
        try Data("不可发送的外部文件".utf8).write(to: external)
        let reference: StoredChatAttachment
        var processor = workspace.processor
        switch variant {
        case "external": reference = copy(original, fileURL: external)
        case "attachmentID": reference = copy(original, id: UUID())
        case "conversationID": reference = copy(original, conversationID: UUID())
        case "otherRoot":
            processor = try ChatAttachmentProcessor(applicationSupportDirectory: workspace.url, bundleIdentifier: "test.OtherRoot")
            reference = original
        case "traversal":
            reference = copy(original, fileURL: original.fileURL.deletingLastPathComponent()
                .appendingPathComponent("../\(original.id.uuidString)/content.txt"))
        default: reference = copy(original, thumbnailURL: external)
        }
        IntegrationChatURLProtocol.reset()
        await #expect(throws: ChatAttachmentError.unsafeStoragePath) {
            try await collect(makeService(processor), messages: [.init(role: "user", content: "", attachments: [reference])])
        }
        #expect(IntegrationChatURLProtocol.requests.isEmpty)
        #expect(try String(contentsOf: external, encoding: .utf8) == "不可发送的外部文件")
    }

    @Test(arguments: ["file", "thumbnail", "attachment", "conversation", "root"])
    func symlinksAreRejectedBeforeSending(_ component: String) async throws {
        let workspace = try ChatIntegrationWorkspace()
        defer { workspace.remove() }
        let stored = try await workspace.saveImage()
        let target: URL
        switch component {
        case "file": target = stored.fileURL
        case "thumbnail": target = try #require(stored.thumbnailURL)
        case "attachment": target = stored.fileURL.deletingLastPathComponent()
        case "conversation": target = workspace.processor.storageDirectory.appendingPathComponent(workspace.conversationID.uuidString)
        default: target = workspace.processor.storageDirectory
        }
        let moved = workspace.url.appendingPathComponent("moved")
        try FileManager().moveItem(at: target, to: moved)
        try FileManager().createSymbolicLink(at: target, withDestinationURL: moved)
        IntegrationChatURLProtocol.reset()
        await #expect(throws: ChatAttachmentError.unsafeStoragePath) {
            try await collect(makeService(workspace.processor), messages: [.init(role: "user", content: "", attachments: [stored])])
        }
        #expect(IntegrationChatURLProtocol.requests.isEmpty)
        #expect(FileManager().fileExists(atPath: moved.path))
    }

    @Test func SSEAndJSONReasoningAreIndependentAndReplyReturnsOnlyAnswer() async throws {
        let workspace = try ChatIntegrationWorkspace()
        defer { workspace.remove() }
        let service = makeService(workspace.processor)
        let sse = """
            data: {"choices":[{"index":0,"delta":{"reasoning_content":"先分析"}}]}

            data: {"choices":[{"index":1,"delta":{"reasoning_content":"忽略其他 choice"}},{"index":0,"delta":{"reasoning_content":"再检查","content":"最终答案"},"finish_reason":"stop"}]}

            data: [DONE]

            """
        let json = #"{"choices":[{"message":{"content":"最终答案","reasoning_content":"先分析再检查"},"finish_reason":"stop"}]}"#
        for isSSE in [false, true] {
            IntegrationChatURLProtocol.reset(body: isSSE ? sse : json)
            var config = configuration
            config.streaming = isSSE
            let events = try await collect(service, messages: [.init(role: "user", content: "问题")], configuration: config)
            let expected: [ChatStreamEvent] = isSSE
                ? [.reasoningDelta("先分析"), .reasoningDelta("再检查"), .delta("最终答案"), .finished(reason: "stop")]
                : [.reasoningDelta("先分析再检查"), .delta("最终答案"), .finished(reason: "stop")]
            #expect(events == expected)
            #expect(try await service.reply(to: [.init(role: "user", content: "问题")], configuration: config) == "最终答案")
        }
    }

    @Test(arguments: [false, true])
    func reasoningOnlyResponseEmitsProgressThenExplainsMissingFinalAnswer(_ isSSE: Bool) async throws {
        let workspace = try ChatIntegrationWorkspace()
        defer { workspace.remove() }
        let body = isSSE
            ? "data: {\"choices\":[{\"delta\":{\"reasoning_content\":\"尚在推理\"},\"finish_reason\":\"length\"}]}\n\n"
            : #"{"choices":[{"message":{"reasoning_content":"尚在推理"},"finish_reason":"length"}]}"#
        IntegrationChatURLProtocol.reset(body: body)
        var events: [ChatStreamEvent] = []
        do {
            for try await event in makeService(workspace.processor).stream([.init(role: "user", content: "问题")], configuration: configuration) {
                events.append(event)
            }
            Issue.record("仅推理应抛出 reasoningOnly")
        } catch {
            #expect(error as? ChatError == .reasoningOnly)
        }
        #expect(events == [.reasoningDelta("尚在推理")])
    }

    @Test func attachmentOnlySendPublishesPendingStateAndPersistsReasoningOnSuccess() async throws {
        let workspace = try ChatIntegrationWorkspace()
        defer { workspace.remove() }
        let attachment = try await workspace.saveText("输入", named: "input.txt")
        let (events, continuation) = AsyncThrowingStream<ChatStreamEvent, Error>.makeStream()
        let session = ChatSession { messages, _ in
            #expect(messages == [.init(role: "user", content: "", attachments: [attachment])])
            return events
        }
        var completed: [[ChatMessage]] = []
        session.onTurnCompleted = { messages, _ in completed.append(messages) }
        session.attachments = [attachment]
        session.send(configuration: configuration)
        #expect(session.pendingQuestion == "")
        #expect(session.pendingAttachments == [attachment])
        #expect(session.attachments == [attachment])
        continuation.yield(.reasoningDelta("先思考"))
        try await waitFor { session.partialReasoning == "先思考" }
        #expect(session.partialAnswer.isEmpty)
        #expect(session.messages.isEmpty)
        continuation.yield(.reasoningDelta("\n再回答"))
        continuation.yield(.delta("答案"))
        continuation.yield(.finished(reason: "stop"))
        continuation.finish()
        try await waitFor { !session.isSending }
        #expect(session.messages == [.init(role: "user", content: "", attachments: [attachment]),
                                     .init(role: "assistant", content: "答案", reasoningContent: "先思考\n再回答")])
        #expect(session.attachments.isEmpty)
        #expect(session.pendingAttachments.isEmpty)
        #expect(session.pendingQuestion == nil)
        #expect(session.partialReasoning.isEmpty)
        #expect(completed == [session.messages])
    }

    @Test func failedAndCancelledSendsKeepDraftAttachmentsAndReasoningProgress() async throws {
        let workspace = try ChatIntegrationWorkspace()
        defer { workspace.remove() }
        let attachment = workspace.reference()
        let failed = ChatSession { _, _ in
            integrationAnswer([.reasoningDelta("可见的部分推理")], error: ChatError.reasoningOnly)
        }
        failed.draft = "  原始草稿\n"
        failed.attachments = [attachment]
        var completions = 0
        failed.onTurnCompleted = { _, _ in completions += 1 }
        failed.send(configuration: configuration)
        try await waitFor { !failed.isSending }
        #expect(failed.messages.isEmpty)
        #expect(failed.draft == "  原始草稿\n")
        #expect(failed.attachments == [attachment])
        #expect(failed.pendingQuestion == "原始草稿")
        #expect(failed.pendingAttachments == [attachment])
        #expect(failed.partialReasoning == "可见的部分推理")
        #expect(failed.error == ChatError.reasoningOnly.localizedDescription)
        #expect(completions == 0)
        failed.stop()
        #expect(failed.partialReasoning.isEmpty)
        #expect(failed.pendingAttachments.isEmpty)
        #expect(failed.attachments == [attachment])

        let (events, continuation) = AsyncThrowingStream<ChatStreamEvent, Error>.makeStream()
        let cancelled = ChatSession { _, _ in events }
        cancelled.attachments = [attachment]
        cancelled.send(configuration: configuration)
        continuation.yield(.reasoningDelta("部分"))
        try await waitFor { cancelled.partialReasoning == "部分" }
        cancelled.stop()
        #expect(!cancelled.isSending)
        #expect(cancelled.messages.isEmpty)
        #expect(cancelled.attachments == [attachment])
        #expect(cancelled.pendingQuestion == nil)
        #expect(cancelled.pendingAttachments.isEmpty)
        #expect(cancelled.partialReasoning.isEmpty)
        if case .terminated = continuation.yield(.delta("迟到回答")) {} else { Issue.record("取消应终止流") }
    }

    @Test func failedAttachmentLoadingKeepsSessionDraftAndDoesNotSend() async throws {
        let workspace = try ChatIntegrationWorkspace()
        defer { workspace.remove() }
        let service = makeService(workspace.processor)
        let stored = workspace.reference()
        IntegrationChatURLProtocol.reset()
        let session = ChatSession { service.stream($0, configuration: $1) }
        session.draft = "请读附件"
        session.attachments = [stored]
        session.send(configuration: configuration)
        try await waitFor { !session.isSending }
        #expect(session.messages.isEmpty)
        #expect(session.draft == "请读附件")
        #expect(session.attachments == [stored])
        #expect(session.error == ChatAttachmentError.unreadableFile.localizedDescription)
        #expect(IntegrationChatURLProtocol.requests.isEmpty)
    }

    @Test func regenerationUsesOnlyCommittedContextAndReplacesAnswerAfterSuccess() async throws {
        let workspace = try ChatIntegrationWorkspace()
        defer { workspace.remove() }
        let stored = try await workspace.saveText("已提交附件", named: "committed.txt")
        let old: [ChatMessage] = [.init(role: "user", content: "第一问"), .init(role: "assistant", content: "第一答"),
                                  .init(role: "user", content: "", attachments: [stored]),
                                  .init(role: "assistant", content: "保留到成功的原答案", reasoningContent: "原推理")]
        // 未发草稿故意指向不存在的附件：若误发，真实 service 的预检会失败。
        let unsent = workspace.reference()
        let service = makeService(workspace.processor)
        IntegrationChatURLProtocol.reset(body: #"{"choices":[{"message":{"content":"新答案","reasoning_content":"新推理"},"finish_reason":"stop"}]}"#)
        let session = ChatSession(messages: old) { service.stream($0, configuration: $1) }
        session.draft = "绝对不能发送的草稿"
        session.attachments = [unsent]
        var completed: [[ChatMessage]] = []
        session.onTurnCompleted = { messages, config in
            #expect(config.model == "test-model")
            completed.append(messages)
        }
        #expect(session.canRegenerate)
        session.regenerate(configuration: configuration)
        #expect(session.isSending)
        #expect(!session.canRegenerate)
        #expect(session.messages == old)
        #expect(session.pendingQuestion == "")
        #expect(session.pendingAttachments == [stored])
        try await waitFor { !session.isSending }
        #expect(Array(session.messages.dropLast()) == Array(old.dropLast()))
        #expect(session.messages.count == old.count)
        #expect(session.messages.last == .init(role: "assistant", content: "新答案", reasoningContent: "新推理"))
        #expect(session.draft == "绝对不能发送的草稿")
        #expect(session.attachments == [unsent])
        #expect(session.canRegenerate)
        #expect(completed == [session.messages])
        let sent = try capturedMessages()
        #expect(sent.count == old.count - 1)
        #expect(sent.filter { $0["role"] as? String == "user" }.count == 2)
        let last = try #require(sent.last?["content"] as? String)
        #expect(last.contains("已提交附件"))
        #expect(!last.contains("绝对不能发送的草稿"))
        #expect(!sent.contains { $0["content"] as? String == "保留到成功的原答案" })
    }

    @Test func regenerationFailuresNeverLoseOriginalAnswerOrDraft() async throws {
        let workspace = try ChatIntegrationWorkspace()
        defer { workspace.remove() }
        let original: [ChatMessage] = [.init(role: "user", content: "旧问题", attachments: [workspace.reference()]),
                                       .init(role: "assistant", content: "原答案", reasoningContent: "原推理")]
        let attachment = workspace.reference()
        let endings: [([ChatStreamEvent], (any Error)?)] = [
            ([.delta("失败前的一半")], AIServiceError.networkError),
            ([.reasoningDelta("只有推理")], ChatError.reasoningOnly),
            ([.delta("被过滤"), .finished(reason: "content_filter")], nil),
            ([.delta("被截断"), .finished(reason: "length")], nil),
            ([.finished(reason: "stop")], nil),
            ([.delta("未知结束"), .finished(reason: "tool_calls")], nil),
        ]
        for (events, failure) in endings {
            let session = ChatSession(messages: original) { _, _ in integrationAnswer(events, error: failure) }
            session.draft = "未提交草稿"
            session.attachments = [attachment]
            var completed = 0
            session.onTurnCompleted = { _, _ in completed += 1 }
            session.regenerate(configuration: configuration)
            try await waitFor { !session.isSending }
            #expect(session.messages == original)
            #expect(session.draft == "未提交草稿")
            #expect(session.attachments == [attachment])
            #expect(session.error != nil)
            #expect(completed == 0)
            #expect(session.canRegenerate)
        }
    }

    @Test func stoppingRegenerationRejectsLateEventsAndPreservesEditedDraft() async throws {
        let workspace = try ChatIntegrationWorkspace()
        defer { workspace.remove() }
        let old: [ChatMessage] = [.init(role: "user", content: "旧问题"), .init(role: "assistant", content: "原回答")]
        let (events, continuation) = AsyncThrowingStream<ChatStreamEvent, Error>.makeStream()
        let session = ChatSession(messages: old) { _, _ in events }
        session.draft = "原未发草稿"
        session.attachments = [workspace.reference()]
        session.regenerate(configuration: configuration)
        continuation.yield(.reasoningDelta("新推理的一半"))
        continuation.yield(.delta("新回答的一半"))
        try await waitFor { session.partialAnswer == "新回答的一半" }
        #expect(session.messages == old)
        session.draft = "期间修改的未发草稿"
        let editedAttachments = [workspace.reference()]
        session.attachments = editedAttachments
        session.stop()
        continuation.yield(.delta("迟到"))
        continuation.yield(.finished(reason: "stop"))
        continuation.finish()
        await Task.yield()
        #expect(session.messages == old)
        #expect(session.draft == "期间修改的未发草稿")
        #expect(session.attachments == editedAttachments)
        #expect(session.partialAnswer.isEmpty)
        #expect(session.partialReasoning.isEmpty)
        #expect(session.pendingAttachments.isEmpty)
        #expect(session.canRegenerate)
    }

    @Test func canRegenerateRequiresACompletedPairAndDoesNotIssueDuplicateRequests() async throws {
        let calls = OSAllocatedUnfairLock(initialState: 0)
        let invalid: [[ChatMessage]] = [[], [.init(role: "assistant", content: "孤立回答")],
                                         [.init(role: "user", content: "没有回答")],
                                         [.init(role: "system", content: "system"), .init(role: "assistant", content: "answer")]]
        for messages in invalid {
            let session = ChatSession(messages: messages) { _, _ in
                calls.withLock { $0 += 1 }
                return integrationAnswer([])
            }
            #expect(!session.canRegenerate)
            session.regenerate(configuration: configuration)
            #expect(session.messages == messages)
            #expect(!session.isSending)
        }
        #expect(calls.withLock { $0 } == 0)
        let (events, continuation) = AsyncThrowingStream<ChatStreamEvent, Error>.makeStream()
        let session = ChatSession(messages: [.init(role: "user", content: "q"), .init(role: "assistant", content: "a")]) { _, _ in
            calls.withLock { $0 += 1 }
            return events
        }
        session.regenerate(configuration: configuration)
        session.regenerate(configuration: configuration)
        session.send(configuration: configuration)
        #expect(calls.withLock { $0 } == 1)
        session.stop()
        continuation.finish()
    }

    @Test func successDoesNotEraseNewDraftAndClearRestoreCleanAllPendingState() async throws {
        let workspace = try ChatIntegrationWorkspace()
        defer { workspace.remove() }
        let oldAttachment = workspace.reference()
        let newAttachment = workspace.reference()
        let (events, continuation) = AsyncThrowingStream<ChatStreamEvent, Error>.makeStream()
        let session = ChatSession { _, _ in events }
        session.draft = "已发送"
        session.attachments = [oldAttachment]
        session.send(configuration: configuration)
        session.draft = "新草稿"
        session.attachments = [newAttachment]
        continuation.yield(.delta("回答"))
        continuation.yield(.finished(reason: "stop"))
        continuation.finish()
        try await waitFor { !session.isSending }
        #expect(session.draft == "新草稿")
        #expect(session.attachments == [newAttachment])
        #expect(session.messages.first?.attachments == [oldAttachment])
        let restored = session.messages
        session.clear()
        #expect(session.messages.isEmpty && session.attachments.isEmpty && session.draft.isEmpty)
        #expect(session.pendingAttachments.isEmpty && session.partialReasoning.isEmpty)
        session.attachments = [newAttachment]
        session.draft = "应丢弃"
        session.restore(messages: restored)
        #expect(session.messages == restored)
        #expect(session.attachments.isEmpty && session.draft.isEmpty)
        #expect(session.pendingQuestion == nil && session.partialReasoning.isEmpty)
    }

    @Test func synchronousDeletionCleansOnlyDeletedConversationsAndKeepsFavoritesAndTranslations() async throws {
        let workspace = try ChatIntegrationWorkspace()
        defer { workspace.remove() }
        let first = try await workspace.saveText("删除", named: "first.txt")
        let favoriteID = UUID()
        let favoriteAttachment = try await workspace.saveText("收藏", named: "favorite.txt", conversationID: favoriteID)
        let orphanID = UUID()
        let orphanAttachment = try await workspace.saveText("无记录的附件", named: "orphan.txt", conversationID: orphanID)
        let container = try memoryContainer()
        let context = container.mainContext
        let translation = TranslationRecord(sourceText: "不删除翻译", targetText: "keep", sourceLanguage: .english,
                                            targetLanguage: .simplifiedChinese, engineType: .apple)
        context.insert(translation)
        let store = ChatConversationStore(context: context, attachmentProcessor: workspace.processor)
        _ = try store.save(id: workspace.conversationID, messages: [.init(role: "user", content: "", attachments: [first])],
                           profileID: nil, modelName: "test")
        let favorite = try store.save(id: favoriteID, messages: [.init(role: "user", content: "", attachments: [favoriteAttachment])],
                                      profileID: nil, modelName: "test")
        try store.toggleFavorite(favorite)
        #expect(FileManager().fileExists(atPath: favoriteAttachment.fileURL.path))
        let unrelated = workspace.processor.storageDirectory.deletingLastPathComponent().appendingPathComponent("translation.store")
        try Data("其他数据".utf8).write(to: unrelated)
        #expect(try store.deleteUnfavorited() == [workspace.conversationID])
        #expect(!FileManager().fileExists(atPath: workspace.processor.storageDirectory.appendingPathComponent(workspace.conversationID.uuidString).path))
        #expect(try store.conversations().map(\.id) == [favoriteID])
        #expect(FileManager().fileExists(atPath: favoriteAttachment.fileURL.path))
        // 不存在的记录不能借由 delete 触发清理任意 UUID 目录。
        #expect(try store.delete([orphanID]).isEmpty)
        #expect(FileManager().fileExists(atPath: orphanAttachment.fileURL.path))
        #expect(try String(contentsOf: unrelated, encoding: .utf8) == "其他数据")
        #expect(try context.fetchCount(FetchDescriptor<TranslationRecord>()) == 1)
        // 保留原同步 API 语义：用户明确选中收藏记录删除时仍可删除。
        #expect(try store.delete([favoriteID]) == [favoriteID])
        #expect(!FileManager().fileExists(atPath: favoriteAttachment.fileURL.path))
        #expect(try store.delete([favoriteID]).isEmpty)
    }

    @Test func deletionFailurePreservesRetryableRecordsAndNeverFollowsSymlink() async throws {
        let workspace = try ChatIntegrationWorkspace()
        defer { workspace.remove() }
        let goodID = UUID()
        let good = try await workspace.saveText("可重试", named: "good.txt", conversationID: goodID)
        let broken = try await workspace.saveText("原附件", named: "broken.txt")
        let container = try memoryContainer()
        let store = ChatConversationStore(context: container.mainContext, attachmentProcessor: workspace.processor)
        for (id, attachment) in [(goodID, good), (workspace.conversationID, broken)] {
            _ = try store.save(id: id, messages: [.init(role: "user", content: "", attachments: [attachment])], profileID: nil, modelName: "test")
        }
        let directory = workspace.processor.storageDirectory.appendingPathComponent(workspace.conversationID.uuidString)
        let moved = workspace.url.appendingPathComponent("real-conversation")
        let outside = workspace.url.appendingPathComponent("outside", isDirectory: true)
        try FileManager().createDirectory(at: outside, withIntermediateDirectories: false)
        let marker = outside.appendingPathComponent("keep.txt")
        try Data("不能删除".utf8).write(to: marker)
        try FileManager().moveItem(at: directory, to: moved)
        try FileManager().createSymbolicLink(at: directory, withDestinationURL: outside)
        #expect(throws: ChatAttachmentError.unsafeStoragePath) { try store.deleteUnfavorited() }
        #expect(Set(try store.conversations().map(\.id)) == [goodID, workspace.conversationID])
        #expect(try String(contentsOf: marker, encoding: .utf8) == "不能删除")
        try FileManager().removeItem(at: directory)
        try FileManager().moveItem(at: moved, to: directory)
        #expect(try store.deleteUnfavorited() == [goodID, workspace.conversationID])
        #expect(try store.conversations().isEmpty)
        #expect(!FileManager().fileExists(atPath: good.fileURL.path))
        #expect(!FileManager().fileExists(atPath: broken.fileURL.path))
        #expect(FileManager().fileExists(atPath: marker.path))
    }

    private func makeService(_ processor: ChatAttachmentProcessor) -> AIChatService {
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [IntegrationChatURLProtocol.self]
        return AIChatService(session: URLSession(configuration: config), attachmentProcessor: processor)
    }

    private func collect(_ service: AIChatService, messages: [ChatMessage], configuration: AIConfiguration? = nil) async throws -> [ChatStreamEvent] {
        var events: [ChatStreamEvent] = []
        for try await event in service.stream(messages, configuration: configuration ?? self.configuration) { events.append(event) }
        return events
    }

    private func capturedMessages() throws -> [[String: Any]] {
        let request = try #require(IntegrationChatURLProtocol.requests.last)
        let body = try #require(request.httpBody)
        let object = try #require(JSONSerialization.jsonObject(with: body) as? [String: Any])
        return try #require(object["messages"] as? [[String: Any]])
    }

    private func memoryContainer() throws -> ModelContainer {
        try ModelContainer(for: ChatConversation.self, TranslationRecord.self,
                           configurations: ModelConfiguration(isStoredInMemoryOnly: true))
    }

    private func waitFor(_ predicate: () -> Bool) async throws {
        for _ in 0..<300 {
            if predicate() { return }
            try await Task.sleep(for: .milliseconds(5))
        }
        try #require(predicate(), "会话未在预期时间进入目标状态")
    }

    private func copy(_ stored: StoredChatAttachment, id: UUID? = nil, conversationID: UUID? = nil,
                      fileURL: URL? = nil, thumbnailURL: URL? = nil) -> StoredChatAttachment {
        StoredChatAttachment(id: id ?? stored.id, conversationID: conversationID ?? stored.conversationID,
                             fileName: stored.fileName, type: stored.type, fileURL: fileURL ?? stored.fileURL,
                             thumbnailURL: thumbnailURL ?? stored.thumbnailURL, byteCount: stored.byteCount)
    }
}

private struct ChatIntegrationWorkspace: Sendable {
    static let bundleID = "test.LightAIBar.ChatIntegration"
    let url: URL
    let processor: ChatAttachmentProcessor
    let conversationID = UUID()

    init() throws {
        url = FileManager().temporaryDirectory.appendingPathComponent("LightAIBar-ChatIntegration-\(UUID())", isDirectory: true)
            .standardizedFileURL.resolvingSymlinksInPath()
        try FileManager().createDirectory(at: url, withIntermediateDirectories: true)
        processor = try ChatAttachmentProcessor(applicationSupportDirectory: url, bundleIdentifier: Self.bundleID)
    }

    func reference() -> StoredChatAttachment {
        let id = UUID()
        return StoredChatAttachment(id: id, conversationID: conversationID, fileName: "missing.txt", type: .text,
            fileURL: processor.storageDirectory.appendingPathComponent(conversationID.uuidString)
                .appendingPathComponent(id.uuidString).appendingPathComponent("content.txt"), thumbnailURL: nil)
    }

    func saveText(_ text: String, named name: String, conversationID: UUID? = nil) async throws -> StoredChatAttachment {
        let source = url.appendingPathComponent(name)
        try Data(text.utf8).write(to: source)
        let attachment = try await processor.processFile(at: source)
        return try await processor.save(attachment, conversationID: conversationID ?? self.conversationID)
    }

    func saveImage(name: String = "image.png") async throws -> StoredChatAttachment {
        let context = try #require(CGContext(data: nil, width: 4, height: 2, bitsPerComponent: 8, bytesPerRow: 16,
            space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
        context.setFillColor(CGColor(red: 0.2, green: 0.5, blue: 0.8, alpha: 0.5))
        context.fill(CGRect(x: 0, y: 0, width: 4, height: 2))
        let image = try #require(context.makeImage())
        let data = try #require(NSBitmapImageRep(cgImage: image).representation(using: .png, properties: [:]))
        let processed = try await processor.processImage(data: data, fileName: name)
        return try await processor.save(.image(processed), conversationID: conversationID)
    }

    func savePDF(_ text: String) async throws -> StoredChatAttachment {
        let data = NSMutableData()
        let consumer = try #require(CGDataConsumer(data: data))
        var bounds = CGRect(x: 0, y: 0, width: 300, height: 200)
        let context = try #require(CGContext(consumer: consumer, mediaBox: &bounds, nil))
        context.beginPDFPage(nil)
        let string = NSAttributedString(string: text, attributes: [
            NSAttributedString.Key(kCTFontAttributeName as String): CTFontCreateWithName("Helvetica" as CFString, 12, nil),
        ])
        context.textPosition = CGPoint(x: 15, y: 100)
        CTLineDraw(CTLineCreateWithAttributedString(string), context)
        context.endPDFPage()
        context.closePDF()
        let source = url.appendingPathComponent("report.pdf")
        try (data as Data).write(to: source)
        let attachment = try await processor.processFile(at: source)
        return try await processor.save(attachment, conversationID: conversationID)
    }

    func remove() { try? FileManager().removeItem(at: url) }
}

private func integrationAnswer(_ events: [ChatStreamEvent], error: (any Error)? = nil) -> AsyncThrowingStream<ChatStreamEvent, Error> {
    AsyncThrowingStream { continuation in
        for event in events { continuation.yield(event) }
        continuation.finish(throwing: error)
    }
}

private final class IntegrationChatURLProtocol: URLProtocol, @unchecked Sendable {
    private struct State: Sendable {
        var requests: [URLRequest] = []
        var body = #"{"choices":[{"message":{"content":"OK"},"finish_reason":"stop"}]}"#
    }
    private static let state = OSAllocatedUnfairLock(initialState: State())
    static var requests: [URLRequest] { state.withLock { $0.requests } }

    static func reset(body: String? = nil) {
        state.withLock { $0 = State(body: body ?? State().body) }
    }

    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }

    override func startLoading() {
        var captured = request
        if captured.httpBody == nil, let stream = captured.httpBodyStream {
            stream.open()
            defer { stream.close() }
            var data = Data()
            var buffer = [UInt8](repeating: 0, count: 4_096)
            while stream.hasBytesAvailable {
                let count = stream.read(&buffer, maxLength: buffer.count)
                guard count > 0 else { break }
                data.append(contentsOf: buffer.prefix(count))
            }
            captured.httpBody = data
        }
        let capturedRequest = captured
        let body = Self.state.withLock {
            $0.requests.append(capturedRequest)
            return $0.body
        }
        guard let url = request.url,
              let response = HTTPURLResponse(url: url, statusCode: 200, httpVersion: "HTTP/1.1", headerFields: ["Content-Type": "application/json"]) else {
            client?.urlProtocol(self, didFailWithError: URLError(.badURL))
            return
        }
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        let data = Data(body.utf8)
        // 故意在 UTF-8 字符和 SSE 行中间拆包，且 SSE 也标成 JSON。
        for offset in stride(from: 0, to: data.count, by: 7) {
            client?.urlProtocol(self, didLoad: data.subdata(in: offset..<min(offset + 7, data.count)))
        }
        client?.urlProtocolDidFinishLoading(self)
    }

    override func stopLoading() {}
}
