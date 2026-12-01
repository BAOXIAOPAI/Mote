import Foundation
import Testing
@testable import LightAIBar

private actor ChatRequestGate {
    private var requests: [String: CheckedContinuation<[String], Never>] = [:]
    private var observers: [String: CheckedContinuation<Void, Never>] = [:]

    func request(_ text: String) async -> [String] {
        await withCheckedContinuation { continuation in
            requests[text] = continuation
            observers.removeValue(forKey: text)?.resume()
        }
    }

    func waitForRequest(_ text: String) async {
        if requests[text] != nil { return }
        await withCheckedContinuation { observers[text] = $0 }
    }

    func finish(_ text: String, words: [String]) {
        requests.removeValue(forKey: text)?.resume(returning: words)
    }
}

@Suite(.serialized)
@MainActor
struct ChatSessionTests {
    let config = AIConfiguration(baseURL: "https://example.com/v1", model: "test", apiKey: "test")

    @Test func followUpKeepsRolesAndClearStartsFresh() async throws {
        let session = ChatSession { messages, _ in
            chatAnswer([.delta(messages.map(\.role).joined(separator: ",")), .finished(reason: "stop")])
        }
        session.draft = "first"
        session.send(configuration: config)
        try await settle(session)
        #expect(session.messages.last?.content == "user")
        #expect(session.draft.isEmpty)
        session.draft = "second"
        session.send(configuration: config)
        try await settle(session)
        #expect(session.messages.last?.content == "user,assistant,user")
        session.clear()
        #expect(session.messages.isEmpty)
        #expect(session.draft.isEmpty)
    }

    @Test func partialAnswerGrowsWhileStreamingThenJoinsTheConversation() async throws {
        let (events, continuation) = AsyncThrowingStream<ChatStreamEvent, Error>.makeStream()
        let session = ChatSession { _, _ in events }
        session.draft = "  什么是缓存？\n"
        session.send(configuration: config)
        #expect(session.isSending)
        #expect(session.pendingQuestion == "什么是缓存？")
        #expect(session.partialAnswer.isEmpty)
        continuation.yield(.delta("复用"))
        try await waitFor { session.partialAnswer == "复用" }
        continuation.yield(.delta("之前的结果。"))
        try await waitFor { session.partialAnswer == "复用之前的结果。" }
        #expect(session.messages.isEmpty)
        #expect(session.isSending)
        continuation.yield(.finished(reason: "stop"))
        continuation.finish()
        try await settle(session)
        #expect(session.messages == [ChatMessage(role: "user", content: "什么是缓存？"),
                                     ChatMessage(role: "assistant", content: "复用之前的结果。")])
        #expect(session.pendingQuestion == nil)
        #expect(session.partialAnswer.isEmpty)
        #expect(session.draft.isEmpty)
        #expect(session.error == nil)
    }

    @Test func answerCutOffAtLengthLimitIsKeptWithNotice() async throws {
        let session = ChatSession { _, _ in chatAnswer([.delta("前半段"), .finished(reason: "length")]) }
        session.draft = "写一篇长文"
        session.send(configuration: config)
        try await settle(session)
        #expect(session.messages.last == ChatMessage(role: "assistant", content: "前半段"))
        #expect(session.draft.isEmpty)
        #expect(session.error == String(localized: "The answer reached the length limit and was cut off."))
    }

    @Test func unusableOrFailedAnswerShowsErrorAndKeepsDraft() async throws {
        let endings: [([ChatStreamEvent], (any Error)?, String)] = [
            ([.delta("hidden"), .finished(reason: "content_filter")], nil, ChatError.invalidResponse.localizedDescription),
            ([.delta(" \n"), .finished(reason: "stop")], nil, ChatError.invalidResponse.localizedDescription),
            ([], nil, ChatError.invalidResponse.localizedDescription),
            ([.delta("一半")], AIServiceError.networkError, AIServiceError.networkError.localizedDescription),
            ([], AIServiceError.unauthorized, AIServiceError.unauthorized.localizedDescription),
        ]
        for (events, failure, message) in endings {
            let session = ChatSession { _, _ in chatAnswer(events, error: failure) }
            session.draft = "retry me"
            session.send(configuration: config)
            try await settle(session)
            #expect(session.error == message)
            #expect(session.draft == "retry me")
            #expect(session.messages.isEmpty)
            #expect(session.pendingQuestion == nil)
            #expect(session.partialAnswer.isEmpty)
        }
    }

    @Test func stopDuringStreamingEndsStreamAndKeepsDraft() async throws {
        let (events, continuation) = AsyncThrowingStream<ChatStreamEvent, Error>.makeStream()
        let session = ChatSession { _, _ in events }
        session.draft = "可以改写的问题"
        session.send(configuration: config)
        continuation.yield(.delta("写到一半"))
        try await waitFor { session.partialAnswer == "写到一半" }
        session.stop()
        #expect(!session.isSending)
        #expect(session.pendingQuestion == nil)
        #expect(session.partialAnswer.isEmpty)
        #expect(session.draft == "可以改写的问题")
        // Ending the stream is what cancels the real service's request.
        guard case .terminated = continuation.yield(.delta("迟到")) else {
            Issue.record("Stop should end the answer stream")
            return
        }
        try await Task.sleep(for: .milliseconds(30))
        #expect(session.messages.isEmpty)
        #expect(session.partialAnswer.isEmpty)
        #expect(session.error == nil)
    }

    @Test func clearDiscardsLateReplyEvenWhenProviderIgnoresCancellation() async throws {
        let gate = ChatRequestGate()
        let session = ChatSession { _, _ in
            AsyncThrowingStream { continuation in
                // Deliberately keeps going after the session stops listening.
                Task {
                    let words = await gate.request("chat")
                    continuation.yield(.delta(words.joined()))
                    continuation.yield(.finished(reason: "stop"))
                    continuation.finish()
                }
            }
        }
        session.draft = "hello"
        session.send(configuration: config)
        await gate.waitForRequest("chat")
        session.clear()
        await gate.finish("chat", words: ["late"])
        try await Task.sleep(for: .milliseconds(30))
        #expect(session.messages.isEmpty)
        #expect(!session.isSending)
        #expect(session.draft.isEmpty)
        #expect(session.partialAnswer.isEmpty)
    }

    @Test func contextStaysBoundedWithCompletePairs() async throws {
        let session = ChatSession { messages, _ in
            #expect(messages.count <= 13)
            #expect(messages.first?.role == "user")
            return chatAnswer([.delta("answer"), .finished(reason: "stop")])
        }
        for index in 0..<10 {
            session.draft = "question \(index)"
            session.send(configuration: config)
            try await settle(session)
        }
        #expect(session.messages.count <= 14)
    }

    private func settle(_ session: ChatSession) async throws {
        try await waitFor { !session.isSending }
    }

    private func waitFor(_ predicate: () -> Bool) async throws {
        for _ in 0..<200 {
            if predicate() { return }
            try await Task.sleep(for: .milliseconds(5))
        }
        Issue.record("Chat did not reach the expected state")
    }
}

/// An answer stream that yields `events`, then ends with `error` if one is given.
private func chatAnswer(_ events: [ChatStreamEvent], error: (any Error)? = nil) -> AsyncThrowingStream<ChatStreamEvent, Error> {
    AsyncThrowingStream { continuation in
        for event in events { continuation.yield(event) }
        continuation.finish(throwing: error)
    }
}
